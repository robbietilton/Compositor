import AppKit
import Testing
@testable import Compositor

/// Fill fades a layer's own pixels and leaves its effects as they are, as Photoshop's Fill opacity does: at 0% a
/// stroke, a shadow or a color overlay is all that is left.
@MainActor struct FillEffectTests {
    /// A 200 × 200 image with a black disc of radius 60 in the middle.
    private func disc() throws -> CGImage {
        let context = try BrushRaster.context(width: 200, height: 200, mask: false)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fillEllipse(in: CGRect(x: 40, y: 40, width: 120, height: 120))
        return try #require(context.makeImage())
    }

    /// The premultiplied RGBA at (x, y), top row first.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let context = try BrushRaster.copy(image)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let at = (y * image.width + x) * 4
        return (0..<4).map { Int(bytes[at + $0]) }
    }

    private func close(_ a: [Int], _ b: [Int], within: Int = 3) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) <= within }
    }

    @Test func atZeroOnlyTheStrokeIsLeft() throws {
        let effects = LayerEffects(stroke: StrokeEffect(size: 12, red: 1, green: 0, blue: 0, opacity: 1), fill: FillEffect())
        let (image, inset) = try LayerEffectsRenderer.render(try disc(), mask: nil, effects: effects)
        let center = 100 + Int(inset)
        #expect(try pixel(image, center, center)[3] == 0)
        #expect(close(try pixel(image, center + 66, center), [255, 0, 0, 255]))
    }

    @Test func halfFillHalvesThePixels() throws {
        let effects = LayerEffects(fill: FillEffect(opacity: 0.5))
        let (image, inset) = try LayerEffectsRenderer.render(try disc(), mask: nil, effects: effects)
        let center = 100 + Int(inset)
        #expect(close(try pixel(image, center, center), [0, 0, 0, 128]))
    }

    /// A color overlay stays at its own strength while the pixels beneath it fade: a half-white overlay on black at
    /// half fill is half white over a quarter of black.
    @Test func interiorEffectsStayAsThePixelsFade() throws {
        let overlay = ColorOverlayEffect(red: 1, green: 1, blue: 1, opacity: 0.5)
        let expected = [128, 128, 128, 191]
        let effects = LayerEffects(colorOverlay: overlay, fill: FillEffect(opacity: 0.5))
        let (image, inset) = try LayerEffectsRenderer.render(try disc(), mask: nil, effects: effects)
        let center = 100 + Int(inset)
        let middle = try pixel(image, center, center)
        #expect(close(middle, expected), "\(middle)")
        // The CPU fallback, directly: the same pixels.
        let shown = try disc()
        let styled = try BrushRaster.copy(shown)
        LayerEffectsRenderer.recolor(styled, overlay.color, alpha: overlay.opacity, amount: nil,
                                     in: CGRect(x: 0, y: 0, width: 200, height: 200))
        let faded = try LayerEffectsRenderer.faded(try #require(styled.makeImage()), shown: shown,
                                                   in: CGRect(x: 0, y: 0, width: 200, height: 200),
                                                   size: CGSize(width: 200, height: 200), by: 0.5,
                                                   interior: LayerEffects(colorOverlay: overlay))
        let cpu = try pixel(faded, 100, 100)
        #expect(close(cpu, expected), "\(cpu)")
        // And the edge outside the disc stays empty: the overlay is kept to the layer's shape.
        #expect(try pixel(faded, 10, 10)[3] == 0)
    }

    @Test func aHiddenFillLeavesThePixels() throws {
        let effects = LayerEffects(stroke: StrokeEffect(size: 4), fill: FillEffect(enabled: false))
        #expect(effects.fillOpacity == 1)
        let (image, inset) = try LayerEffectsRenderer.render(try disc(), mask: nil, effects: effects)
        #expect(try pixel(image, 100 + Int(inset), 100 + Int(inset))[3] == 255)
    }

    /// A project keeps its Fill, and an older version can't claim one.
    @Test func fillIsSavedAndReopened() async throws {
        let session = EditorSession()
        session.createDocument(width: 48, height: 48)
        let image = try #require(try BrushRaster.context(width: 24, height: 24, mask: false).makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Sample"))
        let id = try #require(session.activeLayerID)
        session.setEffects(LayerEffects(stroke: StrokeEffect(size: 4), fill: FillEffect(opacity: 0.25)))
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".comp")
        defer { try? FileManager.default.removeItem(at: project) }
        let snapshot = try #require(session.projectSnapshot())
        #expect(snapshot.manifest.version == ProjectManifest.current)
        try await ProjectStore.shared.save(snapshot, to: project)
        let loaded = try await ProjectStore.shared.load(from: project)
        #expect(loaded.manifest.layers.first { $0.id == id }?.effects?.fill?.opacity == 0.25)
        // Declared as version 23, the same project is refused rather than drawn with the pixels the fill hides;
        // without the fill, it opens.
        let manifest = project.appendingPathComponent("manifest.json")
        func declare23(keepingFill: Bool) throws {
            let data = try Data(contentsOf: manifest)
            var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["version"] = 23
            var layers = try #require(json["layers"] as? [[String: Any]])
            for index in layers.indices where !keepingFill {
                if var effects = layers[index]["effects"] as? [String: Any] {
                    effects["fill"] = nil
                    layers[index]["effects"] = effects
                }
            }
            json["layers"] = layers
            try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        }
        try declare23(keepingFill: true)
        await #expect(throws: (any Error).self) { try await ProjectStore.shared.load(from: project) }
        try declare23(keepingFill: false)
        _ = try await ProjectStore.shared.load(from: project)
    }

    @Test func addingFillStartsWithThePixelsGone() throws {
        let session = EditorSession()
        session.createDocument(width: 48, height: 48)
        let context = try BrushRaster.context(width: 24, height: 24, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 3, y: 3, width: 18, height: 18))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Sample"))
        session.addEffect(.fill)
        #expect(session.activeEffects.fill?.opacity == 0)
        #expect(session.activeEffects.kinds == [.fill])
        session.changeEffects { $0.fill?.opacity = 0.4 }
        session.finishEffectsEditing(commit: true)
        #expect(session.activeEffects.fill?.opacity == 0.4)
        let id = try #require(session.activeLayerID)
        session.toggleEffect(.fill, on: id)
        #expect(session.activeEffects.fillOpacity == 1)
    }
}

