import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// The same commit `OK` runs, on a 16-bit layer, must match a direct native grade of that source and snapshot.
struct CameraRawCommitParityTests {
    @MainActor
    @Test func guiCommitMatchesTheDirectNativeGrade() async throws {
        let source = try Self.picture()
        let sourceChecksum = try #require(CameraRawRenderTrace.checksum(source))
        let cases = Self.cases()
        let tone = cases.first { $0.name == "B" }!.settings
        let toneImage = try tone.applyNativeSixteenBitGrade(source)
        let toneChecksum = try #require(CameraRawRenderTrace.checksum(toneImage))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("m1212-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for item in cases {
            let session = EditorSession()
            session.createDocument(width: source.width, height: source.height)
            let asset = try DeepLayer.asset(source, name: item.name)
            session.insert(asset)
            session.beginFilter(.cameraRaw)
            let edit = try #require(session.filterEdit)
            var settings = edit.settings
            settings.cameraRaw = item.settings
            session.updateFilter(settings, preview: false)
            #expect(edit.renderSettings().cameraRaw == item.settings.normalized)
            await session.commitFilter()
            let layer = try #require(session.activeLayer?.asset)
            if item.settings.isIdentity {
                #expect(layer.image === asset.image || CameraRawRenderTrace.checksum(layer.image) == sourceChecksum)
                #expect(session.lastCameraRawCommitTrace == nil)
                continue
            }
            let trace = try #require(session.lastCameraRawCommitTrace)
            #expect(trace.purpose == .commit)
            #expect(trace.disposition == .committed)
            #expect(trace.route == "native16", "\(item.name) route \(trace.route) \(trace.legacyReason ?? "")")
            #expect(trace.settings == item.settings.normalized)
            switch item.name {
            case "C": #expect(trace.stages.sharpen >= 1 && trace.stages.detail >= 1)
            case "D", "E": #expect(trace.stages.textureClarity >= 1)
            case "F": #expect(trace.stages.pointColor >= 1)
            case "G": #expect(trace.stages.lookup >= 1)
            case "H":
                #expect(trace.stages.sharpen >= 1 && trace.stages.noiseLuminance >= 1 && trace.stages.noiseColor >= 1)
                #expect(trace.stages.textureClarity >= 1 && trace.stages.calibration >= 1 && trace.stages.shadows >= 1)
                #expect(trace.stages.dehaze >= 1)
            default: #expect(trace.stages.lookup >= 1)
            }
            let committed = try #require(layer.deep ?? (layer.image.bitsPerComponent == 16 ? layer.image : nil))
            let direct = try item.settings.applyNativeSixteenBitGrade(source)
            #expect(CameraRawRenderTrace.checksum(committed) == CameraRawRenderTrace.checksum(direct))
            let committedChecksum = try #require(CameraRawRenderTrace.checksum(committed))
            #expect(committedChecksum != sourceChecksum)
            if item.name != "B" { #expect(committedChecksum != toneChecksum) }
            let snapshot = try #require(try session.projectSnapshot())
            let url = directory.appendingPathComponent("\(item.name).comp")
            try await ProjectStore.shared.save(snapshot, to: url)
            let loaded = try await ProjectStore.shared.load(from: url)
            let reopened = try #require(loaded.images.values.first?.deep ?? loaded.images.values.first?.image)
            #expect(CameraRawRenderTrace.checksum(reopened) == committedChecksum)
        }
    }

    @MainActor
    @Test func sixteenBitExportDecodesToTheLayer() async throws {
        let source = try Self.picture()
        let session = EditorSession()
        session.createDocument(width: source.width, height: source.height)
        session.insert(try DeepLayer.asset(source, name: "Picture"))
        session.beginFilter(.cameraRaw)
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.exposure = 0.35
        settings.cameraRaw.contrast = 12
        session.updateFilter(settings, preview: false)
        await session.commitFilter()
        let snapshot = try #require(try session.projectSnapshot())
        let raster = try await ImageExporter.shared.render(snapshot, sixteenBit: true)
        #expect(raster.image.bitsPerComponent == 16)
        let png = try await ImageExporter.shared.pngData(raster)
        let decoded = try Self.decode(png)
        #expect(decoded.bitsPerComponent == 16)
        #expect(CameraRawRenderTrace.checksum(decoded) == CameraRawRenderTrace.checksum(raster.image))
        let layer = try #require(session.activeLayer?.asset?.deep)
        #expect(CameraRawRenderTrace.checksum(decoded) == CameraRawRenderTrace.checksum(layer))
    }

