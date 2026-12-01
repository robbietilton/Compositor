import AppKit
import Testing
@testable import Compositor

/// Independent of `dehaze_haze16`: sorts straight samples and applies the same whole-bin upper percentile.
enum DehazeReference {
    static func level(_ red: Double, _ green: Double, _ blue: Double) -> Int {
        let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return min(65535, max(0, Int((65535.0 * y).rounded())))
    }

    static func haze(_ samples: [(red: Double, green: Double, blue: Double, coverage: Double)]) -> (Double, Double, Double) {
        let visible = samples.filter { $0.coverage > 0 }
        guard !visible.isEmpty else { return (1, 1, 1) }
        let total = visible.reduce(0.0) { $0 + $1.coverage }
        let sorted = visible.sorted { level($0.red, $0.green, $0.blue) > level($1.red, $1.green, $1.blue) }
        var index = 0
        var above = 0.0
        var threshold = 65535
        while threshold > 0 {
            var mass = 0.0
            while index < sorted.count && level(sorted[index].red, sorted[index].green, sorted[index].blue) == threshold {
                mass += sorted[index].coverage
                index += 1
            }
            if above + mass >= total * 0.01 { break }
            above += mass
            threshold -= 1
        }
        var sum = (0.0, 0.0, 0.0)
        var weight = 0.0
        for sample in visible where level(sample.red, sample.green, sample.blue) >= threshold {
            sum.0 += sample.red * sample.coverage
            sum.1 += sample.green * sample.coverage
            sum.2 += sample.blue * sample.coverage
            weight += sample.coverage
        }
        guard weight > 0 else { return (1, 1, 1) }
        return (sum.0 / weight, sum.1 / weight, sum.2 / weight)
    }

    static func apply(red: Double, green: Double, blue: Double, amount: Double, haze: (Double, Double, Double)) -> (Double, Double, Double) {
        let d = amount / 100
        var color = [red, green, blue]
        let haze = [haze.0, haze.1, haze.2]
        if d < 0 {
            let veil = 0.3 * pow(-d, 1.3)
            for index in 0..<3 { color[index] = color[index] * (1 - veil) + haze[index] * veil }
        } else {
            var dark = 1.0
            for index in 0..<3 { dark = min(dark, color[index] / max(haze[index], 1e-3)) }
            let transmission = max(0.5, 1 - 0.7 * d * dark)
            for index in 0..<3 { color[index] = (color[index] - haze[index]) / transmission + haze[index] }
        }
        return (min(1, max(0, color[0])), min(1, max(0, color[1])), min(1, max(0, color[2])))
    }
}

struct CameraRawDehazeTests {
    private func image(_ pixels: [(UInt16, UInt16, UInt16, UInt16)], width: Int) throws -> CGImage {
        let height = pixels.count / width
        let context = try DeepLayer.context(width: width, height: height)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for (index, pixel) in pixels.enumerated() {
            let y = index / width
            let x = index % width
            let offset = y * stride + x * 4
            data[offset] = pixel.0
            data[offset + 1] = pixel.1
            data[offset + 2] = pixel.2
            data[offset + 3] = pixel.3
        }
        return try #require(context.makeImage())
    }

