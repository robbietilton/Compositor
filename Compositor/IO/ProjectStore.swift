import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension UTType {
    static let compositorProject = UTType(exportedAs: "com.compositor.project", conformingTo: .package)
    nonisolated static let photoshopImage = UTType(importedAs: "com.adobe.photoshop-image")
    nonisolated static let photoshopLargeImage = UTType(importedAs: "com.adobe.photoshop-large-image")
    nonisolated static let importableImages: [UTType] = [.jpeg, .png, .gif, .heic, .heif, .tiff, .webP, .openEXR, .radianceHDR, .photoshopImage,
                                             .photoshopLargeImage, .rawImage, .svg, .pdf]
    /// OpenEXR, the format renders (Blender's among them) keep light brighter than white in.
    static let openEXR = UTType("com.ilm.openexr-image") ?? .image
    /// Radiance HDR (.hdr), the usual format for HDRI panoramas.
    static let radianceHDR = UTType("public.radiance") ?? .image
}

nonisolated struct ProjectManifest: Codable, Sendable {
    /// The format version new saves write. Official upstream 1.8.1 uses 23 for ordinary documents;
    /// the ladder in `EditorSession.projectSnapshot()` writes 22–26 when reshape, movie links,
    /// correction stacks, RAW, or HDR correction sources require it.
    static let current = 26
    /// Every version `load` accepts: each one a release has written (1 through `current`), and 27 from the
    /// GIF branch's own builds. Leaving out 15 and 16 once locked out projects saved by 1.5.4 and 1.5.5.
    /// The package-header and manifest checks both read this, so they can't drift apart when `current` is bumped.
    static let supported = Set(1...current).union([27])

    var format = "com.compositor.project"
    var version = ProjectManifest.current
    var colorSpace = "sRGB"
    var resolution: Double? = nil // Older version-1 projects default to 72 pixels/inch.
    let documentID: UUID
    let width: Int
    let height: Int
    let activeLayerID: UUID?
    var layers: [ProjectLayerRecord]
    /// Alignment guides. Missing on versions 1–7.
    var guides: [CanvasGuide]? = nil
}

nonisolated struct ProjectLayerRecord: Codable, Sendable {
    let id: UUID
    let name: String
    var isVisible: Bool
    let transform: LayerTransform
    let imageFile: String?
    var parentID: UUID? = nil
    var isGroup: Bool? = nil
    var opacity: Double? = nil
    var blendMode: LayerBlendMode? = nil
    var maskFile: String? = nil
    var maskEnabled: Bool? = nil
    var maskSourceID: UUID? = nil
    var adjustment: LayerAdjustment? = nil
    /// A mask moved apart from its layer: where it sits on the document.
    var maskPlacement: LayerTransform? = nil
    /// Nil (older projects) is linked.
    var maskLinked: Bool? = nil
    /// A shape layer's shape, drawn again when the layer is scaled. Older versions ignore it and keep the pixels.
    var shape: LayerShapeStyle? = nil
    /// The stroke and drop shadow drawn around the layer.
    var effects: LayerEffects? = nil
    var text: LayerTextStyle? = nil
    /// The embedded animation and masks scoped to individual frames. Missing before version 27.
    var gif: ProjectGIFRecord? = nil
    /// Linked movie with sandbox bookmark, duration, and playhead. Missing before version 23.
    var movie: MovieLink? = nil
    /// Editable ReShape mesh + immutable source asset. Missing before version 22.
    var reshape: ProjectReshapeRecord? = nil
    /// Ordered non-destructive correction stack. Missing before version 23.
    /// Full Camera Raw (`cameraRawFull`) nodes require version 24.
    var correctionStack: ProjectCorrectionStackRecord? = nil
    /// Original RAW file source retained inside the package. Missing before version 25.
    var rawSourceFile: String? = nil
    /// Persistent RAW development settings and developed output metadata. Missing before version 25.
    var rawDevelopment: ProjectRawDevelopmentRecord? = nil
}

nonisolated struct ProjectRawDevelopmentRecord: Codable, Sendable {
    /// `<source-id>.raw-source.<ext>` under `images/`.
    let sourceFile: String
    /// Versioned Codable development settings.
    let settings: RawDevelopmentSettingsPersistentState
    /// Dimensions of the developed output at last full-resolution develop.
    var developedWidth: Int
    var developedHeight: Int
    /// Color space the developed image was rendered into.
    var developedColorSpace: String
    /// 8 or 16 bits per component.
    var developedBitsPerComponent: Int
    /// Original As Shot development defaults read from the file.
    /// Stored separately from `settings` so edited values can't overwrite the originals.
    var asShotSettings: RawDevelopmentSettingsPersistentState?
    /// Camera metadata extracted from EXIF/TIFF (Make, Model, focal length, etc.).
    var cameraMetadata: [String: String]?
    /// Original sensor color space, if determinable.
    var colorSpace: String?
    /// Original sensor bits per component.
    var bitsPerComponent: Int?
    /// Which RAW features this camera's decoder supports.
    var supportsNoiseReduction: Bool = false
    var supportsLensCorrection: Bool = false
    var supportsHighlightRecovery: Bool = false

    init(sourceFile: String, settings: RawDevelopmentSettingsPersistentState,
         developedWidth: Int, developedHeight: Int,
         developedColorSpace: String, developedBitsPerComponent: Int,
         asShotSettings: RawDevelopmentSettingsPersistentState? = nil,
         cameraMetadata: [String: String]? = nil,
         colorSpace: String? = nil,
         bitsPerComponent: Int? = nil,
         supportsNoiseReduction: Bool = false,
         supportsLensCorrection: Bool = false,
         supportsHighlightRecovery: Bool = false) {
        self.sourceFile = sourceFile
        self.settings = settings
        self.developedWidth = developedWidth
        self.developedHeight = developedHeight
        self.developedColorSpace = developedColorSpace
        self.developedBitsPerComponent = developedBitsPerComponent
        self.asShotSettings = asShotSettings
        self.cameraMetadata = cameraMetadata
        self.colorSpace = colorSpace
        self.bitsPerComponent = bitsPerComponent
        self.supportsNoiseReduction = supportsNoiseReduction
        self.supportsLensCorrection = supportsLensCorrection
        self.supportsHighlightRecovery = supportsHighlightRecovery
    }
}

nonisolated struct ProjectReshapeRecord: Codable, Sendable {
    /// `<layer UUID>.reshape-source.png` under `images/`.
    let sourceFile: String
    /// `<layer UUID>.reshape.json` under `images/`.
    let meshFile: String
}

nonisolated struct ProjectCorrectionStackRecord: Codable, Sendable {
    /// Immutable source PNG under `images/` (`<layer UUID>.corrections-source.png`, or shared reshape source).
    let sourceFile: String
    /// `<layer UUID>.corrections.json` under `images/`.
    let stackFile: String
}

