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
}
