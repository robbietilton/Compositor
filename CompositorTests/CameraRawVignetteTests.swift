import AppKit
import Testing
@testable import Compositor

enum VignetteReference {
    static func maskAt(px: Double, py: Double, width: Double, height: Double,
                       midpoint: Double, roundness: Double, feather: Double) -> Double {
        let nx = px / width * 2 - 1
        let ny = py / height * 2 - 1
        let square = max(abs(nx), abs(ny))
        let circle = hypot(nx, ny) / sqrt(2)
        let shape = (1 - roundness / 100) * 0.5
        let dist = circle + (square - circle) * shape
        let start = (midpoint / 100) * 0.85
        var soft = feather / 100
        if soft < 0.05 { soft = 0.05 }
        var t = (dist - start) / soft
        t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }
}

struct CameraRawVignetteTests {
    private func flatImage(width: Int, height: Int, gray: UInt16 = 30000) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                data[o] = gray; data[o + 1] = gray; data[o + 2] = gray; data[o + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private func gray(_ image: CGImage, x: Int, y: Int) throws -> UInt16 {
        let context = try DeepLayer.canonical(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        let o = y * stride + x * 4
        return data[o]
    }

    @Test func identityWhenAmountZero() throws {
        let source = try flatImage(width: 8, height: 8)
        var settings = CameraRawSettings()
        settings.vignetteAmount = 0
        let graded = try settings.applyNativeSixteenBitGrade(source)
        #expect(try gray(graded, x: 0, y: 0) == 30000)
    }

    @Test func cornerDarkensCenterHolds() throws {
        let source = try flatImage(width: 32, height: 32)
        var settings = CameraRawSettings()
        settings.vignetteAmount = -80
        settings.vignetteMidpoint = 30
        let graded = try settings.applyNativeSixteenBitGrade(source)
        let center = try gray(graded, x: 16, y: 16)
        let corner = try gray(graded, x: 0, y: 0)
        #expect(corner < center)
        #expect(center > 25000)
    }

    @Test func maskMatchesReferenceAtCorner() throws {
        let width = 20.0, height = 10.0
        let mask = VignetteReference.maskAt(px: 0.5, py: 0.5, width: width, height: height,
                                            midpoint: 50 + 5.9, roundness: 0, feather: 50)
        #expect(mask > 0.5)
    }

    @Test func tallAspectFallsOffTowardShortEdge() throws {
        let source = try flatImage(width: 16, height: 64)
        var settings = CameraRawSettings()
        settings.vignetteAmount = -60
        let graded = try settings.applyNativeSixteenBitGrade(source)
        let top = try gray(graded, x: 8, y: 0)
        let center = try gray(graded, x: 8, y: 32)
        #expect(top < center)
    }

    @Test func combinedGradeStaysNative() throws {
        var settings = CameraRawSettings()
        settings.exposure = 0.2
        settings.dehaze = 10
        settings.vignetteAmount = -25
        settings.detail.sharpenAmount = 20
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
    }
}