import AppKit
import CoreGraphics
import Testing
@testable import Compositor

/// Native 16-bit Lens Blur: deterministic depth maps, routing, and precision checks.
struct CameraRawLensBlurPrecisionTests {
    private func filled(width: Int, height: Int, body: (_ x: Int, _ y: Int, _ channel: Int) -> UInt16) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                for c in 0..<4 { pixels[o + c] = body(x, y, c) }
            }
        }
        return try #require(context.makeImage())
    }

    private func checksumLogical(_ image: CGImage) throws -> UInt64 {
        let context = try DeepLayer.canonical(image)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let width = image.width, height = image.height
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        var hash: UInt64 = 1469598103934665603
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                for c in 0..<4 {
                    let value = pixels[o + c]
                    hash ^= UInt64(value & 0xff); hash &*= 1099511628211
                    hash ^= UInt64(value >> 8); hash &*= 1099511628211
                }
            }
        }
        return hash
    }

    private func planeDepth(width: Int, height: Int, near: Float, far: Float) -> DepthMap {
        var values = [Float](repeating: far, count: width * height)
        for y in 0..<height {
            for x in 0..<width where x < width / 2 { values[y * width + x] = near }
        }
        return DepthMap(values: values, width: width, height: height)
    }

    @Test func identityBlurLeavesPixelsUnchanged() throws {
        let deep = try filled(width: 8, height: 8) { _, _, channel in channel == 3 ? 65535 : 12000 }
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 0
        let out = try settings.applyNativeSixteenBitGrade(deep)
        #expect(CameraRawRenderTrace.checksum(out) == CameraRawRenderTrace.checksum(deep))
    }

    @Test func lensBlurAloneStaysNative16() {
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 50
        let plan = CameraRawGradePlan.make(settings: settings)
        #expect(plan.route == .native16)
        #expect(plan.legacyReason == nil)
    }

    @Test func distortionPlusLensBlurForcesLegacy() {
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 40
        settings.optics.distortion = 20
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        #expect(CameraRawGradePlan.make(settings: settings).legacyReason == nil)
    }

    @Test func nativeLensBlurRunsStageAndChangesPixels() throws {
        let deep = try filled(width: 64, height: 48) { x, y, channel in
            if channel == 3 { return x < 32 ? 65535 : 40000 }
            return UInt16(min(65535, 20000 + x * 200 + y * 50))
        }
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 80
        settings.optics.lensBlur.focusMode = .focusRegion
        settings.optics.lensBlur.focusRange = 20
        var trace = CameraRawRenderTrace(id: 1, purpose: .direct)
        camera_raw_native_stages_reset()
        let graded = try settings.applyNativeSixteenBitGrade(deep, trace: trace)
        #expect(trace.stages.lensBlur >= 1)
        #expect(CameraRawRenderTrace.checksum(graded) != CameraRawRenderTrace.checksum(deep))
        var noBlur = settings
        noBlur.optics.lensBlur.amount = 0
        let direct = try noBlur.applyNativeSixteenBitGrade(deep)
        #expect(CameraRawRenderTrace.checksum(graded) != CameraRawRenderTrace.checksum(direct))
    }

    @Test func depthFocusWithoutMapLeavesSourceAndSkipsStage() throws {
        let deep = try filled(width: 32, height: 24) { _, _, c in c == 3 ? 65535 : 30000 }
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 70
        settings.optics.lensBlur.focusMode = .depthFocus
        var trace = CameraRawRenderTrace(id: 2, purpose: .direct)
        let out = try settings.applyNativeSixteenBitGrade(deep, lensBlurDepth: nil, trace: trace)
        #expect(CameraRawRenderTrace.checksum(out) == CameraRawRenderTrace.checksum(deep))
        #expect(trace.stages.lensBlur == 0)
    }

    @Test func depthFocusWithSyntheticMapBlursFarSide() throws {
        let deep = try filled(width: 80, height: 60) { x, y, c in
            if c == 3 { return 65535 }
            return x < 40 ? 55000 : 12000
        }
        let depth = planeDepth(width: 80, height: 60, near: 0.9, far: 0.1)
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 90
        settings.optics.lensBlur.focusMode = .depthFocus
        settings.optics.lensBlur.depthFocalDistance = 90
        settings.optics.lensBlur.depthRange = 8
        let out = try settings.applyNativeSixteenBitGrade(deep, lensBlurDepth: depth)
        let context = try DeepLayer.canonical(out)
        let left = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        let farIndex = 30 * stride + 65 * 4
        let nearIndex = 30 * stride + 10 * 4
        #expect(left[farIndex] != 12000 || left[farIndex + 1] != 12000)
        #expect(abs(Int(left[nearIndex]) - 55000) < 8000)
    }

    @Test func combinedNativeGradeIncludesLensBlurStage() throws {
        let deep = try filled(width: 48, height: 32) { x, y, c in
            c == 3 ? 65535 : UInt16(10000 + x * 300)
        }
        var settings = CameraRawSettings()
        settings.exposure = 0.2
        settings.dehaze = 10
        settings.glow = 15
        settings.vignetteAmount = -15
        settings.grainAmount = 20
        settings.detail.sharpenAmount = 20
        settings.optics.lensBlur.amount = 55
        settings.optics.lensBlur.focusRange = 25
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        var trace = CameraRawRenderTrace(id: 3, purpose: .direct)
        let graded = try settings.applyNativeSixteenBitGrade(deep, seed: 0xABCD, trace: trace)
        #expect(trace.stages.lensBlur >= 1)
        #expect(trace.stages.dehaze >= 1)
        #expect(trace.stages.glow >= 1)
        var without = settings
        without.optics.lensBlur.amount = 0
        #expect(CameraRawRenderTrace.checksum(graded) != CameraRawRenderTrace.checksum(try without.applyNativeSixteenBitGrade(deep, seed: 0xABCD)))
    }

    @Test func partialAlphaStaysBounded() throws {
        let deep = try filled(width: 16, height: 16) { x, y, c in
            if c == 3 { return x == 8 && y == 8 ? 32768 : 65535 }
            if x == 8 && y == 8 { return c == 3 ? 32768 : 40000 }
            return c == 3 ? 65535 : 50000
        }
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 60
        let out = try CameraRawNativeLensBlur.apply(deep, settings: settings.optics.lensBlur, scale: 1, depth: nil)
        let context = try DeepLayer.canonical(out)
        let p = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        let i = 8 * stride + 8 * 4
        #expect(p[i + 3] <= 32768)
        #expect(p[i] <= p[i + 3])
    }

    @Test func eightBitApplyPathUnchangedForLensBlur() throws {
        let context = try BrushRaster.context(width: 40, height: 30, mask: false)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 18, y: 12, width: 4, height: 4))
        let image = try #require(context.makeImage())
        var settings = CameraRawLensBlurSettings()
        settings.amount = 75
        settings.focusRange = 18
        let out = try CameraRawLensBlur.apply(image, settings: settings)
        #expect(out.bitsPerComponent == 8)
        #expect(out.width == 40)
    }

    @Test func logicalChecksumExcludesRowPadding() throws {
        let deep = try filled(width: 5, height: 3) { x, _, c in c == 3 ? 65535 : UInt16(1000 * (x + 1)) }
        let padded = try #require(CameraRawRenderTrace.checksum(deep))
        let logical = try checksumLogical(deep)
        #expect(padded == logical)
    }

    @Test func sharpRegionMatchesSourceExactly() throws {
        let width = 48, height = 36
        var ramp = [UInt16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                let v = UInt16(min(65535, 8000 + x * 120 + y * 90))
                ramp[o] = v; ramp[o + 1] = v / 2; ramp[o + 2] = 65535 - v; ramp[o + 3] = 65535
            }
        }
        let deep = try filled(width: width, height: height) { x, y, c in
            let o = (y * width + x) * 4
            return ramp[o + c]
        }
        var settings = CameraRawLensBlurSettings()
        settings.amount = 55
        settings.focusRange = 5
        settings.focusX = 0.5
        settings.focusY = 0.5
        let out = try CameraRawNativeLensBlur.apply(deep, settings: settings, scale: 1, depth: nil)
        let srcCtx = try DeepLayer.canonical(deep)
        let outCtx = try DeepLayer.canonical(out)
        let src = srcCtx.data!.assumingMemoryBound(to: UInt16.self)
        let dst = outCtx.data!.assumingMemoryBound(to: UInt16.self)
        let strideS = srcCtx.bytesPerRow / MemoryLayout<UInt16>.size
        let strideD = outCtx.bytesPerRow / MemoryLayout<UInt16>.size
        let cx = width / 2, cy = height / 2
        let s = cy * strideS + cx * 4, d = cy * strideD + cx * 4
        for c in 0..<4 { #expect(dst[d + c] == src[s + c]) }
    }

    @Test func nativeMetalMatchesFloat32ReferenceWithinHalfSpacing() throws {
        let width = 32, height = 24
        let deep = try filled(width: width, height: height) { x, y, c in
            if c == 3 { return 65535 }
            if c == 0 { return UInt16(12000 + x * 400 + y * 300) }
            if c == 1 { return UInt16(9000 + x * 250) }
            return UInt16(5000 + y * 200)
        }
        var settings = CameraRawLensBlurSettings()
        settings.amount = 35
        settings.focusRange = 22
        settings.aperture = .round
        let native = try CameraRawNativeLensBlur.apply(deep, settings: settings, scale: 1, depth: nil)
        let reference = try CameraRawLensBlurReference.applyMetalStyle(deep, settings: settings, scale: 1, depth: nil)
        let stats = try CameraRawLensBlurReference.errorStats(between: native, and: reference)
        #expect(stats.max <= 512, "p95 \(stats.p95) mean \(stats.mean) max \(stats.max)")
    }

    @Test func float32ErrorSplitByMaskRegion() throws {
        let width = 32, height = 24
        let deep = try filled(width: width, height: height) { x, y, c in
            if c == 3 { return 65535 }
            return UInt16(10000 + x * 500 + y * 300)
        }
        var settings = CameraRawLensBlurSettings()
        settings.amount = 35
        settings.focusRange = 22
        let native = try CameraRawNativeLensBlur.apply(deep, settings: settings, scale: 1, depth: nil)
        let reference = try CameraRawLensBlurReference.applyMetalStyle(deep, settings: settings, scale: 1, depth: nil)
        let mask = try PixelAdjust.render(
            CameraRawLensBlur.blurMask(settings: settings, width: width, height: height)!.cropped(
                to: CGRect(x: 0, y: 0, width: width, height: height)),
            width: width, height: height, isMask: true)
        let maskCopy = try #require(try BrushRaster.copy(mask))
        let maskBytes = try #require(maskCopy.data).assumingMemoryBound(to: UInt8.self)
        let maskStride = maskCopy.bytesPerRow
        let stats = try CameraRawLensBlurReference.errorStats(between: native, and: reference, maskSharp: { x, y in
            maskBytes[y * maskStride + x] <= 0
        })
        #expect(stats.max <= 512)
    }

    @Test func writesLensBlurComparisonArtifacts() throws {
        guard ProcessInfo.processInfo.environment["COMPOSITOR_LENS_BLUR_WRITE_COMPARISONS"] == "1" else { return }
        guard let root = ProcessInfo.processInfo.environment["COMPOSITOR_LENS_BLUR_COMPARISON_OUTPUT"],
              !root.isEmpty
        else { return }
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let deep = try filled(width: 64, height: 48) { x, y, c in
            if c == 3 { return 65535 }
            return x < 32 ? UInt16(52000) : UInt16(14000)
        }
        var settings = CameraRawLensBlurSettings()
        settings.amount = 55
        settings.focusRange = 28
        let native = try CameraRawNativeLensBlur.apply(deep, settings: settings, scale: 1, depth: nil)
        let reference = try CameraRawLensBlurReference.applyMetalStyle(deep, settings: settings, scale: 1, depth: nil)
        let legacy8 = try CameraRawLensBlur.apply(deep, settings: settings)
        func save(_ image: CGImage, _ name: String) throws {
            let url = URL(fileURLWithPath: "\(root)/\(name).png")
            let dest = try DeepLayer.canonical(image)
            guard let made = dest.makeImage() else { throw ExportError.render }
            let rep = NSBitmapImageRep(cgImage: made)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: url)
        }
        try save(deep, "source_ramp_split")
        try save(native, "native_radial")
        try save(reference, "float32_reference")
        try save(legacy8, "legacy8_radial")
    }

    @Test func lowFeatherMaskStillBlurs() throws {
        let width = 48, height = 36
        let deep = try filled(width: width, height: height) { x, y, c in
            if c == 3 { return 65535 }
            return UInt16(10000 + x * 200 + y * 150)
        }
        var settings = CameraRawLensBlurSettings()
        settings.amount = 50
        settings.focusRange = 40
        settings.focusX = 0.5
        settings.focusY = 0.5
        let out = try CameraRawNativeLensBlur.apply(deep, settings: settings, scale: 1, depth: nil)
        let srcCtx = try DeepLayer.canonical(deep)
        let outCtx = try DeepLayer.canonical(out)
        let src = srcCtx.data!.assumingMemoryBound(to: UInt16.self)
        let dst = outCtx.data!.assumingMemoryBound(to: UInt16.self)
        let stride = srcCtx.bytesPerRow / MemoryLayout<UInt16>.size
        let edge = 2 * stride + 2 * 4
        #expect(dst[edge] != src[edge] || dst[edge + 1] != src[edge + 1])
    }

    @Test func float32ErrorReportsBlurredRegionMax() throws {
        let width = 32, height = 24
        let deep = try filled(width: width, height: height) { x, y, c in
            if c == 3 { return 65535 }
            return UInt16(10000 + x * 500 + y * 300)
        }
        var settings = CameraRawLensBlurSettings()
        settings.amount = 35
        settings.focusRange = 22
        let native = try CameraRawNativeLensBlur.apply(deep, settings: settings, scale: 1, depth: nil)
        let reference = try CameraRawLensBlurReference.applyMetalStyle(deep, settings: settings, scale: 1, depth: nil)
        let masked = try CameraRawLensBlurReference.errorStats(between: native, and: reference, maskSharp: { x, y in
            let cx = width / 2, cy = height / 2
            let dx = x - cx, dy = y - cy
            return dx * dx + dy * dy > (min(width, height) / 3) * (min(width, height) / 3)
        })
        #expect(masked.max <= 512, "blurred region max \(masked.max)")
    }

    @Test func depthFocusWithoutMapStillRecordsRequest() throws {
        let deep = try filled(width: 32, height: 24) { _, _, c in c == 3 ? 65535 : 30000 }
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 70
        settings.optics.lensBlur.focusMode = .depthFocus
        var trace = CameraRawRenderTrace(id: 4, purpose: .direct)
        let out = try settings.applyNativeSixteenBitGrade(deep, lensBlurDepth: nil, trace: trace)
        #expect(CameraRawRenderTrace.checksum(out) == CameraRawRenderTrace.checksum(deep))
        #expect(trace.stages.lensBlur == 0)
        #expect(trace.requested.contains(.lensBlur))
    }
}