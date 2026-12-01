import AppKit
import Darwin
import Testing
@testable import Compositor

struct CameraRawNativePerformanceTests {
    /// Run with TEST_RUNNER_CAMERA_RAW_BENCHMARK=1. Ordinary runs return immediately.
    /// Times are the native grade only: no checksum and no PNG encode.
    @Test func nativeGradeStageTimes() throws {
        guard ProcessInfo.processInfo.environment["CAMERA_RAW_BENCHMARK"] == "1" else { return }
        let sizes = [(1024, 680, 1.0), (3000, 2000, 1.0), (6000, 4000, 1.0)]
        for (width, height, scale) in sizes {
            let source = try Self.ramp(width: width, height: height)
            let statsCold = try Self.timeStatistics(source)
            var statsWarm: [Double] = []
            for _ in 0..<(width >= 6000 ? 2 : 3) { statsWarm.append(try Self.timeStatistics(source)) }
            print(String(format: "[SUMMARY] %dx%d scale %.3f statistics cold %.3f warm %.3f rss %d",
                         width, height, scale, statsCold, statsWarm.sorted()[statsWarm.count / 2], Self.residentMB()))
            let matched = try Self.eightBitLevels(source)
            let eight = matched.eight
            for (name, settings) in Self.cases {
                let cold = try Self.time(source, settings: settings, scale: scale)
                var warm: [Double] = []
                let repeats = width >= 6000 ? 2 : 3
                for _ in 0..<repeats {
                    warm.append(try Self.time(source, settings: settings, scale: scale))
                }
                let median = warm.sorted()[warm.count / 2]
                let spread = (warm.max() ?? median) - (warm.min() ?? median)
                print(String(format: "[SUMMARY] %dx%d scale %.3f %@ cold %.3f warm %.3f spread %.3f rss %d",
                             width, height, scale, name, cold, median, spread, Self.residentMB()))
                let legacyCold = try Self.timeLegacy(eight, settings: settings)
                var legacyWarm: [Double] = []
                for _ in 0..<repeats { legacyWarm.append(try Self.timeLegacy(eight, settings: settings)) }
                let legacyMedian = legacyWarm.sorted()[legacyWarm.count / 2]
                print(String(format: "[SUMMARY] %dx%d legacy8 %@ cold %.3f warm %.3f rss %d",
                             width, height, name, legacyCold, legacyMedian, Self.residentMB()))
                if name == "combined" {
                    let reconstruct = try Self.timeReconstruction(source, settings: settings, limit: width >= 6000 ? 90 : 180)
                    print(String(format: "[SUMMARY] %dx%d legacy16 %@ rss %d",
                                 width, height, reconstruct, Self.residentMB()))
                }
                if width == 1024, name == "exposure" || name == "combined" || name == "shadows" {
                    let matchedCold = try Self.time(matched.sixteen, settings: settings, scale: scale)
                    print(String(format: "[SUMMARY] %dx%d matched16 %@ %.3f rss %d",
                                 width, height, name, matchedCold, Self.residentMB()))
                }
            }
            let displayStart = CFAbsoluteTimeGetCurrent()
            _ = try DeepLayer.dithered(source)
            print(String(format: "[SUMMARY] %dx%d display %.3f rss %d",
                         width, height, CFAbsoluteTimeGetCurrent() - displayStart, Self.residentMB()))
            if width == 1024 {
                var reproduced = CameraRawSettings()
                reproduced.exposure = 0.4
                reproduced.contrast = 20
                reproduced.shadows = 30
                reproduced.temperature = 10
                let cold = try Self.time(source, settings: reproduced, scale: 1)
                var warm: [Double] = []
                for _ in 0..<3 { warm.append(try Self.time(source, settings: reproduced, scale: 1)) }
                print(String(format: "[SUMMARY] %dx%d scale 1.000 m12.9 cold %.3f warm %.3f rss %d",
                             width, height, cold, warm.sorted()[1], Self.residentMB()))
            }
        }
        let previewFull = try Self.ramp(width: 3000, height: 2000)
        var previewCombined = CameraRawSettings()
        previewCombined.exposure = 0.4; previewCombined.contrast = 20; previewCombined.shadows = 30
        previewCombined.texture = 20; previewCombined.clarity = 15; previewCombined.dehaze = 20
        previewCombined.glow = 25; previewCombined.vignetteAmount = -20; previewCombined.grainAmount = 30
        previewCombined.detail.sharpenAmount = 25
        for factor in [0.25, 0.5, 1.0] {
            let width = max(1, Int(3000 * factor))
            let height = max(1, Int(2000 * factor))
            let source: CGImage
            if factor < 1 {
                source = try #require(try DeepLayer.scaled(previewFull, width: width, height: height))
            } else {
                source = previewFull
            }
            var warm: [Double] = []
            for _ in 0..<3 { warm.append(try Self.time(source, settings: previewCombined, scale: factor)) }
            let median = warm.sorted()[warm.count / 2]
            print(String(format: "[SUMMARY] adaptive-preview %dx%d scale %.2f combined warm %.3f rss %d",
                         width, height, factor, median, Self.residentMB()))
        }
        #expect(Self.residentMB() > 0)
    }

