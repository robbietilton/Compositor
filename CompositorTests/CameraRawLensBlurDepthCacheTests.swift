import CoreGraphics
import Testing
@testable import Compositor

struct CameraRawLensBlurDepthCacheTests {
    private func grayDeep(width: Int, height: Int, value: UInt16) throws -> CGImage {
        let ctx = try DeepLayer.context(width: width, height: height)
        let px = ctx.data!.assumingMemoryBound(to: UInt16.self)
        let stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                px[o] = value; px[o + 1] = value; px[o + 2] = value; px[o + 3] = 65535
            }
        }
        return try #require(ctx.makeImage())
    }

    @Test func depthCacheIdentityChangesWhenDeepPixelsChange() throws {
        let a = try grayDeep(width: 40, height: 30, value: 12000)
        let b = try grayDeep(width: 40, height: 30, value: 45000)
        var layer = ImageLayer(name: "L", blankSize: CGSize(width: 40, height: 30))
        layer.asset = try DeepLayer.asset(a, name: "A")
        let editA = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        let idA = try #require(editA.lensBlurDepthCacheIdentity)
        layer.asset = try DeepLayer.asset(b, name: "B")
        let editB = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        let idB = try #require(editB.lensBlurDepthCacheIdentity)
        #expect(idA != idB)
    }

    @Test func invalidateClearsHeldDepth() throws {
        let deep = try grayDeep(width: 24, height: 20, value: 20000)
        var layer = ImageLayer(name: "L", blankSize: CGSize(width: 24, height: 20))
        layer.asset = try DeepLayer.asset(deep, name: "A")
        let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        edit.invalidateLensBlurDepth()
        _ = edit.lensBlurDepth
        let before = DepthModel.inferenceCount
        _ = edit.lensBlurDepth
        if DepthModel.isReady {
            #expect(DepthModel.inferenceCount == before)
        }
    }

    @MainActor
    @Test func zoomDoesNotChangeDepthCacheIdentity() throws {
        let deep = try grayDeep(width: 80, height: 60, value: 18000)
        var layer = ImageLayer(name: "L", blankSize: CGSize(width: 80, height: 60))
        layer.asset = try DeepLayer.asset(deep, name: "A")
        let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        let before = edit.lensBlurDepthCacheIdentity
        try edit.applyCameraRawPreviewResolution(viewportZoom: 0.25)
        let after = edit.lensBlurDepthCacheIdentity
        #expect(before == after)
    }

    @Test func syntheticDepthMapIsValid() {
        let map = DepthMap(values: [0.2, 0.5, 0.8, 1.0], width: 2, height: 2)
        #expect(map.isValidForLensBlur)
        let flat = DepthMap(values: [0.5, 0.5, 0.5, 0.5], width: 2, height: 2)
        #expect(flat.isValidForLensBlur)
        let bad = DepthMap(values: [.nan, 0.5], width: 1, height: 2)
        #expect(!bad.isValidForLensBlur)
    }
}