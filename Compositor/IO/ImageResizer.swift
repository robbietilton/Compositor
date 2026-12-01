import Foundation
import CoreGraphics

nonisolated struct ImageSizeOptions: Sendable {
    var width: Int
    var height: Int
    var resolution: Double
    var sampling: LayerSampling = .high
    /// One-shot 4× learned upscale of the rasterized quarter-resolution pass. Sampling on layers stays `.high`.
    var appleSuperResolution = false
}

actor ImageResizer {
    static let shared = ImageResizer()

    func resize(_ snapshot: ProjectSnapshot, to options: ImageSizeOptions) async throws -> ProjectSnapshot {
        guard (1...DocumentLimits.maxSide).contains(options.width), (1...DocumentLimits.maxSide).contains(options.height),
              options.resolution.isFinite, (1...9600).contains(options.resolution) else { throw ProjectError.tooLarge }
        let old = snapshot.manifest
        var manifest = ProjectManifest(resolution: options.resolution, documentID: old.documentID,
            width: options.width, height: options.height, activeLayerID: old.activeLayerID, layers: [],
            guides: old.guides)
        if old.width == options.width && old.height == options.height {
            manifest.layers = old.layers
            return ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks,
                                   animations: snapshot.animations,
                                   reshapeSources: snapshot.reshapeSources,
                                   reshapeMeshes: snapshot.reshapeMeshes,
                                   correctionSources: snapshot.correctionSources,
                                   correctionStacks: snapshot.correctionStacks)
        }
        guard options.width * options.height <= DocumentLimits.maxSurfacePixels else { throw ProjectError.tooLarge }
        let sx = CGFloat(options.width) / CGFloat(old.width)
        let sy = CGFloat(options.height) / CGFloat(old.height)
        if options.appleSuperResolution {
            guard abs(sx - 4) < 0.001, abs(sy - 4) < 0.001 else { throw AppleSuperResolutionError.notFourTimes }
            guard await AppleSuperResolutionScaler.shared.isAvailable() else { throw AppleSuperResolutionError.unsupported }
            for layer in old.layers where layer.correctionStack != nil || layer.reshape != nil {
                throw LayerCorrectionError.unsupported("Apple Super Resolution cannot resize layers with persistent correction stacks or reshape sources.")
            }
        }
        // Effects are sized in pixels, so they scale with the pixels, as Photoshop's Scale Styles does: by the mean of
        // the two factors when the image is stretched. Live text and shapes are resampled into plain pixels.
        let effectScale = (sx * sy).squareRoot()
        manifest.guides = old.guides?.map { $0.scaled(x: sx, y: sy) }
        var images: [UUID: ImportedImage] = [:]
        var masks: [UUID: ImportedImage] = [:]
        var animations = snapshot.animations
        var reshapeSources: [UUID: ImportedImage] = [:]
        var reshapeMeshes: [UUID: MeshWarpPersistentState] = [:]
        var correctionSources: [UUID: ImportedImage] = [:]
        var correctionStacks: [UUID: LayerCorrectionStackPersistentState] = [:]
        var usedPixels = 0, usedMaskPixels = 0
        for layer in old.layers {
            try Task.checkCancellation()
            // Rasterize each transformed layer independently. Nonuniform scaling of a
            // rotated rectangle can introduce shear, which width/height/angle cannot represent.
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
                .map { layer.transform.point($0) }.map { CGPoint(x: $0.x * sx, y: $0.y * sy) }
            let left = floor(corners.map(\.x).min()!), top = floor(corners.map(\.y).min()!)
            let width = Int(ceil(corners.map(\.x).max()!) - left)
            let height = Int(ceil(corners.map(\.y).max()!) - top)
            let transform = LayerTransform(origin: CGPoint(x: left, y: top),
                size: CGSize(width: width, height: height), sampling: options.sampling)
            guard transform.isValid else { throw ProjectError.tooLarge }
            if layer.imageFile != nil {
                guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height),
                      width * height <= DocumentLimits.documentPixelBudget - usedPixels else { throw ProjectError.tooLarge }
                usedPixels += width * height
                guard let source = snapshot.images[layer.id] else { throw ProjectError.missingImage }
                images[layer.id] = try await resizedImage(source, from: layer.transform, to: transform, scaleX: sx, scaleY: sy,
                                                        options: options)
            }
            if layer.maskFile != nil {
                guard let source = snapshot.masks[layer.id] else { throw ProjectError.missingImage }
                masks[layer.id] = try resizedMask(source, placement: layer.maskPlacement, from: layer.transform,
                    to: transform, scaleX: sx, scaleY: sy, usedPixels: &usedMaskPixels)
            }
            var gif = layer.gif
            if let animation = snapshot.animations[layer.id] {
                var resized = animation.resizing(from: layer.transform, to: transform, scaleX: sx, scaleY: sy)
                for (index, source) in animation.framePixels {
                    guard width * height <= DocumentLimits.documentPixelBudget - usedPixels else { throw ProjectError.tooLarge }
                    usedPixels += width * height
                    resized.framePixels[index] = try await resizedImage(source, from: layer.transform, to: transform, scaleX: sx, scaleY: sy,
                                                                       options: options)
                }
                guard resized.geometry?.isValid == true else { throw ProjectError.tooLarge }
                animations[layer.id] = resized
                gif?.geometry = resized.geometry
            }
            var reshape = layer.reshape
            var correction = layer.correctionStack
            if reshape != nil {
                guard let source = snapshot.reshapeSources[layer.id],
                      var mesh = snapshot.reshapeMeshes[layer.id] else { throw ProjectError.missingImage }
                guard width * height <= DocumentLimits.documentPixelBudget - usedPixels else { throw ProjectError.tooLarge }
                usedPixels += width * height
                let resizedSource = try await resizedImage(source, from: layer.transform, to: transform, scaleX: sx, scaleY: sy,
                                                           options: options)
                mesh.imageWidth = width
                mesh.imageHeight = height
                // UV mesh stays; only the source/display pixel footprint changes.
                do { _ = try mesh.makeGrid() } catch { throw ProjectError.invalid }
                reshapeSources[layer.id] = resizedSource
                reshapeMeshes[layer.id] = mesh
                reshape = ProjectReshapeRecord(sourceFile: "\(layer.id.uuidString).reshape-source.png",
                                               meshFile: "\(layer.id.uuidString).reshape.json")
            }
            if correction != nil {
                guard let source = snapshot.correctionSources[layer.id],
                      var stack = snapshot.correctionStacks[layer.id] else { throw ProjectError.missingImage }
                if reshape == nil {
                    guard width * height <= DocumentLimits.documentPixelBudget - usedPixels else { throw ProjectError.tooLarge }
                    usedPixels += width * height
                }
                let resizedSource: ImportedImage
                if let existing = reshapeSources[layer.id] {
                    resizedSource = existing
                } else {
                    resizedSource = try await resizedImage(source, from: layer.transform, to: transform, scaleX: sx, scaleY: sy,
                                                           options: options)
                }
                stack.sourceWidth = width
                stack.sourceHeight = height
                for i in stack.nodes.indices where stack.nodes[i].kind == .reshape {
                    guard var mesh = stack.nodes[i].mesh else { throw ProjectError.invalid }
                    mesh.imageWidth = width
                    mesh.imageHeight = height
                    do { _ = try mesh.makeGrid() } catch { throw ProjectError.invalid }
                    stack.nodes[i].mesh = mesh
                }
                correctionSources[layer.id] = resizedSource
                correctionStacks[layer.id] = stack
                let sourceFile = stack.nodes.contains(where: { $0.kind == .reshape })
                    ? "\(layer.id.uuidString).reshape-source.png"
                    : "\(layer.id.uuidString).corrections-source.png"
                correction = ProjectCorrectionStackRecord(sourceFile: sourceFile,
                                                          stackFile: "\(layer.id.uuidString).corrections.json")
            }
            manifest.layers.append(ProjectLayerRecord(id: layer.id, name: layer.name, isVisible: layer.isVisible,
                transform: transform, imageFile: layer.imageFile, parentID: layer.parentID, isGroup: layer.isGroup, opacity: layer.opacity, blendMode: layer.blendMode, maskFile: layer.maskFile, maskEnabled: layer.maskEnabled, maskSourceID: layer.maskSourceID, adjustment: layer.adjustment,
                maskPlacement: layer.maskPlacement.map { $0.placing($0.unitToDocument.concatenating(CGAffineTransform(scaleX: sx, y: sy))) },
                maskLinked: layer.maskLinked, effects: layer.effects?.scaled(by: effectScale), gif: gif, reshape: reshape,
                correctionStack: correction))
        }
        return ProjectSnapshot(manifest: manifest, images: images, masks: masks, animations: animations,
                               reshapeSources: reshapeSources, reshapeMeshes: reshapeMeshes,
                               correctionSources: correctionSources, correctionStacks: correctionStacks)
    }

    private func resizedImage(_ source: ImportedImage, from original: LayerTransform, to transform: LayerTransform,
                              scaleX: CGFloat, scaleY: CGFloat, options: ImageSizeOptions) async throws -> ImportedImage {
        let width = Int(transform.size.width), height = Int(transform.size.height)
        let deep = try DeepLayer.flattened(source)
            let context = try deep.map { try DeepLayer.context(width: width, height: height, hdr: DeepLayer.isHDR($0)) }
                ?? BrushRaster.context(width: width, height: height, mask: false)
            context.translateBy(x: -transform.origin.x, y: -transform.origin.y)
            context.scaleBy(x: scaleX, y: scaleY)
            var sourceTransform = original
            sourceTransform.sampling = transform.sampling
            LayerRenderer.draw(deep ?? source.image, transform: sourceTransform, center: sourceTransform.center, in: context)
            guard var image = context.makeImage() else { throw ExportError.render }
            if options.appleSuperResolution {
                guard deep == nil, !DeepLayer.isHDR(image) else { throw AppleSuperResolutionError.unsupported }
                let quarterW = max(1, width / 4), quarterH = max(1, height / 4)
                guard quarterW <= AppleSuperResolutionScaler.maxInputSide,
                      quarterH <= AppleSuperResolutionScaler.maxInputSide else {
                    throw AppleSuperResolutionError.dimensionLimit
                }
                guard let quarter = CGContext(data: nil, width: quarterW, height: quarterH, bitsPerComponent: 8,
                                              bytesPerRow: quarterW * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw ExportError.render
                }
                quarter.interpolationQuality = .high
                quarter.draw(image, in: CGRect(x: 0, y: 0, width: quarterW, height: quarterH))
                guard let low = quarter.makeImage() else { throw ExportError.render }
                image = try await AppleSuperResolutionScaler.shared.upscaleFourTimes(low)
            }
        if deep != nil { return try DeepLayer.asset(image, name: source.name) }
        return ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: source.name)
    }

    private func resizedMask(_ source: ImportedImage, placement: LayerTransform?, from original: LayerTransform,
                             to transform: LayerTransform, scaleX: CGFloat, scaleY: CGFloat,
                             usedPixels: inout Int) throws -> ImportedImage {
        // Uniform masks are resolution independent. Placed masks keep their pixels while their placement scales.
        let keepsPixels = (source.image.width == 1 && source.image.height == 1) || placement != nil
        let width = keepsPixels ? source.image.width : Int(transform.size.width)
        let height = keepsPixels ? source.image.height : Int(transform.size.height)
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height),
              width * height <= DocumentLimits.documentPixelBudget - usedPixels else { throw ProjectError.tooLarge }
        usedPixels += width * height
        if keepsPixels { return source }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ExportError.render }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -transform.origin.x, y: -transform.origin.y)
        context.scaleBy(x: scaleX, y: scaleY)
        var sourceTransform = original
        sourceTransform.sampling = transform.sampling
        LayerRenderer.drawCoverage(source.image, transform: sourceTransform, in: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return try LayerMask.asset(from: image)
    }
}

extension EditorSession {
    /// Keeps the zoom, so the image visibly grows or shrinks on screen; fitting it to the window again made a resize
    /// look like nothing had happened. Canvas Size keeps it too, for the same reason.
    func applyImageSize(_ snapshot: ProjectSnapshot) {
        applyDocumentSize(snapshot, actionName: "Image Size", keepingZoom: true)
    }

    func applyDocumentSize(_ snapshot: ProjectSnapshot, actionName: String, keepingZoom: Bool = false) {
        guard document?.id == snapshot.manifest.documentID else { return }
        beginEdit(actionName)
        let m = snapshot.manifest
        document = CanvasDocument(id: m.documentID, width: m.width, height: m.height,
            layers: snapshot.documentLayers, resolution: m.resolution ?? 72, guides: m.guides ?? [])
        endEdit()
        if keepingZoom { viewport.recenter() } else { viewport.fit(documentSize: document!.size) }
    }
}
