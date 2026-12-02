import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// View › Show › Distances, as on the Mac: while a layer is moved, the pixel gaps around it are drawn in pink, each with
/// its length, and they go when it's let go.
@MainActor struct PadDistancesTests {
    /// How many of the overlay's pixels are the distances' pink, drawn at 1x.
    private func pinkPixels(in overlay: PadOverlayView) -> Int {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: overlay.bounds, format: format).image { _ in overlay.draw(overlay.bounds) }
        let width = Int(overlay.bounds.width), height = Int(overlay.bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] > 200 && pixels[$0 + 1] < 110 && pixels[$0 + 3] > 200 }.count
    }

    @Test func movingALayerShowsTheGapsAroundIt() throws {
        let window = EditorWindowController()
        window.loadViewIfNeeded()
        let tab = try #require(window.activeTab)
        let session = tab.session, input = tab.canvas.input, overlay = tab.canvas.overlayView
        let canvas = CGSize(width: 400, height: 300)
        overlay.frame = CGRect(origin: .zero, size: canvas)
        session.viewport.resize(to: canvas, backingScale: 1, documentSize: nil)
        session.createNewProject(width: 400, height: 300)
        let context = try BrushRaster.context(width: 100, height: 80, mask: false)
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Blue"))
        session.selectTool(.move)
        let was = session.showsDistances
        defer { session.showsDistances = was }
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { session.viewport.viewPoint(from: CGPoint(x: x, y: y), documentSize: canvas) }

        for shows in [false, true] {
            session.showsDistances = shows
            let transform = session.editedTransform(for: try #require(session.activeLayer))
            let box = CGRect(origin: transform.origin, size: transform.size)
            input.began(at: point(box.midX, box.midY), keys: .control)
            input.moved(to: point(box.midX + 15, box.midY + 5), keys: .control)
            #expect(session.distanceLines.isEmpty != shows, "shows: \(shows)")
            if shows { #expect(pinkPixels(in: overlay) > 100, "the gaps, in pink") }
            else { #expect(pinkPixels(in: overlay) == 0, "none while Distances is off") }
            input.ended(at: point(box.midX + 15, box.midY + 5), keys: .control)
            #expect(pinkPixels(in: overlay) == 0, "gone once it's let go, shows: \(shows)")
        }
    }
}
