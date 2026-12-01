import CoreGraphics
import Testing
@testable import Compositor

@Suite(.serialized)
struct CameraRawOpticsPrecisionTests {
    private static func filled(width: Int, height: Int,
                               _ pixel: (_ x: Int, _ y: Int, _ channel: Int) -> UInt16) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let base = y * stride + x * 4
                for c in 0..<4 { data[base + c] = pixel(x, y, c) }
            }
        }
        return try #require(context.makeImage())
    }

    @Test func identityDistortionPreservesPixels() throws {
        let deep = try Self.filled(width: 16, height: 16) { x, y, c in
            if c == 3 { return 65535 }
            return UInt16(12000 + x * 200 + y * 150)
        }
        var settings = CameraRawSettings()
        settings.optics.distortion = 0
        let out = try settings.applyNativeSixteenBitGrade(deep)
        let a = try #require(CameraRawRenderTrace.checksum(deep))
        let b = try #require(CameraRawRenderTrace.checksum(out))
        #expect(a == b)
    }

    @Test func removeChromaticAberrationChangesGradient() throws {
        let deep = try Self.filled(width: 64, height: 32) { x, _, c in
            if c == 3 { return 65535 }
            if c == 0 { return UInt16(10000 + x * 800) }
            if c == 1 { return UInt16(20000 + x * 100) }
            return UInt16(55000 - x * 600)
        }
        var settings = CameraRawSettings()
        settings.optics.removeChromaticAberration = true
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
        let out = try settings.applyNativeSixteenBitGrade(deep)
        let before = try #require(CameraRawRenderTrace.checksum(deep))
        let after = try #require(CameraRawRenderTrace.checksum(out))
        #expect(before != after)
    }

    @Test func partialAlphaDistortionFinishesOnNativeRoute() throws {
        let deep = try Self.filled(width: 24, height: 24) { x, y, c in
            let edge = x == 0 || y == 0 || x == 23 || y == 23
            if c == 3 { return edge ? 0 : 65535 }
            return UInt16(30000 + x * 100)
        }
        var settings = CameraRawSettings()
        settings.optics.distortion = 8
        let out = try settings.applyNativeSixteenBitGrade(deep)
        #expect(out.width == deep.width)
        #expect(out.bitsPerComponent == 16)
    }

    @Test func manualDistortionChangesFlatField() throws {
        let deep = try Self.filled(width: 32, height: 32) { x, y, c in
            if c == 3 { return 65535 }
            return UInt16(20000 + x * 50 + y * 40)
        }
        var settings = CameraRawSettings()
        settings.optics.distortion = 20
        let out = try settings.applyNativeSixteenBitGrade(deep)
        let before = try #require(CameraRawRenderTrace.checksum(deep))
        let after = try #require(CameraRawRenderTrace.checksum(out))
        #expect(before != after)
    }

    @Test func opticsAndExposureStayNativeCombined() throws {
        var settings = CameraRawSettings()
        settings.optics.removeChromaticAberration = true
        settings.optics.distortion = 5
        settings.exposure = 0.4
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
    }

    @Test func opticalVignetteStaysNativeWithLensBlur() throws {
        var settings = CameraRawSettings()
        settings.optics.vignetteAmount = 25
        settings.optics.lensBlur.amount = 30
        settings.optics.lensBlur.focusRange = 20
        let plan = CameraRawGradePlan.make(settings: settings)
        #expect(plan.route == .native16)
        #expect(plan.legacyReason == nil)
    }
}