nonisolated struct ProjectGIFRecord: Codable, Sendable {
    let sourceFile: String
    let selectedFrameIndex: Int
    var geometry: GIFFrameGeometry? = nil
    var framePixels: [ProjectGIFPixelsRecord] = []
    var deletedFrameIndices: [Int] = []
    var frameOrder: [GIFFrameReference]? = nil
    var timing: ProjectGIFTimingRecord? = nil

    init(sourceFile: String, selectedFrameIndex: Int, geometry: GIFFrameGeometry? = nil,
         framePixels: [ProjectGIFPixelsRecord] = [],
         deletedFrameIndices: [Int] = [], frameOrder: [GIFFrameReference]? = nil, timing: ProjectGIFTimingRecord? = nil) {
        self.sourceFile = sourceFile
        self.selectedFrameIndex = selectedFrameIndex
        self.geometry = geometry
        self.framePixels = framePixels
        self.deletedFrameIndices = deletedFrameIndices
        self.frameOrder = frameOrder
        self.timing = timing
    }

    private enum CodingKeys: String, CodingKey { case sourceFile, selectedFrameIndex, geometry, framePixels, deletedFrameIndices, frameOrder, timing }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceFile = try values.decode(String.self, forKey: .sourceFile)
        selectedFrameIndex = try values.decode(Int.self, forKey: .selectedFrameIndex)
        geometry = try values.decodeIfPresent(GIFFrameGeometry.self, forKey: .geometry)
        framePixels = try values.decodeIfPresent([ProjectGIFPixelsRecord].self, forKey: .framePixels) ?? []
        deletedFrameIndices = try values.decodeIfPresent([Int].self, forKey: .deletedFrameIndices) ?? []
        frameOrder = try values.decodeIfPresent([GIFFrameReference].self, forKey: .frameOrder)
        timing = try values.decodeIfPresent(ProjectGIFTimingRecord.self, forKey: .timing)
    }
}

nonisolated struct ProjectGIFTimingRecord: Codable, Sendable {
    var mode: GIFDelayMode
    var uniformDelay: TimeInterval
    var frameDelays: [ProjectGIFDelayRecord]

    init(_ timing: GIFFrameTiming) {
        mode = timing.mode
        uniformDelay = timing.uniformDelay
        frameDelays = timing.frameDelays.keys.sorted().map { ProjectGIFDelayRecord(index: $0, duration: timing.frameDelays[$0]!) }
    }

    var frameTiming: GIFFrameTiming {
        var timing = GIFFrameTiming(mode: mode, uniformDelay: uniformDelay)
        for record in frameDelays { timing.frameDelays[record.index] = record.duration }
        return timing
    }

    var isValid: Bool {
        frameDelays.count <= GIFTimelineLimits.maxFrames && frameTiming.isValid
            && Set(frameDelays.map(\.index)).count == frameDelays.count
            && frameDelays.allSatisfy { (0..<GIFTimelineLimits.frameIdentityLimit).contains($0.index) }
    }
}

nonisolated struct ProjectGIFDelayRecord: Codable, Sendable {
    let index: Int
    let duration: TimeInterval
}

nonisolated struct ProjectGIFPixelsRecord: Codable, Sendable {
    let index: Int
    let imageFile: String
}

nonisolated struct ProjectSnapshot: @unchecked Sendable {
    // Snapshot dictionaries are value copies; their CGImages and GIF sources are immutable across actors.
    let manifest: ProjectManifest
    let images: [UUID: ImportedImage]
    var masks: [UUID: ImportedImage] = [:]
    var animations: [UUID: GIFAnimation] = [:]
    /// Immutable ReShape sources keyed by layer id (rendered display stays in `images`).
    var reshapeSources: [UUID: ImportedImage] = [:]
    /// Validated mesh payloads keyed by layer id.
    var reshapeMeshes: [UUID: MeshWarpPersistentState] = [:]
    /// Immutable correction-stack sources keyed by layer id.
    var correctionSources: [UUID: ImportedImage] = [:]
    /// Validated correction-stack payloads keyed by layer id.
    var correctionStacks: [UUID: LayerCorrectionStackPersistentState] = [:]
    /// Immutable RAW sources keyed by layer id (original camera bytes retained in the package).
    var rawSources: [UUID: RawSourceAsset] = [:]
}

nonisolated enum ProjectError: LocalizedError {
    case invalid, version(Int), missingImage, tooLarge, encode
    var errorDescription: String? {
        switch self {
        case .invalid: "This is not a valid Compositor project, or its metadata is damaged."
        case .version(let version): "This project uses format version \(version). This app supports versions 1–\(ProjectManifest.current) and 27."
        case .missingImage: "An image inside the project is missing or damaged. The current document has not been replaced."
        case .tooLarge: "This project exceeds the supported canvas, layer, file-size, or \(DocumentLimits.documentBudgetMegapixels)-megapixel document limit."
        case .encode: "An image could not be saved. The previous project has not been replaced."
        }
    }
}

