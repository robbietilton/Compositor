import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

struct CameraRawHDRTests {
    /// Linear-light scene values encoded to extended sRGB, matching authoritative HDR storage.
    private func encodedRamp(width: Int = 64, height: Int = 8, linearPeak: Float = 4) throws -> CGImage {
        var floats = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let linear = Float(x) / Float(max(width - 1, 1)) * linearPeak
                let encoded = extendedEncoded(linear)
                let i = (y * width + x) * 4
                floats[i] = encoded
                floats[i + 1] = extendedEncoded(linear * 0.95)
                floats[i + 2] = extendedEncoded(linear * 0.9)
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
        return try DeepLayer.wideAsset(ramp, name: "hdr-ramp").deep ?? ramp
    }

    private func extendedEncoded(_ linear: Float) -> Float {
        let magnitude = abs(linear)
        let encoded: Float
        if magnitude <= 0.0031308 {
            encoded = magnitude * 12.92
        } else {
            encoded = 1.055 * powf(magnitude, 1 / 2.4) - 0.055
        }
        return linear < 0 ? -encoded : encoded
    }

    private func peak(_ image: CGImage) throws -> Float {
        let context = try DeepLayer.hdr(image)
        let data = try #require(context.data)
        return withExtendedLifetime(context) {
            deep_half_peak(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow, image.width, image.height)
        }
    }

