import CoreGraphics
import Testing
@testable import Compositor

@Suite(.serialized)
struct CameraRawGeometryPrecisionTests {
    private func ramp16(width: Int, height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let base = y * stride + x * 4
                data[base] = UInt16(x * 1024)
                data[base + 1] = UInt16(y * 1024)
                data[base + 2] = 32768
                data[base + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    @Test func identityGeometryPreservesChecksum() throws {
        let deep = try ramp16(width: 32, height: 24)
        let out = try CameraRawSettings().applyNativeSixteenBitGrade(deep)
        let a = try #require(CameraRawRenderTrace.checksum(deep))
        let b = try #require(CameraRawRenderTrace.checksum(out))
        #expect(a == b)
    }

    @Test func perspectiveGradeChangesPixels() throws {
        let deep = try ramp16(width: 64, height: 48)
        var settings = CameraRawSettings()
        settings.geometry.upright = .off
        settings.geometry.vertical = 12
        settings.geometry.framingMode = .keepOriginalSize
        let out = try settings.applyNativeSixteenBitGrade(deep)
        let before = try #require(CameraRawRenderTrace.checksum(deep))
        let after = try #require(CameraRawRenderTrace.checksum(out))
        #expect(before != after)
    }

    @Test func perspectiveStaysNativeRoute() throws {
        var settings = CameraRawSettings()
        settings.geometry.vertical = 15
        let plan = CameraRawGradePlan.make(settings: settings)
        #expect(plan.route == .native16)
    }

    @Test func expandToFitAllowedOnNativeDeepAsset() throws {
        let context = try DeepLayer.context(width: 8, height: 8)
        let image = try #require(context.makeImage())
        let deep = try DeepLayer.asset(image, name: "deep")
        var settings = CameraRawSettings()
        settings.geometry.framingMode = .expandToFit
        settings.geometry.vertical = 10
        #expect(CameraRawGeometrySettings.supportsExpandToFit(on: deep, settings: settings) == true)
        #expect(CameraRawGradePlan.make(settings: settings).route == .native16)
    }

    @Test func nativePerspectiveMatchesLegacyGeometryBackend() throws {
        let deep = try ramp16(width: 16, height: 16)
        var geometry = CameraRawGeometrySettings()
        geometry.horizontal = 4
        geometry.framingMode = .keepOriginalSize
        let applied = try geometry.applyResult(deep, horizonDegrees: 0)
        var settings = CameraRawSettings()
        settings.geometry = geometry
        let native = try settings.applyNativeSixteenBitGradeReturningExpansion(deep)
        let a = try #require(CameraRawRenderTrace.checksum(applied.image))
        let b = try #require(CameraRawRenderTrace.checksum(native.image))
        #expect(a == b)
        #expect(native.image.bitsPerComponent == 16)
    }

    @Test func partialAlphaGeometryPreservesBounds() throws {
        let context = try DeepLayer.context(width: 20, height: 20)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<20 {
            for x in 0..<20 {
                let base = y * stride + x * 4
                let edge = x == 0 || y == 0 || x == 19 || y == 19
                data[base + 3] = edge ? 0 : 65535
                data[base] = 50000
                data[base + 1] = 40000
                data[base + 2] = 30000
            }
        }
        let deep = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.geometry.vertical = 6
        let out = try settings.applyNativeSixteenBitGrade(deep)
        #expect(out.width == deep.width)
        #expect(out.height == deep.height)
    }
}