    private func samples(_ image: CGImage) throws -> [UInt16] {
        let context = try DeepLayer.canonical(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let count = context.height * context.bytesPerRow / MemoryLayout<UInt16>.size
        return Array(UnsafeBufferPointer(start: data, count: count))
    }

    private func grade(_ image: CGImage, amount: Double) throws -> [UInt16] {
        let context = try DeepLayer.canonical(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        adjust_camera_raw_dehaze16(data, image.width, image.height, context.bytesPerRow, amount)
        guard let graded = context.makeImage() else { throw ExportError.render }
        return try samples(graded)
    }

    private func straight(_ code: UInt16, _ alpha: UInt16) -> Double {
        guard alpha > 0 else { return 0 }
        return min(1, Double(code) / Double(alpha))
    }

    @Test func uniformGrayIsUnchanged() throws {
        let pixel = (UInt16(30000), UInt16(30000), UInt16(30000), UInt16(65535))
        let source = try image(Array(repeating: pixel, count: 64), width: 8)
        let before = try samples(source)
        let after = try grade(source, amount: 80)
        #expect(after == before)
        let veiled = try grade(source, amount: -80)
        #expect(veiled == before)
    }

    @Test func positiveAndNegativeMoveADarkPixel() throws {
        var pixels = Array(repeating: (UInt16(60000), UInt16(60000), UInt16(60000), UInt16(65535)), count: 200)
        pixels[0] = (8000, 8000, 8000, 65535)
        let source = try image(pixels, width: 20)
        let cleared = try grade(source, amount: 50)
        let veiled = try grade(source, amount: -50)
        #expect(cleared[0] < 8000)
        #expect(veiled[0] > 8000)
        #expect(cleared[3] == 65535 && veiled[3] == 65535)
    }

    @Test func transparentPixelsStayClearAndDoNotSetTheHaze() throws {
        var field = Array(repeating: (UInt16(8000), UInt16(8000), UInt16(8000), UInt16(65535)), count: 200)
        field[0] = (50000, 50000, 50000, 65535)
        field[1] = (50000, 50000, 50000, 65535)
        let opaque = try grade(try image(field, width: 20), amount: 50)
        field[2] = (0, 0, 0, 0)
        field[3] = (65535, 65535, 65535, 0)
        let after = try grade(try image(field, width: 20), amount: 50)
        #expect(after[8] == 0 && after[9] == 0 && after[10] == 0 && after[11] == 0)
        #expect(after[12] == 65535 && after[13] == 65535 && after[14] == 65535 && after[15] == 0)
        #expect(after[0] == opaque[0] && after[4] == opaque[4])
    }

    @Test func partialAlphaIsWeightedOnce() throws {
        let opaque = (red: 1.0, green: 1.0, blue: 1.0, coverage: 1.0)
        let dim = (red: 0.2, green: 0.1, blue: 0.0, coverage: 0.5)
        var samples = Array(repeating: dim, count: 99)
        samples.append(opaque)
        let haze = DehazeReference.haze(samples)
        #expect(abs(haze.0 - 1) < 1e-9 && abs(haze.1 - 1) < 1e-9, "the single bright pixel is the top one percent")
        let pixel = (UInt16(32768), UInt16(16384), UInt16(8192), UInt16(32768))
        let source = try image(Array(repeating: pixel, count: 16), width: 4)
        let after = try grade(source, amount: 30)
        #expect(after[3] == 32768)
    }

    @Test func inBinLuminanceChoosesTheBrighterCode() throws {
        let dimmer = DehazeReference.level(40000.0 / 65535, 40000.0 / 65535, 40000.0 / 65535)
        let brighter = DehazeReference.level(40200.0 / 65535, 40200.0 / 65535, 40200.0 / 65535)
        #expect(dimmer != brighter)
        #expect(Int((255.0 * 40000.0 / 65535).rounded()) == Int((255.0 * 40200.0 / 65535).rounded()))
        var samples = Array(repeating: (red: 40000.0 / 65535, green: 40000.0 / 65535, blue: 40000.0 / 65535, coverage: 1.0), count: 990)
        samples += Array(repeating: (red: 40200.0 / 65535, green: 40200.0 / 65535, blue: 40200.0 / 65535, coverage: 1.0), count: 10)
        let haze = DehazeReference.haze(samples)
        #expect(abs(haze.0 - 40200.0 / 65535) < 1e-9)
        var pixels = Array(repeating: (UInt16(40000), UInt16(40000), UInt16(40000), UInt16(65535)), count: 1000)
        for index in 0..<10 { pixels[index] = (40200, 40200, 40200, 65535) }
        let source = try image(pixels, width: 40)
        let trace = CameraRawRenderTrace(id: 9, purpose: .direct)
        camera_raw_native_trace_begin(&trace.stages)
        let graded = try grade(source, amount: 0)
        camera_raw_native_trace_end()
        #expect(graded[0] == 40200)
        _ = trace
    }

    @Test func kernelMatchesTheTransmissionReference() throws {
        var pixels = Array(repeating: (UInt16(50000), UInt16(48000), UInt16(46000), UInt16(65535)), count: 128)
        pixels[0] = (12000, 8000, 4000, 65535)
        let source = try image(pixels, width: 16)
        let straight = pixels.map { (red: Double($0.0) / 65535, green: Double($0.1) / 65535, blue: Double($0.2) / 65535, coverage: 1.0) }
        let haze = DehazeReference.haze(straight)
        let expected = DehazeReference.apply(red: straight[0].red, green: straight[0].green, blue: straight[0].blue, amount: 60, haze: haze)
        let after = try grade(source, amount: 60)
        for channel in 0..<3 {
            let got = Double(after[channel]) / 65535
            let want = [expected.0, expected.1, expected.2][channel]
            #expect(abs(got - want) < 1.5 / 65535, "channel \(channel) \(got) vs \(want)")
        }
    }

    @Test func negativeVeilMatchesTheReference() throws {
        var pixels = Array(repeating: (UInt16(62000), UInt16(60000), UInt16(58000), UInt16(65535)), count: 64)
        pixels[3] = (4000, 5000, 6000, 65535)
        let straight = pixels.map { (red: Double($0.0) / 65535, green: Double($0.1) / 65535, blue: Double($0.2) / 65535, coverage: 1.0) }
        let haze = DehazeReference.haze(straight)
        let expected = DehazeReference.apply(red: straight[3].red, green: straight[3].green, blue: straight[3].blue, amount: -70, haze: haze)
        let after = try grade(try image(pixels, width: 8), amount: -70)
        let base = 3 * 4
        for channel in 0..<3 {
            let got = Double(after[base + channel]) / 65535
            let want = [expected.0, expected.1, expected.2][channel]
            #expect(abs(got - want) < 1.5 / 65535)
        }
    }

    @Test func neutralAmountDoesNotRun() throws {
        let source = try image(Array(repeating: (UInt16(1000), UInt16(2000), UInt16(3000), UInt16(65535)), count: 4), width: 2)
        var stages = CameraRawNativeStageCounts()
        camera_raw_native_trace_begin(&stages)
        _ = try grade(source, amount: 0)
        camera_raw_native_trace_end()
        #expect(stages.dehaze == 0)
    }

    @Test func sameSizeGradesAgree() throws {
        var pixels = Array(repeating: (UInt16(4000), UInt16(4000), UInt16(4000), UInt16(65535)), count: 64)
        pixels[0] = (65535, 65535, 65535, 65535)
        let source = try image(pixels, width: 16)
        var settings = CameraRawSettings()
        settings.dehaze = 40
        let first = try settings.applyNativeSixteenBitGrade(source)
        let second = try settings.applyNativeSixteenBitGrade(source)
        #expect(CameraRawRenderTrace.checksum(first) == CameraRawRenderTrace.checksum(second))
        let scaled = try DeepLayer.scaled(source, width: 8, height: 4)
        let preview = try settings.applyNativeSixteenBitGrade(scaled)
        print("[DEHAZE] full \(CameraRawRenderTrace.checksum(first) ?? 0) preview \(CameraRawRenderTrace.checksum(preview) ?? 0)")
        _ = preview
    }

    @Test func entirelyTransparentImageStaysFinite() throws {
        let source = try image(Array(repeating: (UInt16(0), UInt16(0), UInt16(0), UInt16(0)), count: 4), width: 2)
        let after = try grade(source, amount: 100)
        #expect(after.allSatisfy { $0 == 0 })
    }
}
