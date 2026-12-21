import AppKit
import UniformTypeIdentifiers
import Testing
@testable import Compositor

@MainActor struct ProjectWorkspaceTests {
    @Test func newCanvasOpensAnEmptyTabWithoutAModal() {
        let workspace = ProjectWorkspace()
        let original = workspace.current
        original.session.createDocument(width: 4000, height: 3000)
        workspace.newCanvas()
        #expect(workspace.tabs.count == 2)
        #expect(workspace.current !== original)
        #expect(workspace.current.session.document == nil)
        #expect(!workspace.current.session.showsNewDocument)
        #expect(workspace.canSwitch)
        #expect(original.session.document?.size.width == 4000)
        workspace.newCanvas()
        #expect(workspace.tabs.count == 3)
        #expect(!workspace.current.session.showsNewDocument)
    }

    /// A gradient waiting for Apply used to leave Quit and the close button doing nothing at all; quitting applies it.
    @Test func quittingAppliesAPendingGradient() async throws {
        let workspace = ProjectWorkspace()
        let session = workspace.current.session
        session.createDocument(width: 100, height: 20)
        session.addBlankLayer()
        session.selectTool(.gradient)
        session.beginGradient(at: CGPoint(x: 0, y: 10))
        session.moveGradient(end: CGPoint(x: 100, y: 10))
        session.endGradientDrag()
        #expect(!workspace.canSwitch)
        let count = session.history.undoCount
        await workspace.settlePendingEdits()
        #expect(session.gradientEdit == nil)
        #expect(session.history.undoCount == count + 1)
        #expect(workspace.canSwitch)
    }

    /// An open dialog used to block Quit too; quitting cancels it, leaving the layer as it was.
    @Test func quittingCancelsAnOpenDialog() async throws {
        let workspace = ProjectWorkspace()
        let session = workspace.current.session
        session.createDocument(width: 100, height: 20)
        session.insert(try LiveMaskTests().asset([200, 100, 50, 255]))
        let original = session.activeLayer?.asset?.image
        for open in [{ session.beginFilter(.gaussianBlur) }, { session.beginHueSaturation() }, { session.beginLevels() }] {
            open()
            #expect(!workspace.canSwitch)
            await workspace.settlePendingEdits()
            #expect(workspace.canSwitch)
            #expect(session.activeLayer?.asset?.image === original)
        }
    }

    @Test func layerDropProviderCopiesIntoANewProject() async throws {
        let workspace = ProjectWorkspace()
        let source = workspace.current
        source.session.createDocument(width: 100, height: 100)
        source.session.insert(try LiveMaskTests().asset([255,255,255,255]))
        let id = try #require(source.session.activeLayerID)
        let provider = NSItemProvider(item: Data(id.uuidString.utf8) as NSData, typeIdentifier: ProjectWorkspace.layerType)
        await workspace.receiveProviders([provider])
        #expect(workspace.tabs.count == 2)
        #expect(workspace.current.id != source.id)
        #expect(workspace.current.session.document?.layers.count == 1)
        #expect(workspace.current.session.activeLayerID != id)
        #expect(source.session.document?.layers.first?.id == id)
    }

