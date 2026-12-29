import AppKit
import UniformTypeIdentifiers

/// Pixels copied from the canvas, with where they came from so Paste can put them back in place.
struct PixelClipboard {
    let image: CGImage
    let origin: CGPoint
    /// The pasteboard's change count right after writing; a mismatch means another app copied since.
    let changeCount: Int
}

/// The copied pixels as PNG for other apps, made in the background: a large layer takes a third of a second, which Copy
/// shouldn't wait for. An app that asks sooner waits for the rest of it, and quitting hands it over first.
private final class CopiedPNG: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    /// The one on the pasteboard, which doesn't hold on to it itself.
    @MainActor private static var current: CopiedPNG?
    private let encoding = DispatchGroup()
    /// Written once, before `encoding` is done, and read only after.
    private var data: Data?

    @MainActor static func put(_ image: CGImage, on pasteboard: NSPasteboard) {
        let copy = CopiedPNG(), item = NSPasteboardItem()
        item.setDataProvider(copy, forTypes: [.png])
        current = copy
        DispatchQueue.global(qos: .userInitiated).async(group: copy.encoding) {
            copy.data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
        pasteboard.writeObjects([item])
        // The promise is kept as soon as it can be, so nothing is lost should the app not live to be asked.
        copy.encoding.notify(queue: .main) {
            guard current === copy, let data = copy.data else { return }
            item.setData(data, forType: .png)
        }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        encoding.wait()
        if let data { item.setData(data, forType: type) }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        DispatchQueue.main.async { if Self.current === self { Self.current = nil } }
    }
}

/// A whole layer copied with no selection. Paste brings it back complete — folder contents, mask, effects, editable
/// text: in this project as a copy above it, in another as dragging it onto that project's tab does.
struct CopiedLayer {
    /// Top to bottom as the document lists them; a layer inside a copied folder comes with the folder, not on its own.
    let ids: [UUID]
    /// As `PixelClipboard.changeCount`: anything copied since replaces it.
    let changeCount: Int
}

extension EditorSession {
    /// The pasteboard Copy and Paste use: the system's, except under tests, where each test process gets one of its own,
    /// so tests running in parallel processes don't copy over each other's pixels.
    static let pasteboard: NSPasteboard = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        ? .general : .withUniqueName()

    /// Whole-pixel bounds of what Copy takes: the selection, or the whole canvas without one.
    /// Path boolean operations leave tiny float noise (59.9999999), so round with a tolerance
    /// rather than letting it add a whole pixel.
    func selectionCopyRegion() -> CGRect? {
        guard let document else { return nil }
        let canvas = CGRect(origin: .zero, size: document.size)
        let bounds = selection?.coverageBounds ?? canvas
        let tolerance: CGFloat = 0.001
        let minX = floor(bounds.minX + tolerance), minY = floor(bounds.minY + tolerance)
        let region = CGRect(x: minX, y: minY, width: ceil(bounds.maxX - tolerance) - minX,
                            height: ceil(bounds.maxY - tolerance) - minY).intersection(canvas)
        guard !region.isNull, region.width >= 1, region.height >= 1 else { return nil }
        return region
    }

    var canCopyPixels: Bool {
        guard canEditLayers, let layer = activeLayer, !layer.isGroup || isMaskSelected, selection?.isEmpty != true else { return false }
        return isMaskSelected ? selectedMask(for: layer) != nil : layer.asset != nil
    }

