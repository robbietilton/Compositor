import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Compositor

@Suite(.serialized)
@MainActor
struct M16BStabilityTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("M16B-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func checker(width: Int = 48, height: Int = 48) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func hdrRamp(width: Int, height: Int, peak: Float) throws -> CGImage {
        var floats = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let linear = Float(x) / Float(max(width - 1, 1)) * peak
                let encoded = linear <= 0.0031308 ? linear * 12.92 : 1.055 * powf(linear, 1 / 2.4) - 0.055
                let i = (y * width + x) * 4
                floats[i] = encoded
                floats[i + 1] = encoded * 0.9
                floats[i + 2] = encoded * 0.8
                floats[i + 3] = 1
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)
        let ramp = try #require(CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128,
                                        bytesPerRow: width * 16, space: CGColorSpace(name: CGColorSpace.extendedSRGB)!,
                                        bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false,
                                        intent: .defaultIntent))
        return try DeepLayer.wideAsset(ramp, name: "hdr").deep ?? ramp
    }

    @Test func preVersion26EXRCorrectionSourceRejectedOnSave() async throws {
        let session = EditorSession()
        session.createDocument(width: 16, height: 16)
        let ramp = try hdrRamp(width: 16, height: 16, peak: 2)
        session.insert(try DeepLayer.wideAsset(ramp, name: "hdr"))
        try session.addCorrection(kind: .cameraRawFull, cameraRawFull: CameraRawSettings())
        let base = try #require(try session.projectSnapshot())
        var manifest = base.manifest
        manifest.version = 25
        let snapshot = ProjectSnapshot(manifest: manifest, images: base.images, masks: base.masks,
                                       correctionSources: base.correctionSources, correctionStacks: base.correctionStacks)
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("BadEXR.comp")
        do {
            try await ProjectStore.shared.save(snapshot, to: url)
            Issue.record("save accepted EXR correction source at manifest v25")
        } catch {}
    }

    @Test func mismatchedRAWSourceFilenameRejectedOnSave() async throws {
        let session = EditorSession()
        session.createDocument(width: 32, height: 24)
        var layer = ImageLayer(name: "RAW", blankSize: CGSize(width: 32, height: 24))
        let source = RawSourceAsset(
            rawData: Data(repeating: 0xCD, count: 4096),
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 32,
            pixelHeight: 24,
            asShotSettings: RawDevelopSettings()
        )
        layer.rawDevelopment = RawDevelopmentPersistentState(
            source: source,
            settings: RawDevelopmentSettingsPersistentState(),
            developedWidth: 32,
            developedHeight: 24,
            developedColorSpace: "sRGB",
            developedBitsPerComponent: 16
        )
        session.document?.layers.append(layer)
        session.activeLayerID = layer.id
        let base = try #require(try session.projectSnapshot())
        let record = try #require(base.manifest.layers.first)
        let raw = try #require(record.rawDevelopment)
        let badRaw = ProjectRawDevelopmentRecord(
            sourceFile: "wrong-name.raw-source.dng",
            settings: raw.settings,
            developedWidth: raw.developedWidth,
            developedHeight: raw.developedHeight,
            developedColorSpace: raw.developedColorSpace,
            developedBitsPerComponent: raw.developedBitsPerComponent,
            asShotSettings: raw.asShotSettings,
            cameraMetadata: raw.cameraMetadata,
            colorSpace: raw.colorSpace,
            bitsPerComponent: raw.bitsPerComponent,
            supportsNoiseReduction: raw.supportsNoiseReduction,
            supportsLensCorrection: raw.supportsLensCorrection,
            supportsHighlightRecovery: raw.supportsHighlightRecovery
        )
        var badLayer = record
        badLayer.rawDevelopment = badRaw
        var manifest = base.manifest
        manifest.layers[0] = badLayer
        let snapshot = ProjectSnapshot(manifest: manifest, images: base.images, rawSources: base.rawSources)
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("BadRAW.comp")
        do {
            try await ProjectStore.shared.save(snapshot, to: url)
            Issue.record("save accepted mismatched RAW filename")
        } catch {}
    }

    @Test func rawSourceBytesSurviveSaveReopenAndSaveAs() async throws {
        let session = EditorSession()
        session.createDocument(width: 48, height: 48)
        let originalBytes = Data((0..<8192).map { UInt8($0 % 251) })
        let source = RawSourceAsset(
            rawData: originalBytes,
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 48,
            pixelHeight: 48,
            asShotSettings: RawDevelopSettings()
        )
        var layer = ImageLayer(name: "RAW", blankSize: CGSize(width: 48, height: 48))
        layer.asset = ImportedImage(image: try checker(), thumbnail: try checker(), name: "display")
        layer.rawDevelopment = RawDevelopmentPersistentState(
            source: source,
            settings: RawDevelopmentSettingsPersistentState(),
            developedWidth: 48,
            developedHeight: 48,
            developedColorSpace: "sRGB",
            developedBitsPerComponent: 16
        )
        if var layers = session.document?.layers, !layers.isEmpty {
            layers[0] = layer
            session.document?.layers = layers
        } else {
            session.document?.layers = [layer]
        }
        session.activeLayerID = layer.id
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appendingPathComponent("Primary.comp")
        let duplicate = root.appendingPathComponent("Copy.comp")
        let snapshot = try #require(try session.projectSnapshot())
        try await ProjectStore.shared.save(snapshot, to: primary)
        let loaded = try await ProjectStore.shared.load(from: primary)
        let reopened = try #require(loaded.rawSources.values.first?.rawData)
        #expect(reopened == originalBytes)
        try await ProjectStore.shared.save(loaded, to: duplicate)
        let copied = try await ProjectStore.shared.load(from: duplicate)
        #expect(try #require(copied.rawSources.values.first?.rawData) == originalBytes)
    }

    @Test func truncatedLayerPNGRejectedOnLoad() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = EditorSession()
        session.createDocument(width: 8, height: 8)
        session.insert(ImportedImage(image: try checker(width: 8, height: 8), thumbnail: try checker(width: 8, height: 8), name: "L"))
        let snapshot = try #require(try session.projectSnapshot())
        let url = root.appendingPathComponent("Trunc.comp")
        try await ProjectStore.shared.save(snapshot, to: url)
        let imageFile = try #require(snapshot.manifest.layers.first?.imageFile)
        let path = url.appendingPathComponent("images").appendingPathComponent(imageFile)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: path)
        do {
            _ = try await ProjectStore.shared.load(from: url)
            Issue.record("truncated PNG opened")
        } catch {}
    }

    @Test func plainDocumentSaveUsesFormat23() throws {
        let session = EditorSession()
        session.createDocument(width: 64, height: 64)
        session.insert(ImportedImage(image: try checker(), thumbnail: try checker(), name: "L"))
        let snapshot = try #require(try session.projectSnapshot())
        #expect(snapshot.manifest.version == 23)
    }

    @Test func rapidUndoRedoPreservesStackIdentity() throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        session.insert(ImportedImage(image: try checker(), thumbnail: try checker(), name: "L"))
        var settings = CameraRawSettings()
        settings.exposure = 0.2
        try session.addCorrection(kind: .cameraRawFull, cameraRawFull: settings)
        let sourceBytes = try MeshWarpRaster.rgba8Bytes(from: try #require(session.activeLayer?.correctionStack?.source.image))
        for exposure in [0.4, 0.6, 0.8] as [Double] {
            let node = try #require(session.activeLayer?.correctionStack?.nodes.first?.id)
            try session.editCameraRawFull(nodeID: node) { $0.exposure = exposure }
        }
        session.undo()
        session.undo()
        session.redo()
        let restored = try MeshWarpRaster.rgba8Bytes(from: try #require(session.activeLayer?.correctionStack?.source.image))
        #expect(restored == sourceBytes)
        #expect(session.history.canUndo)
    }
}