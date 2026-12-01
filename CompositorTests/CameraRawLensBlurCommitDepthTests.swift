import CoreGraphics
import Testing
@testable import Compositor

struct CameraRawLensBlurCommitDepthTests {
    @MainActor
    @Test func commitRefusesDepthFocusWithoutValidMap() async throws {
        let ctx = try DeepLayer.context(width: 32, height: 24)
        let px = ctx.data!.assumingMemoryBound(to: UInt16.self)
        let stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<24 {
            for x in 0..<32 {
                let o = y * stride + x * 4
                px[o] = 12000; px[o + 1] = 10000; px[o + 2] = 8000; px[o + 3] = 65535
            }
        }
        let deep = try #require(ctx.makeImage())
        let session = EditorSession()
        session.createDocument(width: 32, height: 24)
        session.insert(try DeepLayer.asset(deep, name: "P"))
        session.beginFilter(.cameraRaw)
        var edit = try #require(session.filterEdit).settings
        edit.cameraRaw.optics.lensBlur.amount = 50
        edit.cameraRaw.optics.lensBlur.focusMode = .depthFocus
        session.updateFilter(edit, preview: false)
        guard !DepthModel.isReady else { return }
        #expect(!session.filterEdit!.hasValidLensBlurDepthForCommit)
        await session.commitFilter()
        #expect(session.filterEdit != nil, "commit should be refused while depth model is unavailable")
    }

    @MainActor
    @Test func radialBlurCommitsWithoutDepthModel() async throws {
        let ctx = try DeepLayer.context(width: 24, height: 20)
        let px = ctx.data!.assumingMemoryBound(to: UInt16.self)
        let stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<20 {
            for x in 0..<24 {
                let o = y * stride + x * 4
                px[o] = 14000; px[o + 1] = 12000; px[o + 2] = 10000; px[o + 3] = 65535
            }
        }
        let deep = try #require(ctx.makeImage())
        let session = EditorSession()
        session.createDocument(width: 24, height: 20)
        session.insert(try DeepLayer.asset(deep, name: "P"))
        session.beginFilter(.cameraRaw)
        var edit = try #require(session.filterEdit).settings
        edit.cameraRaw.optics.lensBlur.amount = 40
        edit.cameraRaw.optics.lensBlur.focusMode = .focusRegion
        session.updateFilter(edit, preview: false)
        #expect(session.filterEdit!.hasValidLensBlurDepthForCommit)
        await session.commitFilter()
        #expect(session.filterEdit == nil)
    }
}