    private func linearPeak(_ image: CGImage) throws -> Float {
        let context = try DeepLayer.hdr(image)
        let data = try #require(context.data)
        let pixels = data.assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        var maxLinear: Float = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let o = y * stride + x * 4
                let alpha = deep_half_float(pixels[o + 3])
                guard alpha > 0 else { continue }
                for c in 0..<3 {
                    let enc = deep_half_float(pixels[o + c]) / alpha
                    let lin = deep_extended_linear(enc)
                    if lin > maxLinear, lin.isFinite { maxLinear = lin }
                }
            }
        }
        return maxLinear
    }

    @Test func identityPreservesValuesAboveOne() throws {
        let ramp = try encodedRamp()
        #expect(try peak(ramp) > 1.001)
        let graded = try CameraRawSettings().applyNativeHDRGrade(ramp)
        #expect(abs(try peak(graded) - peak(ramp)) < 0.02)
    }

    @Test func exposureRoundTripAboveOne() throws {
        let ramp = try encodedRamp()
        var settings = CameraRawSettings()
        settings.exposure = 1
        let up = try settings.applyNativeHDRGrade(ramp)
        #expect(try peak(up) > 1.8)
        settings.exposure = -1
        let down = try settings.applyNativeHDRGrade(up)
        #expect(abs(try peak(down) - peak(ramp)) < 0.08)
    }

    @Test func contrastPreservesHighlights() throws {
        let ramp = try encodedRamp(linearPeak: 4)
        var settings = CameraRawSettings()
        settings.contrast = 25
        let graded = try settings.applyNativeHDRGrade(ramp)
        #expect(try peak(graded) > 1.001)
    }

    @Test func textureIdentityAtZero() throws {
        let ramp = try encodedRamp()
        let peakBefore = try linearPeak(ramp)
        var settings = CameraRawSettings()
        settings.texture = 0
        settings.clarity = 0
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.legacyReason == nil)
        let graded = try settings.applyNativeHDRGrade(ramp)
        #expect(abs(try linearPeak(graded) - peakBefore) < 0.02)
    }

    @Test func dehazePreservesPeakAboveOne() throws {
        let ramp = try encodedRamp(linearPeak: 4)
        var settings = CameraRawSettings()
        settings.dehaze = 25
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.legacyReason == nil)
        let graded = try settings.applyNativeHDRGrade(ramp)
        #expect(try linearPeak(graded) > 1.001)
    }

    private func centerEncoded(_ image: CGImage) throws -> (Float, Float, Float) {
        let context = try DeepLayer.hdr(image)
        let data = try #require(context.data)
        let pixels = data.assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        let x = image.width / 2, y = image.height / 2
        let o = y * stride + x * 4
        return (deep_half_float(pixels[o]), deep_half_float(pixels[o + 1]), deep_half_float(pixels[o + 2]))
    }

    @Test func grainDeterministic() throws {
        var settings = CameraRawSettings()
        settings.grainAmount = 40
        let one = try settings.applyNativeHDRGrade(try encodedRamp(width: 64, height: 32, linearPeak: 2), seed: 42)
        let two = try settings.applyNativeHDRGrade(try encodedRamp(width: 64, height: 32, linearPeak: 2), seed: 42)
        let three = try settings.applyNativeHDRGrade(try encodedRamp(width: 64, height: 32, linearPeak: 2), seed: 99)
        let sampleOne = try centerEncoded(one)
        let sampleTwo = try centerEncoded(two)
        let sampleThree = try centerEncoded(three)
        #expect(sampleOne == sampleTwo)
        #expect(sampleOne != sampleThree)
    }

    @Test func lensBlurDoesNotForceLegacyOptics() {
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 50
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.route == .nativeHDR)
        #expect(plan.legacyReason == nil)
    }

    @Test func legacyOpticsStillRefusedOnHDR() {
        var settings = CameraRawSettings()
        settings.optics.vignetteAmount = 15
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.legacyReason == "optics")
    }

    @Test @MainActor func hdrCorrectionStackCommitPreservesIsHDR() throws {
        let ramp = try encodedRamp(linearPeak: 4)
        let source = try DeepLayer.wideAsset(ramp, name: "hdr")
        let session = EditorSession()
        session.createDocument(width: ramp.width, height: ramp.height)
        session.insert(source)
        try session.addCorrection(kind: .cameraRawFull, cameraRawFull: CameraRawSettings())
        let asset = try #require(session.activeLayer?.asset)
        #expect(asset.isHDR)
        #expect(try peak(try #require(asset.deep)) > 1.5)
    }

    @Test func toneMappedSDRShoulderCompressesHighlights() throws {
        let ramp = try encodedRamp(linearPeak: 4)
        let mapped = try DeepLayer.toneMappedSDR(ramp)
        #expect(!DeepLayer.isHDR(mapped))
        let context = try DeepLayer.canonical(mapped)
        let data = try #require(context.data?.assumingMemoryBound(to: UInt16.self))
        let x = ramp.width - 1
        let enc = Float(data[x * 4]) / 65535
        #expect(enc > 0.95 && enc < 0.9995, "shoulder keeps encoded highlight below unorm white: \(enc)")
        let clipped = try DeepLayer.toneMappedSDR(ramp, clipHighlights: true)
        let clipCtx = try DeepLayer.canonical(clipped)
        let clipData = try #require(clipCtx.data?.assumingMemoryBound(to: UInt16.self))
        let clipEnc = Float(clipData[x * 4]) / 65535
        #expect(clipEnc <= 1.01)
    }

    @Test func volumeDeformPreservesHDRPeak() throws {
        let ramp = try encodedRamp(width: 64, height: 64, linearPeak: 4)
        let peakBefore = try peak(ramp)
        var settings = CameraRawSettings()
        settings.geometry.volumeHorizontal = 15
        let warped = try settings.applyNativeHDRGradeReturningExpansion(ramp).image
        #expect(try peak(warped) > peakBefore * 0.5)
        #expect(try peak(warped) > 1.2)
    }

    @Test func genericLensProfileStillRefusesHDR() {
        var settings = CameraRawSettings()
        settings.optics.enableLensProfile = true
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.legacyReason != nil)
    }

    @Test func colorRangeMaskAllowedOnHDR() {
        var mask = CameraRawLocalMask(kind: .colorRange)
        mask.enabled = true
        mask.adjustments.exposure = 0.25
        var settings = CameraRawSettings()
        settings.localMasks = [mask]
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.route == .nativeHDR)
        #expect(plan.legacyReason == nil)
    }

    @Test func manualDistortionStaysOnTheHDRGrade() throws {
        var settings = CameraRawSettings()
        settings.optics.distortion = 25
        let plan = CameraRawGradePlan.make(settings: settings, sourceIsHDR: true)
        #expect(plan.route == .nativeHDR)
        #expect(plan.legacyReason == nil)
        let ramp = try encodedRamp(width: 48, height: 48, linearPeak: 4)
        let warped = try settings.applyNativeHDRGrade(ramp)
        #expect(DeepLayer.isHDR(warped))
        #expect(try peak(warped) > 1.2)
    }

    /// `lens_distort_half` blends IEEE float16 encoded components. It does not decode extended sRGB to linear light,
    /// and a half-covered neighbor stays half covered instead of being renormalized to opaque.
    @Test func halfDistortInterpolatesEncodedPremultipliedSamples() throws {
        let image = try halfImage(width: 2, height: 1) { x, pixel in
            let encoded: Float = x == 0 ? 0 : 4
            pixel[0] = deep_float_half(encoded)
            pixel[1] = deep_float_half(encoded * 0.5)
            pixel[2] = deep_float_half(x == 0 ? -0.25 : 0.25)
            pixel[3] = deep_float_half(1)
        }
        let identity = try distort(image, k: 0)
        let copied = try samples(identity)
        #expect(approx(copied[0][2], -0.25))
        #expect(approx(copied[1][0], 4))

        let blended = try samples(try distort(image, k: 5))
        // k = 5 samples the boundary between the two pixels. Encoded midpoint is 2.
        // Decoding to linear light first would land near 3, not 2.
        #expect(approx(blended[1][0], 2, tolerance: 0.05))
        #expect(abs(blended[1][0] - 3) > 0.4)
        #expect(approx(blended[1][2], 0, tolerance: 0.02))
        #expect(approx(blended[1][3], 1))

        let coverage = try halfImage(width: 2, height: 1) { x, pixel in
            let alpha: Float = x == 0 ? 1 : 0
            pixel[0] = deep_float_half(2 * alpha)
            pixel[1] = deep_float_half(0.2 * alpha)
            pixel[2] = deep_float_half(0)
            pixel[3] = deep_float_half(alpha)
        }
        let faded = try samples(try distort(coverage, k: 5))
        #expect(approx(faded[1][3], 0.5, tolerance: 0.02))
        #expect(approx(faded[1][0], 1, tolerance: 0.05))
        #expect(faded[1][3] < 0.9, "partial coverage must not be renormalized to opaque")
    }

    @Test @MainActor func correctionSourceEXRRoundTripKeepsExtendedSamples() async throws {
        let ramp = try encodedRamp(width: 16, height: 4, linearPeak: 4)
        let before = try peak(ramp)
        let straight = try samples(ramp)
        let session = EditorSession()
        session.createDocument(width: ramp.width, height: ramp.height)
        session.insert(try DeepLayer.wideAsset(ramp, name: "hdr"))
        try session.addCorrection(kind: .cameraRawFull, cameraRawFull: CameraRawSettings())
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HDRSourceEXR-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("HDR.comp")
        let snapshot = try #require(try session.projectSnapshot())
        try await ProjectStore.shared.save(snapshot, to: url)
        let reopened = try await ProjectStore.shared.load(from: url)
        try await ProjectStore.shared.save(reopened, to: url)
        let rendered = try await ImageExporter.shared.render(snapshot, sixteenBit: true, hdr: true)
        let export = try await ImageExporter.shared.exrData(rendered)
        #expect(CGImageSourceGetType(try #require(CGImageSourceCreateWithData(export as CFData, nil))) as String?
            == UTType.openEXR.identifier)
        let exr = try #require(try FileManager.default.contentsOfDirectory(at: url.appendingPathComponent("images"), includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasSuffix(".corrections-source.exr") })
        let bytes = try Data(contentsOf: exr)
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
        #expect(CGImageSourceGetType(source) as String? == UTType.openEXR.identifier)
        #expect(CGImageSourceGetCount(source) == 1)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
        #expect(decoded.width == ramp.width && decoded.height == ramp.height)
        let restored = try #require(try DeepLayer.hdr(decoded).makeImage())
        #expect(DeepLayer.isHDR(restored))
        #expect(abs(try peak(restored) - before) < 0.05)
        let back = try samples(restored)
        let opaque = straight[straight.count - 1]
        let roundTrip = back[back.count - 1]
        #expect(approx(roundTrip[3], opaque[3], tolerance: 0.02))
        #expect(approx(roundTrip[0], opaque[0], tolerance: 0.05))
        #expect(roundTrip[0] > 1.2)
    }

    @Test @MainActor func sdrExportsCompressHighlightsWithoutReplacingHDR() async throws {
        let ramp = try encodedRamp(width: 32, height: 2, linearPeak: 4)
        let session = EditorSession()
        session.createDocument(width: ramp.width, height: ramp.height)
        session.insert(try DeepLayer.wideAsset(ramp, name: "hdr"))
        let snapshot = try #require(try session.projectSnapshot())
        let hdr = try await ImageExporter.shared.render(snapshot, sixteenBit: true, hdr: true)
        #expect(DeepLayer.isHDR(hdr.image))
        #expect(try peak(hdr.image) > 1.5)
        let mapped = try DeepLayer.toneMappedSDR(hdr.image)
        let encoded = try unormRow(mapped)
        #expect(encoded.last! > 0.9 && encoded.last! < 0.9995)
        #expect(zip(encoded, encoded.dropFirst()).allSatisfy { $1 + 0.002 >= $0 })
        let brightest = try samples16(mapped).last!
        #expect(brightest[0] >= brightest[1] && brightest[1] >= brightest[2])
        let eight = try await ImageExporter.shared.render(snapshot)
        let sixteen = try await ImageExporter.shared.render(snapshot, sixteenBit: true)
        #expect(eight.image.bitsPerComponent == 8 && !DeepLayer.isHDR(eight.image))
        #expect(sixteen.image.bitsPerComponent == 16 && !DeepLayer.isHDR(sixteen.image))
        let eightRow = try eightBitRow(eight.image)
        #expect(eightRow.last! > eightRow.first! + 20)
        let sixteenRow = try unormRow(sixteen.image)
        #expect(sixteenRow.last! > 0.9 && sixteenRow.last! < 0.9995)
        #expect(zip(sixteenRow, sixteenRow.dropFirst()).allSatisfy { $1 + 0.002 >= $0 })
        #expect(try peak(hdr.image) > 1.5)
    }

    @Test func exposureDoublesLinearLight() throws {
        let ramp = try encodedRamp(width: 32, linearPeak: 2)
        let before = try linearPeak(ramp)
        var settings = CameraRawSettings()
        settings.exposure = 1
        let up = try settings.applyNativeHDRGrade(ramp)
        let after = try linearPeak(up)
        #expect(after > before * 1.95)
        settings.exposure = -1
        let down = try settings.applyNativeHDRGrade(up)
        #expect(abs(try linearPeak(down) - before) < before * 0.03 + 0.01)
    }

    private func halfImage(width: Int, height: Int, _ fill: (Int, UnsafeMutablePointer<UInt16>) -> Void) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height, hdr: true)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                fill(x, data + y * stride + x * 4)
            }
        }
        return try #require(context.makeImage())
    }

    private func distort(_ image: CGImage, k: Double) throws -> CGImage {
        let destination = try DeepLayer.context(width: image.width, height: image.height, hdr: true)
        let source = try DeepLayer.hdr(image)
        guard let from = source.data, let into = destination.data else { throw ExportError.render }
        lens_distort_half(from.assumingMemoryBound(to: UInt16.self), into.assumingMemoryBound(to: UInt16.self),
                          image.width, image.height, source.bytesPerRow, k)
        return try #require(destination.makeImage())
    }

    private func samples(_ image: CGImage) throws -> [[Float]] {
        let context = try DeepLayer.hdr(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        var rows: [[Float]] = []
        for y in 0..<image.height {
            for x in 0..<image.width {
                let origin = y * stride + x * 4
                rows.append((0..<4).map { deep_half_float(data[origin + $0]) })
            }
        }
        return rows
    }

    private func samples16(_ image: CGImage) throws -> [[Float]] {
        let context = try DeepLayer.canonical(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        var rows: [[Float]] = []
        for y in 0..<image.height {
            for x in 0..<image.width {
                let origin = y * stride + x * 4
                rows.append((0..<4).map { Float(data[origin + $0]) / 65535 })
            }
        }
        return rows
    }

    private func unormRow(_ image: CGImage) throws -> [Float] {
        let row = try samples16(image)
        return (0..<image.width).map { row[$0][0] }
    }

    private func eightBitRow(_ image: CGImage) throws -> [Int] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.width).map { Int(data[$0 * 4]) }
    }

    private func approx(_ value: Float, _ expected: Float, tolerance: Float = 0.01) -> Bool {
        abs(value - expected) <= tolerance
    }
}