    /// The active layer's pixels (or mask as opaque gray) exactly as they sit on the canvas,
    /// clipped to the selection (soft edges kept), or the whole canvas without one.
    /// `sixteenBit`: a 16-bit layer's pixels lifted at 16 bits (`DeepLayer`).
    func renderSelectedPixels(from layer: ImageLayer, mask: Bool, sixteenBit: Bool = false) throws -> (image: CGImage, region: CGRect)? {
        guard let document else { return nil }
        let clip = try selection?.clip(canvas: document.size)
        if clip != nil, clip?.coverage == nil { return nil }
        guard let region = selectionCopyRegion() else { return nil }
        let deep = sixteenBit && !mask ? try displayedAsset(for: layer).flatMap { try DeepLayer.flattened($0) } : nil
        let context = deep == nil ? try BrushRaster.context(width: Int(region.width), height: Int(region.height), mask: false)
                                  : try DeepLayer.context(width: Int(region.width), height: Int(region.height),
                                                          hdr: deep.map(DeepLayer.isHDR) ?? false)
        context.translateBy(x: -region.minX, y: -region.minY)
        clip?.apply(to: context)
        let transform = displayedTransform(for: layer)
        if mask, let owned = selectedMask(for: layer) {
            let placement = displayedMaskPlacement(for: layer)
            context.setFillColor(gray: placement == nil ? 0 : LayerMask.background(of: owned.asset.thumbnail), alpha: 1)
            context.fill(region)
            LayerRenderer.drawCoverage(owned.asset.image, transform: placement ?? transform, in: context)
        } else if !mask, let image = deep ?? displayedAsset(for: layer)?.image {
            LayerRenderer.draw(image, transform: transform, center: transform.center, in: context)
        } else { return nil }
        guard let image = context.makeImage() else { throw ExportError.render }
        return (image, region)
    }

    var canCopyMerged: Bool {
        canEditLayers && selection?.isEmpty != true && document?.renderLayers.contains { $0.asset != nil } == true
    }