    /// An image dropped from outside has no position yet: it's centered on the canvas.
    @Test func aDroppedImageIsCentered() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let workspace = ProjectWorkspace()
        let session = workspace.current.session
        session.createDocument(width: 1000, height: 800)
        await workspace.receiveProviders([try #require(NSItemProvider(contentsOf: url))], into: workspace.current.id)
        let dropped = try #require(session.activeLayer)
        #expect(dropped.asset != nil)
        #expect(abs(dropped.transform.center.x - 500) <= 1 && abs(dropped.transform.center.y - 400) <= 1)
    }

    /// Layers 40 pixels square, the first at `origins[0]`, in a project of 1000 × 800, and another project of `size`.
    private func twoProjects(_ origins: [CGPoint], size: CGSize) throws -> (workspace: ProjectWorkspace, ids: [UUID], target: ProjectTab) {
        let workspace = ProjectWorkspace()
        let session = workspace.current.session
        session.createDocument(width: 1000, height: 800)
        let context = try BrushRaster.context(width: 40, height: 40, mask: false)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let image = try #require(context.makeImage())
        let ids = try origins.map { origin in
            session.insert(ImportedImage(image: image, thumbnail: image, name: "Box"),
                           centeredAt: CGPoint(x: origin.x + 20, y: origin.y + 20))
            return try #require(session.activeLayerID)
        }
        let source = workspace.current.id
        let target = workspace.addTab(reuseEmpty: false)
        target.session.createDocument(width: Int(size.width), height: Int(size.height))
        workspace.select(source)
        return (workspace, ids, target)
    }
    private func origins(_ tab: ProjectTab) -> [CGPoint] { tab.session.document?.layers.map(\.transform.origin) ?? [] }

    /// From 1000 × 800: the same place on a canvas that size, and as far from the middle on any other, also when only part
    /// of it shows there.
    @Test(arguments: [(CGSize(width: 1000, height: 800), CGPoint(x: 100, y: 120)), (CGSize(width: 3000, height: 2000), CGPoint(x: 1100, y: 720)),
                      (CGSize(width: 780, height: 540), CGPoint(x: -10, y: -10))])
    func aLayerDraggedToAnotherTabKeepsItsPosition(_ size: CGSize, _ expected: CGPoint) async throws {
        let (workspace, ids, target) = try twoProjects([CGPoint(x: 100, y: 120)], size: size)
        let provider = NSItemProvider(item: Data(ids[0].uuidString.utf8) as NSData, typeIdentifier: ProjectWorkspace.layerType)
        await workspace.receiveProviders([provider], into: target.id)
        #expect(workspace.current === target)
        #expect(origins(target) == [expected])
        target.session.undo()
        #expect(origins(target).isEmpty)
    }

    @Test func aLayerPastedIntoAnotherTabKeepsItsPosition() async throws {
        let (workspace, ids, target) = try twoProjects([CGPoint(x: 100, y: 120)], size: CGSize(width: 1000, height: 800))
        workspace.current.session.selectLayer(ids[0])
        workspace.current.session.copySelection()
        workspace.select(target.id)
        #expect(workspace.pasteCopiedLayer())
        for _ in 0..<100 where origins(target).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(origins(target) == [CGPoint(x: 100, y: 120)])
    }

    private func providers(_ ids: [UUID]) -> [NSItemProvider] {
        ids.map { NSItemProvider(item: Data($0.uuidString.utf8) as NSData, typeIdentifier: ProjectWorkspace.layerType) }
    }

    @Test func layersDraggedTogetherToNewMakeOneProjectAsTheyAreArranged() async throws {
        let triangle = [CGPoint(x: 400, y: 100), CGPoint(x: 300, y: 260), CGPoint(x: 500, y: 260)]
        let (workspace, ids, _) = try twoProjects(triangle, size: CGSize(width: 100, height: 100))
        // As the list hands them over, top first.
        await workspace.receiveProviders(providers(ids.reversed()))
        #expect(workspace.tabs.count == 3, "one more, not three")
        let made = workspace.current
        #expect(made.session.document?.size == CGSize(width: 240, height: 200))
        #expect(origins(made) == [CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 160), CGPoint(x: 200, y: 160)])
        #expect(made.session.selectedLayerIDs.count == 3)
    }

    @Test func anArrangementInTheMiddleIsInTheMiddleOfALargerCanvas() async throws {
        let triangle = [CGPoint(x: 480, y: 280), CGPoint(x: 380, y: 480), CGPoint(x: 580, y: 480)]
        let (workspace, ids, target) = try twoProjects(triangle, size: CGSize(width: 5000, height: 4000))
        await workspace.receiveProviders(providers(ids), into: target.id)
        #expect(origins(target) == triangle.map { CGPoint(x: $0.x + 2000, y: $0.y + 1600) })
    }

    @Test func layersDraggedTogetherToATabArriveInOneStep() async throws {
        let triangle = [CGPoint(x: 400, y: 100), CGPoint(x: 300, y: 260), CGPoint(x: 500, y: 260)]
        let (workspace, ids, target) = try twoProjects(triangle, size: CGSize(width: 1000, height: 800))
        await workspace.receiveProviders(providers(ids), into: target.id)
        #expect(origins(target) == triangle)
        target.session.undo()
        #expect(origins(target).isEmpty)
    }

    @Test func layersThatWouldNotShowAreCenteredTogether() async throws {
        let (workspace, ids, target) = try twoProjects([CGPoint(x: 700, y: 600), CGPoint(x: 760, y: 620)], size: CGSize(width: 200, height: 300))
        await workspace.copyLayers(ids, into: target.id)
        // 100 × 60 between them, in the middle of 200 × 300, as far apart as they were.
        #expect(origins(target) == [CGPoint(x: 50, y: 120), CGPoint(x: 110, y: 140)])
    }

    @Test func layersOfWhichOneShowsAreNotMovedIntoView() async throws {
        let (workspace, ids, target) = try twoProjects([CGPoint(x: 480, y: 380), CGPoint(x: 700, y: 600)], size: CGSize(width: 200, height: 300))
        await workspace.copyLayers(ids, into: target.id)
        #expect(origins(target) == [CGPoint(x: 80, y: 130), CGPoint(x: 300, y: 350)])
    }

    /// The only tab, still blank, doesn't close: it would only be replaced. New tabs take the lowest free Untitled
    /// number, so closing the last project gives "Untitled" again rather than counting up (issue #231).
    @Test func untitledNumbersStayLowAndTheBlankTabStays() async {
        let workspace = ProjectWorkspace()
        let first = workspace.current
        #expect(first.title == "Untitled" && !workspace.canClose(first))
        await workspace.close(first.id)
        #expect(workspace.tabs.count == 1 && workspace.current === first && first.title == "Untitled")

        first.session.createDocument(width: 10, height: 10)
        #expect(workspace.canClose(first))
        let second = workspace.addTab(), third = workspace.addTab()
        #expect(second.title == "Untitled 2" && third.title == "Untitled 3")
        workspace.removeTab(second.id)
        #expect(workspace.addTab().title == "Untitled 2", "the lowest free number")
        for tab in workspace.tabs { workspace.removeTab(tab.id) }
        #expect(workspace.tabs.count == 1 && workspace.current.title == "Untitled", "the last tab closed leaves Untitled")
    }

    @Test func tabsKeepIndependentDocumentsAndUndo() throws {
        let workspace = ProjectWorkspace()
        let first = workspace.current
        first.session.createDocument(width: 4000, height: 4000)
        first.session.addBlankLayer()
        let second = workspace.addTab()
        second.session.createDocument(width: 640, height: 480)
        second.session.addBlankLayer()
        second.session.undo()
        #expect(first.session.document?.layers.count == 1)
        #expect(second.session.document?.layers.isEmpty == true)
        workspace.select(first.id)
        #expect(workspace.current === first)
        #expect(first.session.document?.size.width == 4000)
        workspace.removeTab(second.id)
        #expect(workspace.current === first)
        workspace.removeTab(first.id)
        #expect(workspace.tabs.count == 1 && workspace.current.session.document == nil)
    }

    @Test func crossProjectCopyRemapsIdentityAndHasIndependentUndo() async throws {
        let workspace = ProjectWorkspace()
        let first = workspace.current
        first.session.createDocument(width: 100, height: 100)
        first.session.insert(try LiveMaskTests().asset([255,255,255,255]))
        let original = try #require(first.session.activeLayerID)
        let second = workspace.addTab()
        second.session.createDocument(width: 200, height: 200)
        await workspace.copyLayer(original, into: second.id)
        let copied = try #require(second.session.document?.layers.first)
        #expect(copied.id != original)
        #expect(copied.transform.center == CGPoint(x: 100, y: 100), "in the middle there, in the middle here")
        #expect(first.session.document?.layers.count == 1)
        second.session.undo()
        #expect(second.session.document?.layers.isEmpty == true)
        #expect(first.session.document?.layers.count == 1)
        second.session.redo()
        #expect(second.session.document?.layers.first?.id == copied.id)
    }

    /// A layer dragged into a new project tab makes a canvas its own size, with it filling it, not the size of the
    /// canvas it came from.
    @Test func aLayerDraggedIntoANewTabSizesTheCanvasToIt() async throws {
        let workspace = ProjectWorkspace()
        let first = workspace.current
        first.session.createDocument(width: 400, height: 300)
        let context = try #require(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let image = try #require(context.makeImage())
        first.session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"), centeredAt: CGPoint(x: 300, y: 100))
        let original = try #require(first.session.activeLayerID)
        await workspace.copyLayer(original, into: nil)
        let created = workspace.current
        #expect(created !== first)
        #expect(created.session.document?.size == CGSize(width: 120, height: 80))
        #expect(created.session.document?.layers.first?.transform.origin == .zero)
    }

    @Test func dockCreatesTabsAndTargetedImportUsesExistingTab() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let workspace = ProjectWorkspace()
        await workspace.receive([url, url])
        #expect(workspace.tabs.count == 2)
        let first = workspace.tabs[0]
        await workspace.receive([url], into: first.id)
        #expect(workspace.tabs.count == 2)
        #expect(workspace.current === first)
        #expect(first.session.document?.layers.count == 2)
        #expect(workspace.tabs[1].session.document?.layers.count == 1)
    }

