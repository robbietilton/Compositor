import AppKit
import Testing
@testable import Compositor

struct CameraRawAdaptivePreviewTests {
    @Test func zoomBelowOneShrinksPreviewBuffer() throws {
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        var layer = ImageLayer(name: "P", blankSize: CGSize(width: 400, height: 300))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "P")
        let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        #expect(edit.previewScale == 1)
        try edit.applyCameraRawPreviewResolution(viewportZoom: 0.25)
        #expect(edit.previewScale == 0.25)
        #expect(edit.previewSource.width == 100)
        #expect(edit.previewSource.height == 75)
        try edit.applyCameraRawPreviewResolution(viewportZoom: 1)
        #expect(edit.previewScale == 1)
        #expect(edit.previewSource.width == 400)
    }

    @Test func factorAtOrAboveFullZoomStaysUnity() {
        #expect(FilterEdit.cameraRawInteractivePreviewFactor(viewportZoom: 1) == 1)
        #expect(FilterEdit.cameraRawInteractivePreviewFactor(viewportZoom: 2) == 1)
        #expect(FilterEdit.cameraRawInteractivePreviewFactor(viewportZoom: 0.5) == 0.5)
        #expect(FilterEdit.cameraRawInteractivePreviewFactor(viewportZoom: 1, sliderInteracting: true) == 0.5)
        #expect(FilterEdit.cameraRawInteractivePreviewFactor(viewportZoom: 0.75, sliderInteracting: true) == 0.75)
    }

    @Test func sliderDragHalvesFullZoomGradeBuffer() throws {
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        var layer = ImageLayer(name: "P", blankSize: CGSize(width: 400, height: 300))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "P")
        let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        edit.cameraRawViewportZoom = 1
        edit.cameraRawSliderInteracting = true
        try edit.applyCameraRawPreviewResolution(viewportZoom: 1)
        #expect(edit.previewSource.width == 200)
        #expect(edit.previewSource.height == 150)
        edit.cameraRawSliderInteracting = false
        try edit.applyCameraRawPreviewResolution(viewportZoom: 1)
        #expect(edit.previewSource.width == 400)
        #expect(edit.previewSource.height == 300)
    }

    @Test func numericFieldCommitStepsWithoutWideningDragPreview() throws {
        let holder = CameraRawNumberHolder()
        holder.value = 0
        holder.range = CameraRawSettings.toneRange
        holder.decimals = 0
        holder.text = "40"
        var committed: Double?
        holder.onCommit = { committed = $0 }
        holder.flush()
        #expect(committed == 40)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        var layer = ImageLayer(name: "P", blankSize: CGSize(width: 400, height: 300))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "P")
        let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        edit.cameraRawSliderInteracting = true
        edit.cameraRawViewportZoom = 1
        try edit.applyCameraRawPreviewResolution(viewportZoom: 1)
        #expect(edit.previewSource.width == 200)
        edit.cameraRawSliderInteracting = false
        try edit.applyCameraRawPreviewResolution(viewportZoom: 1)
        #expect(edit.previewSource.width == 400)
    }

    @Test func supersededPreviewRequestDoesNotPresent() {
        let layer = UUID()
        let current = CameraRawPreviewDecision(
            requestID: 3, latestRequestID: 4, layerID: layer, activeLayerID: layer,
            sourceRevision: 1, activeSourceRevision: 1, previewEnabled: true,
            committing: false, cancelled: false, editStillOpen: true, newerPending: false,
            gradePixelWidth: 400, gradePixelHeight: 300,
            activeGradePixelWidth: 400, activeGradePixelHeight: 300)
        #expect(!current.shouldPresent)
        var cancelled = current
        cancelled.requestID = 4
        cancelled.latestRequestID = 4
        cancelled.cancelled = true
        #expect(!cancelled.shouldPresent)
    }

    @Test func zoomChangeDuringDragUpdatesPreviewScale() throws {
        let context = try BrushRaster.context(width: 800, height: 600, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        let image = try #require(context.makeImage())
        var layer = ImageLayer(name: "P", blankSize: CGSize(width: 800, height: 600))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "P")
        let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: FilterSettings())
        edit.cameraRawSliderInteracting = true
        edit.cameraRawViewportZoom = 1
        try edit.applyCameraRawPreviewResolution(viewportZoom: 1)
        #expect(edit.previewSource.width == 400)
        edit.cameraRawViewportZoom = 0.5
        try edit.applyCameraRawPreviewResolution(viewportZoom: 0.5)
        #expect(edit.previewSource.width == 400)
    }

    @Test func pendingHalfResolutionBlockedWhileCommitting() {
        let layer = UUID()
        var committing = CameraRawPreviewDecision(
            requestID: 2, latestRequestID: 2, layerID: layer, activeLayerID: layer,
            sourceRevision: 1, activeSourceRevision: 1, previewEnabled: true,
            committing: true, cancelled: false, editStillOpen: true, newerPending: false,
            gradePixelWidth: 400, gradePixelHeight: 300,
            activeGradePixelWidth: 400, activeGradePixelHeight: 300)
        #expect(!committing.shouldPresent)
        committing.gradePixelWidth = 200
        committing.gradePixelHeight = 150
        #expect(!committing.shouldPresent)
    }

    @Test func halfResolutionPreviewCannotReplaceSettledFullResolution() {
        let layer = UUID()
        let settled = CameraRawPreviewDecision(
            requestID: 3, latestRequestID: 3, layerID: layer, activeLayerID: layer,
            sourceRevision: 2, activeSourceRevision: 2, previewEnabled: true,
            committing: false, cancelled: false, editStillOpen: true, newerPending: false,
            gradePixelWidth: 400, gradePixelHeight: 300,
            activeGradePixelWidth: 400, activeGradePixelHeight: 300)
        #expect(settled.shouldPresent)
        var dragResult = settled
        dragResult.requestID = 3
        dragResult.gradePixelWidth = 200
        dragResult.gradePixelHeight = 150
        dragResult.activeGradePixelWidth = 400
        dragResult.activeGradePixelHeight = 300
        #expect(!dragResult.shouldPresent)
    }

    @MainActor
    @Test func commitIgnoresCanvasZoomForAuthoritativePixels() async throws {
        let context = try DeepLayer.context(width: 64, height: 48)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<48 {
            for x in 0..<64 {
                let o = y * stride + x * 4
                let level = UInt16(8000 + x * 200 + y * 100)
                data[o] = level; data[o + 1] = level; data[o + 2] = level; data[o + 3] = 65535
            }
        }
        let source = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.exposure = 0.25
        settings.optics.lensBlur.amount = 45
        settings.optics.lensBlur.focusRange = 28
        for zoom: CGFloat in [0.125, 0.25, 0.5, 1, 1.25, 2] {
            let session = EditorSession()
            session.createDocument(width: 64, height: 48)
            session.insert(try DeepLayer.asset(source, name: "Z"))
            session.beginFilter(.cameraRaw)
            let seed = try #require(session.filterEdit?.seed)
            let direct = try settings.applyNativeSixteenBitGrade(source, seed: seed)
            session.viewport.setZoom(zoom, anchoredAt: session.viewport.center, documentSize: CGSize(width: 64, height: 48))
            let edit = try #require(session.filterEdit)
            try edit.applyCameraRawPreviewResolution(viewportZoom: zoom)
            var panel = edit.settings
            panel.cameraRaw = settings
            session.updateFilter(panel, preview: false)
            await session.commitFilter()
            let layer = try #require(session.activeLayer?.asset?.deep ?? session.activeLayer?.asset?.image)
            #expect(CameraRawRenderTrace.checksum(layer) == CameraRawRenderTrace.checksum(direct))
            #expect(layer.width == source.width && layer.height == source.height)
        }
    }

    @Test func reducedPreviewLensBlurDiffersFromFullButCommitDoesNot() async throws {
        let context = try DeepLayer.context(width: 96, height: 72)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<72 {
            for x in 0..<96 {
                let o = y * stride + x * 4
                let v = UInt16(10000 + x * 180 + y * 120)
                data[o] = v; data[o + 1] = v; data[o + 2] = v; data[o + 3] = 65535
            }
        }
        let source = try #require(context.makeImage())
        var settings = CameraRawSettings()
        settings.optics.lensBlur.amount = 42
        settings.optics.lensBlur.focusRange = 25
        let full = try settings.applyNativeSixteenBitGrade(source)
        let previewSource = try DeepLayer.scaled(source, width: 48, height: 36)
        let previewGrade = try settings.applyNativeSixteenBitGrade(previewSource, scale: 0.5)
        #expect(CameraRawRenderTrace.checksum(previewGrade) != CameraRawRenderTrace.checksum(full))
        let session = EditorSession()
        await MainActor.run {
            session.createDocument(width: 96, height: 72)
            session.insert(try! DeepLayer.asset(source, name: "A"))
            session.beginFilter(.cameraRaw)
            var panel = try! #require(session.filterEdit).settings
            panel.cameraRaw = settings
            session.updateFilter(panel, preview: false)
            session.viewport.setZoom(0.5, anchoredAt: session.viewport.center, documentSize: CGSize(width: 96, height: 72))
            try! session.filterEdit!.applyCameraRawPreviewResolution(viewportZoom: 0.5)
        }
        await session.commitFilter()
        let committed = try #require(session.activeLayer?.asset?.deep)
        #expect(CameraRawRenderTrace.checksum(committed) == CameraRawRenderTrace.checksum(full))
    }
}