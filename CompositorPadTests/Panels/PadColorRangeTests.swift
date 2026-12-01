import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// Select › Color Range… on iPad, as the Mac's panel: a touch on the canvas picks the color to select, the eyedroppers
/// or Shift and Option add or take colors away, Fuzziness and Invert change what's selected, and the selection shows on
/// the canvas as it changes; OK keeps it as one step to undo, and Cancel puts back the one there was.
@MainActor struct PadColorRangeTests {
    /// A shown window with a 200 × 100 project, red on the left half and blue on the right.
    private func shownWindow() async throws -> (window: UIWindow, controller: EditorWindowController, session: EditorSession,
                                                canvas: PadCanvasView) {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let controller = EditorWindowController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let session = try #require(controller.activeTab?.session)
        session.createNewProject(width: 200, height: 100)
        let context = try BrushRaster.context(width: 200, height: 100, mask: false)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red and Blue"))
        let canvas = try #require(views(PadCanvasView.self, in: controller.view).first)
        return (window, controller, session, canvas)
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Where `point` of the document is on the canvas.
    private func onCanvas(_ point: CGPoint, of session: EditorSession) throws -> CGPoint {
        let size = try #require(session.document?.size)
        return session.viewport.viewPoint(from: point, documentSize: size)
    }

    private let red = CGPoint(x: 50, y: 50), blue = CGPoint(x: 150, y: 50)

    /// The selection's bounds, rounded to whole pixels.
    private func selected(_ session: EditorSession) -> CGRect? {
        session.selection.map { $0.path.boundingBoxOfPath.integral }
    }

    /// Opens Color Range from the Select menu and waits for its editor.
    private func open(in controller: EditorWindowController) async throws -> ColorRangeEditorController {
        let bar = MenuBarModel.built(by: AppDelegate())
        let command = try #require(bar.menu(titled: "Select")?.commands.first { $0.title == "Color Range…" })
        try #require(controller.canPerformAction(command.action, withSender: command))
        controller.perform(command.action, with: command)
        try await eventually { (controller.presentedViewController as? ColorRangeEditorController)?.isBeingPresented == false }
        let editor = try #require(controller.presentedViewController as? ColorRangeEditorController)
        // Nothing else comes up over it.
        #expect(!controller.canPerformAction(command.action, withSender: command))
        return editor
    }

    /// The editor's button labeled `label`.
    private func button(_ label: String, in editor: UIViewController) throws -> UIButton {
        try #require(views(UIButton.self, in: editor.view).first { $0.accessibilityLabel == label }, "\(label)")
    }

    /// A touch picks the color under it, and the canvas shows what that selects; OK keeps it as one step to undo.
    @Test func aTouchPicksTheColorAndOKKeepsIt() async throws {
        let (window, controller, session, canvas) = try await shownWindow()
        defer { window.isHidden = true }
        let editor = try await open(in: controller)
        #expect(editor.hint.text == "Tap the image to pick the color to select.")
        #expect(canvas.colorRangeSamplingBegan(at: try onCanvas(red, of: session), keys: []))
        try await eventually { selected(session) == CGRect(x: 0, y: 0, width: 100, height: 100) }
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(editor.hint.text == "Add colors with the + eyedropper or Shift, and take them away with − or Option.")
        try await eventually { session.colorRange?.preview != nil }
        editor.updatePropertiesIfNeeded()
        #expect(editor.preview.image != nil)

        try button("OK", in: editor).sendActions(for: .primaryActionTriggered)
        #expect(session.colorRange == nil)
        #expect(session.history.undoName == "Color Range")
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 100, height: 100))
        try await eventually { controller.presentedViewController == nil }
        #expect(controller.presentedViewController == nil)
    }

    /// The second eyedropper adds the color touched, and the third takes it away, as Shift and Option do whichever is
    /// chosen; the eyedropper they'll use shows armed while they're held.
    @Test func eyedroppersAndKeysAddAndTakeAway() async throws {
        let (window, controller, session, canvas) = try await shownWindow()
        defer { window.isHidden = true }
        let editor = try await open(in: controller)
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(red, of: session), keys: [])
        try button("Add color", in: editor).sendActions(for: .primaryActionTriggered)
        #expect(session.colorRange?.sampleMode == .add)
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: [])
        try await eventually { selected(session)?.width == 200 }
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 200, height: 100))

        canvas.keysChanged(.alternate)
        #expect(session.colorRange?.effectiveMode == .remove)
        editor.updatePropertiesIfNeeded()
        #expect(try button("Remove color", in: editor).accessibilityTraits.contains(.selected))
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: .alternate)
        canvas.keysChanged([])
        #expect(session.colorRange?.effectiveMode == .add)
        try await eventually { selected(session)?.width == 100 }
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 100, height: 100))

        // Sample starts over from the color touched; Shift adds another.
        try button("Sample color", in: editor).sendActions(for: .primaryActionTriggered)
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(red, of: session), keys: [])
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: .shift)
        try await eventually { selected(session)?.width == 200 }
        #expect(selected(session)?.width == 200)
        editor.cancel()
    }

    /// Invert selects everything but the colors picked; Fuzziness is held to the Mac's 0–200.
    @Test func invertAndFuzziness() async throws {
        let (window, controller, session, canvas) = try await shownWindow()
        defer { window.isHidden = true }
        let editor = try await open(in: controller)
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(red, of: session), keys: [])
        try await eventually { selected(session) != nil }
        editor.setInvert(true)
        try await eventually { selected(session)?.minX == 100 }
        #expect(selected(session) == CGRect(x: 100, y: 0, width: 100, height: 100))
        editor.setFuzziness(500)
        #expect(session.colorRange?.fuzziness == 200)
        editor.setFuzziness(12.4)
        #expect(session.colorRange?.fuzziness == 12)
        editor.cancel()
    }

    /// Cancel puts back the selection there was, with nothing to undo; so does Escape.
    @Test func cancelPutsBackTheSelection() async throws {
        let (window, controller, session, canvas) = try await shownWindow()
        defer { window.isHidden = true }
        session.selectAll()
        let before = session.history.undoName
        var editor = try await open(in: controller)
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: [])
        try await eventually { selected(session)?.minX == 100 }
        try button("Cancel", in: editor).sendActions(for: .primaryActionTriggered)
        #expect(session.colorRange == nil)
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(session.history.undoName == before)
        try await eventually { controller.presentedViewController == nil }

        editor = try await open(in: controller)
        _ = canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: [])
        let escape = try #require(controller.keyCommands?.first { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty })
        try #require(controller.canPerformAction(try #require(escape.action), withSender: escape))
        controller.perform(escape.action, with: escape)
        #expect(session.colorRange == nil)
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 200, height: 100))
        _ = editor
        try await eventually { controller.presentedViewController == nil }
    }

    /// A touch a second finger takes over, to zoom or move the canvas, puts back the colors picked before it, and the
    /// selection they make: a pinch's first finger would otherwise have picked the color where it landed.
    @Test func aPinchPutsBackTheColorsPicked() async throws {
        let (window, controller, session, canvas) = try await shownWindow()
        defer { window.isHidden = true }
        session.selectAll()
        let editor = try await open(in: controller)
        // Before any color is picked, the selection there was comes back.
        #expect(canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: []))
        try await eventually { selected(session)?.minX == 100 }
        canvas.colorRangeSamplingEnded(cancelled: true)
        #expect(session.colorRange?.include.isEmpty == true)
        try await eventually { selected(session)?.width == 200 }
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 200, height: 100))

        // After one, that color's selection.
        #expect(canvas.colorRangeSamplingBegan(at: try onCanvas(red, of: session), keys: []))
        canvas.colorRangeSamplingEnded(cancelled: false)
        try await eventually { selected(session) == CGRect(x: 0, y: 0, width: 100, height: 100) }
        let picked = try #require(session.colorRange.map { ($0.include, $0.exclude) })
        #expect(canvas.colorRangeSamplingBegan(at: try onCanvas(blue, of: session), keys: .shift))
        try await eventually { selected(session)?.width == 200 }
        canvas.colorRangeSamplingEnded(cancelled: true)
        #expect(session.colorRange?.include == picked.0 && session.colorRange?.exclude == picked.1)
        try await eventually { selected(session)?.width == 100 }
        #expect(selected(session) == CGRect(x: 0, y: 0, width: 100, height: 100))
        editor.cancel()
        try await eventually { controller.presentedViewController == nil }
    }

    /// While it's open the layers wait, as an adjustment's editor holds them, and a touch with Space held still moves the
    /// canvas rather than picking.
    @Test func theLayersWaitAndSpaceStillPans() async throws {
        let (window, controller, session, canvas) = try await shownWindow()
        defer { window.isHidden = true }
        let editor = try await open(in: controller)
        #expect(canvas.editHoldsTheLayers)
        canvas.spaceHeld = true
        #expect(!canvas.colorRangeSamplingBegan(at: try onCanvas(red, of: session), keys: []))
        canvas.spaceHeld = false
        editor.cancel()
        try await eventually { controller.presentedViewController == nil }
    }
}