/// Effects follow a slider while it is dragged, not only once it stops.
@MainActor struct EffectsPreviewDragTests {
    @Test func previewsLandWhileTheSettingsKeepChanging() async throws {
        let session = EditorSession()
        session.createDocument(width: 800, height: 800)
        let context = try BrushRaster.context(width: 600, height: 600, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fillEllipse(in: CGRect(x: 50, y: 50, width: 500, height: 500))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Disc"))
        var layer = try #require(session.activeLayer)
        let cache = EffectsPreviewCache()
        cache.prepare(layers: [layer])
        // A change every 8 ms for half a second, as a slider sends them; each previous request was still waiting
        // or rendering when the next came.
        var landedDuringDrag = 0
        for step in 0..<60 {
            layer.effects = LayerEffects(stroke: StrokeEffect(size: CGFloat(4 + step)), shadow: ShadowEffect(blur: CGFloat(10 + step)))
            _ = cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil) { landedDuringDrag += 1 }
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(landedDuringDrag > 0, "no preview reached the canvas until the drag stopped")
    }
}

/// A layer's effects follow a color adjustment or filter as it previews, not only once it is applied.
@MainActor struct EffectsFollowPreviewTests {
    @Test func aFilterPreviewShowsWithTheLayersStroke() async throws {
        let session = EditorSession()
        session.createDocument(width: 5000, height: 2000)
        // Wider than the filter preview's 2048 limit, so the preview is made on a copy about half the size.
        let context = try BrushRaster.context(width: 4096, height: 1024, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 512, y: 256, width: 3072, height: 512))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Bar"))
        session.setEffects(LayerEffects(stroke: StrokeEffect(size: 20)))
        let layer = try #require(session.activeLayer)
        #expect(session.colorPreviewLayer(for: layer, transform: layer.transform) == nil)