    @Test func moveTabReordersWithoutTouchingSelectionOrDocuments() {
        let workspace = ProjectWorkspace()
        let a = workspace.current
        let b = workspace.addTab(reuseEmpty: false)
        let c = workspace.addTab(reuseEmpty: false)
        #expect(workspace.tabs.map(\.id) == [a.id, b.id, c.id])
        workspace.moveTab(c.id, to: 0)
        #expect(workspace.tabs.map(\.id) == [c.id, a.id, b.id])
        workspace.moveTab(a.id, to: 2)
        #expect(workspace.tabs.map(\.id) == [c.id, b.id, a.id])
        // An out-of-range target clamps to the array's bounds instead of crashing.
        workspace.moveTab(c.id, to: 99)
        #expect(workspace.tabs.map(\.id) == [b.id, a.id, c.id])
        // Moving to where a tab already is, or moving an id that isn't a tab, does nothing.
        let unchanged = workspace.tabs.map(\.id)
        workspace.moveTab(c.id, to: 2)
        workspace.moveTab(UUID(), to: 0)
        #expect(workspace.tabs.map(\.id) == unchanged)
        #expect(workspace.current === c) // reordering is chrome — it never moves the selection
    }

    /// Quit asks about the project on screen first, then the others left to right.
    @Test @MainActor func quitAsksAboutTheActiveTabFirst() {
        let workspace = ProjectWorkspace()
        let first = workspace.current
        let second = workspace.addTab(reuseEmpty: false)
        let third = workspace.addTab(reuseEmpty: false)
        workspace.select(second.id)
        #expect(workspace.quitOrder.map(\.id) == [second.id, first.id, third.id])
        workspace.select(third.id)
        #expect(workspace.quitOrder.map(\.id) == [third.id, first.id, second.id])
        workspace.select(first.id)
        #expect(workspace.quitOrder.map(\.id) == [first.id, second.id, third.id])
    }
}
