import Testing
import UIKit
@testable import Compositor

/// The New canvas card a window shows with no project, as the Mac's New Canvas sheet.
@MainActor struct PadNewCanvasTests {
    /// The views of `type` in `view`, depth first.
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    /// The button between the fields is named for what it does, with no hint, which would only say the name again: its
    /// help, which only an iPad app running on a Mac shows as a tooltip, is the name, as the Mac's.
    @Test func theSwapButtonIsNamedWithoutAHint() throws {
        let card = NewCanvasView()
        let swap = try #require(views(UIButton.self, in: card).first { $0.accessibilityLabel == "Swap width and height" })
        #expect(swap.accessibilityHint == nil)
    }

    /// The fields start at the size of the canvas made last, as the Mac's sheet does since 1.6.10, or 1920 × 1080 the
    /// first time; a canvas that isn't made isn't remembered.
    @Test func itStartsAtTheLastCanvasSize() throws {
        let defaults = try #require(UserDefaults(suiteName: "PadNewCanvasTests \(UUID().uuidString)"))
        func fields(_ card: NewCanvasView) -> [String?] {
            views(UITextField.self, in: card).filter { ["Width", "Height"].contains($0.accessibilityLabel) }.map(\.text)
        }
        let first = NewCanvasView(defaults: defaults)
        #expect(fields(first) == ["1920", "1080"])

        let typed = views(UITextField.self, in: first).filter { ["Width", "Height"].contains($0.accessibilityLabel) }
        typed[0].text = "800"
        typed[1].text = "600"
        var made: (Int, Int)?
        first.onCreate = { made = ($0, $1); return true }
        try #require(views(UIButton.self, in: first).first { $0.configuration?.title == "Create canvas" })
            .sendActions(for: .primaryActionTriggered)
        #expect(made.map { [$0.0, $0.1] } == [800, 600])
        #expect(fields(NewCanvasView(defaults: defaults)) == ["800", "600"])

        typed[0].text = "64"
        first.onCreate = { _, _ in false }
        try #require(views(UIButton.self, in: first).first { $0.configuration?.title == "Create canvas" })
            .sendActions(for: .primaryActionTriggered)
        #expect(fields(NewCanvasView(defaults: defaults)) == ["800", "600"], "not made, not remembered")
    }
}
