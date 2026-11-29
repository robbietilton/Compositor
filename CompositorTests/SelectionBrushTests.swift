import AppKit
import Testing
@testable import Compositor

@MainActor
struct SelectionBrushTests {
    /// A session on the Magic tool's Brush mode, with a 10-pixel brush, so each stroke's reach is 5 pixels either side.
    private func makeSession(width: Int = 100, height: Int = 60) -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height, emptyLayer: true)
        session.selectTool(.wand)
        session.wandMode = .brush
        session.selectionBrushDiameter = 10
        return session
    }

    /// Paints a stroke through `points` and ends it, as a drag and its release would.
    private func paint(_ session: EditorSession, _ points: [CGPoint], mode: SelectionMode = .replace) {
        session.beginBrushSelection(at: points[0], mode: mode)
        for point in points.dropFirst() { session.extendLasso(to: point) }
        session.finishLasso()
    }

    private func covers(_ session: EditorSession, _ point: CGPoint) -> Bool {
        session.selection?.path.contains(point, using: .winding) == true
    }

    private func selectAll(_ session: EditorSession, in rect: CGRect) {
        session.applySelection(CGPath(rect: rect, transform: nil), mode: .replace, name: "Select")
    }

    @Test func strokeSelectsTheAreaItCovers() {
        let session = makeSession()
        paint(session, [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 20)])
        #expect(covers(session, CGPoint(x: 40, y: 20)))
        #expect(covers(session, CGPoint(x: 40, y: 23)))
        // The round end reaches 5 pixels past the first point.
        #expect(covers(session, CGPoint(x: 16, y: 20)))
        #expect(!covers(session, CGPoint(x: 40, y: 30)))
        #expect(!covers(session, CGPoint(x: 40, y: 10)))
    }

    @Test func clickPaintsASingleDab() {
        let session = makeSession()
        paint(session, [CGPoint(x: 50, y: 30)])
        #expect(covers(session, CGPoint(x: 50, y: 30)))
        #expect(!covers(session, CGPoint(x: 50, y: 40)))
    }

    @Test func strokeOverTheEdgeIsClippedToTheCanvas() {
        let session = makeSession()
        paint(session, [CGPoint(x: -5, y: 10), CGPoint(x: 20, y: 10)])
        let box = session.selection?.path.boundingBoxOfPath
        #expect((box?.minX ?? -1) >= 0)
        #expect(covers(session, CGPoint(x: 2, y: 10)))
    }

    @Test func addExtendsTheSelection() {
        let session = makeSession()
        selectAll(session, in: CGRect(x: 0, y: 0, width: 20, height: 60))
        paint(session, [CGPoint(x: 60, y: 30)], mode: .add)
        #expect(covers(session, CGPoint(x: 10, y: 30)))
        #expect(covers(session, CGPoint(x: 60, y: 30)))
    }

    @Test func subtractRemovesTheStrokeFromTheSelection() {
        let session = makeSession()
        selectAll(session, in: CGRect(x: 0, y: 0, width: 100, height: 60))
        paint(session, [CGPoint(x: 50, y: 30)], mode: .subtract)
        #expect(!covers(session, CGPoint(x: 50, y: 30)))
        #expect(covers(session, CGPoint(x: 50, y: 50)))
    }

    @Test func subtractWithNoSelectionChangesNothing() {
        let session = makeSession()
        paint(session, [CGPoint(x: 50, y: 30)], mode: .subtract)
        #expect(session.selection == nil)
    }

    @Test func replaceSwapsTheWholeSelectionForTheStroke() {
        let session = makeSession()
        selectAll(session, in: CGRect(x: 0, y: 0, width: 20, height: 60))
        paint(session, [CGPoint(x: 60, y: 30)])
        #expect(!covers(session, CGPoint(x: 10, y: 30)))
        #expect(covers(session, CGPoint(x: 60, y: 30)))
    }

    @Test func undoRemovesTheStroke() {
        let session = makeSession()
        paint(session, [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 20)])
        #expect(session.selection != nil)
        session.undo()
        #expect(session.selection == nil)
    }

    @Test func strokeNeedsBrushMode() {
        let session = makeSession()
        session.wandMode = .wand
        session.beginBrushSelection(at: CGPoint(x: 50, y: 30), mode: .replace)
        #expect(session.lassoDraft == nil)
    }

    @Test func tabCyclesThroughThreeModes() {
        let session = makeSession()
        session.wandMode = .wand
        session.cycleToolMode()
        #expect(session.wandMode == .object)
        session.cycleToolMode()
        #expect(session.wandMode == .brush)
        session.cycleToolMode()
        #expect(session.wandMode == .wand)
    }

    /// The selection's coverage at a pixel, 0–255, read the way the edits read it.
    private func coverage(_ session: EditorSession, _ x: Int, _ y: Int) throws -> Int {
        let document = try #require(session.document)
        let width = Int(document.size.width), height = Int(document.size.height)
        let image = try #require(try session.selection?.coverage(width: width, height: height))
        return Int(SelectionStrength.values(of: image)[y * width + x])
    }

    @Test func softStrokeFadesTowardItsRim() throws {
        let session = makeSession(width: 100, height: 60)
        session.selectionBrushDiameter = 40
        session.selectionBrushHardness = 0
        paint(session, [CGPoint(x: 50, y: 30)])
        #expect(try coverage(session, 50, 30) > 240)
        // Halfway to the rim the falloff is about half strength; near the rim it is faint, and past it nothing.
        let middle = try coverage(session, 60, 30)
        #expect(middle > 90 && middle < 160)
        let nearRim = try coverage(session, 68, 30)
        #expect(nearRim > 0 && nearRim < 40)
        #expect(try coverage(session, 80, 30) == 0)
    }

    @Test func opacityCapsHowStrongAStrokeGets() throws {
        let session = makeSession(width: 100, height: 60)
        session.selectionBrushDiameter = 40
        session.selectionBrushOpacity = 0.5
        // Back over the same ground: overlapping dabs take the stronger value rather than adding up.
        paint(session, [CGPoint(x: 30, y: 30), CGPoint(x: 70, y: 30), CGPoint(x: 30, y: 30), CGPoint(x: 70, y: 30)])
        let center = try coverage(session, 50, 30)
        #expect(center > 118 && center < 137)
    }

    @Test func softSubtractTakesStrengthFromAHardSelection() throws {
        let session = makeSession(width: 100, height: 60)
        selectAll(session, in: CGRect(x: 0, y: 0, width: 100, height: 60))
        session.selectionBrushDiameter = 40
        session.selectionBrushHardness = 0
        paint(session, [CGPoint(x: 50, y: 30)], mode: .subtract)
        #expect(try coverage(session, 50, 30) < 10)
        #expect(try coverage(session, 50, 5) == 255)
    }

    @Test func movingASoftSelectionKeepsItsEdge() throws {
        let session = makeSession(width: 100, height: 60)
        session.selectionBrushDiameter = 40
        session.selectionBrushHardness = 0
        paint(session, [CGPoint(x: 50, y: 30)])
        #expect(session.beginSelectionMove())
        session.moveSelection(by: CGSize(width: 10, height: 0))
        session.endSelectionMove()
        #expect(try coverage(session, 60, 30) > 240)
        let nearRim = try coverage(session, 78, 30)
        #expect(nearRim > 0 && nearRim < 40)
    }

    @Test func undoBringsBackTheSoftSelection() throws {
        let session = makeSession(width: 100, height: 60)
        session.selectionBrushDiameter = 40
        session.selectionBrushHardness = 0
        paint(session, [CGPoint(x: 30, y: 30)])
        paint(session, [CGPoint(x: 80, y: 30)])
        #expect(try coverage(session, 30, 30) == 0)
        session.undo()
        #expect(try coverage(session, 30, 30) > 240)
    }
}
