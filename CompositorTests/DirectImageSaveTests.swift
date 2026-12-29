import AppKit
import ImageIO
import Testing
@testable import Compositor

@Suite(.serialized)
@MainActor
struct DirectImageSaveTests {
    private func makeImage(width: Int = 8, height: Int = 8, red: CGFloat = 1, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func makeSnapshot(
        width: Int = 8,
        height: Int = 8,
        image: CGImage? = nil,
        layerTransform: LayerTransform? = nil,
        mutateLayer: ((inout ProjectLayerRecord) -> Void)? = nil,
        mutateManifest: ((inout ProjectManifest) -> Void)? = nil
    ) throws -> ProjectSnapshot {
        let raster = try image ?? makeImage(width: width, height: height)
        let id = UUID()
        let transform = layerTransform ?? LayerTransform(origin: .zero, size: CGSize(width: width, height: height))
        var record = ProjectLayerRecord(id: id, name: "Layer 1", isVisible: true, transform: transform, imageFile: "\(id).png")
        mutateLayer?(&record)
        var manifest = ProjectManifest(documentID: UUID(), width: width, height: height, activeLayerID: id, layers: [record])
        mutateManifest?(&manifest)
        return ProjectSnapshot(manifest: manifest, images: [id: ImportedImage(image: raster, thumbnail: raster, name: "Layer 1")])
    }

    @Test func disabledByDefaultAndSkippedForSaveAsOrExistingProjects() throws {
        let snap = try makeSnapshot()
        let pngURL = URL(fileURLWithPath: "/tmp/photo.png")
        let compURL = URL(fileURLWithPath: "/tmp/photo.comp")

        #expect(DirectImageSave.target(for: snap, source: pngURL, projectURL: nil, enabled: false) == nil)
        #expect(DirectImageSave.target(for: snap, source: pngURL, projectURL: nil, asNew: true, enabled: true) == nil)
        #expect(DirectImageSave.target(for: snap, source: pngURL, projectURL: compURL, enabled: true) == nil)
        #expect(DirectImageSave.target(for: snap, source: nil, projectURL: nil, enabled: true) == nil)
    }

    @Test func compatibleFlatFormatsMatchSourceFormat() throws {
        let snap = try makeSnapshot()
        for (ext, expected): (String, ExportFormat) in [
            ("png", .png),
            ("jpg", .jpeg),
            ("jpeg", .jpeg),
        ] {
            let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
            let target = DirectImageSave.target(for: snap, source: url, projectURL: nil, enabled: true)
            #expect(target == DirectImageSave.Target(url: url, format: expected))
        }

        for unsupported in ["tif", "tiff", "webp", "psd", "gif", "heic", "pdf"] {
            let url = URL(fileURLWithPath: "/tmp/sample.\(unsupported)")
            #expect(DirectImageSave.target(for: snap, source: url, projectURL: nil, enabled: true) == nil)
        }
    }

    @Test func jpegRequiresOpaqueFullCanvasWhilePngAllowsTransparency() throws {
        let semiTransparent = try makeImage(alpha: 0.5)
        let alphaSnap = try makeSnapshot(image: semiTransparent)
        let jpgURL = URL(fileURLWithPath: "/tmp/alpha.jpg")
        let pngURL = URL(fileURLWithPath: "/tmp/alpha.png")

        #expect(DirectImageSave.target(for: alphaSnap, source: jpgURL, projectURL: nil, enabled: true) == nil)
        #expect(DirectImageSave.target(for: alphaSnap, source: pngURL, projectURL: nil, enabled: true) == DirectImageSave.Target(url: pngURL, format: .png))

        let shifted = try makeSnapshot(layerTransform: LayerTransform(origin: CGPoint(x: 2, y: 0), size: CGSize(width: 8, height: 8)))
        #expect(DirectImageSave.target(for: shifted, source: jpgURL, projectURL: nil, enabled: true) == nil)
        #expect(DirectImageSave.target(for: shifted, source: pngURL, projectURL: nil, enabled: true) == nil)
    }

    @Test func nonDestructiveAndMultiLayerDocumentsFallBackToProjectSave() throws {
        let pngURL = URL(fileURLWithPath: "/tmp/edit.png")

        let hidden = try makeSnapshot(mutateLayer: { $0.isVisible = false })
        #expect(DirectImageSave.target(for: hidden, source: pngURL, projectURL: nil, enabled: true) == nil)

        let masked = try makeSnapshot(mutateLayer: { $0.maskFile = "mask.png" })
        #expect(DirectImageSave.target(for: masked, source: pngURL, projectURL: nil, enabled: true) == nil)

        let reducedOpacity = try makeSnapshot(mutateLayer: { $0.opacity = 0.75 })
        #expect(DirectImageSave.target(for: reducedOpacity, source: pngURL, projectURL: nil, enabled: true) == nil)

        let blended = try makeSnapshot(mutateLayer: { $0.blendMode = .multiply })
        #expect(DirectImageSave.target(for: blended, source: pngURL, projectURL: nil, enabled: true) == nil)

        let withEffects = try makeSnapshot(mutateLayer: { $0.effects = LayerEffects(stroke: StrokeEffect()) })
        #expect(DirectImageSave.target(for: withEffects, source: pngURL, projectURL: nil, enabled: true) == nil)

        let withGuides = try makeSnapshot(mutateManifest: { $0.guides = [CanvasGuide(id: UUID(), axis: .vertical, position: 4)] })
        #expect(DirectImageSave.target(for: withGuides, source: pngURL, projectURL: nil, enabled: true) == nil)

        let twoLayers = try makeSnapshot(mutateManifest: { manifest in
            let secondID = UUID()
            manifest.layers.append(ProjectLayerRecord(
                id: secondID, name: "Layer 2", isVisible: true,
                transform: LayerTransform(origin: .zero, size: CGSize(width: 8, height: 8)),
                imageFile: "\(secondID).png"
            ))
        })
        #expect(DirectImageSave.target(for: twoLayers, source: pngURL, projectURL: nil, enabled: true) == nil)
    }

    private func withDirectSave(_ perform: (URL) async throws -> Void) async throws {
        let previous = UserDefaults.standard.object(forKey: DirectImageSave.defaultsKey)
        UserDefaults.standard.set(true, forKey: DirectImageSave.defaultsKey)
        defer { UserDefaults.standard.set(previous, forKey: DirectImageSave.defaultsKey) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DirectSave-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await perform(folder)
    }

    private func write(_ image: CGImage, to url: URL, type: String = "public.png",
                       properties: [CFString: Any] = [:], count: Int = 1) throws {
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, count, nil))
        for _ in 0..<count { CGImageDestinationAddImage(writer, image, properties as CFDictionary) }
        try #require(CGImageDestinationFinalize(writer))
    }