actor ProjectStore {
    static let shared = ProjectStore()
    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    func save(_ snapshot: ProjectSnapshot, to url: URL, quickLook: QuickLookImages? = nil) throws {
        try validate(snapshot.manifest)
        let animatedIDs = Set(snapshot.manifest.layers.filter { $0.gif != nil }.map(\.id))
        guard Set(snapshot.animations.keys) == animatedIDs else { throw ProjectError.invalid }
        let reshapeIDs = Set(snapshot.manifest.layers.filter { $0.reshape != nil }.map(\.id))
        guard Set(snapshot.reshapeSources.keys) == reshapeIDs,
              Set(snapshot.reshapeMeshes.keys) == reshapeIDs else { throw ProjectError.invalid }
        let correctionIDs = Set(snapshot.manifest.layers.filter { $0.correctionStack != nil }.map(\.id))
        guard Set(snapshot.correctionSources.keys) == correctionIDs,
              Set(snapshot.correctionStacks.keys) == correctionIDs else { throw ProjectError.invalid }
        var images: [String: FileWrapper] = [:]
        var pixels = 0, maskPixels = 0
        var gifBytes = 0, thumbnailPixels = 0
        for layer in snapshot.manifest.layers {
          for isMask in [false, true] {
            guard let filename = isMask ? layer.maskFile : layer.imageFile else { continue }
            guard let asset = (isMask ? snapshot.masks : snapshot.images)[layer.id] else { throw ProjectError.missingImage }
            if isMask {
                guard LayerMask.isValid(asset.image) else { throw ProjectError.invalid }
                try checkSize(width: asset.image.width, height: asset.image.height, used: &maskPixels)
            } else { try checkSize(width: asset.image.width, height: asset.image.height, used: &pixels) }
            let data = try autoreleasepool {
                let data = NSMutableData()
                // An HDR layer saves as OpenEXR, which keeps light brighter than white (`ImportedImage.file(for:)`).
                let type = !isMask && filename.hasSuffix(".exr") ? UTType.openEXR : .png
                guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                    throw ProjectError.encode
                }
                // A 16-bit or HDR layer saves its full pixels; `image` is only their dithered copy.
                CGImageDestinationAddImage(destination, isMask ? asset.image : try DeepLayer.flattened(asset) ?? asset.image, nil)
                guard CGImageDestinationFinalize(destination) else { throw ProjectError.encode }
                return data as Data
            }
            guard data.count <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
            if layer.gif != nil, !isMask, asset.deep != nil { throw ProjectError.invalid }
            if layer.reshape != nil, !isMask, asset.deep != nil {
                throw ProjectError.invalid
            }
            images[filename] = FileWrapper(regularFileWithContents: data)
          }
            if let correction = layer.correctionStack {
                guard let source = snapshot.correctionSources[layer.id],
                      let stack = snapshot.correctionStacks[layer.id],
                      let display = snapshot.images[layer.id]?.image else { throw ProjectError.missingImage }
                try validateCorrectionStack(stack: stack, source: source, display: display,
                                            record: correction, layerID: layer.id,
                                            reshape: layer.reshape,
                                            reshapeMesh: snapshot.reshapeMeshes[layer.id],
                                            rawDevelopment: layer.rawDevelopment,
                                            embeddedRawBytes: snapshot.rawSources[layer.id] != nil)
                try checkSize(width: source.image.width, height: source.image.height, used: &pixels)
                if images[correction.sourceFile] == nil {
                    let sourceData = try correctionSourceData(source)
                    images[correction.sourceFile] = FileWrapper(regularFileWithContents: sourceData)
                }
                images[correction.stackFile] = FileWrapper(regularFileWithContents: try stack.encodedJSON())
            }
            if let reshape = layer.reshape {
                guard let source = snapshot.reshapeSources[layer.id],
                      let mesh = snapshot.reshapeMeshes[layer.id],
                      let display = snapshot.images[layer.id]?.image else { throw ProjectError.missingImage }
                try validateReshape(mesh: mesh, source: source, display: display, record: reshape, layerID: layer.id,
                                    allowDisplaySizeMismatch: layer.correctionStack != nil)
                if layer.correctionStack == nil {
                    try checkSize(width: source.image.width, height: source.image.height, used: &pixels)
                }
                if images[reshape.sourceFile] == nil {
                    images[reshape.sourceFile] = FileWrapper(regularFileWithContents: try pngData(source.image))
                }
                let meshData = try mesh.encodedJSON()
                images[reshape.meshFile] = FileWrapper(regularFileWithContents: meshData)
            }
            // Persistent RAW source: write the original immutable bytes into the package.
            if let raw = layer.rawDevelopment,
               let source = snapshot.rawSources[layer.id] {
                try validateRawSource(source, manifestFile: raw.sourceFile)
                try checkSize(width: source.pixelWidth, height: source.pixelHeight, used: &pixels)
                images[raw.sourceFile] = FileWrapper(regularFileWithContents: source.rawData)
            }
            guard let gif = layer.gif else { continue }
            guard let animation = snapshot.animations[layer.id], let image = snapshot.images[layer.id]?.image else {
                throw ProjectError.missingImage
            }
            try validateAnimation(animation, record: gif, image: image)
            try checkGIFBudget(animation.source, bytes: &gifBytes, thumbnails: &thumbnailPixels)
            images[gif.sourceFile] = FileWrapper(regularFileWithContents: animation.source.data)
            for record in gif.framePixels {
                guard let asset = animation.framePixels[record.index] else { throw ProjectError.missingImage }
                try checkSize(width: asset.image.width, height: asset.image.height, used: &pixels)
                images[record.imageFile] = FileWrapper(regularFileWithContents: try pngData(asset.image))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = try encoder.encode(snapshot.manifest)
        guard metadata.count <= 4 * 1024 * 1024 else { throw ProjectError.tooLarge }
        var contents = [
            "manifest.json": FileWrapper(regularFileWithContents: metadata),
            "images": FileWrapper(directoryWithFileWrappers: images)
        ]
        // Quick Look's Space-bar preview reads this by name; loading ignores it.
        if let quickLook {
            contents["QuickLook"] = FileWrapper(directoryWithFileWrappers: [
                "Preview.jpg": FileWrapper(regularFileWithContents: quickLook.preview),
            ])
        }
        let package = FileWrapper(directoryWithFileWrappers: contents)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { destination in
            do {
                // Foundation stages a sibling package and atomically replaces the
                // destination only once the complete package has been written.
                try package.write(to: destination, options: .atomic, originalContentsURL: nil)
            } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError as NSError? { throw error }
    }

    func load(from url: URL) throws -> ProjectSnapshot {
        var coordinationError: NSError?
        var result: Result<ProjectSnapshot, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { source in
            result = Result { try readPackage(source) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ProjectError.invalid }
        return try result.get()
    }

    private func readPackage(_ url: URL) throws -> ProjectSnapshot {
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw ProjectError.invalid }
        let metadataURL = url.appendingPathComponent("manifest.json")
        try checkFile(metadataURL, inside: url, maximumBytes: 4 * 1024 * 1024)
        let manifest: ProjectManifest
        let metadata = try Data(contentsOf: metadataURL)
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: metadata) }
        catch { throw ProjectError.invalid }
        guard header.format == "com.compositor.project" else { throw ProjectError.invalid }
        guard ProjectManifest.supported.contains(header.version) else { throw ProjectError.version(header.version) }
        do { manifest = try JSONDecoder().decode(ProjectManifest.self, from: metadata) }
        catch { throw ProjectError.invalid }
        try validate(manifest)
        var images: [UUID: ImportedImage] = [:]
        var masks: [UUID: ImportedImage] = [:]
        var animations: [UUID: GIFAnimation] = [:]
        var reshapeSources: [UUID: ImportedImage] = [:]
        var reshapeMeshes: [UUID: MeshWarpPersistentState] = [:]
        var correctionSources: [UUID: ImportedImage] = [:]
        var correctionStacks: [UUID: LayerCorrectionStackPersistentState] = [:]
        var rawSources: [UUID: RawSourceAsset] = [:]
        var pixels = 0, maskPixels = 0
        var gifBytes = 0, thumbnailPixels = 0
        for layer in manifest.layers {
          for isMask in [false, true] {
            guard let filename = isMask ? layer.maskFile : layer.imageFile else { continue }
            let file = url.appendingPathComponent("images").appendingPathComponent(filename)
            try checkFile(file, inside: url, maximumBytes: 512 * 1024 * 1024)
            let asset = try autoreleasepool {
                // Decoded from the file's bytes in memory, not from the file: an image made from a file source stays tied
                // to it, and the next save replaces that file (ImageIO: "mmapped file changed"), so an image kept for undo
                // could later read someone else's pixels.
                let bytes = try Data(contentsOf: file)
                // An HDR layer's EXR from version 13; masks are always PNG.
                let exr = !isMask && filename.hasSuffix(".exr")
                guard !exr || manifest.version >= 13,
                      let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                      CGImageSourceGetType(source) as String? == (exr ? UTType.openEXR : .png).identifier,
                      CGImageSourceGetCount(source) == 1,
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      // 16-bit layer images from version 12; masks stay 8-bit.
                      case let depth = properties[kCGImagePropertyDepth] as? Int ?? 8,
                      exr || depth <= 8 || (depth == 16 && !isMask && manifest.version >= 12) else { throw ProjectError.missingImage }
                if isMask { try checkSize(width: width, height: height, used: &maskPixels) }
                else { try checkSize(width: width, height: height, used: &pixels) }
                guard let image = CGImageSourceCreateImageAtIndex(source, 0,
                    [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 96,
                        kCGImageSourceShouldCacheImmediately: true
                      ] as CFDictionary) else { throw ProjectError.missingImage }
                if isMask, !LayerMask.isValid(image) { throw ProjectError.invalid }
                if exr { return try DeepLayer.wideAsset(image, name: layer.name) }
                if depth == 16 { return try DeepLayer.asset(image, name: layer.name) }
                if isMask { return ImportedImage(image: image, thumbnail: thumbnail, name: layer.name) }
                // A PNG decodes with straight alpha, or none; the brush and the canvas work in premultiplied pixels, and
                // converting each tile a stroke touched made painting on an opened project's layers chug. Converted
                // once here, into the layout an imported image or a new layer has.
                guard let standard = try BrushRaster.copy(image).makeImage() else { throw ProjectError.missingImage }
                return ImportedImage(image: standard, thumbnail: thumbnail, name: layer.name)
            }
            if layer.gif != nil, !isMask, asset.deep != nil { throw ProjectError.invalid }
            if layer.reshape != nil, !isMask, asset.deep != nil {
                throw ProjectError.invalid
            }
            if isMask { masks[layer.id] = asset } else { images[layer.id] = asset }
          }
            if let correction = layer.correctionStack {
                let sourceFile = url.appendingPathComponent("images").appendingPathComponent(correction.sourceFile)
                try checkFile(sourceFile, inside: url, maximumBytes: 512 * 1024 * 1024)
                let source = correction.sourceFile.hasSuffix(".exr")
                    ? try readCorrectionSourceEXR(sourceFile, name: layer.name, used: &pixels, manifestVersion: manifest.version)
                    : try readCorrectionSourcePNG(sourceFile, name: layer.name, used: &pixels)
                let stackFile = url.appendingPathComponent("images").appendingPathComponent(correction.stackFile)
                try checkFile(stackFile, inside: url, maximumBytes: LayerCorrectionStack.maximumEncodedBytes)
                let stackData = try Data(contentsOf: stackFile)
                let stack: LayerCorrectionStackPersistentState
                do { stack = try LayerCorrectionStackPersistentState.decode(from: stackData) }
                catch { throw ProjectError.invalid }
                if stack.nodes.contains(where: { $0.kind == .cameraRawFull }), manifest.version < 24 {
                    throw ProjectError.invalid
                }
                guard let display = images[layer.id]?.image else { throw ProjectError.missingImage }
                let hasRawBytes = layer.rawDevelopment.map { url.appendingPathComponent("images")
                    .appendingPathComponent($0.sourceFile) }
                let embeddedRaw = hasRawBytes.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                try validateCorrectionStack(stack: stack, source: source, display: display,
                                            record: correction, layerID: layer.id,
                                            reshape: layer.reshape, reshapeMesh: nil,
                                            rawDevelopment: layer.rawDevelopment,
                                            embeddedRawBytes: embeddedRaw)
                _ = try stack.makeStack(source: source)
                correctionSources[layer.id] = source
                correctionStacks[layer.id] = stack
            }
            if let reshape = layer.reshape {
                let sourceFile = url.appendingPathComponent("images").appendingPathComponent(reshape.sourceFile)
                try checkFile(sourceFile, inside: url, maximumBytes: 512 * 1024 * 1024)
                let source: ImportedImage
                if let shared = correctionSources[layer.id], reshape.sourceFile == layer.correctionStack?.sourceFile {
                    source = shared
                } else {
                    source = try readPNG(sourceFile, name: layer.name, isMask: false, used: &pixels)
                }
                let meshFile = url.appendingPathComponent("images").appendingPathComponent(reshape.meshFile)
                try checkFile(meshFile, inside: url, maximumBytes: MeshWarpPersistentState.maximumEncodedBytes)
                let meshData = try Data(contentsOf: meshFile)
                let mesh: MeshWarpPersistentState
                do { mesh = try MeshWarpPersistentState.decode(from: meshData) }
                catch { throw ProjectError.invalid }
                guard let display = images[layer.id]?.image else { throw ProjectError.missingImage }
                try validateReshape(mesh: mesh, source: source, display: display, record: reshape, layerID: layer.id,
                                    allowDisplaySizeMismatch: layer.correctionStack != nil)
                // Rebuild triangulation; reject if the payload cannot become a live mesh.
                _ = try mesh.makeGrid()
                reshapeSources[layer.id] = source
                reshapeMeshes[layer.id] = mesh
                if let stack = correctionStacks[layer.id],
                   let node = stack.nodes.first(where: { $0.kind == .reshape }),
                   let embedded = node.mesh,
                   embedded != mesh {
                    throw ProjectError.invalid
                }
            }
            // Persistent RAW source: read the original immutable bytes back from the package.
// RAW bytes are stored as-is; they are only decoded when a develop is actually requested.
            if let rawRecord = layer.rawDevelopment {
                let sourceFile = url.appendingPathComponent("images").appendingPathComponent(rawRecord.sourceFile)
                try checkFile(sourceFile, inside: url, maximumBytes: RawDevelopmentLimits.maxRawSourceBytes)
                let rawData = try Data(contentsOf: sourceFile)
                guard !rawData.isEmpty else { throw ProjectError.missingImage }
                let ext = sourceFile.pathExtension
                guard let type = UTType(filenameExtension: ext),
                      type.conforms(to: .rawImage) else {
                    throw ProjectError.invalid
                }
                // Reject malformed source-ID references: filename must be <valid-UUID>.raw-source.<ext>
                let fileBase = rawRecord.sourceFile.components(separatedBy: ".").first ?? ""
                guard let sourceID = UUID(uuidString: fileBase) else {
                    throw ProjectError.invalid
                }
                // Reconstruct camera metadata from JSON-encoded strings.
                var cameraMetadata: [String: Any] = [:]
                if let stored = rawRecord.cameraMetadata {
                    for (key, jsonString) in stored {
                        if let data = jsonString.data(using: .utf8),
                           let value = try? JSONSerialization.jsonObject(with: data, options: []) {
                            cameraMetadata[key] = value
                        } else {
                            // Fallback for simple string values
                            cameraMetadata[key] = jsonString
                        }
                    }
                }
                // As Shot settings are preserved independently of edited settings.
                let asShotSettings: RawDevelopSettings
                if let asShotPersistent = rawRecord.asShotSettings {
                    asShotSettings = asShotPersistent.makeSettings()
                } else {
                    // Backward compatibility: v25 projects written before this fix.
                    asShotSettings = rawRecord.settings.makeSettings()
                }
                let sourceAsset = RawSourceAsset(sourceID: sourceID,
                                                 rawData: rawData,
                                                 fileExtension: ext,
                                                 utType: type.identifier,
                                                 pixelWidth: rawRecord.developedWidth > 0 ? rawRecord.developedWidth : 0,
                                                 pixelHeight: rawRecord.developedHeight > 0 ? rawRecord.developedHeight : 0,
                                                 cameraMetadata: cameraMetadata,
                                                 colorSpace: rawRecord.colorSpace,
                                                 bitsPerComponent: rawRecord.bitsPerComponent ?? 0,
                                                 asShotSettings: asShotSettings,
                                                 supportsNoiseReduction: rawRecord.supportsNoiseReduction,
                                                 supportsLensCorrection: rawRecord.supportsLensCorrection,
                                                 supportsHighlightRecovery: rawRecord.supportsHighlightRecovery)
                rawSources[layer.id] = sourceAsset
            }
            guard let gif = layer.gif else { continue }
            let file = url.appendingPathComponent("images").appendingPathComponent(gif.sourceFile)
            let byteCount = try checkFile(file, inside: url, maximumBytes: GIFSource.byteLimit)
            guard byteCount <= GIFSource.totalByteLimit - gifBytes else { throw ProjectError.tooLarge }
            let source: GIFSource
            do { source = try GIFDecoder.source(Data(contentsOf: file), name: layer.name) }
            catch ImageImportError.tooLarge { throw ProjectError.tooLarge }
            catch ImageImportError.tooManyFrames { throw ProjectError.tooLarge }
            catch { throw ProjectError.missingImage }
            var animation = GIFAnimation(source: source, selectedFrameIndex: gif.selectedFrameIndex, geometry: gif.geometry)
            animation.deletedFrameIndices = Set(gif.deletedFrameIndices)
            animation.frameOrder = gif.frameOrder
            animation.timing = gif.timing?.frameTiming ?? GIFFrameTiming()
            guard let image = images[layer.id]?.image else { throw ProjectError.missingImage }
            for record in gif.framePixels {
                let pixelsFile = url.appendingPathComponent("images").appendingPathComponent(record.imageFile)
                try checkFile(pixelsFile, inside: url, maximumBytes: 512 * 1024 * 1024)
                animation.framePixels[record.index] = try readPNG(pixelsFile, name: layer.name, isMask: false, used: &pixels)
            }
            try validateAnimation(animation, record: gif, image: image)
            try checkGIFBudget(source, bytes: &gifBytes, thumbnails: &thumbnailPixels)
            animations[layer.id] = animation
        }
        return ProjectSnapshot(manifest: manifest, images: images, masks: masks, animations: animations,
                               reshapeSources: reshapeSources, reshapeMeshes: reshapeMeshes,
                               correctionSources: correctionSources, correctionStacks: correctionStacks,
                               rawSources: rawSources)
    }

    private func validate(_ manifest: ProjectManifest) throws {
        guard manifest.format == "com.compositor.project" else { throw ProjectError.invalid }
        guard ProjectManifest.supported.contains(manifest.version) else { throw ProjectError.version(manifest.version) }
        guard manifest.colorSpace == "sRGB" else { throw ProjectError.invalid }
        if let resolution = manifest.resolution {
            guard resolution.isFinite, (1...9600).contains(resolution) else { throw ProjectError.invalid }
        }
        guard (1...DocumentLimits.maxSide).contains(manifest.width), (1...DocumentLimits.maxSide).contains(manifest.height),
              manifest.layers.count <= 10_000 else { throw ProjectError.tooLarge }
        for layer in manifest.layers {
            if let movie = layer.movie {
                guard manifest.version >= 23, layer.imageFile != nil, layer.isGroup != true, layer.gif == nil,
                      movie.duration.isFinite, movie.duration > 0, (0...movie.duration).contains(movie.seconds) else { throw ProjectError.invalid }
            }
            if layer.shape?.smoothing == true {
                guard manifest.version >= 14 else { throw ProjectError.invalid }
            }
            if let correction = layer.correctionStack {
                let sourceOK = correction.sourceFile == "\(layer.id.uuidString).corrections-source.png"
                    || correction.sourceFile == "\(layer.id.uuidString).corrections-source.exr"
                    || correction.sourceFile == "\(layer.id.uuidString).reshape-source.png"
                guard manifest.version >= 23, layer.imageFile != nil, layer.isGroup != true,
                      layer.adjustment == nil, layer.gif == nil, sourceOK,
                      correction.stackFile == "\(layer.id.uuidString).corrections.json" else {
                    throw ProjectError.invalid
                }
                if correction.sourceFile.hasSuffix(".exr"), manifest.version < 26 {
                    throw ProjectError.invalid
                }
            }
            if let reshape = layer.reshape {
                guard manifest.version >= 22, layer.imageFile != nil, layer.isGroup != true,
                      layer.adjustment == nil, layer.gif == nil,
                      reshape.sourceFile == "\(layer.id.uuidString).reshape-source.png",
                      reshape.meshFile == "\(layer.id.uuidString).reshape.json" else {
                    throw ProjectError.invalid
                }
            }
            if let gif = layer.gif {
                let identityLimit = manifest.version >= 17 ? GIFTimelineLimits.frameIdentityLimit : GIFTimelineLimits.maxFrames
                guard manifest.version >= 17, layer.imageFile != nil, layer.isGroup != true,
                      layer.adjustment == nil, layer.text == nil, layer.shape == nil,
                      layer.reshape == nil, layer.correctionStack == nil,
                      gif.sourceFile == "\(layer.id.uuidString).gif",
                      (0..<identityLimit).contains(gif.selectedFrameIndex),
                      gif.geometry.map(\.isValid) ?? true else { throw ProjectError.invalid }
                var indices = Set<Int>()
                guard gif.deletedFrameIndices.isEmpty || manifest.version >= 17,
                      gif.deletedFrameIndices.count <= GIFTimelineLimits.maxFrames else { throw ProjectError.invalid }
                for index in gif.deletedFrameIndices {
                    guard (0..<GIFTimelineLimits.maxFrames).contains(index), indices.insert(index).inserted else {
                        throw ProjectError.invalid
                    }
                }
                indices.removeAll()
                if let order = gif.frameOrder {
                    guard manifest.version >= 17, !order.isEmpty, order.count <= GIFTimelineLimits.maxFrames else {
                        throw ProjectError.invalid
                    }
                    for frame in order {
                        guard (0..<identityLimit).contains(frame.index), indices.insert(frame.index).inserted,
                              (0..<GIFTimelineLimits.maxFrames).contains(frame.sourceIndex) else { throw ProjectError.invalid }
                    }
                    indices.removeAll()
                }
                if let timing = gif.timing {
                    guard manifest.version >= 17, timing.isValid else { throw ProjectError.invalid }
                }
                guard gif.framePixels.count <= GIFTimelineLimits.maxFrames else { throw ProjectError.invalid }
                indices.removeAll()
                for pixels in gif.framePixels {
                    guard (0..<identityLimit).contains(pixels.index), indices.insert(pixels.index).inserted,
                          pixels.imageFile == "\(layer.id.uuidString).frame-\(pixels.index).png" else { throw ProjectError.invalid }
                }
            }
            // A line's dashes and caps arrived in version 15, and only lines have them.
            if let shape = layer.shape, shape.lineStyle != nil || shape.lineCap != nil {
                guard manifest.version >= 15, shape.kind == .line else { throw ProjectError.invalid }
            }
            // A rectangle or ellipse's inside stroke arrived in version 22, and only those shapes have one.
            if let shape = layer.shape,
               shape.strokeWidth != nil || shape.strokeRed != nil || shape.strokeGreen != nil || shape.strokeBlue != nil {
                guard manifest.version >= 22, shape.kind == .rectangle || shape.kind == .ellipse,
                      let width = shape.strokeWidth, width.isFinite, width > 0, width <= 5000,
                      let red = shape.strokeRed, let green = shape.strokeGreen, let blue = shape.strokeBlue,
                      red.isFinite, green.isFinite, blue.isFinite,
                      (0...1).contains(red), (0...1).contains(green), (0...1).contains(blue) else { throw ProjectError.invalid }
            }
            if let text = layer.text {
                // Per-letter colors arrived in version 10, per-letter faces in version 11.
                guard text.isValid,
                      text.colorRuns == nil || manifest.version >= 10,
                      text.fontRuns == nil || manifest.version >= 11,
                      layer.imageFile != nil, layer.isGroup != true, layer.adjustment == nil else { throw ProjectError.invalid }
            }
            if let adjustment = layer.adjustment {
                guard manifest.version >= 7, layer.isGroup != true, layer.imageFile == nil, adjustment.isValid else { throw ProjectError.invalid }
                if adjustment.kind == .gaussianBlur || adjustment.kind == .motionBlur || adjustment.kind == .addNoise {
                    guard manifest.version >= 9 else { throw ProjectError.invalid }
                }
                // Progressive Blur, Bloom / Glow and RGB Split layers arrived in version 16.
                if [.progressiveBlur, .bloomGlow, .rgbSplit].contains(adjustment.kind) || adjustment.filterLayerSettings != nil {
                    guard manifest.version >= 16 else { throw ProjectError.invalid }
                }
                // Vignette, Lens Effects and Tonal Contrast layers arrived in version 18.
                let filterLayer = adjustment.filterLayerSettings
                if [.vignette, .lensEffects, .tonalContrast].contains(adjustment.kind)
                    || filterLayer?.vignette != nil || filterLayer?.tonal != nil || filterLayer?.lens != nil {
                    guard manifest.version >= 18 else { throw ProjectError.invalid }
                }
                // Sharpen layers arrived in version 19.
                if adjustment.kind == .sharpen || filterLayer?.sharpen != nil {
                    guard manifest.version >= 19 else { throw ProjectError.invalid }
                }
                // Reduce Noise layers arrived in version 21.
                if adjustment.kind == .reduceNoise || filterLayer?.reduceNoise != nil {
                    guard manifest.version >= 21 else { throw ProjectError.invalid }
                }
            }
            // Persistent RAW source arrived in version 25.
            if let raw = layer.rawDevelopment {
                guard manifest.version >= 25, layer.isGroup != true,
                      layer.adjustment == nil, layer.gif == nil else { throw ProjectError.invalid }
                guard raw.settings.isValid() else { throw ProjectError.invalid }
                // sourceFile format: <sourceID>.raw-source.<ext> where sourceID is a UUID
                // (which itself contains hyphens), so check from the end. Reject malformed
                // source-ID references rather than falling back to the layer ID.
                let components = raw.sourceFile.components(separatedBy: ".")
                guard components.count >= 3,
                      components[components.count - 2] == "raw-source",
                      UUID(uuidString: components.first ?? "") != nil else { throw ProjectError.invalid }
            }
            // Layer masks arrived in version 4, folder masks in version 6.
            guard layer.maskFile == nil || (manifest.version >= (layer.isGroup == true ? 6 : 4)
                && layer.maskFile == "\(layer.id.uuidString).mask.png"),
                layer.maskEnabled == nil || layer.maskFile != nil,
                layer.maskPlacement.map({ $0.isValid && layer.maskFile != nil }) ?? true else { throw ProjectError.invalid }
            let opacity = layer.opacity ?? 1
            let blend = layer.blendMode ?? .normal
            // Folders took an opacity of their own in version 8, which multiplies into what is inside
            // them; their blend mode is still pass-through, so it stays Normal.
            guard opacity.isFinite, (0...1).contains(opacity),
                  (manifest.version >= 3 || (opacity == 1 && blend == .normal)),
                  (layer.isGroup != true || (blend == .normal && (manifest.version >= 8 || opacity == 1))) else { throw ProjectError.invalid }
        }
        try LayerHierarchy.validate(manifest.layers)
        try LiveMaskGraph.validate(manifest.layers)
        if manifest.version < 5, manifest.layers.contains(where: { $0.maskSourceID != nil }) { throw ProjectError.invalid }
        if manifest.version == 1, manifest.layers.contains(where: { $0.parentID != nil || $0.isGroup == true }) { throw ProjectError.invalid }
        var ids = Set<UUID>()
        for layer in manifest.layers {
            guard ids.insert(layer.id).inserted, layer.transform.isValid,
                  !layer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  layer.name.utf8.count <= 16_384,
                  layer.imageFile == nil || layer.imageFile == "\(layer.id.uuidString).png"
                    || (manifest.version >= 13 && layer.imageFile == "\(layer.id.uuidString).exr") else { throw ProjectError.invalid }
        }
        if let id = manifest.activeLayerID, !ids.contains(id) { throw ProjectError.invalid }
        try validateGuides(manifest)
    }

    private func validateGuides(_ manifest: ProjectManifest) throws {
        let guides = manifest.guides ?? []
        if manifest.version < 8 {
            guard guides.isEmpty else { throw ProjectError.invalid }
            return
        }
        guard guides.count <= 1_000 else { throw ProjectError.tooLarge }
        var ids = Set<UUID>()
        for guide in guides {
            guard ids.insert(guide.id).inserted, guide.position.isFinite, abs(guide.position) <= 1_000_000 else {
                throw ProjectError.invalid
            }
        }
    }

    private func checkSize(width: Int, height: Int, used: inout Int) throws {
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height), width * height <= DocumentLimits.documentPixelBudget - used else {
            throw ProjectError.tooLarge
        }
        used += width * height
    }

    private func validateReshape(mesh: MeshWarpPersistentState, source: ImportedImage, display: CGImage,
                                 record: ProjectReshapeRecord, layerID: UUID,
                                 allowDisplaySizeMismatch: Bool = false) throws {
        let displayOK = allowDisplaySizeMismatch
            || (display.width == mesh.imageWidth && display.height == mesh.imageHeight)
        guard record.sourceFile == "\(layerID.uuidString).reshape-source.png",
              record.meshFile == "\(layerID.uuidString).reshape.json",
              source.deep == nil, source.image.bitsPerComponent <= 8, !DeepLayer.isHDR(source.image),
              source.image.width == mesh.imageWidth, source.image.height == mesh.imageHeight,
              displayOK,
              mesh.schemaVersion == MeshWarpPersistentState.schemaVersion else {
            throw ProjectError.invalid
        }
        // Ensure the payload reconstructs; triangulation is derived, not trusted from disk.
        do { _ = try mesh.makeGrid() } catch { throw ProjectError.invalid }
    }

    private static func lensPolicyForValidation(raw: ProjectRawDevelopmentRecord?,
                                              embeddedRawBytes: Bool)
        -> (CameraRawLensCorrectionPolicy.Source, Bool) {
        guard let raw else { return (.renderedImage, false) }
        let source: CameraRawLensCorrectionPolicy.Source =
            embeddedRawBytes ? .redevelopableRaw : .previouslyDevelopedRaw
        return (source, raw.settings.lensCorrection)
    }

    private func validateCorrectionStack(stack: LayerCorrectionStackPersistentState,
                                         source: ImportedImage, display: CGImage,
                                         record: ProjectCorrectionStackRecord, layerID: UUID,
                                         reshape: ProjectReshapeRecord?,
                                         reshapeMesh: MeshWarpPersistentState?,
                                         rawDevelopment: ProjectRawDevelopmentRecord? = nil,
                                         embeddedRawBytes: Bool = false) throws {
        let sourceOK = record.sourceFile == "\(layerID.uuidString).corrections-source.png"
            || record.sourceFile == "\(layerID.uuidString).corrections-source.exr"
            || record.sourceFile == "\(layerID.uuidString).reshape-source.png"
        let sourcePrecisionOK = {
            let hdr = DeepLayer.isHDR(source.image) || (source.deep.map { DeepLayer.isHDR($0) } ?? false)
            if hdr {
                return record.sourceFile.hasSuffix(".exr")
            }
            if let deep = source.deep { return deep.bitsPerComponent == 16 }
            return source.image.bitsPerComponent <= 8
        }()
        guard record.stackFile == "\(layerID.uuidString).corrections.json", sourceOK, sourcePrecisionOK,
              source.image.width == stack.sourceWidth, source.image.height == stack.sourceHeight,
              stack.schemaVersion == 1 || stack.schemaVersion == LayerCorrectionStackPersistentState.schemaVersion,
              !stack.nodes.isEmpty, stack.nodes.count <= LayerCorrectionStack.maximumNodes else {
            throw ProjectError.invalid
        }
        let hasFull = stack.nodes.contains { $0.kind == .cameraRawFull }
        // Schema 1 stacks and geometry-only v23 packages cannot carry full Camera Raw.
        if hasFull, stack.schemaVersion < 2 { throw ProjectError.invalid }
        do {
            let live = try stack.makeStack(source: source)
            let policy = Self.lensPolicyForValidation(raw: rawDevelopment, embeddedRawBytes: embeddedRawBytes)
            let renderOptions = LayerCorrectionRenderer.Options(
                useCache: false,
                lensMetadata: source.lensMetadata,
                policySource: policy.0,
                appleCorrectionActive: policy.1,
                requireLensBlurDepth: true)
            // Display size must match a fresh render for dimension-preserving stacks.
            let rendered = try LayerCorrectionRenderer.renderCopy(live, options: renderOptions)
            guard rendered.image.width == display.width, rendered.image.height == display.height else {
                throw ProjectError.invalid
            }
            if let reshape, let reshapeMesh {
                guard let node = stack.nodes.first(where: { $0.kind == .reshape }),
                      let embedded = node.mesh,
                      embedded == reshapeMesh,
                      reshape.sourceFile == "\(layerID.uuidString).reshape-source.png" else {
                    throw ProjectError.invalid
                }
            } else if stack.nodes.contains(where: { $0.kind == .reshape }) {
                // Reshape dual-write is required when a reshape node is present.
                guard reshape != nil else { throw ProjectError.invalid }
            }
        } catch {
            throw ProjectError.invalid
        }
    }

    /// Validates a RAW source retained in the project package: byte budget, decoded dimensions,
    /// format sanity, and path safety.
    private func validateRawSource(_ source: RawSourceAsset, manifestFile: String) throws {
        let expectedFile = source.fileName()
        guard manifestFile == expectedFile else { throw ProjectError.invalid }
        guard source.byteCount <= RawDevelopmentLimits.maxRawSourceBytes else {
            throw ProjectError.tooLarge
        }
        guard source.byteCount > 0 else { throw ProjectError.missingImage }
        guard (1...DocumentLimits.maxSide).contains(source.pixelWidth),
              (1...DocumentLimits.maxSide).contains(source.pixelHeight) else {
            throw ProjectError.invalid
        }
        guard source.pixelWidth > 0, source.pixelHeight > 0 else { throw ProjectError.invalid }
        // Sanity-check the format identifier looks like a real UTI.
        guard UTType(source.utType) != nil else { throw ProjectError.invalid }
    }

    /// Budgets for RAW source retention, shared with the document limits.
    enum RawDevelopmentLimits {
        /// Maximum original RAW bytes retained in a single layer source.
        static let maxRawSourceBytes = 512 * 1024 * 1024
        /// Maximum decoded megapixels for a developed RAW asset.
        static let maxDecodedMegapixels: Double = 200
        /// Maximum combined RAW source bytes across all layers in a document.
        static let maxTotalRawBytes = 1 * 1024 * 1024 * 1024
    }

    private func validateAnimation(_ animation: GIFAnimation, record: ProjectGIFRecord, image: CGImage) throws {
        let source = animation.source
        guard animation.selectedFrameIndex == record.selectedFrameIndex, animation.geometry == record.geometry,
              animation.deletedFrameIndices == Set(record.deletedFrameIndices),
              animation.frameOrder == record.frameOrder, animation.hasValidFrameOrder,
              animation.timing == (record.timing?.frameTiming ?? GIFFrameTiming()),
              animation.timing.isValid(for: Set(animation.frameReferences.map(\.index))),
              !source.frames.isEmpty, source.frames.count <= GIFTimelineLimits.maxFrames,
              record.deletedFrameIndices.allSatisfy({ source.frames.indices.contains($0) }),
              animation.containsFrame(record.selectedFrameIndex),
              Set(animation.framePixels.keys) == Set(record.framePixels.map(\.index)),
              animation.framePixels.allSatisfy({ index, asset in
                  animation.containsFrame(index) && asset.deep == nil && asset.image.bitsPerComponent <= 8
                      && asset.image.width == (record.geometry?.width ?? source.width)
                      && asset.image.height == (record.geometry?.height ?? source.height)
              }),
              (1...DocumentLimits.maxSide).contains(source.width), (1...DocumentLimits.maxSide).contains(source.height),
              image.width == (record.geometry?.width ?? source.width),
              image.height == (record.geometry?.height ?? source.height) else { throw ProjectError.invalid }
        guard source.data.count <= GIFSource.byteLimit else { throw ProjectError.tooLarge }
        guard let encoded = CGImageSourceCreateWithData(source.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(encoded) as String? == UTType.gif.identifier,
              CGImageSourceGetCount(encoded) == source.frames.count else { throw ProjectError.missingImage }
        for (index, frame) in source.frames.enumerated() {
            guard frame.index == index, frame.duration.isFinite, frame.duration >= GIFTimelineLimits.minimumFrameDuration,
                  let properties = CGImageSourceCopyPropertiesAtIndex(encoded, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width == source.width, height == source.height else { throw ProjectError.invalid }
            var pixels = 0
            try checkSize(width: width, height: height, used: &pixels)
            guard width * height <= DocumentLimits.maxSurfacePixels else { throw ProjectError.tooLarge }
        }
    }

    private func checkGIFBudget(_ source: GIFSource, bytes: inout Int, thumbnails: inout Int) throws {
        guard source.data.count <= GIFSource.totalByteLimit - bytes else { throw ProjectError.tooLarge }
        bytes += source.data.count
        for frame in source.frames {
            let width = frame.thumbnail.width, height = frame.thumbnail.height
            guard (1...GIFTimelineLimits.thumbnailSide).contains(width), (1...GIFTimelineLimits.thumbnailSide).contains(height),
                  width * height <= GIFSource.totalThumbnailPixelBudget - thumbnails else { throw ProjectError.tooLarge }
            thumbnails += width * height
        }
    }

    private func pngData(_ image: CGImage) throws -> Data {
        try autoreleasepool {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                throw ProjectError.encode
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ProjectError.encode }
            guard data.length <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
            return data as Data
        }
    }

    private func correctionSourceData(_ source: ImportedImage) throws -> Data {
        let hdr = source.isHDR
        if hdr { return try correctionSourceEXRData(source) }
        return try correctionSourcePNGData(source)
    }

    private func correctionSourceEXRData(_ source: ImportedImage) throws -> Data {
        try autoreleasepool {
            let data = NSMutableData()
            guard let pixels = try DeepLayer.flattened(source) ?? source.deep else { throw ProjectError.encode }
            guard let destination = CGImageDestinationCreateWithData(data, UTType.openEXR.identifier as CFString, 1, nil) else {
                throw ProjectError.encode
            }
            CGImageDestinationAddImage(destination, pixels, nil)
            guard CGImageDestinationFinalize(destination) else { throw ProjectError.encode }
            guard data.length <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
            return data as Data
        }
    }

    private func correctionSourcePNGData(_ source: ImportedImage) throws -> Data {
        try autoreleasepool {
            let data = NSMutableData()
            let pixels = try DeepLayer.flattened(source) ?? source.image
            let depth = pixels.bitsPerComponent > 8 ? 16 : 8
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                throw ProjectError.encode
            }
            if depth == 16 {
                CGImageDestinationAddImage(destination, pixels, nil)
            } else {
                guard let standard = try BrushRaster.copy(pixels).makeImage() else { throw ProjectError.encode }
                CGImageDestinationAddImage(destination, standard, nil)
            }
            guard CGImageDestinationFinalize(destination) else { throw ProjectError.encode }
            guard data.length <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
            return data as Data
        }
    }

    private func readCorrectionSourceEXR(_ file: URL, name: String, used: inout Int, manifestVersion: Int) throws -> ImportedImage {
        guard manifestVersion >= 26 else { throw ProjectError.invalid }
        return try autoreleasepool {
            let bytes = try Data(contentsOf: file)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(source) as String? == UTType.openEXR.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw ProjectError.missingImage }
            try checkSize(width: width, height: height, used: &used)
            guard let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 96,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw ProjectError.missingImage }
            return try DeepLayer.wideAsset(image, name: name)
        }
    }

    private func readCorrectionSourcePNG(_ file: URL, name: String, used: inout Int) throws -> ImportedImage {
        try autoreleasepool {
            let bytes = try Data(contentsOf: file)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  case let depth = properties[kCGImagePropertyDepth] as? Int ?? 8,
                  depth == 8 || depth == 16 else { throw ProjectError.missingImage }
            try checkSize(width: width, height: height, used: &used)
            guard let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 96,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw ProjectError.missingImage }
            if depth == 16 { return try DeepLayer.asset(image, name: name) }
            guard let standard = try BrushRaster.copy(image).makeImage() else { throw ProjectError.missingImage }
            return ImportedImage(image: standard, thumbnail: thumbnail, name: name)
        }
    }

    private func readPNG(_ file: URL, name: String, isMask: Bool, used: inout Int) throws -> ImportedImage {
        try autoreleasepool {
            // The bytes own the pixels independently of the file, which an atomic save may replace while undo keeps them.
            let bytes = try Data(contentsOf: file)
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (properties[kCGImagePropertyDepth] as? Int ?? 8) <= 8 else { throw ProjectError.missingImage }
            try checkSize(width: width, height: height, used: &used)
            guard let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 96,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { throw ProjectError.missingImage }
            if isMask, !LayerMask.isValid(image) { throw ProjectError.invalid }
            if isMask { return ImportedImage(image: image, thumbnail: thumbnail, name: name) }
            // Premultiplied, as a layer's image is (`load`).
            guard let standard = try BrushRaster.copy(image).makeImage() else { throw ProjectError.missingImage }
            return ImportedImage(image: standard, thumbnail: thumbnail, name: name)
        }
    }

    @discardableResult
    private func checkFile(_ file: URL, inside package: URL, maximumBytes: Int) throws -> Int {
        let root = package.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) else { throw ProjectError.invalid }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= maximumBytes else { throw ProjectError.tooLarge }
        return size
    }
}
