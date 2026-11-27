import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// The tool rail's icons, as the Mac's rail has them.
@MainActor struct PadToolRailTests {
    /// Every tool has its icon, and so does each mode the Mac's rail shows its own icon for: the Marquee's Ellipse, the
    /// Eraser, the Polygonal Lasso and the Magic tool's Object mode. Where SF Symbols has nothing to match, it's the
    /// Mac's own.
    @Test func everyToolAndModeHasItsIcon() throws {
        let session = EditorSession()
        var icons: [NavigationTool: UIImage] = [:]
        for tool in NavigationTool.allCases where tool != .idle {
            icons[tool] = ToolRailView.image(for: tool, in: session)
            #expect(icons[tool] != nil, "\(tool)")
        }
        session.marqueeKind = .ellipse
        session.lassoKind = .polygonal
        session.wandMode = .object
        session.brushMode = .erase
        for tool in [NavigationTool.marquee, .lasso, .wand, .brush] {
            let mode = try #require(ToolRailView.image(for: tool, in: session), "\(tool)")
            #expect(mode.pngData() != icons[tool]?.pngData(), "\(tool)")
        }
        #expect(icons[.cloneStamp]?.isSymbolImage == false && icons[.gradient]?.isSymbolImage == false)
        #expect(ToolRailView.image(for: .lasso, in: session)?.isSymbolImage == false)
        #expect(ToolRailView.image(for: .wand, in: session)?.isSymbolImage == false)
        #expect(icons[.brush]?.isSymbolImage == true)
    }

    /// Each tool's button is named for its tool, as the Mac's help names it, with no hint, which would only say the name
    /// again: its help, which only an iPad app running on a Mac shows as a tooltip, is the name.
    @Test func eachToolIsNamedWithoutAHint() {
        let rail = ToolRailView()
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { subview in ((subview as? UIButton).map { [$0] } ?? []) + buttons(in: subview) }
        }
        let shown = buttons(in: rail)
        for tool in NavigationTool.allCases where tool != .idle {
            let button = shown.first { $0.accessibilityLabel == tool.label }
            #expect(button != nil && button?.accessibilityHint == nil, "\(tool)")
        }
    }

    /// Reset and swap sit side by side beneath the two colors, as on the Mac since 1.6.15: reset, a small square split
    /// into black and white, then swap. The foreground is set off from the background behind it by a gap of the rail's
    /// own color.
    @Test func resetAndSwapSitBeneathTheColors() throws {
        let session = EditorSession()
        session.createDocument(width: 100, height: 100)
        let rail = ToolRailView(frame: CGRect(x: 0, y: 0, width: 56, height: 1600))
        rail.session = session
        rail.layoutIfNeeded()
        func all(in view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + all(in: $0) } }
        func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: rail) }
        let shown = all(in: rail)
        let foreground = try #require(shown.first { $0.accessibilityLabel == "Foreground color" })
        let background = try #require(shown.first { $0.accessibilityLabel == "Background color" })
        let reset = try #require(shown.first { $0.accessibilityLabel == "Reset colors" } as? UIButton)
        let swap = try #require(shown.first { $0.accessibilityLabel == "Swap colors" } as? UIButton)
        #expect(frame(reset).minY >= frame(background).maxY && frame(swap).minY >= frame(background).maxY)
        #expect(abs(frame(reset).midY - frame(swap).midY) < 0.5 && frame(reset).maxX <= frame(swap).minX)
        #expect(reset.configuration?.image?.isSymbolImage == false)
        #expect(swap.configuration?.image?.isSymbolImage == true)
        let gap = shown.first { !($0 is UIControl) && frame($0) == frame(foreground).insetBy(dx: -2, dy: -2) }
        #expect(gap?.backgroundColor == rail.backgroundColor && gap?.isUserInteractionEnabled == false)
        if let gap {
            #expect(shown.firstIndex { $0 === background }! < shown.firstIndex { $0 === gap }!)
            #expect(shown.firstIndex { $0 === gap }! < shown.firstIndex { $0 === foreground }!)
        }
        // Each takes its own touch, though the background's reaches past its edge.
        let resetMiddle = CGPoint(x: frame(reset).midX, y: frame(reset).midY)
        #expect(rail.hitTest(resetMiddle, with: nil) === reset)
        session.foregroundColor = PaletteColor(red: 1, green: 0, blue: 0)
        reset.sendActions(for: .primaryActionTriggered)
        #expect(session.foregroundColor == .black)
    }

    /// The stamp is the Mac's: a round handle over a wide pad, with nothing beside the handle.
    @Test func theStampIsTheMacs() throws {
        let image = try #require(ToolRailView.image(for: .cloneStamp, in: EditorSession()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 4
        let drawn = try #require(UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.withTintColor(.black).draw(at: .zero)
        }.cgImage)
        let context = try BrushRaster.copy(drawn)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Where in the stamp's square, as the Mac draws it.
        let side = image.size.width
        func ink(_ x: Double, _ y: Double) -> UInt8 {
            let px = Int(x * side * 4), py = Int(y * side * 4)
            return bytes[py * context.bytesPerRow + px * 4 + 3]
        }
        #expect(ink(0.5, 0.17) > 200, "handle")
        #expect(ink(0.5, 0.42) > 200, "neck")
        #expect(ink(0.15, 0.88) > 200 && ink(0.85, 0.88) > 200, "pad")
        #expect(ink(0.1, 0.1) < 30 && ink(0.9, 0.1) < 30, "beside the handle")
    }
}