    @MainActor
    @Test func transparentExportKeepsClearPixels() async throws {
        let context = try DeepLayer.context(width: 4, height: 2)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<2 {
            for x in 0..<4 {
                let i = y * stride + x * 4
                pixels[i] = 20000
                pixels[i + 1] = 10000
                pixels[i + 2] = 4000
                pixels[i + 3] = 65535
            }
        }
        let clear = 1 * stride
        pixels[clear] = 0
        pixels[clear + 1] = 0
        pixels[clear + 2] = 0
        pixels[clear + 3] = 0
        let partial = clear + 4
        pixels[partial] = 16384
        pixels[partial + 1] = 8192
        pixels[partial + 2] = 4096
        pixels[partial + 3] = 32768
        let image = try #require(context.makeImage())
        let session = EditorSession()
        session.createDocument(width: 4, height: 2)
        session.insert(try DeepLayer.asset(image, name: "Clear"))
        let snapshot = try #require(try session.projectSnapshot())
        let raster = try await ImageExporter.shared.render(snapshot, sixteenBit: true)
        let decoded = try Self.decode(try await ImageExporter.shared.pngData(raster))
        let out = try DeepLayer.canonical(decoded)
        let samples = try #require(out.data).assumingMemoryBound(to: UInt16.self)
        let row = out.bytesPerRow / MemoryLayout<UInt16>.size
        let decodedClear = samples.advanced(by: row)
        #expect(decodedClear[0] == 0 && decodedClear[1] == 0 && decodedClear[2] == 0 && decodedClear[3] == 0)
        let decodedPartial = samples.advanced(by: row + 4)
        #expect(decodedPartial[3] == 32768)
        #expect(decodedPartial[0] == 16384 && decodedPartial[1] == 8192 && decodedPartial[2] == 4096)
    }

    private struct Case {
        var name: String
        var settings: CameraRawSettings
    }

    private static func cases() -> [Case] {
        var tone = CameraRawSettings()
        tone.exposure = 0.35
        tone.contrast = 12
        tone.temperature = 8
        tone.vibrance = 15
        var sharpen = tone
        sharpen.detail.sharpenAmount = 40
        var texture = tone
        texture.texture = 25
        var clarity = tone
        clarity.clarity = -20
        var point = tone
        var picked = CameraRawPointColor()
        picked.hue = 0
        picked.saturation = 1
        picked.luminance = 0.5
        picked.hueShift = 40
        picked.hueRange = 30
        picked.saturationRange = 0.5
        picked.luminanceRange = 0.5
        point.mixer.points = [picked]
        var curve = tone
        curve.curve.rgb = CameraRawCurveSettings.mediumContrast
        curve.curve.refineSaturation = 25
        var combined = tone
        combined.dehaze = 25
        combined.detail.sharpenAmount = 30
        combined.detail.noiseLuminance = 10
        combined.detail.noiseColor = 10
        combined.texture = 12
        combined.clarity = 8
        combined.calibration.shadowTint = 6
        combined.shadows = 15
        return [
            Case(name: "A", settings: CameraRawSettings()),
            Case(name: "B", settings: tone),
            Case(name: "C", settings: sharpen),
            Case(name: "D", settings: texture),
            Case(name: "E", settings: clarity),
            Case(name: "F", settings: point),
            Case(name: "G", settings: curve),
            Case(name: "H", settings: combined),
        ]
    }

    private static func picture() throws -> CGImage {
        let width = 32, height = 16
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + x * 4
                let t = UInt16(1000 + x * 1800 + y * 200)
                pixels[i] = x < 4 ? 52000 : t
                pixels[i + 1] = x < 4 ? 6000 : UInt16(800 + y * 900)
                pixels[i + 2] = x < 4 ? 4000 : UInt16(20000 + x * 400)
                pixels[i + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private static func decode(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}