        session.beginFilter(.gaussianBlur)
        session.updateFilter(FilterSettings(radius: 8), preview: true)
        for _ in 0..<400 where session.filterEdit?.previewImage(for: layer.id) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let shown = try #require(session.filterEdit?.previewImage(for: layer.id))
        let transform = session.displayedTransform(for: layer)
        let previewing = try #require(session.colorPreviewLayer(for: layer, transform: transform))
        // The effects are made from the blurred preview, not the pixels under it...
        #expect(previewing.asset?.image === shown)
        // ...with the stroke as wide on the canvas as it will be: the preview has fewer pixels per point.
        let ratio = (CGFloat(shown.width) / transform.size.width) / (CGFloat(image.width) / layer.transform.size.width)
        #expect(ratio < 0.75)
        #expect(abs((previewing.effects?.stroke?.size ?? 0) - 20 * ratio) < 0.01)
        session.cancelFilter()
    }
}

/// Pressing OK on a filter keeps the effects made from its preview on screen until those of the applied pixels are
/// ready, where the preview drew them, rather than flashing the layer without them.
@MainActor struct EffectsThroughOKTests {
    private func image(_ width: Int, _ height: Int, gray: CGFloat) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 4, y: 4, width: width - 8, height: height - 8))
        return try #require(context.makeImage())
    }

    @Test func thePreviewsEffectsStandInForTheAppliedOnes() async throws {
        let cache = EffectsPreviewCache()
        var layer = ImageLayer(name: "Box", blankSize: CGSize(width: 40, height: 40))
        layer.effects = LayerEffects(stroke: StrokeEffect(size: 4))
        let grown = LayerTransform(origin: CGPoint(x: -10, y: -10), size: CGSize(width: 60, height: 60))
        layer.asset = ImportedImage(image: try image(60, 60, gray: 0.5), thumbnail: try image(60, 60, gray: 0.5), name: "Box")
        cache.prepare(layers: [layer])
        // The preview's effects, drawn on the grown layer.
        var landed = false
        _ = cache.preview(for: layer, mask: nil, transform: grown, maskPlacement: nil, followsPreview: true) { landed = true }
        for _ in 0..<300 where !landed { try await Task.sleep(for: .milliseconds(10)) }
        try #require(landed)
        // OK: new pixels on a trimmed layer. Their effects aren't made yet, and the preview's are shown where they were.
        let applied = try image(50, 50, gray: 0.4)
        layer.asset = ImportedImage(image: applied, thumbnail: applied, name: "Box")
        let trimmed = LayerTransform(origin: CGPoint(x: -5, y: -5), size: CGSize(width: 50, height: 50))
        let shown = try #require(cache.preview(for: layer, mask: nil, transform: trimmed, maskPlacement: nil) {})
        let placement = try #require(shown.placement)
        #expect(placement == LayerEffectsRenderer.placed(grown, image: shown.image, inset: shown.inset))
    }
}

/// An effect's panel is one undo step however many changes it took, and Cancel leaves none.
@MainActor struct EffectsPanelUndoTests {
    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 48, height: 48)
        let context = try BrushRaster.context(width: 24, height: 24, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 3, y: 3, width: 18, height: 18))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Sample"))
        return session
    }

    @Test func draggingAStrokesSizeThenOKIsOneStep() throws {
        let session = try session()
        let count = session.history.undoCount
        session.addEffect(.stroke)
        for size in 1...20 { session.changeEffects { $0.stroke?.size = CGFloat(size) } }
        #expect(session.activeEffects.stroke?.size == 20, "the canvas shows each change as it is made")
        session.finishEffectsEditing(commit: true)
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Add Stroke")
        session.undo()
        #expect(session.activeEffects.stroke == nil)
        session.redo()
        #expect(session.activeEffects.stroke?.size == 20)

        // Editing it again: one step back to the size it had.
        let id = try #require(session.activeLayerID)
        session.selectEffect(.stroke, on: id, editing: true)
        for size in 21...30 { session.changeEffects { $0.stroke?.size = CGFloat(size) } }
        session.finishEffectsEditing(commit: true)
        #expect(session.history.undoCount == count + 2 && session.history.undoName == "Edit Stroke")
        session.undo()
        #expect(session.activeEffects.stroke?.size == 20)
    }

    @Test func cancelRecordsNothing() throws {
        let session = try session()
        let count = session.history.undoCount
        session.addEffect(.shadow)
        session.changeEffects { $0.shadow?.distance = 40 }
        session.finishEffectsEditing(commit: false)
        #expect(session.activeEffects.shadow == nil && session.history.undoCount == count)
    }
}
