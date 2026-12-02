import Foundation
import CoreGraphics
import ImageIO
import Synchronization
import UniformTypeIdentifiers

extension UTType {
    static let compositorProject = UTType(exportedAs: "com.compositor.project", conformingTo: .package)
    nonisolated static let photoshopImage = UTType(importedAs: "com.adobe.photoshop-image")
    nonisolated static let photoshopLargeImage = UTType(importedAs: "com.adobe.photoshop-large-image")
    nonisolated static let importableImages: [UTType] = [.jpeg, .png, .gif, .heic, .heif, .tiff, .webP, .openEXR, .radianceHDR,
                                                         .photoshopImage, .photoshopLargeImage, .rawImage, .svg, .pdf]
    /// OpenEXR, the format renders (Blender's among them) keep light brighter than white in.
    nonisolated static let openEXR = UTType("com.ilm.openexr-image") ?? .image
    /// Radiance HDR (.hdr), the usual format for HDRI panoramas.
    nonisolated static let radianceHDR = UTType("public.radiance") ?? .image
}

nonisolated struct ProjectManifest: Codable, Sendable {
    /// The format version new saves write.
    static let current = 23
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
    var movie: MovieLink? = nil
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
}

/// The bytes of a project's images as its package last held them, read or written, so a save writes an image that
/// hasn't changed as it was rather than encoding it again. Each open project keeps one; images are kept by identity,
/// and only those the package holds. An 8-bit image read from the package costs nothing more, as its bytes are what
/// it's drawn from; a 16-bit or HDR layer's, and any a save encoded, keep their bytes beside their pixels, so when
/// memory runs short they're all let go, and the next save encodes everything.
nonisolated final class EncodedImages: @unchecked Sendable {
    /// What a layer's or mask's file holds, by identity: its image and, for a 16-bit or HDR layer, the 16-bit pixels
    /// the file is encoded from (`DeepLayer.flattened`), which an edit can replace apart from the image; and how, as
    /// a mask's file holds its image alone, and an EXR whose light all stays within white is read as a 16-bit layer,
    /// whose file is PNG (`DeepLayer.wideAsset`), so its bytes mustn't be written as that PNG.
    struct Pixels: Hashable {
        let image: ObjectIdentifier
        let deep: ObjectIdentifier?
        let mask: Bool, exr: Bool
        init(_ asset: ImportedImage, mask: Bool, exr: Bool) {
            image = ObjectIdentifier(asset.image)
            deep = asset.deep.map { ObjectIdentifier($0) }
            self.mask = mask
            self.exr = exr
        }
    }
    /// The images are held so their identifiers can't be reused by others while their bytes are kept.
    private let held = Mutex<(bytes: [Pixels: (image: CGImage, deep: CGImage?, data: Data)], encoded: Int)>(([:], 0))
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init() {
        pressure.setEventHandler { [weak self] in self?.hold([]) }
        pressure.resume()
    }

    deinit { pressure.cancel() }

    /// The bytes `asset` was read from or last written as, as a `mask`'s file or a layer's, PNG or with `exr`, OpenEXR.
    func data(for asset: ImportedImage, mask: Bool, exr: Bool) -> Data? {
        held.withLock { $0.bytes[Pixels(asset, mask: mask, exr: exr)]?.data }
    }

    /// What the package holds now: these assets, as these bytes in these files' formats, `encoded` of them made just
    /// now. What it no longer holds is let go.
    func hold(_ files: [(asset: ImportedImage, mask: Bool, exr: Bool, data: Data)], encoded: Int = 0) {
        held.withLock {
            $0.bytes = Dictionary(files.map { (Pixels($0.asset, mask: $0.mask, exr: $0.exr), ($0.asset.image, $0.asset.deep, $0.data)) },
                                  uniquingKeysWith: { first, _ in first })
            $0.encoded += encoded
        }
    }

    /// How many images saves have had to encode, for tests.
    var encoded: Int { held.withLock { $0.encoded } }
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

    func save(_ snapshot: ProjectSnapshot, to url: URL, quickLook: QuickLookImages? = nil, encoded: EncodedImages? = nil) throws {
        let package = try Self.package(for: snapshot, quickLook: quickLook, encoded: encoded)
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

    /// The package `save` writes: the manifest, every layer's and mask's pixels as PNG (an HDR layer's as OpenEXR), a
    /// GIF layer's GIF and edited frames, and the Quick Look preview, validated as `load` validates. A caller that
    /// coordinates the write itself, as a UIDocument does, writes this. With `encoded`, an image the package already
    /// holds is written as the bytes it holds, and only the others are encoded, a few at once.
    nonisolated static func package(for snapshot: ProjectSnapshot, quickLook: QuickLookImages? = nil,
                                    encoded: EncodedImages? = nil) throws -> FileWrapper {
        let encoding = Timing.begin("Encode project")
        try validate(snapshot.manifest)
        let animatedIDs = Set(snapshot.manifest.layers.filter { $0.gif != nil }.map(\.id))
        guard Set(snapshot.animations.keys) == animatedIDs else { throw ProjectError.invalid }
        // Every file to encode or reuse, a GIF layer's edited frames among them, and each GIF as the bytes it came in.
        var files: [(name: String, asset: ImportedImage, isMask: Bool)] = []
        var sources: [(name: String, data: Data)] = []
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
            if layer.gif != nil, !isMask, asset.deep != nil { throw ProjectError.invalid }
            files.append((filename, asset, isMask))
          }
            guard let gif = layer.gif else { continue }
            guard let animation = snapshot.animations[layer.id], let image = snapshot.images[layer.id]?.image else {
                throw ProjectError.missingImage
            }
            try validateAnimation(animation, record: gif, image: image)
            try checkGIFBudget(animation.source, bytes: &gifBytes, thumbnails: &thumbnailPixels)
            sources.append((gif.sourceFile, animation.source.data))
            for record in gif.framePixels {
                guard let asset = animation.framePixels[record.index] else { throw ProjectError.missingImage }
                try checkSize(width: asset.image.width, height: asset.image.height, used: &pixels)
                files.append((record.imageFile, asset, false))
            }
        }
        let (bytes, made) = try Self.data(for: files, reusing: encoded)
        var images: [String: FileWrapper] = [:]
        for (file, data) in zip(files, bytes) { images[file.name] = FileWrapper(regularFileWithContents: data) }
        for source in sources { images[source.name] = FileWrapper(regularFileWithContents: source.data) }
        encoded?.hold(zip(files, bytes).map { ($0.asset, $0.isMask, $0.name.hasSuffix(".exr"), $1) }, encoded: made)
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
        Timing.end(encoding, snapshot.timingDetail + (encoded == nil ? "" : ", \(made) encoded"))
        return FileWrapper(directoryWithFileWrappers: contents)
    }

    /// `files` as the bytes the package holds: each one `encoded` holds as the bytes it holds, the others encoded four
    /// at a time (a 16-bit or HDR layer's one at a time, `deepSlot`), pixels used twice once. Returns how many were
    /// encoded; throws the first file's error, in order.
    private nonisolated static func data(for files: [(name: String, asset: ImportedImage, isMask: Bool)],
                                         reusing encoded: EncodedImages?) throws -> (data: [Data], made: Int) {
        var data = files.map { encoded?.data(for: $0.asset, mask: $0.isMask, exr: $0.name.hasSuffix(".exr")) }
        // Each file to encode, once, however many files hold its pixels in its format (an HDR layer's, EXR).
        func key(_ index: Int) -> EncodedImages.Pixels {
            EncodedImages.Pixels(files[index].asset, mask: files[index].isMask, exr: files[index].name.hasSuffix(".exr"))
        }
        var missing: [Int] = [], first: [EncodedImages.Pixels: Int] = [:]
        for index in files.indices where data[index] == nil {
            if first[key(index)] == nil {
                first[key(index)] = index
                missing.append(index)
            }
        }
        let results = Mutex([Result<Data, any Error>?](repeating: nil, count: missing.count))
        let next = Atomic(0)
        DispatchQueue.concurrentPerform(iterations: min(4, missing.count)) { _ in
            while true {
                let index = next.add(1, ordering: .relaxed).oldValue
                guard index < missing.count else { return }
                let file = files[missing[index]]
                let result = Result { try autoreleasepool {
                    try oneAtATime(if: !file.isMask && file.asset.deep != nil) {
                        try encode(file.asset, mask: file.isMask, exr: file.name.hasSuffix(".exr"))
                    }
                } }
                results.withLock { $0[index] = result }
            }
        }
        for (index, result) in zip(missing, results.withLock { $0 }) { data[index] = try result!.get() }
        for index in files.indices where data[index] == nil { data[index] = data[first[key(index)]!] }
        return (data.map { $0! }, missing.count)
    }

    /// `asset`'s file: its pixels as PNG, or with `exr`, as OpenEXR, which keeps an HDR layer's light brighter than
    /// white (`ImportedImage.file(for:)`). A `mask` is its 8-bit image, which is all a mask's file holds, and a GIF
    /// layer's edited frame is 8-bit too.
    private nonisolated static func encode(_ asset: ImportedImage, mask: Bool, exr: Bool) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, (exr ? UTType.openEXR : .png).identifier as CFString, 1, nil) else {
            throw ProjectError.encode
        }
        // A 16-bit or HDR layer saves its full pixels; `image` is only their dithered copy.
        CGImageDestinationAddImage(destination, mask ? asset.image : try DeepLayer.flattened(asset) ?? asset.image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ProjectError.encode }
        // No more than a package's file may be, as reading checks.
        guard data.length <= 512 * 1024 * 1024 else { throw ProjectError.tooLarge }
        return data as Data
    }

    /// One 16-bit or HDR layer's file decoded or encoded at a time, whatever reads and saves are going on: either draws
    /// the whole layer into its own pixels (`DeepLayer`), some 12 bytes a pixel kept and 8 to 16 more in passing, and
    /// four big ones at once in the lanes could be all a 3 GB iPad lets an app have. 8-bit files keep their four lanes.
    private nonisolated static let deepSlot = DispatchSemaphore(value: 1)

    /// `work`, in the deep slot when `deep` (one at a time with every other deep file's), otherwise now.
    private nonisolated static func oneAtATime<Made>(if deep: Bool = true, _ work: () throws -> Made) rethrows -> Made {
        guard deep else { return try work() }
        deepSlot.wait()
        defer { deepSlot.signal() }
        return try work()
    }

    func load(from url: URL, encoded: EncodedImages? = nil) throws -> ProjectSnapshot {
        var coordinationError: NSError?
        var result: Result<ProjectSnapshot, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { source in
            result = Result { try Self.readPackage(source, encoded: encoded) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ProjectError.invalid }
        return try result.get()
    }

    /// How far `readPackage` has come, said on the thread doing the work for whoever shows it. The thumbnails' counts
    /// come from a few lanes at once, and can arrive out of order.
    nonisolated enum ReadProgress: Sendable, Equatable {
        /// The manifest is read and checked: the canvas's size, its layers, and how many image, mask and edited GIF frame
        /// files they have.
        case manifest(width: Int, height: Int, layers: Int, files: Int)
        /// The first `done` layers' files are read and checked, in package order.
        case layers(done: Int)
        /// `done` files have their image and thumbnail made, or failed to.
        case thumbnails(done: Int)
    }

    /// Reads a package whose reading is already coordinated: `load` coordinates it, and so does a UIDocument. `progress`
    /// is told how far it has come as it goes, and `encoded` what bytes each image was read from.
    nonisolated static func readPackage(_ url: URL, encoded: EncodedImages? = nil,
                                        progress: (@Sendable (ReadProgress) -> Void)? = nil) throws -> ProjectSnapshot {
        let reading = Timing.begin("Read project")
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
        if let progress {
            let files = manifest.layers.reduce(0) {
                $0 + ($1.imageFile == nil ? 0 : 1) + ($1.maskFile == nil ? 0 : 1) + ($1.gif?.framePixels.count ?? 0)
            }
            progress(.manifest(width: manifest.width, height: manifest.height, layers: manifest.layers.count, files: files))
        }
        // Every layer's and mask's file checked first, one by one, then read, a few at once: a package faulty in more than
        // one file is refused for the first fault the checks find, before any found reading it. A GIF layer's GIF and
        // edited frames are checked with its image, and its GIF decoded once every image is read.
        var files: [PackedImage] = []
        var pixels = 0, maskPixels = 0, gifFileBytes = 0
        for (index, layer) in manifest.layers.enumerated() {
          for isMask in [false, true] {
            guard let filename = isMask ? layer.maskFile : layer.imageFile else { continue }
            let file = url.appendingPathComponent("images").appendingPathComponent(filename)
            try checkFile(file, inside: url, maximumBytes: 512 * 1024 * 1024)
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
            // A GIF layer's frames are 8-bit, its image among them.
            if layer.gif != nil, !isMask, exr || depth > 8 { throw ProjectError.invalid }
            if isMask { try checkSize(width: width, height: height, used: &maskPixels) }
            else { try checkSize(width: width, height: height, used: &pixels) }
            files.append(PackedImage(layer: layer.id, name: layer.name, isMask: isMask, exr: exr, depth: depth, bytes: bytes, source: source))
          }
            if let gif = layer.gif {
                let file = url.appendingPathComponent("images").appendingPathComponent(gif.sourceFile)
                let byteCount = try checkFile(file, inside: url, maximumBytes: GIFSource.byteLimit)
                guard byteCount <= GIFSource.totalByteLimit - gifFileBytes else { throw ProjectError.tooLarge }
                gifFileBytes += byteCount
                for record in gif.framePixels {
                    let file = url.appendingPathComponent("images").appendingPathComponent(record.imageFile)
                    try checkFile(file, inside: url, maximumBytes: 512 * 1024 * 1024)
                    let bytes = try Data(contentsOf: file)
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                          CGImageSourceGetType(source) as String? == UTType.png.identifier,
                          CGImageSourceGetCount(source) == 1,
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let width = properties[kCGImagePropertyPixelWidth] as? Int,
                          let height = properties[kCGImagePropertyPixelHeight] as? Int,
                          case let depth = properties[kCGImagePropertyDepth] as? Int ?? 8, depth <= 8 else {
                        throw ProjectError.missingImage
                    }
                    try checkSize(width: width, height: height, used: &pixels)
                    files.append(PackedImage(layer: layer.id, name: layer.name, isMask: false, exr: false, depth: depth,
                                             bytes: bytes, source: source, frame: record.index))
                }
            }
          progress?(.layers(done: index + 1))
        }
        var images: [UUID: ImportedImage] = [:]
        var masks: [UUID: ImportedImage] = [:]
        var framePixels: [UUID: [Int: ImportedImage]] = [:]
        let assets = try assets(for: files, progress: progress)
        for (file, asset) in zip(files, assets) {
            if let frame = file.frame { framePixels[file.layer, default: [:]][frame] = asset }
            else if file.isMask { masks[file.layer] = asset } else { images[file.layer] = asset }
        }
        var animations: [UUID: GIFAnimation] = [:]
        var gifBytes = 0, thumbnailPixels = 0
        for layer in manifest.layers {
            guard let gif = layer.gif else { continue }
            let file = url.appendingPathComponent("images").appendingPathComponent(gif.sourceFile)
            let source: GIFSource
            do { source = try GIFDecoder.source(Data(contentsOf: file), name: layer.name) }
            catch ImageImportError.tooLarge { throw ProjectError.tooLarge }
            catch ImageImportError.tooManyFrames { throw ProjectError.tooLarge }
            catch { throw ProjectError.missingImage }
            var animation = GIFAnimation(source: source, selectedFrameIndex: gif.selectedFrameIndex, geometry: gif.geometry)
            animation.deletedFrameIndices = Set(gif.deletedFrameIndices)
            animation.frameOrder = gif.frameOrder
            animation.timing = gif.timing?.frameTiming ?? GIFFrameTiming()
            animation.framePixels = framePixels[layer.id] ?? [:]
            guard let image = images[layer.id]?.image else { throw ProjectError.missingImage }
            try validateAnimation(animation, record: gif, image: image)
            try checkGIFBudget(source, bytes: &gifBytes, thumbnails: &thumbnailPixels)
            animations[layer.id] = animation
        }
        encoded?.hold(zip(assets, files).map { ($0, $1.isMask, $1.exr, $1.bytes) })
        let snapshot = ProjectSnapshot(manifest: manifest, images: images, masks: masks, animations: animations)
        Timing.end(reading, snapshot.timingDetail)
        return snapshot
    }

    /// A layer's, a mask's or a GIF layer's edited frame's file in a package being read, checked and waiting for its
    /// image and thumbnail.
    private struct PackedImage: @unchecked Sendable {
        let layer: UUID
        let name: String
        let isMask: Bool
        /// An HDR layer's OpenEXR, and the file's bits a channel: 16 for a 16-bit layer's PNG. Either is read into a
        /// layer that keeps its pixels (`DeepLayer`).
        let exr: Bool, depth: Int
        /// The file's bytes, which a save writes again while the image is unchanged.
        let bytes: Data
        /// Read by one call of `asset(for:)` only.
        let source: CGImageSource
        /// For a GIF layer's edited frame, which frame it is.
        var frame: Int? = nil
    }

    /// `files` read, a few at once: their thumbnails are most of the time a package takes to read. Throws the first
    /// file's error, in package order.
    private nonisolated static func assets(for files: [PackedImage],
                                           progress: (@Sendable (ReadProgress) -> Void)?) throws -> [ImportedImage] {
        let results = Mutex([Result<ImportedImage, any Error>?](repeating: nil, count: files.count))
        let next = Atomic(0), finished = Atomic(0)
        // Four at a time, as many as the iPad has performance cores; each takes the next file as soon as it's done.
        DispatchQueue.concurrentPerform(iterations: min(4, files.count)) { _ in
            while true {
                let index = next.add(1, ordering: .relaxed).oldValue
                guard index < files.count else { return }
                let result = Result { try autoreleasepool { try asset(for: files[index]) } }
                results.withLock { $0[index] = result }
                if let progress { progress(.thumbnails(done: finished.add(1, ordering: .relaxed).newValue)) }
            }
        }
        return try results.withLock { $0 }.map { try $0!.get() }
    }

    /// A file's image and thumbnail. The image stays as compressed as its file until something draws it, and what
    /// drawing decodes is kept where the system can let it go; a 16-bit or HDR layer's is drawn into its own pixels
    /// now, one layer at a time (`deepSlot`), and makes its own thumbnail. A mask's PNG says nothing of its color
    /// space and ImageIO takes it as Generic Gray, which saving again would write out as a profile; it's device gray,
    /// as the editor's own masks are, so saving again writes the same bytes.
    private nonisolated static func asset(for file: PackedImage) throws -> ImportedImage {
        if file.exr || file.depth == 16 {
            // The image is made in the slot too, for a format ImageIO decodes there rather than when it's drawn.
            return try oneAtATime {
                guard let image = CGImageSourceCreateImageAtIndex(file.source, 0, nil) else { throw ProjectError.missingImage }
                return try file.exr ? DeepLayer.wideAsset(image, name: file.name) : DeepLayer.asset(image, name: file.name)
            }
        }
        guard var image = CGImageSourceCreateImageAtIndex(file.source, 0, nil) else { throw ProjectError.missingImage }
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(file.source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 96,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ProjectError.missingImage }
        if file.isMask {
            guard LayerMask.isValid(image) else { throw ProjectError.invalid }
            if image.colorSpace?.name == CGColorSpace.genericGrayGamma2_2, let gray = image.copy(colorSpace: CGColorSpaceCreateDeviceGray()) {
                image = gray
            }
        }
        return ImportedImage(image: image, thumbnail: thumbnail, name: file.name)
    }

    private nonisolated static func validate(_ manifest: ProjectManifest) throws {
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
                guard manifest.version == 23, layer.imageFile != nil, layer.isGroup != true, layer.gif == nil,
                      movie.duration.isFinite, movie.duration > 0, (0...movie.duration).contains(movie.seconds) else { throw ProjectError.invalid }
            }
            if layer.shape?.smoothing == true {
                guard manifest.version >= 14 else { throw ProjectError.invalid }
            }
            if let gif = layer.gif {
                let identityLimit = manifest.version >= 17 ? GIFTimelineLimits.frameIdentityLimit : GIFTimelineLimits.maxFrames
                guard manifest.version >= 17, layer.imageFile != nil, layer.isGroup != true,
                      layer.adjustment == nil, layer.text == nil, layer.shape == nil,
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

    private nonisolated static func validateGuides(_ manifest: ProjectManifest) throws {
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

    private nonisolated static func checkSize(width: Int, height: Int, used: inout Int) throws {
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height), width * height <= DocumentLimits.documentPixelBudget - used else {
            throw ProjectError.tooLarge
        }
        used += width * height
    }

    private nonisolated static func validateAnimation(_ animation: GIFAnimation, record: ProjectGIFRecord, image: CGImage) throws {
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

    private nonisolated static func checkGIFBudget(_ source: GIFSource, bytes: inout Int, thumbnails: inout Int) throws {
        guard source.data.count <= GIFSource.totalByteLimit - bytes else { throw ProjectError.tooLarge }
        bytes += source.data.count
        for frame in source.frames {
            let width = frame.thumbnail.width, height = frame.thumbnail.height
            guard (1...GIFTimelineLimits.thumbnailSide).contains(width), (1...GIFTimelineLimits.thumbnailSide).contains(height),
                  width * height <= GIFSource.totalThumbnailPixelBudget - thumbnails else { throw ProjectError.tooLarge }
            thumbnails += width * height
        }
    }

    @discardableResult
    private nonisolated static func checkFile(_ file: URL, inside package: URL, maximumBytes: Int) throws -> Int {
        let root = package.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) else { throw ProjectError.invalid }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= maximumBytes else { throw ProjectError.tooLarge }
        return size
    }
}
