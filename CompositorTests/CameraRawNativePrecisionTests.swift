import AppKit
import Testing
@testable import Compositor

@Suite(.serialized)
struct CameraRawNativePrecisionTests {
    private func ramp(width: Int = 256, height: Int = 4) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt16(min(65535, x * 65535 / max(1, width - 1)))
                let index = (y * width + x) * 4
                pixels[index] = value
                pixels[index + 1] = value
                pixels[index + 2] = value
                pixels[index + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private func reds(_ deep: CGImage) throws -> [UInt16] {
        let context = try DeepLayer.canonical(deep)
        let src = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        return (0..<deep.width).map { src[$0 * 4] }
    }

    @Test func subEightBitStepsStayDistinctAfterExposure() throws {
        let context = try DeepLayer.context(width: 8, height: 1)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let inputs: [UInt16] = [13000, 13056, 13100, 13200, 13312, 13400, 13500, 13600]
        for (index, value) in inputs.enumerated() {
            pixels[index * 4] = value
            pixels[index * 4 + 1] = value
            pixels[index * 4 + 2] = value
            pixels[index * 4 + 3] = 65535
        }
        let deep = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.exposure = 0.35
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let output = try reds(graded)
        #expect(Set(output).count == inputs.count)
    }

    @Test func exposureRampKeepsHundredsOfLevels() throws {
        let deep = try ramp()
        var settings = CameraRawSettings()
        settings.exposure = 0.5
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        #expect(Set(try reds(graded)).count > 200)
    }

    @Test func identityPreservesCanonicalPixels() throws {
        let deep = try ramp(width: 32, height: 2)
        let graded = try CameraRawSettings().applyNativeSixteenBitGrade(deep)
        #expect(try reds(graded) == reds(deep))
    }

    @Test func partialAlphaIsPreserved() throws {
        let context = try DeepLayer.context(width: 1, height: 1)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        pixels[0] = 20000
        pixels[1] = 20000
        pixels[2] = 20000
        pixels[3] = 20000
        let deep = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.exposure = 0.25
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let contextOut = try DeepLayer.canonical(graded)
        let out = try #require(contextOut.data).assumingMemoryBound(to: UInt16.self)
        #expect(out[3] == 20000)
    }

    @Test func lightAndShadowsStayOnTheNativeRoute() {
        var settings = CameraRawSettings()
        settings.exposure = 0.4
        settings.contrast = 15
        settings.highlights = -10
        settings.shadows = 35
        settings.whites = 8
        settings.blacks = -6
        settings.temperature = 12
        settings.vibrance = 10
        settings.calibration.shadowTint = 8
        let plan = CameraRawGradePlan.make(settings: settings)
        #expect(plan.route == .native16)
        #expect(plan.legacyReason == nil)
        settings.clarity = 5
        settings.texture = -10
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        settings.dehaze = 5
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        settings.grainAmount = 8
        settings.glow = 12
        settings.vignetteAmount = -15
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        #expect(CameraRawGradePlan.make(settings: settings).legacyReason == nil)
    }

    @Test func deepBrightnessIgnoresADifferentDisplayProxy() throws {
        let context = try DeepLayer.context(width: 2, height: 1)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        pixels[0] = 1000
        pixels[1] = 1000
        pixels[2] = 1000
        pixels[3] = 65535
        pixels[4] = 60000
        pixels[5] = 60000
        pixels[6] = 60000
        pixels[7] = 65535
        let deep = try #require(context.makeImage())
        let display = try BrushRaster.context(width: 2, height: 1, mask: false)
        display.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        display.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        let proxy = try #require(display.makeImage())
        let fromDeep = CameraRawTables.brightness(deep: deep)
        let fromProxy = CameraRawTables.brightness(of: proxy)
        #expect(abs(fromDeep.brightest - fromProxy.brightest) > 1)
    }

    @Test func detailIdentityLeavesSixteenBitPixels() throws {
        let deep = try Self.filled(width: 4, height: 2) { _, _, channel in channel == 3 ? 65535 : 18000 }
        var settings = CameraRawSettings()
        settings.detail.sharpenAmount = 0
        settings.detail.noiseLuminance = 0
        settings.detail.noiseColor = 0
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let before = try Self.samples(deep)
        let after = try Self.samples(graded)
        #expect(before == after)
    }

    @Test func sharpeningChangesAnEdgeWithoutCollapsingOneEightBitBin() throws {
        let deep = try Self.filled(width: 16, height: 4) { x, _, channel in
            if channel == 3 { return 65535 }
            if x == 2 { return 13056 }
            if x == 3 { return 13312 }
            return x < 8 ? 8000 : 48000
        }
        var settings = CameraRawSettings()
        settings.detail.sharpenAmount = 80
        settings.detail.sharpenRadius = 10
        settings.detail.sharpenDetail = 25
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let before = try Self.samples(deep)
        let after = try Self.samples(graded)
        #expect(after[8 * 4] != before[8 * 4], "the step at x = 8 is sharpened")
        #expect(after[2 * 4] != after[3 * 4], "13056 and 13312 stay distinct")
    }

    @Test func detailPreservesPartialAlpha() throws {
        let deep = try Self.filled(width: 4, height: 2) { _, _, channel in
            channel == 3 ? 20000 : 9000
        }
        var settings = CameraRawSettings()
        settings.detail.sharpenAmount = 40
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let after = try Self.samples(graded)
        #expect(after[3] == 20000)
        #expect(after[0] <= 20000)
    }

    @Test func luminanceNoiseReductionSmoothsADarkPatch() throws {
        let deep = try Self.filled(width: 12, height: 12) { x, y, channel in
            if channel == 3 { return 65535 }
            let noise = UInt16(((x * 17 + y * 13) % 9) * 400)
            return 2500 + noise
        }
        var settings = CameraRawSettings()
        settings.detail.noiseLuminance = 80
        settings.detail.noiseLuminanceDetail = 50
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let before = try Self.samples(deep)
        let after = try Self.samples(graded)
        #expect(before != after)
        let reds = stride(from: 0, to: after.count, by: 4).map { after[$0] }
        #expect((reds.max() ?? 0) < 12000)
    }

    @Test func lightShadowsAndSharpeningStayNative() {
        var settings = CameraRawSettings()
        settings.exposure = 0.4
        settings.shadows = 30
        settings.temperature = 10
        settings.detail.sharpenAmount = 40
        settings.detail.noiseLuminance = 25
        let plan = CameraRawGradePlan.make(settings: settings)
        #expect(plan.route == .native16)
        #expect(plan.legacyReason == nil)
        #expect(CameraRawGradePlan.make(settings: settings, sharpenMask: true).legacyReason == "sharpen mask")
        settings.optics.vignetteAmount = 10
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        #expect(CameraRawGradePlan.make(settings: settings).legacyReason == nil)
    }

    @Test func eightBitDetailStillUsesTheEightBitKernel() throws {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 4, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for x in 0..<16 {
            for y in 0..<4 {
                let value: UInt8 = x < 8 ? 40 : 200
                let p = pixels + (y * 16 + x) * 4
                p[0] = value; p[1] = value; p[2] = value; p[3] = 255
            }
        }
        let image = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.detail.sharpenAmount = 100
        let graded = try settings.apply(image)
        #expect(graded.bitsPerComponent == 8)
        let out = try #require(CGContext(
            data: nil, width: 16, height: 4, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        out.draw(graded, in: CGRect(x: 0, y: 0, width: 16, height: 4))
        let bytes = try #require(out.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[8 * 4] != 200)
    }

    @Test func detailKernelCounterMovesWhenSharpeningRuns() throws {
        let deep = try Self.filled(width: 8, height: 4) { x, _, channel in
            if channel == 3 { return 65535 }
            return x < 4 ? 8000 : 40000
        }
        var settings = CameraRawSettings()
        settings.detail.sharpenAmount = 50
        camera_raw_native_stages_reset()
        _ = try settings.applyNativeSixteenBitGrade(deep)
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        #expect(counts.detail >= 1)
        #expect(counts.sharpen >= 1)
        #expect(counts.noiseLuminance == 0)
        #expect(counts.noiseColor == 0)
    }

    @Test func refineSaturationStaysNativeAndMovesChroma() throws {
        let deep = try Self.filled(width: 4, height: 1) { x, _, channel in
            if channel == 3 { return 65535 }
            if channel == 0 { return UInt16(20000 + x * 1000) }
            return 8000
        }
        var settings = CameraRawSettings()
        settings.curve.refineSaturation = 80
        settings.curve.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.1), CurvePoint(x: 0.75, y: 0.9), CurvePoint(x: 1, y: 1)]
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        let before = try Self.samples(deep)
        let after = try Self.samples(graded)
        #expect(before != after)
        #expect(after[3] == 65535)
        let spreadBefore = Int(before[0]) - Int(before[1])
        let spreadAfter = Int(after[0]) - Int(after[1])
        #expect(spreadAfter > spreadBefore)
    }

    @Test func negativeRefineSaturationPullsTowardLuminance() throws {
        let deep = try Self.filled(width: 1, height: 1) { _, _, channel in
            channel == 3 ? 65535 : (channel == 0 ? 50000 : 10000)
        }
        var plain = CameraRawSettings()
        plain.curve.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.3, y: 0.15), CurvePoint(x: 0.7, y: 0.85), CurvePoint(x: 1, y: 1)]
        var eased = plain
        eased.curve.refineSaturation = -100
        let colored = try Self.samples(try plain.applyNativeSixteenBitGrade(deep))
        let flat = try Self.samples(try eased.applyNativeSixteenBitGrade(deep))
        let coloredSpread = abs(Int(colored[0]) - Int(colored[2]))
        let flatSpread = abs(Int(flat[0]) - Int(flat[2]))
        #expect(flatSpread < coloredSpread)
    }

    @Test func pointColorSelectsARedAndLeavesABlue() throws {
        let deep = try Self.filled(width: 3, height: 1) { x, _, channel in
            if channel == 3 { return 65535 }
            if x == 0 { return channel == 0 ? 50000 : 4000 }
            if x == 1 { return channel == 2 ? 50000 : 4000 }
            return 30000
        }
        var settings = CameraRawSettings()
        var point = CameraRawPointColor()
        point.hue = 0
        point.saturation = 1
        point.luminance = 0.5
        point.hueShift = 60
        point.saturationShift = 0
        point.luminanceShift = 0
        point.hueRange = 25
        point.saturationRange = 0.5
        point.luminanceRange = 0.5
        settings.mixer.points = [point]
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        camera_raw_native_stages_reset()
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        #expect(counts.pointColor >= 1)
        let after = try Self.samples(graded)
        #expect(after[0] != 50000 || after[1] != 4000 || after[2] != 4000, "the selected red moves")
        #expect(after[4] == 4000 && after[6] == 50000, "a blue outside the range stays")
        #expect(after[8] == 30000 && after[9] == 30000, "a neutral stays")
        #expect(after[3] == 65535 && after[7] == 65535)
    }

    @Test func pointColorWrapsHueAndKeepsSubEightBitCodes() throws {
        let context = try DeepLayer.context(width: 2, height: 1)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        // Two reds inside one 8-bit bin, just off pure red so a hue shift has somewhere to go.
        let inputs: [UInt16] = [40000, 40120]
        for (index, value) in inputs.enumerated() {
            pixels[index * 4] = value
            pixels[index * 4 + 1] = 6000
            pixels[index * 4 + 2] = 5000
            pixels[index * 4 + 3] = 65535
        }
        let deep = try #require(context.makeImage())
        var settings = CameraRawSettings()
        var point = CameraRawPointColor()
        point.hue = 355
        point.saturation = 0.85
        point.luminance = 0.4
        point.hueShift = -30
        point.hueRange = 20
        point.saturationRange = 0.4
        point.luminanceRange = 0.45
        settings.mixer.points = [point]
        let after = try Self.samples(try settings.applyNativeSixteenBitGrade(deep))
        #expect(after[0] != after[4], "40000 and 40120 stay distinct")
        #expect(after[0] != 40000 || after[1] != 6000 || after[2] != 5000, "the wrapped hue moves the color")
    }

    @Test func pointColorKeepsPartialAlphaAndIgnoresClearPixels() throws {
        let deep = try Self.filled(width: 2, height: 1) { x, _, channel in
            if x == 1 { return 0 }
            if channel == 3 { return 18000 }
            return channel == 0 ? 42000 : 5000
        }
        var settings = CameraRawSettings()
        var point = CameraRawPointColor()
        point.hue = 0
        point.saturation = 1
        point.luminance = 0.4
        point.hueShift = 40
        point.hueRange = 40
        point.saturationRange = 0.6
        point.luminanceRange = 0.6
        settings.mixer.points = [point]
        let after = try Self.samples(try settings.applyNativeSixteenBitGrade(deep))
        #expect(after[3] == 18000)
        #expect(after[0] <= 18000)
        #expect(after[4] == 0 && after[7] == 0)
    }

    @Test func twoPointColorsApplyInOrder() throws {
        let deep = try Self.filled(width: 1, height: 1) { _, _, channel in
            channel == 3 ? 65535 : (channel == 0 ? 48000 : 5000)
        }
        var first = CameraRawPointColor()
        first.hue = 0
        first.saturation = 1
        first.luminance = 0.45
        first.hueShift = 20
        first.hueRange = 30
        first.saturationRange = 0.5
        first.luminanceRange = 0.5
        var second = first
        second.hueShift = 0
        second.luminanceShift = 40
        var one = CameraRawSettings()
        one.mixer.points = [first]
        var both = one
        both.mixer.points = [first, second]
        let single = try Self.samples(try one.applyNativeSixteenBitGrade(deep))
        let doubled = try Self.samples(try both.applyNativeSixteenBitGrade(deep))
        #expect(doubled != single)
    }

    @Test func textureAndClarityStayDistinctOnAnEdge() throws {
        let deep = try Self.filled(width: 24, height: 4) { x, _, channel in
            if channel == 3 { return 65535 }
            return x < 12 ? 8000 : 48000
        }
        var texture = CameraRawSettings()
        texture.texture = 100
        var clarity = CameraRawSettings()
        clarity.clarity = 100
        camera_raw_native_stages_reset()
        let textured = try Self.samples(try texture.applyNativeSixteenBitGrade(deep))
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        #expect(counts.textureClarity >= 1)
        let clarified = try Self.samples(try clarity.applyNativeSixteenBitGrade(deep))
        let before = try Self.samples(deep)
        #expect(textured[11 * 4] != before[11 * 4])
        #expect(textured[8 * 4] == before[8 * 4], "texture's fine radius does not reach this far")
        #expect(clarified[8 * 4] != before[8 * 4], "clarity's wider radius reaches further in")
        #expect(textured != clarified)
        var flat = CameraRawSettings()
        flat.texture = 100
        flat.clarity = 100
        let even = try Self.filled(width: 16, height: 8) { _, _, channel in channel == 3 ? 65535 : 20000 }
        let evenGraded = try Self.samples(try flat.applyNativeSixteenBitGrade(even))
        let evenOriginal = try Self.samples(even)
        #expect(evenGraded == evenOriginal)
    }

    @Test func negativeClarityNarrowsAStepAndKeepsAlpha() throws {
        let deep = try Self.filled(width: 32, height: 8) { x, _, channel in
            if channel == 3 { return x == 0 ? 0 : 20000 }
            return x < 16 ? 12000 : 42000
        }
        var settings = CameraRawSettings()
        settings.clarity = -100
        let after = try Self.samples(try settings.applyNativeSixteenBitGrade(deep))
        let before = try Self.samples(deep)
        let stride = 32 * 4
        let hard = abs(Int(before[15 * 4 + stride]) - Int(before[16 * 4 + stride]))
        let soft = abs(Int(after[15 * 4 + stride]) - Int(after[16 * 4 + stride]))
        #expect(soft < hard)
        #expect(after[3] == 0)
        #expect(after[7] == 20000)
    }

    @Test func sameSizePreviewAndCommitAgreeForTexture() throws {
        let deep = try Self.filled(width: 24, height: 12) { x, y, channel in
            if channel == 3 { return 65535 }
            return UInt16(8000 + (x * 17 + y * 9) % 50 * 400)
        }
        var settings = CameraRawSettings()
        settings.texture = 60
        settings.clarity = -30
        let commit = try Self.samples(try settings.applyNativeSixteenBitGrade(deep, scale: 1))
        let preview = try Self.samples(try settings.applyNativeSixteenBitGrade(deep, scale: 0.25))
        #expect(commit == preview, "radii follow the picture, not the preview scale")
    }

    @Test func combinedGradeStaysNativeAndRunsEachStage() throws {
        let deep = try Self.filled(width: 16, height: 8) { x, y, channel in
            if channel == 3 { return 40000 }
            if channel == 0 { return UInt16(10000 + x * 2000) }
            return UInt16(8000 + y * 1000)
        }
        var settings = CameraRawSettings()
        settings.exposure = 0.3
        settings.contrast = 12
        settings.highlights = -15
        settings.shadows = 25
        settings.whites = 8
        settings.blacks = -8
        settings.temperature = 10
        settings.tint = -6
        settings.vibrance = 12
        settings.saturation = 8
        settings.calibration.shadowTint = 10
        settings.curve.refineSaturation = -30
        settings.curve.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.55), CurvePoint(x: 1, y: 1)]
        var point = CameraRawPointColor()
        point.hue = 10
        point.saturation = 0.6
        point.luminance = 0.4
        point.hueShift = 15
        point.saturationShift = 10
        point.hueRange = 40
        point.saturationRange = 0.5
        point.luminanceRange = 0.5
        settings.mixer.points = [point]
        settings.mixer.hue[0] = 10
        settings.grading.midtones.hue = 200
        settings.grading.midtones.saturation = 20
        settings.grading.blending = 40
        settings.grading.balance = 15
        settings.texture = 25
        settings.clarity = 15
        settings.detail.sharpenAmount = 30
        settings.detail.noiseLuminance = 20
        settings.detail.noiseColor = 20
        let plan = CameraRawGradePlan.make(settings: settings)
        #expect(plan.route == .native16)
        #expect(plan.legacyReason == nil)
        camera_raw_native_stages_reset()
        let graded = try settings.applyNativeSixteenBitGrade(deep)
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        #expect(counts.pointColor >= 1)
        #expect(counts.textureClarity >= 1)
        #expect(counts.detail >= 1)
        #expect(counts.sharpen >= 1)
        #expect(counts.noiseLuminance >= 1)
        #expect(counts.noiseColor >= 1)
        let after = try Self.samples(graded)
        let original = try Self.samples(deep)
        #expect(after != original)
        #expect(after[3] == 40000)
        #expect(after[0] <= 40000)
    }

    @Test func combinedNativeEffectsGradeRunsAllStages() throws {
        let context = try DeepLayer.context(width: 64, height: 48)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<48 {
            for x in 0..<64 {
                let o = y * stride + x * 4
                let level = UInt16(12000 + x * 200 + y * 150)
                data[o] = level; data[o + 1] = level; data[o + 2] = level; data[o + 3] = 65535
            }
        }
        data[0] = 60000; data[1] = 60000; data[2] = 62000; data[3] = 65535
        let deep = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.exposure = 0.15
        settings.texture = 20
        settings.clarity = 12
        settings.dehaze = 15
        settings.glow = 25
        settings.vignetteAmount = -30
        settings.grainAmount = 35
        settings.detail.sharpenAmount = 25
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        var trace = CameraRawRenderTrace(id: 1, purpose: .direct)
        camera_raw_native_stages_reset()
        let graded = try settings.applyNativeSixteenBitGrade(deep, seed: 0xBEEF, trace: trace)
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        #expect(counts.glow >= 1)
        #expect(counts.vignette >= 1)
        #expect(counts.grain >= 1)
        #expect(counts.dehaze >= 1)
        #expect(counts.textureClarity >= 1)
        #expect(counts.sharpen >= 1)
        var noGlow = settings; noGlow.glow = 0
        let a = try CameraRawRenderTrace.checksum(graded)
        let b = try #require(CameraRawRenderTrace.checksum(try noGlow.applyNativeSixteenBitGrade(deep, seed: 0xBEEF)))
        #expect(a != b)
    }

    @Test func legacyReasonsNameTheBlockingControl() {
        func reason(_ body: (inout CameraRawSettings) -> Void) -> String? {
            var settings = CameraRawSettings()
            settings.exposure = 0.2
            body(&settings)
            return CameraRawGradePlan.make(settings: settings, hasSelection: false).legacyReason
        }
        #expect(reason { $0.glow = 10 } == nil)
        #expect(reason { $0.vignetteAmount = -10 } == nil)
        #expect(reason { $0.grainAmount = 10 } == nil)
        #expect(reason { $0.optics.lensBlur.amount = 50 } == nil)
        #expect(reason { $0.optics.vignetteAmount = 10 } == nil)
        #expect(reason { $0.geometry.rotate = 2 } == nil)
        #expect(CameraRawGradePlan.make(settings: CameraRawSettings(), hasSelection: true).route == .native16)
        #expect(CameraRawGradePlan.make(settings: CameraRawSettings(), sharpenMask: true).legacyReason == "sharpen mask")
        let hdrIdentity = CameraRawGradePlan.make(settings: CameraRawSettings(), sourceIsHDR: true)
        #expect(hdrIdentity.route == .nativeHDR)
        #expect(hdrIdentity.legacyReason == nil)
        var hdrContrast = CameraRawSettings()
        hdrContrast.contrast = 5
        #expect(CameraRawGradePlan.make(settings: hdrContrast, sourceIsHDR: true).legacyReason == nil)
        var mask = CameraRawSettings()
        mask.localMasks = [CameraRawLocalMask()]
        // An empty mask does not apply. A mask that changes pixels does.
        #expect(CameraRawGradePlan.make(settings: mask).route == .native16)
        var active = CameraRawLocalMask()
        active.adjustments.exposure = 0.4
        mask.localMasks = [active]
        #expect(CameraRawGradePlan.make(settings: mask).route == .native16)
    }

    @Test func eightBitTextureStillUsesTheEightBitImage() throws {
        let context = try #require(CGContext(
            data: nil, width: 32, height: 8, bitsPerComponent: 8, bytesPerRow: 128,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<8 {
            for x in 0..<32 {
                let value: UInt8 = x < 16 ? 40 : 200
                let p = pixels + (y * 32 + x) * 4
                p[0] = value; p[1] = value; p[2] = value; p[3] = 255
            }
        }
        let image = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.texture = 100
        let graded = try settings.apply(image)
        #expect(graded.bitsPerComponent == 8)
    }

    /// Full-resolution Ricoh Detail cases. Skipped unless both the fixture path and
    /// COMPOSITOR_RAW_DETAIL_EXPERIMENT=1 are set, so a crop comparison does not repeat the 6000×4000 passes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"] != nil
                   && ProcessInfo.processInfo.environment["COMPOSITOR_RAW_DETAIL_EXPERIMENT"] == "1",
                   "COMPOSITOR_RAW_DETAIL_EXPERIMENT is not set"))
    func ricohDetailRouteExperiment() throws {
        let path = try #require(ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"])
        let url = URL(fileURLWithPath: path)
        let developed = try RawImporter.develop(url, settings: RawImporter.asShot(url) ?? RawDevelopSettings(), sixteenBit: true)
        let source = try DeepLayer.image(developed)
        #expect(source.width == 6000 && source.height == 4000)
        #expect(source.bitsPerComponent == 16)
        #expect(!DeepLayer.isHDR(source))
        let inputSum = try Self.checksum(source)
        var lines = ["source \(source.width)x\(source.height) bits \(source.bitsPerComponent) checksum \(inputSum)"]
        func grade(_ name: String, _ settings: CameraRawSettings) throws {
            let plan = CameraRawGradePlan.make(settings: settings)
            camera_raw_native_stages_reset()
            let output = try settings.applyNativeSixteenBitGrade(source)
            var counts = CameraRawNativeStageCounts()
            camera_raw_native_stages_read(&counts)
            let diff = try Self.difference(source, output)
            let sum = try Self.checksum(output)
            lines.append("\(name) route \(plan.route.rawValue) reason \(plan.legacyReason ?? "-") checksum \(sum) changed \(diff.changed) max \(diff.max) detail \(counts.detail) sharpen \(counts.sharpen) luma \(counts.noiseLuminance) color \(counts.noiseColor)")
            #expect(plan.route == .native16)
            #expect(output.bitsPerComponent == 16)
            #expect(!DeepLayer.isHDR(output))
        }
        var tone = CameraRawSettings()
        tone.exposure = 0.35
        tone.contrast = 18
        tone.highlights = -25
        tone.shadows = 35
        tone.whites = 12
        tone.blacks = -12
        tone.temperature = 14
        tone.vibrance = 18
        try grade("A-neutral", CameraRawSettings())
        try grade("B-tone", tone)
        var sharpen = tone
        sharpen.detail.sharpenAmount = 45
        sharpen.detail.sharpenRadius = 12
        sharpen.detail.sharpenDetail = 25
        sharpen.detail.sharpenMasking = 20
        try grade("C-sharpen", sharpen)
        var luma = tone
        luma.detail.noiseLuminance = 30
        luma.detail.noiseLuminanceDetail = 50
        try grade("D-luminance", luma)
        var chroma = tone
        chroma.detail.noiseColor = 30
        chroma.detail.noiseColorDetail = 50
        try grade("E-color", chroma)
        var combined = tone
        combined.detail = sharpen.detail
        combined.detail.noiseLuminance = 30
        combined.detail.noiseColor = 30
        try grade("F-detail", combined)
        let text = lines.joined(separator: "\n") + "\n"
        print(text)
        // The test host is sandboxed and cannot create the work/ acceptance folder. The log line above is the record.
        try? text.write(to: URL(fileURLWithPath: "/tmp/m1211-detail-experiment.txt"), atomically: true, encoding: .utf8)
        #expect(lines.count == 7)
    }

    /// Same developed Ricoh pixels, native 16-bit versus the legacy split, on a center crop.
    /// A full-frame `DeepLayer.run` of luminance NR is the commit path, not this comparison.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"] != nil,
                   "COMPOSITOR_RAW_FIXTURE_PATH is not set"))
    func ricohNativeVersusLegacyCrop() throws {
        let path = try #require(ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"])
        let developed = try RawImporter.develop(URL(fileURLWithPath: path),
                                                settings: RawImporter.asShot(URL(fileURLWithPath: path)) ?? RawDevelopSettings(),
                                                sixteenBit: true)
        let source = try DeepLayer.image(developed)
        let crop = CGRect(x: 2800, y: 1800, width: 384, height: 256)
        let tile = try DeepLayer.image(try #require(source.cropping(to: crop)))
        var m12 = CameraRawSettings()
        m12.exposure = 0.4
        m12.contrast = 15
        m12.highlights = -20
        m12.shadows = 40
        m12.whites = 10
        m12.blacks = -10
        m12.temperature = 12
        m12.vibrance = 15
        m12.detail.sharpenAmount = 40
        m12.detail.noiseLuminance = 25
        try Self.comparePipelines("m12.10-settings", tile, m12)
        var detail = m12
        detail.detail.noiseColor = 25
        detail.texture = 20
        detail.clarity = -15
        detail.curve.refineSaturation = -20
        var point = CameraRawPointColor()
        point.hue = 30
        point.saturation = 0.4
        point.luminance = 0.35
        point.hueShift = 12
        point.saturationShift = 10
        point.hueRange = 50
        point.saturationRange = 0.6
        point.luminanceRange = 0.6
        detail.mixer.points = [point]
        try Self.comparePipelines("combined-supported", tile, detail)
    }

    private static func comparePipelines(_ name: String, _ source: CGImage, _ settings: CameraRawSettings) throws {
        let plan = CameraRawGradePlan.make(settings: settings)
        camera_raw_native_stages_reset()
        let native = try settings.applyNativeSixteenBitGrade(source)
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        let legacy = try DeepLayer.run(source, mixesChannels: true) { half in
            try settings.apply(half)
        }
        let eight = try settings.apply(try DeepLayer.dithered(source))
        let nativeSum = try checksum(native)
        let legacySum = try checksum(legacy)
        let sourceSum = try checksum(source)
        let gap = try difference(native, legacy)
        let kernel = try difference(native, try DeepLayer.image(eight))
        print("\(name) plan \(plan.route.rawValue) source \(sourceSum) native \(nativeSum) legacy \(legacySum) commitPixelsDiffer \(gap.changed) commitMax \(gap.max) kernelPixelsDiffer \(kernel.changed) kernelMax \(kernel.max) detail \(counts.detail) sharpen \(counts.sharpen) luma \(counts.noiseLuminance) color \(counts.noiseColor) texture \(counts.textureClarity) points \(counts.pointColor)")
        #expect(plan.route == .native16)
        #expect(native.bitsPerComponent == 16)
        #expect(legacy.bitsPerComponent == 16)
        #expect(counts.detail >= 1)
    }

    private static func checksum(_ image: CGImage) throws -> UInt64 {
        let samples = try Self.samples(image)
        var hash: UInt64 = 1469598103934665603
        for value in samples {
            hash ^= UInt64(value & 0xff)
            hash &*= 1099511628211
            hash ^= UInt64(value >> 8)
            hash &*= 1099511628211
        }
        return hash
    }

    private static func difference(_ before: CGImage, _ after: CGImage) throws -> (changed: Int, max: Int) {
        let a = try Self.samples(before)
        let b = try Self.samples(after)
        var changed = 0
        var maxDelta = 0
        let pixels = min(a.count, b.count) / 4
        for index in 0..<pixels {
            let base = index * 4
            var moved = false
            for channel in 0..<4 {
                let delta = abs(Int(a[base + channel]) - Int(b[base + channel]))
                if delta > maxDelta { maxDelta = delta }
                if delta != 0 { moved = true }
            }
            if moved { changed += 1 }
        }
        return (changed, maxDelta)
    }

    private static func filled(width: Int, height: Int, _ pixel: (Int, Int, Int) -> UInt16) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                for channel in 0..<4 {
                    pixels[(y * stride) + x * 4 + channel] = pixel(x, y, channel)
                }
            }
        }
        return try #require(context.makeImage())
    }

    private static func samples(_ image: CGImage) throws -> [UInt16] {
        let context = try DeepLayer.canonical(image)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let count = context.height * context.bytesPerRow / MemoryLayout<UInt16>.size
        return Array(UnsafeBufferPointer(start: pixels, count: count))
    }
}