    /// Shift-Cmd-C (Copy Merged): the selection across every visible layer, composited as
    /// the canvas shows it, including opacity, blend modes, and masks.
    func renderMergedPixels() throws -> (image: CGImage, region: CGRect)? {
        guard let document else { return nil }
        let clip = try selection?.clip(canvas: document.size)
        if clip != nil, clip?.coverage == nil { return nil }
        guard let region = selectionCopyRegion() else { return nil }
        // Composited on its own first, then drawn through the selection: a transparency layer would do the same,
        // but Color Burn and Color Dodge need to read what they are blending with, which a group hides.
        let composite = try BrushRaster.context(width: Int(region.width), height: Int(region.height), mask: false)
        composite.translateBy(x: -region.minX, y: -region.minY)
        drawLiveComposite(document, in: composite)
        guard let merged = composite.makeImage() else { throw ExportError.render }
        let context = try BrushRaster.context(width: Int(region.width), height: Int(region.height), mask: false)
        context.translateBy(x: -region.minX, y: -region.minY)
        clip?.apply(to: context)
        BrushRaster.draw(merged, in: region, mask: false, context: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return (image, region)
    }

    func copyMergedSelection() {
        guard canCopyMerged else { return }
        do {
            guard let copied = try renderMergedPixels() else { NSSound.beep(); return }
            store(copied)
        } catch { brushError = error.localizedDescription }
    }

    /// Copy with no selection copies the layer itself, for Paste here or in another project. That works for folders
    /// and adjustments too, which have no pixels of their own to copy.
    var canCopyLayer: Bool { canEditLayers && activeLayer != nil && selection == nil && !isMaskSelected }

    /// Cmd-C: copies the selected pixels (or the whole layer) for Paste, and to the system
    /// pasteboard as PNG for other apps.
    func copySelection() {
        guard canCopyPixels || canCopyLayer, let layer = activeLayer else { return }
        guard canCopyPixels else {
            let pasteboard = Self.pasteboard
            pasteboard.clearContents()
            pasteboard.setString(layer.id.uuidString, forType: NSPasteboard.PasteboardType("com.compositor.copied-layer"))
            pixelClipboard = nil
            copiedLayer = CopiedLayer(ids: copiedLayerIDs(), changeCount: pasteboard.changeCount)
            return
        }
        do {
            guard let copied = try renderSelectedPixels(from: layer, mask: isMaskSelected) else { NSSound.beep(); return }
            store(copied)
            if canCopyLayer { copiedLayer = CopiedLayer(ids: copiedLayerIDs(), changeCount: Self.pasteboard.changeCount) }
        } catch { brushError = error.localizedDescription }
    }

    /// Keeps pixels for Paste and puts them on the system pasteboard as PNG.
    private func store(_ copied: (image: CGImage, region: CGRect)) {
        let pasteboard = Self.pasteboard
        pasteboard.clearContents()
        CopiedPNG.put(copied.image, on: pasteboard)
        pixelClipboard = PixelClipboard(image: copied.image, origin: copied.region.origin, changeCount: pasteboard.changeCount)
        copiedLayer = nil
    }

    /// Cmd-X: copy, then clear the selected pixels.
    func cutSelection() async {
        guard selection != nil, canCopyPixels else { return }
        copySelection()
        await clearSelectedPixels()
    }

    var canPaste: Bool {
        guard document != nil, canEditLayers else { return false }
        if let pixelClipboard, Self.pasteboard.changeCount == pixelClipboard.changeCount { return true }
        return Self.pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Cmd-V: pastes as a new layer above the active one, or with a folder selected, just above the folder rather than
    /// inside it. Pixels copied here go back exactly where they came from; images copied in other apps are centered.
    func paste() {
        guard canPaste, let document else { return }
        let pasteboard = Self.pasteboard
        if let clip = pixelClipboard, pasteboard.changeCount == clip.changeCount {
            addPixelLayer(clip.image, at: clip.origin, name: nextLayerName(), editName: "Paste", besideFolder: true)
        } else if let external = NSImage(pasteboard: pasteboard)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let image = try? Self.sRGBCopy(of: external) {
            let origin = CGPoint(x: floor((document.size.width - CGFloat(image.width)) / 2),
                                 y: floor((document.size.height - CGFloat(image.height)) / 2))
            addPixelLayer(image, at: origin, name: nextLayerName(), editName: "Paste", besideFolder: true)
        } else { NSSound.beep() }
    }

    /// Cmd-V on the New canvas screen with an image on the clipboard rather than a size copied as text: a canvas the
    /// image's size, with the image in it, as importing the image makes. Files copied in the Finder come in themselves
    /// (the clipboard also holds their icon, as an image).
    var canPasteImageAsNewCanvas: Bool {
        guard document == nil, !isProjectBusy, !isImporting else { return false }
        let pasteboard = Self.pasteboard
        if let text = pasteboard.string(forType: .string), CanvasDocument.validDimension(text) != nil { return false }
        return !copiedImageFiles(pasteboard).isEmpty || pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    func pasteImageAsNewCanvas() async {
        guard canPasteImageAsNewCanvas else { return }
        let pasteboard = Self.pasteboard
        let files = copiedImageFiles(pasteboard)
        if !files.isEmpty { await importImages(files, allowDirectSave: false); return }
        // Image data alone: through a file, so it's read as any imported image is (16 bits kept, color converted).
        guard let type = pasteboard.availableType(from: [.png, .tiff]), let data = pasteboard.data(forType: type) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Pasted Image").appendingPathExtension(type == .png ? "png" : "tiff")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch { importError = error.localizedDescription; return }
        await importImages([file], allowDirectSave: false)
    }

    /// Image files copied in the Finder.
    private func copiedImageFiles(_ pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { url in
            UTType(filenameExtension: url.pathExtension).map { $0.conforms(to: .image) || url.pathExtension.lowercased() == "psd" } ?? false
        }
    }

    /// Cmd-J (Layer via Copy): the selection's pixels become a new layer in place; with no
    /// selection the whole layer is duplicated.
    func layerViaCopy() {
        guard canEditLayers, let layer = activeLayer, selection?.isEmpty != true else { return }
        // Without a selection it duplicates, folders included; with one it copies pixels, which a folder has none of.
        guard selection != nil else { duplicateActiveLayer(); return }
        guard !layer.isGroup else { return }
        do {
            guard let copied = try renderSelectedPixels(from: layer, mask: isMaskSelected) else { NSSound.beep(); return }
            addPixelLayer(copied.image, at: copied.region.origin, name: nextLayerName(), editName: "Layer via Copy")
        } catch { brushError = error.localizedDescription }
    }

    /// The selected layers Copy and Duplicate take whole, in document order, leaving out any inside a selected folder.
    private func copiedLayerIDs() -> [UUID] {
        let selected = selectedLayerIDs.union(activeLayerID.map { [$0] } ?? [])
        let nested = selected.reduce(into: Set<UUID>()) { $0.formUnion(descendantIDs(of: $1)) }
        return (document?.layers ?? []).map(\.id).filter { selected.contains($0) && !nested.contains($0) }
    }

    /// ⌘J and Duplicate Layer: every selected layer, as Photoshop does.
    func duplicateActiveLayer() {
        duplicateLayers(copiedLayerIDs())
    }

    /// A copy of each layer (a folder with all it holds), as one undo step: Duplicate Layer, and Paste of layers Copy
    /// took whole. One copy sits just above its original; several stack together, in their order, above the topmost
    /// original, as Photoshop's do. The copies end up selected.
    func duplicateLayers(_ ids: [UUID], editName: String = "Duplicate Layer") {
        guard canEditLayers, !ids.isEmpty else { return }
        let active = activeLayerID
        beginEdit(editName)
        var copiesOf: [UUID: UUID] = [:]
        for id in ids { if let copy = insertCopy(of: id) { copiesOf[id] = copy } }
        guard !copiesOf.isEmpty else { endEdit(); return }
        if copiesOf.count > 1, let layers = document?.layers {
            // Panel order, top first, so layers in different folders compare as they're seen.
            let panel = LayerHierarchy.entries(layers.map(\.hierarchyRecord), topFirst: true, collapsed: []).map(\.layer.id)
            let originals = panel.filter { copiesOf[$0] != nil }
            if let top = originals.first, let topLayer = layers.first(where: { $0.id == top }) {
                let parent = topLayer.parentID
                var below = top
                for original in originals.reversed() {
                    guard let copy = copiesOf[original], placeLayer(copy, in: parent, above: below) else { continue }
                    below = copy
                }
            }
        }
        relinkCopiedClipping(copiesOf)
        activeLayerID = active.flatMap { copiesOf[$0] } ?? copiesOf[ids[0]] ?? copiesOf.values.first
        selectedLayerIDs = Set(copiesOf.values)
        endEdit()
    }

    /// Inserts a copy of the layer and anything it holds just above it; returns the copy's id.
    private func insertCopy(of id: UUID) -> UUID? {
        guard let layer = document?.layers.first(where: { $0.id == id }),
              let index = document?.layers.firstIndex(where: { $0.id == layer.id }) else { return nil }
        let included = descendantIDs(of: layer.id).union([layer.id])
        let originals = (document?.layers ?? []).filter { included.contains($0.id) }
        guard (document?.layers.count ?? 0) + originals.count <= 10_000 else { return nil }
        guard canRetainGIFSources(in: (document?.layers ?? []) + originals) else { return nil }
        let mapping = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, UUID()) })
        let copies = originals.map { original in
            ImageLayer(id: mapping[original.id]!, asset: displayedAsset(for: original),
                name: original.name + (original.id == layer.id ? " copy" : ""), isVisible: original.isVisible,
                transform: original.transform, parentID: original.parentID.map { mapping[$0] ?? $0 },
                isGroup: original.isGroup, opacity: original.opacity, blendMode: original.blendMode,
                mask: original.mask, maskSourceID: original.maskSourceID.map { mapping[$0] ?? $0 },
                adjustment: original.adjustment, shape: original.shape, effects: original.effects, text: original.text,
                gifAnimation: currentGIFAnimation(for: original), movie: original.movie)
        }
        document?.layers.insert(contentsOf: copies, at: index + 1)
        for original in originals where collapsedGroupIDs.contains(original.id) {
            collapsedGroupIDs.insert(mapping[original.id]!)
        }
        return mapping[layer.id]
    }

