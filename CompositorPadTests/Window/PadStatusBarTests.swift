import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// The iPad's status bar says what the Mac's does beside the canvas's size: the selection's size and feather, and the
/// size of a shape or the length of a line as it's dragged out.
@MainActor struct PadStatusBarTests {
    /// A 400 × 300 canvas fitted to a view its size, with one layer covering it, and a status bar showing it.
    private func shown() throws -> (session: EditorSession, input: PadCanvasInput, bar: StatusBarView) {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 400, height: 300), backingScale: 1, documentSize: nil)
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        let bar = StatusBarView(frame: CGRect(x: 0, y: 0, width: 1200, height: StatusBarView.height))
        bar.session = session
        return (session, PadCanvasInput(session: session), bar)
    }

    /// The canvas point over document pixel (`x`, `y`).
    private func point(_ x: CGFloat, _ y: CGFloat, in session: EditorSession) -> CGPoint {
        session.viewport.viewPoint(from: CGPoint(x: x, y: y), documentSize: CGSize(width: 400, height: 300))
    }

    /// What the bar shows, left to right.
    private func texts(_ bar: StatusBarView) -> [String] {
        bar.updatePropertiesIfNeeded()
        return labels(in: bar).filter { !$0.isHidden }.compactMap(\.text)
    }

    private func labels(in view: UIView) -> [UILabel] {
        view.subviews.flatMap { ($0 as? UILabel).map { [$0] } ?? labels(in: $0) }
    }

    @Test func itShowsTheSelectionsSizeAsItsDrawnAndItsFeather() throws {
        let (session, input, bar) = try shown()
        #expect(!texts(bar).contains { $0.hasPrefix("Selection") })
        session.selectTool(.marquee)
        session.marqueeKind = .rectangle
        input.began(at: point(50, 40, in: session), keys: .control)
        input.moved(to: point(100, 80, in: session), keys: .control)
        input.moved(to: point(150, 120, in: session), keys: .control)
        #expect(texts(bar).contains("Selection 100 × 80 px"), "as it's drawn")
        input.ended(at: point(150, 120, in: session), keys: .control)
        #expect(texts(bar).contains("Selection 100 × 80 px"), "once it's drawn")

        session.featherSelection(by: 4)
        #expect(Array(texts(bar).dropFirst().prefix(3)) == ["400 × 300 px", "Selection 100 × 80 px · Feather 4 px", "sRGB · Transparent"],
                "beside the canvas's size, as on the Mac")
        session.deselect()
        #expect(!texts(bar).contains { $0.hasPrefix("Selection") })
        #expect(Array(texts(bar).dropFirst().prefix(2)) == ["400 × 300 px", "sRGB · Transparent"])
    }

    @Test func itShowsAShapesSizeAndALinesLengthAsTheyreDraggedOut() throws {
        let (session, input, bar) = try shown()
        session.selectTool(.shape)
        session.shapeKind = .rectangle
        input.began(at: point(20, 30, in: session), keys: .control)
        input.moved(to: point(80, 70, in: session), keys: .control)
        input.moved(to: point(140, 110, in: session), keys: .control)
        #expect(texts(bar).contains("Shape 120 × 80 px"))
        input.ended(at: point(140, 110, in: session), keys: .control)
        #expect(!texts(bar).contains { $0.hasPrefix("Shape") }, "gone once it's drawn")

        session.shapeKind = .line
        input.began(at: point(10, 10, in: session), keys: .control)
        input.moved(to: point(40, 50, in: session), keys: .control)
        input.moved(to: point(70, 90, in: session), keys: .control)
        #expect(texts(bar).contains("Line 100 px"))
        input.ended(at: point(70, 90, in: session), keys: .control)
        #expect(!texts(bar).contains { $0.hasPrefix("Line") })
    }
}
