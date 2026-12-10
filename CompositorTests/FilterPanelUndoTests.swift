import CoreGraphics
import Testing
@testable import Compositor

/// A filter's panel undoes and redoes its own settings, apart from the document's history.
@MainActor struct FilterPanelUndoTests {
    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 64, height: 64, emptyLayer: true)
        let context = try BrushRaster.context(width: 64, height: 64, mask: false)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Square"))
        return session
    }

    private func blur(_ session: EditorSession, to radius: Double) throws {
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        settings.radius = radius
        session.updateFilter(settings, preview: edit.preview)
    }

    @Test func changesUndoAndRedoOneAtATime() throws {
        let session = try session()
        let documentUndo = session.history.canUndo
        session.beginFilter(.gaussianBlur)
        let edit = try #require(session.filterEdit)
        let start = edit.settings.radius
        #expect(!session.canUndoFilterChange, "nothing to undo yet")
        try blur(session, to: 8)
        try blur(session, to: 12)
        session.undoFilterChange()
        #expect(edit.settings.radius == 8)
        session.undoFilterChange()
        #expect(edit.settings.radius == start)
        #expect(!session.canUndoFilterChange)
        session.redoFilterChange()
        #expect(edit.settings.radius == 8)
        #expect(session.canRedoFilterChange)
        #expect(session.history.canUndo == documentUndo, "the document's history is untouched")
        session.cancelFilter()
    }

    /// A new change after undoing drops what could be redone; one that changes nothing isn't a step.
    @Test func aNewChangeDropsTheRedoAndNoChangeIsNoStep() throws {
        let session = try session()
        session.beginFilter(.gaussianBlur)
        let edit = try #require(session.filterEdit)
        try blur(session, to: 8)
        try blur(session, to: 12)
        session.undoFilterChange()
        try blur(session, to: 20)
        #expect(!session.canRedoFilterChange)
        session.updateFilter(edit.settings, preview: !edit.preview)
        session.undoFilterChange()
        #expect(edit.settings.radius == 8, "the preview toggle wasn't a step")
        session.cancelFilter()
    }

    /// Each panel starts with nothing to undo.
    @Test func aNewPanelStartsWithNothingToUndo() throws {
        let session = try session()
        session.beginFilter(.gaussianBlur)
        try blur(session, to: 8)
        session.cancelFilter()
        session.beginFilter(.gaussianBlur)
        #expect(!session.canUndoFilterChange)
        session.cancelFilter()
    }

    /// Hue/Saturation's panel has the same undo; picking which colors the sliders edit isn't a step.
    @Test func hueSaturationUndoesItsOwnSettings() throws {
        let session = try session()
        let documentUndo = session.history.canUndo
        session.beginHueSaturation()
        let edit = try #require(session.hueSaturation)
        var settings = edit.settings
        settings.range = .reds
        session.updateHueSaturation(settings, preview: true)
        #expect(!session.canUndoHueSaturationChange, "choosing the colors isn't a step")
        settings.hue = 30
        session.updateHueSaturation(settings, preview: true)
        settings.range = .master
        settings.hue = -40
        session.updateHueSaturation(settings, preview: true)
        session.undoHueSaturationChange()
        #expect(edit.settings.range == .reds)
        #expect(edit.settings.hue == 30)
        session.undoHueSaturationChange()
        #expect(edit.settings.hue == 0)
        #expect(!session.canUndoHueSaturationChange)
        session.redoHueSaturationChange()
        #expect(edit.settings.hue == 30)
        #expect(session.history.canUndo == documentUndo, "the document's history is untouched")
        session.cancelHueSaturation()
        session.beginHueSaturation()
        #expect(!session.canUndoHueSaturationChange, "a new panel starts with nothing to undo")
        session.cancelHueSaturation()
    }

    /// Undoing back to no change while the last change's preview is still rendering: that render mustn't come back.
    /// A big layer, so the render is still going when Undo comes.
    @Test func hueSaturationUndoToNothingClearsTheRenderingPreview() async throws {
        let session = EditorSession()
        session.createDocument(width: 4000, height: 4000)
        let context = try BrushRaster.context(width: 4000, height: 4000, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4000, height: 4000))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        session.beginHueSaturation()
        let edit = try #require(session.hueSaturation)
        session.updateHueSaturation(HueSaturationSettings(hue: 20), preview: true)
        try await Task.sleep(for: .milliseconds(10))
        session.undoHueSaturationChange()
        #expect(edit.settings.isIdentity)
        while session.hueSaturationTask != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(edit.previewImage(for: edit.layerID) == nil, "the canvas shows the layer as it is")
        session.cancelHueSaturation()
    }
}
