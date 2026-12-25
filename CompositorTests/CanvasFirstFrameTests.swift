import AppKit
import Testing
@testable import Compositor

/// The canvas is drawn at its view's size from the first frame: a project opened in a running app flashed in the top
/// left corner for one before it was centered.
@MainActor
struct CanvasFirstFrameTests {
    private func window(_ session: EditorSession) -> (NSWindow, CanvasView) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let view = CanvasView(session: session)
        window.contentView = view
        window.orderFront(nil)
        return (window, view)
    }

    // The flush draws the window. Neither lets the run loop turn, so what's checked is what the frame just drawn used.
    @Test func aProjectJustOpenedIsCenteredInItsFirstFrame() throws {
        let session = EditorSession()
        session.createDocument(width: 1600, height: 1000)
        #expect(session.viewport.viewSize == .zero)
        let (window, view) = window(session)
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        CATransaction.flush()
        let rect = session.viewport.documentRect(try #require(session.document).size)
        #expect(session.viewport.viewSize == view.bounds.size)
        #expect(abs(rect.midX - view.bounds.midX) < 0.01 && abs(rect.midY - view.bounds.midY) < 0.01)
        #expect(view.bounds.contains(rect), "fitted, too")
    }

    @Test func aResizedWindowIsDrawnAtItsNewSize() {
        let session = EditorSession()
        session.createDocument(width: 1600, height: 1000)
        let (window, view) = window(session)
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        CATransaction.flush()
        window.setContentSize(CGSize(width: 300, height: 260))
        view.needsDisplay = true
        window.displayIfNeeded()
        CATransaction.flush()
        #expect(session.viewport.viewSize == CGSize(width: 300, height: 260))
    }
}
