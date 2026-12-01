import AppKit
import UniformTypeIdentifiers
import Testing
@testable import Compositor

@MainActor
struct HistoryTests {
    @Test func everyLayerEditRoundTripsWithSelection() throws {
        let session = EditorSession()
        var states: [(CanvasDocument?, UUID?)] = []
        func capture() { states.append((session.document, session.activeLayerID)) }
        session.createDocument(width: 800, height: 600); capture()
        session.addBlankLayer(); capture()
        session.addBlankLayer(); capture()
        let id = try #require(session.activeLayerID)
        session.renameLayer(id, to: "Foreground"); capture()
        session.toggleLayerVisibility(id); capture()
        session.reorderLayers(from: IndexSet(integer: 0), to: 2); capture()
        session.moveActiveLayer(by: 1); capture()
        session.deleteActiveLayer(); capture()
        for expected in states.dropLast().reversed() {
            #expect(session.canUndo)
            session.undo()
            #expect(session.document == expected.0)
            #expect(session.activeLayerID == expected.1)
        }
        #expect(!session.canUndo)
        for expected in states.dropFirst() {
            session.redo()
            #expect(session.document == expected.0)
            #expect(session.activeLayerID == expected.1)
        }
        #expect(!session.canRedo)
    }

    @Test func navigationNoOpsAndSaveRevisionPreserveHistory() throws {
        let session = EditorSession()
        session.createDocument(width: 800, height: 600)
        session.addBlankLayer()
        let id = try #require(session.activeLayerID)
        session.history.markSaved()
        #expect(!session.isModified)
        session.renameLayer(id, to: "Changed")
        #expect(session.isModified)
        session.undo()
        #expect(!session.isModified)
        let count = session.history.undoCount
        session.zoom(to: 2)
        session.renameLayer(id, to: "Layer 1")
        session.renameLayer(id, to: "   ")
        session.reorderLayers(from: IndexSet(integer: 0), to: 1)
        #expect(session.history.undoCount == count)
        #expect(session.canRedo)
        session.redo()
        #expect(session.viewport.zoom == 2)
        #expect(session.isModified)
        session.undo()
        session.addBlankLayer()
        #expect(!session.canRedo)
        #expect(session.isModified)
    }

    @Test func replacementCanvasAndNestedTransactionsUndoAsOne() {
        let session = EditorSession()
        session.createDocument(width: 100, height: 200)
        session.beginEdit("Layer Setup")
        session.addBlankLayer()
        session.addBlankLayer()
        #expect(!session.canUndo)
        session.endEdit()
        #expect(session.history.undoName == "Layer Setup")
        session.undo()
        #expect(session.document?.layers.isEmpty == true)
        session.redo()
        let previous = session.document
        session.createDocument(width: 300, height: 400)
        session.undo()
        #expect(session.document == previous)
        session.redo()
        #expect(session.document?.size == CGSize(width: 300, height: 400))
    }

    @Test func historyBlockedDuringImportsAndDialogs() {
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        session.addBlankLayer()
        session.isImporting = true
        session.undo()
        #expect(session.document?.layers.count == 1)
        session.isImporting = false
        session.showsNewDocument = true
        session.undo()
        #expect(session.document?.layers.count == 1)
        session.showsNewDocument = false
        session.undo()
        session.showsImporter = true
        session.redo()
        #expect(session.document?.layers.isEmpty == true)
        session.showsImporter = false
        session.redo()
        #expect(session.document?.layers.count == 1)
    }

    /// Undoing all the way back stops at the image a document was opened from, or the new canvas, rather than closing
    /// it and going back to the welcome screen.
    @Test func undoStopsAtWhatStartedTheDocument() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        await session.importImages([url])
        let opened = try #require(session.document)
        #expect(!session.canUndo)
        session.addBlankLayer()
        session.undo()
        session.undo()
        #expect(session.document == opened)
        session.clearProject()
        session.createDocument(width: 40, height: 40)
        #expect(!session.canUndo && session.document != nil)
    }

    @Test func batchImportIsOneEntryAndFailuresDoNotAddHistory() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = url.appendingPathExtension("missing")
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        await session.importImages([url, missing, url])
        #expect(session.history.undoCount == 1)
        let imported = session.document
        let selection = session.activeLayerID
        #expect(imported?.layers.count == 2)
        session.importError = nil
        session.undo()
        #expect(session.document?.layers.isEmpty == true)
        session.redo()
        #expect(session.document == imported)
        #expect(session.activeLayerID == selection)
        let pixels = try #require(imported?.layers.first?.asset?.image)
        #expect(session.document?.layers.first?.asset?.image === pixels)
        await session.importImages([missing])
        #expect(session.history.undoCount == 1)
    }

    @Test func queuedImportsHaveSeparateUndoEntries() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        async let first: Void = session.importImages([url])
        async let second: Void = session.importImages([url])
        _ = await (first, second)
        #expect(session.history.undoCount == 2)
        session.undo()
        #expect(session.document?.layers.count == 1)
        session.undo()
        #expect(session.document?.layers.isEmpty == true)
    }

    @Test func historyBoundsEntriesAndUniqueRetainedPixels() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = try await ImageImporter.shared.decode(url)
        let history = DocumentHistory(entryLimit: 2, retainedByteLimit: 0)
        var doc = CanvasDocument(width: 64, height: 32)
        doc.layers = [ImageLayer(asset: asset, origin: .zero)]
        for name in ["A", "B", "C"] {
            history.begin("Rename", document: doc, selection: doc.layers[0].id)
            doc.layers[0].name = name
            history.end(document: doc, selection: doc.layers[0].id)
        }
        #expect(history.undoCount == 2)
        #expect(history.retainedBytes(current: doc) == 0)
        history.begin("Delete", document: doc, selection: doc.layers[0].id)
        doc.layers.removeAll()
        history.end(document: doc, selection: nil)
        #expect(history.undoCount == 0)
        #expect(history.retainedBytes(current: doc) == 0)
    }

    @Test func anOversizedUndoKeepsItsRedo() throws {
        func solid(_ value: CGFloat) throws -> ImportedImage {
            let context = try BrushRaster.context(width: 128, height: 128, mask: false)
            context.setFillColor(CGColor(gray: value, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
            let image = try #require(context.makeImage())
            return ImportedImage(image: image, thumbnail: image, name: "Layer")
        }
        let history = DocumentHistory(entryLimit: 8, retainedByteLimit: 1)
        var doc = CanvasDocument(width: 128, height: 128)
        doc.layers = [ImageLayer(asset: try solid(0.2), origin: .zero)]
        history.begin("Edit", document: doc, selection: doc.layers[0].id)
        doc.layers[0].asset = try solid(0.8)
        history.end(document: doc, selection: doc.layers[0].id)
        #expect(history.canUndo)
        #expect(history.undo() != nil)
        #expect(history.canRedo)
        #expect(history.redo() != nil)
    }
}