    /// Each animation layer embeds its source and rebuilds its thumbnails on opening, even when runtime data is shared.
    func canRetainGIFSources(in layers: [ImageLayer]) -> Bool {
        var bytes = 0, thumbnailPixels = 0
        if layers.contains(where: { $0.gifAnimation?.framePixels.isEmpty == false }) {
            let pixels = layers.reduce(0) { total, layer in
                total + (layer.asset.map { $0.image.width * $0.image.height } ?? 0)
                    + (layer.gifAnimation?.framePixels.values.reduce(0) { $0 + $1.image.width * $1.image.height } ?? 0)
            }
            guard pixels <= DocumentLimits.documentPixelBudget else { return false }
        }
        for layer in layers {
            guard let source = layer.gifAnimation?.source else { continue }
            let pixels = source.frames.reduce(0) { $0 + $1.thumbnail.width * $1.thumbnail.height }
            guard source.data.count <= GIFSource.totalByteLimit - bytes,
                  pixels <= GIFSource.totalThumbnailPixelBudget - thumbnailPixels else { return false }
            bytes += source.data.count
            thumbnailPixels += pixels
        }
        return true
    }

    /// Option-drag in the Layers panel: a copy of the layer placed where it was dropped (inside `parent`,
    /// above `target`, or at the very bottom), as one undo step. Folders carry all descendants.
    @discardableResult
    func duplicateLayer(_ id: UUID, in parent: UUID?, above target: UUID? = nil, atBottom: Bool = false) -> Bool {
        guard canEditLayers,
              canPlaceLayer(id, in: parent) else { return false }
        beginEdit("Duplicate Layer")
        defer { endEdit() }
        selectLayer(id)
        duplicateActiveLayer()
        guard let copy = activeLayerID, copy != id else { return false }
        return placeLayer(copy, in: parent, above: target, atBottom: atBottom)
    }

