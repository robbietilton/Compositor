import AppKit
import ImageIO
import Testing
@testable import Compositor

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
            ("tiff", .tiff),
            ("tif", .tiff),
            ("webp", .webp),
        ] {
            let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
            let target = DirectImageSave.target(for: snap, source: url, projectURL: nil, enabled: true)
            #expect(target == DirectImageSave.Target(url: url, format: expected))
        }

        for unsupported in ["psd", "gif", "heic", "pdf"] {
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
        #expect(DirectImageSave.target(for: shifted, source: pngURL, projectURL: nil, enabled: true) == DirectImageSave.Target(url: pngURL, format: .png))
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

    @Test func saveOverwritesCompatiblePNGInPlaceAndClearsModifiedState() async throws {
        let previous = UserDefaults.standard.object(forKey: DirectImageSave.defaultsKey)
        UserDefaults.standard.set(true, forKey: DirectImageSave.defaultsKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: DirectImageSave.defaultsKey) }
            else { UserDefaults.standard.removeObject(forKey: DirectImageSave.defaultsKey) }
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DirectSave-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = folder.appendingPathComponent("QuickEdit.png")
        let red = try makeImage(width: 8, height: 8, red: 1, green: 0, blue: 0, alpha: 1)
        try #require(NSBitmapImageRep(cgImage: red).representation(using: .png, properties: [:])).write(to: url)

        let workspace = ProjectWorkspace()
        await workspace.receive([url], into: workspace.current.id)
        let session = workspace.current.session
        let controller = workspace.current.controller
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

    @Test func saveOverwritesCompatibleOpaqueJPEGInPlace() async throws {
        let previous = UserDefaults.standard.object(forKey: DirectImageSave.defaultsKey)
        UserDefaults.standard.set(true, forKey: DirectImageSave.defaultsKey)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: DirectImageSave.defaultsKey) }
            else { UserDefaults.standard.removeObject(forKey: DirectImageSave.defaultsKey) }
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DirectSaveJPG-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = folder.appendingPathComponent("Snapshot.jpg")
        let red = try makeImage(width: 16, height: 16, red: 1, green: 0, blue: 0, alpha: 1)
        try #require(NSBitmapImageRep(cgImage: red).representation(using: .jpeg, properties: [.compressionFactor: 0.9])).write(to: url)

        let workspace = ProjectWorkspace()
        await workspace.receive([url], into: workspace.current.id)
        let session = workspace.current.session
        let controller = workspace.current.controller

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
