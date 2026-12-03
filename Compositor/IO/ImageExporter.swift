import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Screen and sharing RGB outputs. Default is sRGB so existing export behavior is unchanged.
nonisolated enum ExportRGBProfile: String, CaseIterable, Sendable {
    case sRGB
    case displayP3

    var colorSpace: CGColorSpace {
        switch self {
        case .sRGB: return CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: return CGColorSpace(name: CGColorSpace.displayP3)!
        }
    }
}

nonisolated enum ExportError: LocalizedError {
    case tooLarge, render, encode
    var errorDescription: String? {
        switch self {
        case .tooLarge: "Image export supports canvases up to \(DocumentLimits.maxSurfaceMegapixels) megapixels and \(DocumentLimits.maxSide.formatted()) pixels per side."
        case .render: "The canvas could not be rendered. Try a smaller canvas."
        case .encode: "The image could not be encoded."
        }
    }
}

actor ImageExporter {
    static let shared = ImageExporter()

    /// `sixteenBit`: flattened at 16 bits a channel, drawing 16-bit layers from their 16-bit pixels (`DeepLayer`),
    /// for a 16-bit PNG. Layers, clipping stacks and adjustment layers come through at full precision; effects and
    /// blend modes that need their own surface pass through 8 bits on the way.
    /// `hdr` (with `sixteenBit`): flattened in half floats instead, keeping HDR layers' light brighter than white, for an
    /// EXR.
    /// `hdrClipHighlights`: when flattening for 8-bit SDR and the document has HDR layers, clip highlights to white as the
    /// on-screen layer does. The default is a luminance-preserving shoulder tone map (`DeepLayer.toneMappedSDR`).
    func render(_ snapshot: ProjectSnapshot, sixteenBit: Bool = false, hdr: Bool = false,
                hdrClipHighlights: Bool = false) throws -> ExportRaster {
        if !sixteenBit, !hdr, !hdrClipHighlights,
           snapshot.images.values.contains(where: \.isHDR) {
            let floated = try render(snapshot, sixteenBit: true, hdr: true)
            let mapped = try DeepLayer.toneMappedSDR(floated.image)
            return ExportRaster(image: try DeepLayer.dithered(mapped), resolution: floated.resolution)
        }
        if sixteenBit, !hdr, snapshot.images.values.contains(where: \.isHDR) {
            let floated = try render(snapshot, sixteenBit: true, hdr: true)
            let mapped = try DeepLayer.toneMappedSDR(floated.image)
            return ExportRaster(image: mapped, resolution: floated.resolution)
        }
        let width = snapshot.manifest.width, height = snapshot.manifest.height
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height),
              width * height <= DocumentLimits.maxSurfacePixels else { throw ExportError.tooLarge }
        return try autoreleasepool {
            let hdr = hdr && sixteenBit
            guard let space = hdr ? DeepLayer.hdrSpace : CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height,
                                          bitsPerComponent: sixteenBit ? 16 : 8, bytesPerRow: width * (sixteenBit ? 8 : 4), space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                              | (sixteenBit ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
                                              | (hdr ? CGBitmapInfo.floatComponents.rawValue : 0)) else {
                throw ExportError.render
            }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            let records = Dictionary(uniqueKeysWithValues: snapshot.manifest.layers.map { ($0.id, $0) })
            for layer in snapshot.manifest.layers {
                guard layer.imageFile == nil || snapshot.images[layer.id] != nil,
                      layer.maskFile == nil || snapshot.masks[layer.id] != nil else { throw ProjectError.missingImage }
            }
            try LiveMaskGraph.validate(snapshot.manifest.layers)
            let live = LiveMaskRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: height), source: { records[$0]?.maskSourceID }) { id, target in
                guard let layer = records[id], let asset = snapshot.images[id] else { return }
                let image = sixteenBit ? (try? DeepLayer.flattened(asset)) ?? asset.image : asset.image
                let opacity = layer.effectiveOpacity(in: records)
                let mask = snapshot.mask(for: layer).flatMap { $0.clipImage(placement: $0.placement, over: layer.transform, width: image.width, height: image.height) }
                let effects = LayerEffectsRenderer.cached(image, mask: mask, effects: layer.effects)
                func drawLayer(_ mode: LayerBlendMode, _ into: CGContext) {
                    if let effects {
                        let grown = LayerEffectsRenderer.placed(layer.transform, image: effects.image, inset: effects.inset)
                        LayerRenderer.draw(effects.image, transform: grown, center: grown.center,
                            opacity: opacity, blendMode: mode, mask: nil, in: into)
                        return
                    }
                    LayerRenderer.draw(image, transform: layer.transform, center: layer.transform.center,
                        opacity: opacity, blendMode: mode, mask: mask, in: into)
                }
                let mode = layer.blendMode ?? .normal
                // Core Graphics blends these two wrong; see SeparableBlend.
                if SeparableBlend.needsSurface(mode), SeparableBlend.draw(mode, in: target, body: { drawLayer(.normal, $0) }) { return }
                drawLayer(mode, target)
            }
            live.sixteenBit = sixteenBit
            live.hdr = hdr
            live.adjustment = { records[$0]?.adjustment }
            live.adjustmentOpacity = { records[$0]?.effectiveOpacity(in: records) ?? 1 }
            live.adjustmentClip = { id, ctx in
                if let layer = records[id], let image = snapshot.mask(for: layer)?.enabledImage {
                    FolderMaskClip(image: image, transform: layer.transform).apply(center: layer.transform.center, in: ctx)
                }
            }
            live.prepareStacks(LayerHierarchy.visibleLayers(snapshot.manifest.layers).map(\.id), parent: { records[$0]?.parentID }, blend: { records[$0]?.blendMode ?? .normal })
            FolderMaskClip.draw(LayerHierarchy.visibleLayers(snapshot.manifest.layers).map(\.id), parent: { records[$0]?.parentID }, clip: { id in
                guard let folder = records[id], let image = snapshot.mask(for: folder)?.enabledImage else { return nil }
                let clip = FolderMaskClip(image: image, transform: folder.transform)
                return { clip.apply(center: folder.transform.center, in: $0) }
            }, in: context) { live.drawComposite($0, in: context) }
            guard let image = context.makeImage() else { throw ExportError.render }
            return ExportRaster(image: image, resolution: snapshot.manifest.resolution ?? 72)
        }
    }

    /// The Space-bar preview, saved in the project's QuickLook folder: the flattened image on white, a JPEG up to
    /// 1,024 px on the long side, about 100–200 KB. Nil for canvases too large to flatten on every save.
    func quickLookImages(_ snapshot: ProjectSnapshot) -> QuickLookImages? {
        guard snapshot.manifest.width * snapshot.manifest.height <= 50_000_000,
              let raster = try? render(snapshot),
              let preview = try? scaledJPEG(raster.image, longSide: 1024) else { return nil }
        return QuickLookImages(preview: preview)
    }

    private func scaledJPEG(_ image: CGImage, longSide: CGFloat) throws -> Data {
        let scale = min(1, longSide / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded())), height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        return try autoreleasepool {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw ExportError.render }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
            guard let flattened = context.makeImage() else { throw ExportError.render }
            return try encode(flattened, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        }
    }

    func pngData(_ snapshot: ProjectSnapshot) throws -> Data {
        try pngData(render(snapshot))
    }

    func automationPreview(_ snapshot: ProjectSnapshot) throws -> Data {
        let image = try render(snapshot).image
        let scale = min(1, 960 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let preview = context.makeImage() else { throw ExportError.render }
        return try encode(preview, type: .png)
    }

    /// The document as a layered Photoshop file (see `PSDWriter`), and its flattened picture for the preview. 16 bits a
    /// channel when a layer is.
    func psdData(_ snapshot: ProjectSnapshot) throws -> (data: Data, preview: CGImage) {
        let sixteenBit = snapshot.images.values.contains { $0.deep != nil }
        let composite = try render(snapshot, sixteenBit: sixteenBit)
        // The preview first, while the file isn't there yet: making it takes a few copies of the picture for a moment.
        let preview = sixteenBit ? try DeepLayer.dithered(composite.image) : composite.image
        let data = try PSDWriter.write(snapshot, composite: composite.image, sixteenBit: sixteenBit)
        return (data, preview)
    }

    /// Export Layers as PNGs: the layer `id` on its own, as it looks in the document, trimmed to its pixels. Nil when it
    /// has none, as an adjustment layer or an empty one.
    func layerPNGData(_ snapshot: ProjectSnapshot, layer id: UUID) throws -> Data? {
        let raster = try render(Self.isolating(id, in: snapshot))
        guard let trimmed = ImageTrim.trimImage(raster.image, options: TrimOptions()) else { return nil }
        return try pngData(ExportRaster(image: trimmed, resolution: raster.resolution))
    }

    /// `snapshot` with only the layer `id` showing: it, shown even if it's hidden; what's inside it, if it's a folder, and
    /// the layers clipped to it, each as shown or hidden as it is; and the folders it's in, so their opacity and masks
    /// still apply. Everything else is hidden.
    static func isolating(_ id: UUID, in snapshot: ProjectSnapshot) -> ProjectSnapshot {
        var manifest = snapshot.manifest
        let parents = Dictionary(uniqueKeysWithValues: manifest.layers.map { ($0.id, $0.parentID) })
        var folders: Set<UUID> = []
        var parent = parents[id] ?? nil
        while let folder = parent, folders.insert(folder).inserted { parent = parents[folder] ?? nil }
        func isInside(_ layer: UUID) -> Bool {
            var seen: Set<UUID> = []
            var parent = parents[layer] ?? nil
            while let folder = parent, seen.insert(folder).inserted {
                if folder == id { return true }
                parent = parents[folder] ?? nil
            }
            return false
        }
        let kept = Set(manifest.layers.map(\.id).filter { $0 == id || isInside($0) })
        for index in manifest.layers.indices {
            let layer = manifest.layers[index]
            if layer.id == id || folders.contains(layer.id) { manifest.layers[index].isVisible = true }
            else if !kept.contains(layer.id) && !(layer.maskSourceID.map(kept.contains) ?? false) {
                manifest.layers[index].isVisible = false
            }
        }
        return ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks, animations: snapshot.animations)
    }

    /// The flattened canvas as a TIFF, compressed losslessly: transparency kept in RGB, or with `cmyk`, in that profile's
    /// inks over `matte`, the profile embedded, as print shops take it.
    func tiffData(_ raster: ExportRaster, cmyk: CMYKProfile? = nil, matte: CGColor = CGColor(gray: 1, alpha: 1)) throws -> (data: Data, preview: CGImage) {
        try Task.checkCancellation()
        let image = try cmyk.map { try CMYK.convert(raster.image, to: $0, over: matte) } ?? raster.image
        let data = try encode(image, type: .tiff, properties: [
            kCGImagePropertyDPIWidth: raster.resolution, kCGImagePropertyDPIHeight: raster.resolution,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5], // LZW
        ] as CFDictionary)
        return (data, image)
    }

    /// An HDR flattening (`render(_:sixteenBit:hdr:)`) as OpenEXR, highlights kept.
    func exrData(_ raster: ExportRaster) throws -> Data {
        try encode(raster.image, type: .openEXR, properties: [
            kCGImagePropertyDPIWidth: raster.resolution, kCGImagePropertyDPIHeight: raster.resolution
        ] as CFDictionary)
    }

    func pngData(_ raster: ExportRaster) throws -> Data {
        try encode(raster.image, type: .png, properties: [
            kCGImagePropertyDPIWidth: raster.resolution, kCGImagePropertyDPIHeight: raster.resolution
        ] as CFDictionary)
    }

    /// The flattened canvas at another size, for Export As: resampled at high quality, keeping its resolution, so a
    /// smaller copy is a smaller print too.
    /// Converts a premultiplied RGB flattening into `profile`, over `matte` where alpha is clear. Keeps 16-bit precision
    /// when the source is 16-bit; does not route through an 8-bit intermediate.
    func convertRGB(_ image: CGImage, to profile: ExportRGBProfile, over matte: CGColor) throws -> CGImage {
        let width = image.width, height = image.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if image.bitsPerComponent > 8 {
            let sourceSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
            guard let flat = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8,
                                       space: sourceSpace,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                           | CGBitmapInfo.byteOrder16Little.rawValue),
                  let target = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8,
                                         space: profile.colorSpace,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                             | CGBitmapInfo.byteOrder16Little.rawValue) else {
                throw ExportError.render
            }
            flat.setFillColor(matte)
            flat.fill(bounds)
            flat.draw(image, in: bounds)
            guard let flattened = flat.makeImage() else { throw ExportError.render }
            target.setRenderingIntent(.relativeColorimetric)
            target.interpolationQuality = .high
            target.draw(flattened, in: bounds)
            guard let result = target.makeImage() else { throw ExportError.render }
            return result
        }
        guard let flat = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let target = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: profile.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ExportError.render
        }
        flat.setFillColor(matte)
        flat.fill(bounds)
        flat.draw(image, in: bounds)
        guard let flattened = flat.makeImage() else { throw ExportError.render }
        target.setRenderingIntent(.relativeColorimetric)
        target.draw(flattened, in: bounds)
        guard let result = target.makeImage() else { throw ExportError.render }
        return result
    }

    func resized(_ raster: ExportRaster, width: Int, height: Int) throws -> ExportRaster {
        guard width != raster.image.width || height != raster.image.height else { return raster }
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height),
              width * height <= DocumentLimits.maxSurfacePixels else { throw ExportError.tooLarge }
        try Task.checkCancellation()
        return try autoreleasepool {
            // A 16-bit flattening stays 16-bit, an HDR one HDR.
            let deep = raster.image.bitsPerComponent > 8, hdr = DeepLayer.isHDR(raster.image)
            guard let space = hdr ? DeepLayer.hdrSpace : CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8,
                                          bytesPerRow: width * (deep ? 8 : 4), space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                              | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
                                              | (hdr ? CGBitmapInfo.floatComponents.rawValue : 0)) else { throw ExportError.render }
            context.interpolationQuality = .high
            context.draw(raster.image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = context.makeImage() else { throw ExportError.render }
            return ExportRaster(image: image, resolution: raster.resolution)
        }
    }

    private func encode(_ image: CGImage, type: UTType, properties: CFDictionary? = nil) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw ExportError.encode
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encode }
        return data as Data
    }

    /// `cmyk`: in that profile's inks, for print, the profile embedded.
    func jpeg(_ raster: ExportRaster, options: JPEGOptions, cmyk: CMYKProfile? = nil) throws -> JPEGResult {
        try Task.checkCancellation()
        return try autoreleasepool {
            let image = raster.image
            guard let context = CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
            let matte = CGColor(colorSpace: context.colorSpace!, components: [options.red, options.green, options.blue, 1])!
            context.setFillColor(matte)
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.fill(bounds)
            context.draw(image, in: bounds)
            guard var flattened = context.makeImage() else { throw ExportError.render }
            if let cmyk { flattened = try CMYK.convert(flattened, to: cmyk, over: matte) }
            try Task.checkCancellation()
            let data = try encode(flattened, type: .jpeg,
                properties: [kCGImageDestinationLossyCompressionQuality: min(1, max(0, options.quality)),
                             kCGImagePropertyDPIWidth: raster.resolution,
                             kCGImagePropertyDPIHeight: raster.resolution] as CFDictionary)
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    // Full size, so the dialog's 100% view shows the real artifacts; capped to keep memory in bounds.
                    kCGImageSourceThumbnailMaxPixelSize: min(max(image.width, image.height), 8192),
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { throw ExportError.encode }
            return JPEGResult(data: data, preview: preview)
        }
    }

    /// The picture over a solid color, as a page with that background shows it.
    func flattened(_ raster: ExportRaster, over background: CGColor) throws -> CGImage {
        let image = raster.image
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(background)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { throw ExportError.render }
        return flattened
    }

    func exportPNG(_ snapshot: ProjectSnapshot, to url: URL) throws {
        let data = try pngData(snapshot)
        try write(data, to: url)
    }

    /// One page the document's printed size (its pixels at its resolution), holding the flattened canvas at full
    /// resolution. Core Graphics keeps the pixels lossless, and transparency stays transparent, as in a PNG.
    func pdfData(_ snapshot: ProjectSnapshot) throws -> Data {
        try pdfData(render(snapshot))
    }

    /// `background` fills the page under the picture; nil leaves it clear, as a viewer then shows its own paper.
    /// `cmyk`: the picture in that profile's inks, over `background` (or white paper), for print.
    func pdfData(_ raster: ExportRaster, background: CGColor? = nil, cmyk: CMYKProfile? = nil) throws -> Data {
        let pointsPerPixel = 72 / (raster.resolution > 0 ? raster.resolution : 72)
        var page = CGRect(x: 0, y: 0, width: CGFloat(raster.image.width) * pointsPerPixel,
                          height: CGFloat(raster.image.height) * pointsPerPixel)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw ExportError.encode }
        context.beginPDFPage(nil)
        if let background {
            context.setFillColor(background)
            context.fill(page)
        }
        if let cmyk {
            context.draw(try CMYK.convert(raster.image, to: cmyk, over: background ?? CGColor(gray: 1, alpha: 1)), in: page)
        } else {
            context.draw(raster.image, in: page)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func exportPDF(_ snapshot: ProjectSnapshot, to url: URL) throws {
        let data = try pdfData(snapshot)
        try write(data, to: url)
    }

    func write(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) }
            catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }
}

nonisolated struct QuickLookImages: Sendable {
    let preview: Data
}
nonisolated struct ExportRaster: @unchecked Sendable {
    let image: CGImage
    var resolution: Double = 72
}
nonisolated struct JPEGOptions: Equatable, Sendable {
    var quality: Double = 0.85
    var red: CGFloat = 1
    var green: CGFloat = 1
    var blue: CGFloat = 1
}
nonisolated struct JPEGResult: @unchecked Sendable {
    let data: Data
    let preview: CGImage
}