    @Test func untouchedAndSelectionOnlyJPEGSavesLeaveTheOriginalAlone() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("untouched.jpg")
            try write(makeImage(), to: url, type: "public.jpeg")
            let bytes = try Data(contentsOf: url)
            let workspace = ProjectWorkspace()
            await workspace.receive([url])
            let tab = workspace.current
            try #require(tab.session.originalImage != nil)
            #expect(!tab.session.isModified)
            #expect(await tab.controller.save())
            tab.session.selectAll()
            #expect(await tab.controller.save())
            #expect(try Data(contentsOf: url) == bytes)
            #expect(await tab.controller.confirmQuit())
        }
    }

    @Test func directSaveChecksTheActualFileAndHowItWasOpened() async throws {
        try await withDirectSave { folder in
            let image = try makeImage()
            for (file, type, count) in [("multi.tiff", "public.tiff", 2), ("wrong.png", "public.jpeg", 1),
                                        ("animation.png", "public.png", 2)] {
                let url = folder.appendingPathComponent(file)
                try write(image, to: url, type: type, count: count)
                let workspace = ProjectWorkspace()
                await workspace.receive([url])
                #expect(workspace.current.session.originalImage == nil)
            }
            let url = folder.appendingPathComponent("paste.png")
            try write(image, to: url)
            let session = EditorSession()
            await session.importImages([url], allowDirectSave: false)
            #expect(session.originalImage == nil && session.isModified)
        }
    }

    @Test func originalReplacedByAnotherEditorIsNeverOverwritten() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("photo.png")
            try write(makeImage(), to: url)
            let workspace = ProjectWorkspace()
            await workspace.receive([url])
            let session = workspace.current.session
            let source = try #require(session.originalImage?.source)
            await session.invertPixels()
            let snapshot = try #require(session.projectSnapshot())
            try write(makeImage(red: 0, green: 1), to: url)
            let replacement = try Data(contentsOf: url)
            do {
                _ = try await ImageExporter.shared.exportDirect(snapshot, source: source)
                Issue.record("Unexpectedly replaced an external edit")
            } catch ImageExporter.OriginalError.changed {}
            #expect(try Data(contentsOf: url) == replacement)
            #expect(session.isModified)
        }
    }

    @Test func droppedDisplayP3ScreenshotKeepsWideColorsOutsideBrushAndCrop() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("Screenshot.png")
            let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
            let context = try #require(CGContext(data: nil, width: 163, height: 285, bitsPerComponent: 8, bytesPerRow: 0,
                space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(try #require(CGColor(colorSpace: p3, components: [0, 1, 0, 1])))
            context.fill(CGRect(x: 0, y: 0, width: 163, height: 285))
            context.setFillColor(try #require(CGColor(colorSpace: p3, components: [1, 0, 0, 1])))
            context.fill(CGRect(x: 0, y: 0, width: 163, height: 16))
            try write(#require(context.makeImage()), to: url, properties: [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144])
            let workspace = ProjectWorkspace()
            await workspace.receiveProviders([NSItemProvider(object: url as NSURL)], into: workspace.current.id)
            let session = workspace.current.session
            try #require(session.originalImage?.source.displayP3 == true && session.sourceImageURL == url)
            session.selectTool(.brush)
            session.brushSettings = BrushSettings(diameter: 12, hardness: 1, red: 0, green: 0, blue: 1)
            session.beginBrush(at: CGPoint(x: 20, y: 30))
            session.continueBrush(at: CGPoint(x: 65, y: 30))
            await session.finishBrush()
            try #require(session.isModified && session.brushError == nil)
            try #require(await workspace.current.controller.save())
            #expect(session.projectURL == nil && !session.isModified)
            session.selectTool(.crop)
            session.cropRect = CGRect(x: 10, y: 9, width: 130, height: 272)
            await session.commitCrop()
            try #require(await workspace.current.controller.save())

            let reader = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(reader, 0, nil))
            #expect(image.colorSpace?.name == CGColorSpace.displayP3)
            #expect(image.width == 130 && image.height == 272 && image.bitsPerComponent == 8)
            let properties = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any]
            #expect((properties?[kCGImagePropertyDPIWidth] as? Double)?.rounded() == 144)
            let result = try #require(CGContext(data: nil, width: 130, height: 272, bitsPerComponent: 8, bytesPerRow: 520,
                space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            result.draw(image, in: CGRect(x: 0, y: 0, width: 130, height: 272))
            let bytes = try #require(result.data).assumingMemoryBound(to: UInt8.self)
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                let start = (y * 130 + x) * 4
                return (0..<4).map { bytes[start + $0] }
            }
            #expect(pixel(20, 21)[2] > 230)
            #expect(pixel(100, 21) == [0, 255, 0, 255])
            #expect(pixel(20, 259) == [0, 255, 0, 255])
            #expect(pixel(20, 260) == [255, 0, 0, 255])
        }
    }

    @Test func promisedPNGDropNeverSavesToTheTemporaryCopy() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("Promise.png")
            try write(makeImage(), to: url)
            let provider = NSItemProvider()
            provider.registerFileRepresentation(forTypeIdentifier: "public.png", fileOptions: [], visibility: .all) { completion in
                completion(url, false, nil)
                return nil
            }
            let workspace = ProjectWorkspace()
            await workspace.receiveProviders([provider], into: workspace.current.id)
            let session = workspace.current.session
            #expect(session.document != nil && session.isModified)
            #expect(session.originalImage == nil)
        }
    }

    @Test func otherColorProfilesStillSaveAsProjects() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("wide.png")
            let context = try #require(CGContext(data: nil, width: 24, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.adobeRGB1998)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            try write(#require(context.makeImage()), to: url)
            let workspace = ProjectWorkspace()
            await workspace.receive([url])
            #expect(workspace.current.session.originalImage == nil)
        }
    }

    @Test func jpegQualityAffectsTheSavedFile() async throws {
        try await withDirectSave { folder in
            let previous = UserDefaults.standard.object(forKey: DirectImageSave.qualityKey)
            defer { UserDefaults.standard.set(previous, forKey: DirectImageSave.qualityKey) }
            let ctx = try BrushRaster.context(width: 256, height: 256, mask: false)
            for x in 0..<256 {
                ctx.setFillColor(CGColor(srgbRed: CGFloat((x * 97) % 256) / 255, green: 0.2, blue: 0.6, alpha: 1))
                ctx.fill(CGRect(x: x, y: 0, width: 1, height: 256))
            }
            let image = try #require(ctx.makeImage())
            var sizes: [Int] = []
            for quality in [20.0, 95.0] {
                UserDefaults.standard.set(quality, forKey: DirectImageSave.qualityKey)
                let url = folder.appendingPathComponent("example.jpg")
                try write(image, to: url, type: "public.jpeg")
                let workspace = ProjectWorkspace()
                await workspace.receive([url])
                let session = workspace.current.session
                try #require(session.originalImage != nil)
                await session.invertPixels()
                #expect(await workspace.current.controller.save())
                sizes.append(try Data(contentsOf: url).count)
                session.undo()
                #expect(session.isModified)
                session.redo()
                #expect(!session.isModified)
            }
            #expect(sizes[0] < sizes[1])
        }
    }

    @Test func croppedJPEGKeepsCameraMetadataAndCanSaveAgain() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("camera.jpg")
            try write(makeImage(width: 32, height: 48), to: url, type: "public.jpeg", properties: [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Test artist"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2023:03:02 10:20:30"]
            ])
            let workspace = ProjectWorkspace()
            await workspace.receive([url])
            let session = workspace.current.session
            try #require(session.originalImage != nil)
            session.selectTool(.crop)
            session.cropRect = CGRect(x: 1, y: 3, width: 20, height: 16)
            await session.commitCrop()
            #expect(await workspace.current.controller.save())
            await session.invertPixels()
            #expect(await workspace.current.controller.save())
            let reader = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any])
            #expect(props[kCGImagePropertyPixelWidth] as? Int == 20)
            #expect(props[kCGImagePropertyPixelHeight] as? Int == 16)
            #expect((props[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            #expect(tiff?[kCGImagePropertyTIFFArtist] as? String == "Test artist")
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2023:03:02 10:20:30")
        }
    }

    @Test func deepPNGKeepsItsDepthAndAuthor() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("deep.png")
            let ctx = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 16, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(srgbRed: 0.21, green: 0.52, blue: 0.8, alpha: 0.5))
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
            try write(#require(ctx.makeImage()), to: url, properties: [
                kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGAuthor: "Test artist"]
            ])
            let workspace = ProjectWorkspace()
            await workspace.receive([url])
            let session = workspace.current.session
            try #require(session.originalImage?.source.depth == 16)
            session.selectTool(.crop)
            session.cropRect = CGRect(x: 2, y: 2, width: 16, height: 14)
            await session.commitCrop()
            #expect(await workspace.current.controller.save())
            let reader = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(reader, 0, nil))
            #expect(image.bitsPerComponent == 16 && image.width == 16 && image.height == 14)
            let props = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any]
            let png = props?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            #expect(png?[kCGImagePropertyPNGAuthor] as? String == "Test artist")
        }
    }

    @Test func saveOverwritesCompatiblePNGInPlaceAndClearsModifiedState() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("QuickEdit.png")
            let red = try makeImage(width: 8, height: 8, red: 1, green: 0, blue: 0, alpha: 1)
            try #require(NSBitmapImageRep(cgImage: red).representation(using: .png, properties: [:])).write(to: url)

            let workspace = ProjectWorkspace()
            await workspace.receive([url], into: workspace.current.id)
            let session = workspace.current.session
            let controller = workspace.current.controller
            try #require(session.originalImage != nil)
            #expect(!session.isModified)
            #expect(session.sourceImageURL == url)
            #expect(session.projectURL == nil)

            // Apply a destructive flat edit (invert colors) so the image turns cyan and marks the document modified.
            await session.invertPixels()
            #expect(session.isModified)

            let saved = await controller.save()
            #expect(saved)
            #expect(!session.isModified)
            #expect(session.projectURL == nil)

            let updatedData = try Data(contentsOf: url)
            let bitmap = try #require(NSBitmapImageRep(data: updatedData))
            let pixel = try #require(bitmap.colorAt(x: 4, y: 4))
            #expect(pixel.redComponent < 0.05)
            #expect(pixel.greenComponent > 0.95)
            #expect(pixel.blueComponent > 0.95)
        }
    }

    @Test func saveOverwritesCompatibleOpaqueJPEGInPlace() async throws {
        try await withDirectSave { folder in
            let url = folder.appendingPathComponent("Snapshot.jpg")
            let red = try makeImage(width: 16, height: 16, red: 1, green: 0, blue: 0, alpha: 1)
            try #require(NSBitmapImageRep(cgImage: red).representation(using: .jpeg, properties: [.compressionFactor: 0.9])).write(to: url)

            let workspace = ProjectWorkspace()
            await workspace.receive([url], into: workspace.current.id)
            let session = workspace.current.session
            let controller = workspace.current.controller
            try #require(session.originalImage != nil)
            #expect(!session.isModified)

            await session.invertPixels()
            #expect(session.isModified)

            let saved = await controller.save()
            #expect(saved)
            #expect(!session.isModified)
            #expect(session.projectURL == nil)

            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let bitmap = NSBitmapImageRep(cgImage: image)
            let pixel = try #require(bitmap.colorAt(x: 8, y: 8))
            #expect(pixel.redComponent < 0.1)
            #expect(pixel.greenComponent > 0.9)
            #expect(pixel.blueComponent > 0.9)
        }
    }
}
