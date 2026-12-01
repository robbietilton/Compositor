import AppKit
import Testing
@testable import Compositor

struct CameraRawGrainTests {
    private func flatImage(width: Int, height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                data[o] = 28000; data[o + 1] = 28000; data[o + 2] = 28000; data[o + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private func checksum(_ image: CGImage) -> UInt64? {
        CameraRawRenderTrace.checksum(image)
    }

    @Test func repeatedRendersMatchWithSameSeed() throws {
        let source = try flatImage(width: 32, height: 32)
        var settings = CameraRawSettings()
        settings.grainAmount = 40
        settings.grainSize = 50
        let seed: UInt32 = 0xA5A5_1234
        let first = try settings.applyNativeSixteenBitGrade(source, seed: seed)
        let second = try settings.applyNativeSixteenBitGrade(source, seed: seed)
        #expect(checksum(first) == checksum(second))
    }

    @Test func differentSeedsDiffer() throws {
        let source = try flatImage(width: 16, height: 16)
        var settings = CameraRawSettings()
        settings.grainAmount = 50
        let a = try settings.applyNativeSixteenBitGrade(source, seed: 1)
        let b = try settings.applyNativeSixteenBitGrade(source, seed: 2)
        #expect(checksum(a) != checksum(b))
    }

    @Test func monochromeChannelsMoveTogether() throws {
        let source = try flatImage(width: 8, height: 8)
        var settings = CameraRawSettings()
        settings.grainAmount = 60
        let graded = try settings.applyNativeSixteenBitGrade(source, seed: 99)
        let context = try DeepLayer.canonical(graded)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let o = 0
        let dr = Int(data[o]) - 28000
        let dg = Int(data[o + 1]) - 28000
        let db = Int(data[o + 2]) - 28000
        #expect(abs(dr - dg) <= 1 && abs(dg - db) <= 1)
    }

    @Test func alphaPreserved() throws {
        let context = try DeepLayer.context(width: 2, height: 1)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        data[0] = 20000; data[1] = 20000; data[2] = 20000; data[3] = 40000
        let source = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.grainAmount = 35
        let graded = try settings.applyNativeSixteenBitGrade(source, seed: 7)
        let out = try DeepLayer.canonical(graded)
        let pixels = try #require(out.data).assumingMemoryBound(to: UInt16.self)
        #expect(pixels[3] == 40000)
    }

    @Test func roughnessAndSizeProduceDifferentPatterns() throws {
        let source = try flatImage(width: 24, height: 24)
        var coarse = CameraRawSettings()
        coarse.grainAmount = 45
        coarse.grainSize = 80
        coarse.grainRoughness = 20
        var fine = CameraRawSettings()
        fine.grainAmount = 45
        fine.grainSize = 20
        fine.grainRoughness = 90
        let seed: UInt32 = 42
        let a = try coarse.applyNativeSixteenBitGrade(source, seed: seed)
        let b = try fine.applyNativeSixteenBitGrade(source, seed: seed)
        #expect(checksum(a) != checksum(b))
    }
}