    /// HDR grade only. Ordinary runs return immediately. Output is a materialized half-float image, so the
    /// timer includes completed CPU work rather than a submitted GPU command.
    @Test func nativeHDRGradeStageTimes() throws {
        guard ProcessInfo.processInfo.environment["CAMERA_RAW_BENCHMARK"] == "1" else { return }
        let sizes = [(3000, 2000), (6000, 4000)]
        for (width, height) in sizes {
            let source = try Self.hdrRamp(width: width, height: height)
            let repeats = width >= 6000 ? 1 : 2
            for (name, settings) in Self.hdrCases {
                let cold = try Self.timeHDR(source, settings: settings)
                var warm: [Double] = []
                for _ in 0..<repeats { warm.append(try Self.timeHDR(source, settings: settings)) }
                let median = warm.sorted()[warm.count / 2]
                let spread = (warm.max() ?? median) - (warm.min() ?? median)
                let foot = Self.footprintMB()
                print(String(format: "[SUMMARY] hdr %dx%d %@ cold %.3f warm %.3f spread %.3f rss %d phys %d",
                             width, height, name, cold, median, spread, foot.rss, foot.phys))
            }
        }
        #expect(Self.residentMB() > 0)
    }

    private static var cases: [(String, CameraRawSettings)] {
        var exposure = CameraRawSettings(); exposure.exposure = 0.4
        var folded = CameraRawSettings(); folded.contrast = 20; folded.temperature = 10; folded.vibrance = 15
        var shadows = CameraRawSettings(); shadows.shadows = 30
        var calibration = CameraRawSettings(); calibration.calibration.shadowTint = 20
        var sharpen = CameraRawSettings(); sharpen.detail.sharpenAmount = 40
        var luma = CameraRawSettings(); luma.detail.noiseLuminance = 25
        var chroma = CameraRawSettings(); chroma.detail.noiseColor = 25
        var point = CameraRawSettings()
        var picked = CameraRawPointColor()
        picked.hue = 20; picked.saturation = 0.5; picked.luminance = 0.4
        picked.hueShift = 15; picked.hueRange = 40; picked.saturationRange = 0.5; picked.luminanceRange = 0.5
        point.mixer.points = [picked]
        point.curve.refineSaturation = -20
        var texture = CameraRawSettings(); texture.texture = 30
        var clarity = CameraRawSettings(); clarity.clarity = 30
        var dehaze = CameraRawSettings(); dehaze.dehaze = 30
        var glow = CameraRawSettings(); glow.glow = 40; glow.glowSpread = 20
        var vignette = CameraRawSettings(); vignette.vignetteAmount = -50
        var grain = CameraRawSettings(); grain.grainAmount = 45; grain.grainSize = 40
        var lensBlur = CameraRawSettings()
        lensBlur.optics.lensBlur.amount = 60
        lensBlur.optics.lensBlur.focusRange = 30
        var combined = CameraRawSettings()
        combined.exposure = 0.4; combined.contrast = 20; combined.shadows = 30; combined.temperature = 10
        combined.vibrance = 12; combined.curve.refineSaturation = 15
        combined.texture = 20; combined.clarity = 15
        combined.dehaze = 20
        combined.glow = 25; combined.vignetteAmount = -20; combined.grainAmount = 30
        combined.detail.sharpenAmount = 25; combined.detail.noiseLuminance = 15; combined.detail.noiseColor = 15
        combined.mixer.points = [picked]
        return [("identity", CameraRawSettings()), ("exposure", exposure), ("folded", folded),
                ("shadows", shadows), ("calibration", calibration), ("sharpen", sharpen),
                ("luminanceNR", luma), ("colorNR", chroma), ("pointColor", point),
                ("texture", texture), ("clarity", clarity), ("dehaze", dehaze),
                ("glow", glow), ("vignette", vignette), ("grain", grain), ("lensBlur", lensBlur), ("combined", combined)]
    }