    /// Inserts pixels as a new layer above the active one (inside its folder), all in one undo
    /// step. Pasting drops the selection, as in Photoshop; a drawn shape keeps it. With a folder active, the layer
    /// goes in at the folder's top, or with `besideFolder`, just above the folder, outside it.
    func addPixelLayer(_ image: CGImage, at origin: CGPoint, name: String, editName: String, dropsSelection: Bool = true, shape: LayerShape? = nil, text: LayerText? = nil, besideFolder: Bool = false) {
        guard let document, let thumbnail = try? PixelInvert.thumbnail(of: image) else { return }
        var layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: thumbnail, name: name), origin: origin)
        layer.name = name
        layer.shape = shape
        layer.text = text
        let intoFolder = activeLayer?.isGroup == true && !besideFolder
        layer.parentID = intoFolder ? activeLayerID : activeLayer?.parentID
        // Into a folder, it goes at the top of the folder, as a new blank layer does.
        let index = intoFolder ? newLayerIndex(in: document.layers)
            : document.layers.firstIndex { $0.id == activeLayerID }.map { $0 + 1 } ?? document.layers.count
        finishOpacityEdit()
        beginEdit(editName)
        self.document?.layers.insert(layer, at: index)
        // Added in the middle of a clipping group, it joins the group.
        if var layers = self.document?.layers {
            Self.adoptClipping(layer.id, in: &layers)
            self.document?.layers = layers
        }
        if dropsSelection { self.document?.selection = nil }
        activeLayerID = layer.id
        endEdit()
    }

    func nextLayerName() -> String {
        let names = Set(document?.layers.map(\.name) ?? [])
        var number = 1
        while names.contains("Layer \(number)") { number += 1 }
        return "Layer \(number)"
    }

    /// Normalizes an image from another app to the working sRGB RGBA format.
    private static func sRGBCopy(of image: CGImage) throws -> CGImage {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        guard let copy = context.makeImage() else { throw ExportError.render }
        return copy
    }
}
