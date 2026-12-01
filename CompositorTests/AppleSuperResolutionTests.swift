import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

struct AppleSuperResolutionTests {
    @Test func quarterPassDimensionGate() {
        #expect(AppleSuperResolutionScaler.maxInputSide == 480)
        // ImageSize resizes to the target, then downsamples output/4 before calling VT.
        let outputW = 480 * 4
        let quarter = outputW / 4
        #expect(quarter == 480)
    }

    @Test func rejectsNonFourTimesScale() async throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try #require(ctx.makeImage())
        let snapshot = try await makeTinySnapshot(image: image)
        let options = ImageSizeOptions(width: 128, height: 128, resolution: 72, appleSuperResolution: true)
        do {
            _ = try await ImageResizer.shared.resize(snapshot, to: options)
            Issue.record("expected notFourTimes")
        } catch is AppleSuperResolutionError {
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    /// Photographic quarter of the Ricoh fixture, reconstructed 4× by Apple Super Resolution and by
    /// high-quality resampling. Writes lossless crops when `COMPOSITOR_M16D_SR=1`. Does not rank the two.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMPOSITOR_M16D_SR"] == "1"
                    && ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"] != nil,
                   "Set COMPOSITOR_M16D_SR=1 and COMPOSITOR_RAW_FIXTURE_PATH"))
    func photographicSuperResolutionVersusHighQuality() async throws {
        guard await AppleSuperResolutionScaler.shared.isAvailable() else {
            Issue.record("Apple Super Resolution model not ready")
            return
        }
        let path = try #require(ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"])
        var develop = RawDevelopSettings()
        develop.extendedDynamicRange = false
        let developed = try RawImporter.develop(URL(fileURLWithPath: path), settings: develop, limit: 2000, sixteenBit: false)
        let crop = try #require(developed.cropping(to: CGRect(x: developed.width / 2 - 60, y: developed.height / 2 - 40, width: 120, height: 80)))
        let eight = try opaque8(crop)
        let lanczos = try resampleHigh(eight, width: 480, height: 320)
        let learned = try await AppleSuperResolutionScaler.shared.upscaleFourTimes(eight)
        #expect(lanczos.width == 480 && learned.width == 480)
        #expect(lanczos.height == 320 && learned.height == 320)
        let delta = try meanAbsDelta(lanczos, learned)
        let lanczosEnergy = try laplacianEnergy(lanczos)
        let learnedEnergy = try laplacianEnergy(learned)
        print(String(format: "[M16D-SR] meanAbs=%.4f lanczosEnergy=%.5f learnedEnergy=%.5f", delta, lanczosEnergy, learnedEnergy))
        #expect(delta > 0, "the two reconstructions differ")
        #expect(delta < 0.25, "reconstructions stay in the same color range, delta=\(delta)")
        if let folder = ProcessInfo.processInfo.environment["COMPOSITOR_M16D_SR_OUTPUT"], !folder.isEmpty {
            let preferred = URL(fileURLWithPath: folder, isDirectory: true)
                .appendingPathComponent("run-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            let root: URL
            do {
                try FileManager.default.createDirectory(at: preferred, withIntermediateDirectories: true)
                let probe = preferred.appendingPathComponent(".write-probe")
                try Data([0x6D]).write(to: probe, options: .atomic)
                try FileManager.default.removeItem(at: probe)
                root = preferred
            } catch {
                root = FileManager.default.temporaryDirectory.appendingPathComponent("M16D_sr", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                print("[M16D-SR] output_fallback=\(root.path) reason=\(error)")
            }
            try writeTIFF(eight, to: root.appendingPathComponent("input_120x80.tiff"))
            try writeTIFF(lanczos, to: root.appendingPathComponent("lanczos_4x.tiff"))
            try writeTIFF(learned, to: root.appendingPathComponent("apple_sr_4x.tiff"))
        }
    }

    @Test func upscalesOpaqueSDRWithinCap() async throws {
        guard await AppleSuperResolutionScaler.shared.isAvailable() else {
            Issue.record("Apple Super Resolution model not ready on this host — note for acceptance")
            return
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 120 * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let image = try #require(ctx.makeImage())
        let out = try await AppleSuperResolutionScaler.shared.upscaleFourTimes(image)
        #expect(out.width == 480)
        #expect(out.height == 320)
    }

    private func opaque8(_ image: CGImage) throws -> CGImage {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try #require(context.makeImage())
    }

    private func resampleHigh(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { throw ExportError.render }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: image.height * image.width * 4))
    }

    private func meanAbsDelta(_ a: CGImage, _ b: CGImage) throws -> Double {
        let pa = try pixels(a), pb = try pixels(b)
        let n = min(pa.count, pb.count)
        var sum = 0.0
        for i in stride(from: 0, to: n, by: 4) {
            sum += abs(Double(pa[i]) - Double(pb[i])) + abs(Double(pa[i+1]) - Double(pb[i+1])) + abs(Double(pa[i+2]) - Double(pb[i+2]))
        }
        return sum / Double(max(1, n / 4 * 3)) / 255
    }

    private func laplacianEnergy(_ image: CGImage) throws -> Double {
        let p = try pixels(image)
        let w = image.width, h = image.height
        var energy = 0.0
        var count = 0
        for y in 1..<(h - 1) {
            for x in stride(from: 1, to: w - 1, by: 8) {
                let i = (y * w + x) * 4
                let c = Double(p[i])
                let lap = abs(4 * c - Double(p[i - 4]) - Double(p[i + 4]) - Double(p[((y - 1) * w + x) * 4]) - Double(p[((y + 1) * w + x) * 4]))
                energy += lap
                count += 1
            }
        }
        return energy / Double(max(1, count)) / 255
    }

    private func writeTIFF(_ image: CGImage, to url: URL) throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil) else { throw ExportError.encode }
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyTIFFCompression: 5] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ExportError.encode }
        try (data as Data).write(to: url, options: .atomic)
    }

    private func makeTinySnapshot(image: CGImage) async throws -> ProjectSnapshot {
        let id = UUID()
        let transform = LayerTransform(origin: .zero, size: CGSize(width: 64, height: 64))
        let record = ProjectLayerRecord(id: id, name: "L", isVisible: true, transform: transform, imageFile: "\(id).png")
        let manifest = ProjectManifest(documentID: UUID(), width: 64, height: 64, activeLayerID: id, layers: [record])
        return ProjectSnapshot(manifest: manifest, images: [id: ImportedImage(image: image, thumbnail: image, name: "L")])
    }
}