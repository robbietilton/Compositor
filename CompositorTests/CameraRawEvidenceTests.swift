import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Incremental Detail against a shared tone grade, and 33³ Refine Saturation against the direct formula.
struct CameraRawEvidenceTests {
    @Test func eachDetailStageMovesTheToneResult() throws {
        let source = try Self.picture()
        var tone = CameraRawSettings()
        tone.exposure = 0.3
        tone.contrast = 12
        tone.temperature = 6
        let base = try tone.applyNativeSixteenBitGrade(source)
        let baseSamples = try Self.samples(base)
        let variants: [(String, CameraRawSettings)] = [
            ("sharpen", { var s = tone; s.detail.sharpenAmount = 40; return s }()),
            ("luminance", { var s = tone; s.detail.noiseLuminance = 25; return s }()),
            ("color", { var s = tone; s.detail.noiseColor = 25; return s }()),
        ]
        for (name, settings) in variants {
            let trace = CameraRawRenderTrace(id: 1, purpose: .direct)
            let graded = try settings.applyNativeSixteenBitGrade(source, trace: trace)
            let samples = try Self.samples(graded)
            var changed = 0, maxError = 0, total = 0
            for index in 0..<min(baseSamples.count, samples.count) {
                let delta = abs(Int(samples[index]) - Int(baseSamples[index]))
                if delta > 0 { changed += 1 }
                maxError = max(maxError, delta)
                total += delta
            }
            let mean = Double(total) / Double(max(samples.count, 1))
            print("[DETAIL] \(name) changed \(changed) mean \(String(format: "%.3f", mean)) max \(maxError) stages detail \(trace.stages.detail) sharpen \(trace.stages.sharpen) luma \(trace.stages.noiseLuminance) color \(trace.stages.noiseColor)")
            #expect(changed > 0)
            #expect(trace.stages.detail >= 1)
        }
    }

    @Test func refineSaturationTableMatchesTheDirectFormula() throws {
        let samples: [(String, Double, Double, Double)] = [
            ("neutral", 0.42, 0.40, 0.41),
            ("saturated", 0.9, 0.1, 0.05),
            ("curved", 0.25, 0.55, 0.8),
            ("bright", 0.82, 0.7, 0.6),
            ("dark", 0.08, 0.05, 0.12),
        ]
        for amount in [40.0, -40.0] {
            var curve = CameraRawCurveSettings()
            curve.rgb = CameraRawCurveSettings.mediumContrast
            curve.refineSaturation = amount
            var settings = CameraRawSettings()
            settings.curve = curve
            let tone = curve.toneTable()
            let red = curve.channelTable(curve.red)
            let green = curve.channelTable(curve.green)
            let blue = curve.channelTable(curve.blue)
            var table = try #require(CameraRawTables.identity())
            camera_raw_table_curves(&table, Int32(CameraRawTables.grid), tone, red, green, blue, amount / 100)
            var worst = 0.0
            var total = 0.0
            var count = 0
            for sample in samples {
                let direct = Self.formula(sample.1, sample.2, sample.3, tone: tone, red: red, green: green, blue: blue, refine: amount / 100)
                let interpolated = Self.interpolate(table, red: sample.1, green: sample.2, blue: sample.3)
                for channel in 0..<3 {
                    let error = abs(direct[channel] - interpolated[channel])
                    worst = max(worst, error)
                    total += error
                    count += 1
                }
            }
            print("[REFINE] amount \(amount) worst \(worst) mean \(total / Double(count))")
            #expect(worst < 0.02)
        }
    }

    private static func picture() throws -> CGImage {
        let context = try DeepLayer.context(width: 48, height: 32)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<32 {
            for x in 0..<48 {
                let i = y * stride + x * 4
                let n = UInt16((x * 1300 + y * 900) % 60000 + 2000)
                pixels[i] = x % 7 == 0 ? 52000 : n
                pixels[i + 1] = x % 7 == 0 ? 8000 : UInt16(1000 + y * 1500)
                pixels[i + 2] = x % 7 == 0 ? 4000 : UInt16(40000 - x * 400)
                pixels[i + 3] = 65535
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

    private static func lut(_ table: [Float], _ value: Double) -> Double {
        let scaled = min(1, max(0, value)) * 255
        let lo = Int(scaled)
        let hi = min(255, lo + 1)
        let t = scaled - Double(lo)
        return Double(table[lo]) + (Double(table[hi]) - Double(table[lo])) * t
    }

    private static func rec709(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }

    private static func formula(_ r: Double, _ g: Double, _ b: Double, tone: [Float], red: [Float], green: [Float], blue: [Float], refine: Double) -> [Double] {
        var curved = [lut(tone, r), lut(tone, g), lut(tone, b)]
        if refine < 0 {
            var lifted = [r, g, b]
            let target = lut(tone, rec709(r, g, b))
            let y = rec709(r, g, b)
            if abs(target - y) >= 1e-8 {
                if y < 1e-8 {
                    if target > y { lifted = [target, target, target] }
                } else {
                    let scale = target / y
                    lifted = [clamp(r * scale), clamp(g * scale), clamp(b * scale)]
                }
            }
            let k = -refine
            for channel in 0..<3 { curved[channel] += (lifted[channel] - curved[channel]) * k }
        } else if refine > 0 {
            let lum = rec709(curved[0], curved[1], curved[2])
            let factor = 1 + refine
            for channel in 0..<3 {
                curved[channel] = clamp(lum + (curved[channel] - lum) * factor)
            }
        }
        return [lut(red, curved[0]), lut(green, curved[1]), lut(blue, curved[2])]
    }

    private static func interpolate(_ table: [Float], red: Double, green: Double, blue: Double) -> [Double] {
        let grid = CameraRawTables.grid
        let last = Double(grid - 1)
        func axis(_ value: Double) -> (Int, Int, Double) {
            let scaled = min(last, max(0, value * last))
            let lo = Int(scaled)
            let hi = min(grid - 1, lo + 1)
            return (lo, hi, scaled - Double(lo))
        }
        let (r0, r1, rt) = axis(red)
        let (g0, g1, gt) = axis(green)
        let (b0, b1, bt) = axis(blue)
        func at(_ r: Int, _ g: Int, _ b: Int) -> [Double] {
            let index = ((r * grid + g) * grid + b) * 3
            return [Double(table[index]), Double(table[index + 1]), Double(table[index + 2])]
        }
        var mixed = [0.0, 0.0, 0.0]
        for channel in 0..<3 {
            let c000 = at(r0, g0, b0)[channel], c100 = at(r1, g0, b0)[channel]
            let c010 = at(r0, g1, b0)[channel], c110 = at(r1, g1, b0)[channel]
            let c001 = at(r0, g0, b1)[channel], c101 = at(r1, g0, b1)[channel]
            let c011 = at(r0, g1, b1)[channel], c111 = at(r1, g1, b1)[channel]
            let c00 = c000 + (c100 - c000) * rt
            let c10 = c010 + (c110 - c010) * rt
            let c01 = c001 + (c101 - c001) * rt
            let c11 = c011 + (c111 - c011) * rt
            let c0 = c00 + (c10 - c00) * gt
            let c1 = c01 + (c11 - c01) * gt
            mixed[channel] = c0 + (c1 - c0) * bt
        }
        return mixed
    }
}
