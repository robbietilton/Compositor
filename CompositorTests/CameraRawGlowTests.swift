import AppKit
import Testing
@testable import Compositor

struct CameraRawGlowTests {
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

    private func grade(_ image: CGImage, glow: Double, style: CameraRawGlowStyle = .diffusion, scale: CGFloat = 1) throws -> [UInt16] {
        var settings = CameraRawSettings()
        settings.glow = glow
        settings.glowStyle = style
        return try samples(try settings.applyNativeSixteenBitGrade(image, scale: scale))
    }

    @Test func zeroGlowIsIdentity() throws {
        let pixel = (UInt16(20000), UInt16(20000), UInt16(20000), UInt16(65535))
        let source = try image(Array(repeating: pixel, count: 16), width: 4)
        let before = try samples(source)
        let after = try grade(source, glow: 0)
        #expect(after == before)
    }

    @Test func brightHighlightSpreadsAdditiveLight() throws {
        var pixels = Array(repeating: (UInt16(8000), UInt16(8000), UInt16(8000), UInt16(65535)), count: 64)
        pixels[0] = (60000, 60000, 60000, 65535)
        let source = try image(pixels, width: 8)
        let graded = try grade(source, glow: 40)
        #expect(graded[4] > 8000)
        #expect(graded[3] == 65535)
    }

    @Test func transparentPixelUnchangedDespiteNeighboringGlow() throws {
        var pixels = Array(repeating: (UInt16(60000), UInt16(60000), UInt16(60000), UInt16(65535)), count: 16)
        pixels[5] = (1000, 2000, 3000, 0)
        let source = try image(pixels, width: 4)
        let graded = try grade(source, glow: 50)
        #expect(graded[5 * 4 + 3] == 0)
        #expect(graded[5 * 4] == 1000)
    }

    @Test func previewScaleAffectsNeighborInfluence() throws {
        var pixels = Array(repeating: (UInt16(5000), UInt16(5000), UInt16(5000), UInt16(65535)), count: 64)
        pixels[0] = (60000, 60000, 60000, 65535)
        let source = try image(pixels, width: 8)
        let full = try grade(source, glow: 60, scale: 1)
        let scaled = try grade(source, glow: 60, scale: 0.5)
        #expect(full[4] != scaled[4])
    }

    @Test func kernelRunsAndIncrementsStageCount() throws {
        let context = try DeepLayer.context(width: 4, height: 4)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        data[0] = 50000; data[1] = 50000; data[2] = 50000; data[3] = 65535
        let deep = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.glow = 30
        camera_raw_native_stages_reset()
        _ = try settings.applyNativeSixteenBitGrade(deep)
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        #expect(counts.glow >= 1)
    }
}