    private static func ramp(width: Int, height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt16((x * 17 + y * 13) % 65536)
                let index = (y * width + x) * 4
                pixels[index] = value
                pixels[index + 1] = value / 2
                pixels[index + 2] = 65535 - value
                pixels[index + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private static func timeStatistics(_ source: CGImage) throws -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        _ = try ImageAdjustmentPixels.runSixteen(source) { pixels, width, height, stride in
            _ = CameraRawTables.brightness(pixels, width: width, height: height, stride: stride)
        }
        return CFAbsoluteTimeGetCurrent() - start
    }

    /// 16-bit codes snapped to exact 8-bit levels (`level * 257`), plus the 8-bit image of those colors.
    private static func eightBitLevels(_ source: CGImage) throws -> (sixteen: CGImage, eight: CGImage) {
        let context = try DeepLayer.canonical(source)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let count = context.height * context.bytesPerRow / MemoryLayout<UInt16>.size
        for index in 0..<count {
            let level = Int((Double(pixels[index]) / 65535 * 255).rounded())
            pixels[index] = UInt16(min(255, max(0, level)) * 257)
        }
        let eightContext = try BrushRaster.context(width: source.width, height: source.height, mask: false)
        let bytes = try #require(eightContext.data).assumingMemoryBound(to: UInt8.self)
        let eightStride = eightContext.bytesPerRow
        let sixteenStride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<source.height {
            for x in 0..<source.width {
                let sourceIndex = y * sixteenStride + x * 4
                let destIndex = y * eightStride + x * 4
                for channel in 0..<4 {
                    bytes[destIndex + channel] = UInt8(pixels[sourceIndex + channel] / 257)
                }
            }
        }
        let sixteen = try #require(context.makeImage())
        return (sixteen, try #require(eightContext.makeImage()))
    }

    private static func timeLegacy(_ source: CGImage, settings: CameraRawSettings) throws -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        _ = try settings.apply(source)
        return CFAbsoluteTimeGetCurrent() - start
    }

    /// Full `DeepLayer.run` reconstruction. A size that exceeds `limit` seconds is reported instead of another pass.
    private static func timeReconstruction(_ source: CGImage, settings: CameraRawSettings, limit: Double) throws -> String {
        let start = CFAbsoluteTimeGetCurrent()
        do {
            _ = try DeepLayer.run(source, mixesChannels: true) { half in
                if CFAbsoluteTimeGetCurrent() - start > limit { throw ExportError.tooLarge }
                return try settings.apply(half)
            }
            return String(format: "cold %.3f", CFAbsoluteTimeGetCurrent() - start)
        } catch {
            return String(format: "stopped after %.3f s limit %.0f", CFAbsoluteTimeGetCurrent() - start, limit)
        }
    }

    private static func time(_ source: CGImage, settings: CameraRawSettings, scale: Double) throws -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        _ = try settings.applyNativeSixteenBitGrade(source, scale: scale)
        return CFAbsoluteTimeGetCurrent() - start
    }

    private static var hdrCases: [(String, CameraRawSettings)] {
        var exposure = CameraRawSettings(); exposure.exposure = 0.4
        var shadows = CameraRawSettings(); shadows.shadows = 30
        var texture = CameraRawSettings(); texture.texture = 30
        var clarity = CameraRawSettings(); clarity.clarity = 30
        var dehaze = CameraRawSettings(); dehaze.dehaze = 30
        var glow = CameraRawSettings(); glow.glow = 40
        var vignette = CameraRawSettings(); vignette.vignetteAmount = -30
        var grain = CameraRawSettings(); grain.grainAmount = 40
        var luma = CameraRawSettings(); luma.detail.noiseLuminance = 25
        var lensBlur = CameraRawSettings(); lensBlur.optics.lensBlur.amount = 40
        var distort = CameraRawSettings(); distort.optics.distortion = 15
        var combined = CameraRawSettings()
        combined.exposure = 0.4; combined.contrast = 20; combined.shadows = 30
        combined.texture = 20; combined.clarity = 15; combined.dehaze = 20
        combined.glow = 25; combined.vignetteAmount = -20; combined.grainAmount = 30
        combined.detail.sharpenAmount = 25; combined.detail.noiseLuminance = 15
        return [("exposure", exposure), ("shadows", shadows), ("texture", texture), ("clarity", clarity),
                ("dehaze", dehaze), ("glow", glow), ("vignette", vignette), ("grain", grain),
                ("luminanceNR", luma), ("lensBlur", lensBlur), ("distortion", distort), ("combined", combined)]
    }

    private static func hdrRamp(width: Int, height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height, hdr: true)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            let row = pixels + y * stride
            for x in 0..<width {
                let encoded = Float(x) / Float(max(width - 1, 1)) * 2
                let pixel = row + x * 4
                pixel[0] = deep_float_half(encoded)
                pixel[1] = deep_float_half(encoded * 0.8)
                pixel[2] = deep_float_half(encoded * 0.4)
                pixel[3] = deep_float_half(1)
            }
        }
        return try #require(context.makeImage())
    }

    private static func timeHDR(_ source: CGImage, settings: CameraRawSettings) throws -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        let graded = try settings.applyNativeHDRGrade(source)
        _ = graded.width
        return CFAbsoluteTimeGetCurrent() - start
    }

    private static func footprintMB() -> (rss: Int, phys: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (residentMB(), 0) }
        return (Int(info.resident_size / (1024 * 1024)), Int(info.phys_footprint / (1024 * 1024)))
    }

    private static func residentMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int(info.resident_size / (1024 * 1024))
    }
}
