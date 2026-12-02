import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// Beside the touch, as beside the Mac's pointer: a dark label with a shape's or Marquee's size as it's dragged out,
/// far enough off the point for a fingertip not to cover it.
@MainActor struct PadDragOutSizeTests {
    private func shown() throws -> (session: EditorSession, input: PadCanvasInput, overlay: PadOverlayView) {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 400, height: 300), backingScale: 1, documentSize: nil)
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "White"))
        let overlay = PadOverlayView(session: session)
        overlay.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        return (session, PadCanvasInput(session: session), overlay)
    }

    private func point(_ x: CGFloat, _ y: CGFloat, in session: EditorSession) -> CGPoint {
        session.viewport.viewPoint(from: CGPoint(x: x, y: y), documentSize: CGSize(width: 400, height: 300))
    }

    /// The overlay's alpha at `point`, drawn at 1x.
    private func alpha(of overlay: PadOverlayView, at point: CGPoint) -> CGFloat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: overlay.bounds, format: format).image { _ in overlay.draw(overlay.bounds) }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image.cgImage!, in: CGRect(x: -point.x, y: point.y + 1 - overlay.bounds.height,
                                                 width: overlay.bounds.width, height: overlay.bounds.height))
        return CGFloat(pixel[3]) / 255
    }

    @Test(arguments: [NavigationTool.shape, .marquee])
    func aLabelShowsBesideTheTouchAsItsDraggedOut(_ tool: NavigationTool) throws {
        let (session, input, overlay) = try shown()
        session.selectTool(tool)
        let end = point(140, 160, in: session)
        input.began(at: point(40, 220, in: session), keys: .control)
        input.moved(to: point(90, 190, in: session), keys: .control)
        input.moved(to: end, keys: .control)
        #expect(session.dragOutSize?.text == "100 × 60 px")

        let offset = PadOverlayView.dragOutSizeOffset
        #expect(offset > 14, "further off than the Mac's pointer")
        // Just inside the label's lower left corner, up and right of the touch.
        #expect(alpha(of: overlay, at: CGPoint(x: end.x + offset + 6, y: end.y - offset - 6)) > 0.8, "the label")
        // Where the Mac's would sit, under the fingertip: clear.
        #expect(alpha(of: overlay, at: CGPoint(x: end.x + 10, y: end.y - 10)) < 0.1, "nothing under the finger")

        input.ended(at: end, keys: .control)
        #expect(alpha(of: overlay, at: CGPoint(x: end.x + offset + 6, y: end.y - offset - 6)) < 0.1, "gone once it's let go")
    }

    /// With the Move tool, a resized layer's size and a rotated one's angle, beside the touch on the window's canvas,
    /// gone when it's let go though the transform waits for Apply.
    @Test func aResizeOrRotationShowsItsSizeOrAngle() throws {
        let window = EditorWindowController()
        window.loadViewIfNeeded()
        let tab = try #require(window.activeTab)
        let session = tab.session, input = tab.canvas.input, overlay = tab.canvas.overlayView
        let canvas = CGSize(width: 400, height: 300)
        overlay.frame = CGRect(origin: .zero, size: canvas)
        session.viewport.resize(to: canvas, backingScale: 1, documentSize: nil)
        session.createNewProject(width: 400, height: 300)
        let context = try BrushRaster.context(width: 100, height: 80, mask: false)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        session.selectTool(.move)
        window.transformLayer(nil)
        let box = try #require(session.transformEdit?.draft)
        let offset = PadOverlayView.dragOutSizeOffset

        let corner = point(box.origin.x + box.size.width, box.origin.y + box.size.height, in: session)
        let dragged = CGPoint(x: corner.x + 20, y: corner.y + 10)
        input.began(at: corner)
        input.moved(to: dragged)
        #expect(session.dragOutSize?.text.hasSuffix("px") == true)
        #expect(alpha(of: overlay, at: CGPoint(x: dragged.x + offset + 6, y: dragged.y - offset - 6)) > 0.8, "the size")
        input.ended(at: dragged)
        #expect(session.transformEdit != nil)
        #expect(alpha(of: overlay, at: CGPoint(x: dragged.x + offset + 6, y: dragged.y - offset - 6)) < 0.1, "gone")

        let handle = try #require(overlay.overlay.geometry?.rotationHandle)
        let turned = CGPoint(x: handle.x + 40, y: handle.y + 10)
        input.began(at: handle)
        input.moved(to: CGPoint(x: handle.x + 20, y: handle.y))
        input.moved(to: turned)
        #expect(session.dragOutSize?.text.hasSuffix("°") == true)
        #expect(alpha(of: overlay, at: CGPoint(x: turned.x + offset + 6, y: turned.y - offset - 6)) > 0.8, "the angle")
        input.ended(at: turned)
        #expect(alpha(of: overlay, at: CGPoint(x: turned.x + offset + 6, y: turned.y - offset - 6)) < 0.1, "gone")
        session.cancelTransform()
    }
}
