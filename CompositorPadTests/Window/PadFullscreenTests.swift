import Testing
import UIKit
@testable import Compositor

/// View › Toggle Fullscreen (F) on iPad, as the Mac's: the canvas alone on black, filling the window, with the toolbar,
/// the tab strip, the options bar, the tool rail, the Layers panel and the status bar put away. F again, Escape with
/// nothing to cancel, or the button left in the corner for a finger brings them back.
@MainActor struct PadFullscreenTests {
    private func shownWindow() async throws -> (window: UIWindow, controller: EditorWindowController, session: EditorSession) {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let controller = EditorWindowController()
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let session = try #require(controller.activeTab?.session)
        session.createNewProject(width: 200, height: 100)
        let context = try BrushRaster.context(width: 200, height: 100, mask: false)
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        return (window, controller, session)
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// The bars and panels a fullscreen canvas puts away, as shown now.
    private func chrome(of controller: EditorWindowController) throws -> [UIView] {
        [try #require(views(ToolRailView.self, in: controller.view).first), try #require(views(ToolOptionsBar.self, in: controller.view).first),
         try #require(views(LayersPanelView.self, in: controller.view).first), try #require(views(StatusBarView.self, in: controller.view).first)]
    }

    private func exitButton(in controller: EditorWindowController) throws -> UIButton {
        try #require(views(UIButton.self, in: controller.view).first { $0.accessibilityLabel == "Exit Fullscreen" })
    }

    private func toggle(of bar: MenuBarModel) throws -> UICommand {
        try #require(bar.menu(titled: "View")?.commands.first { $0.title == "Toggle Fullscreen" })
    }

    /// F puts everything but the canvas away, the canvas filling the window, on black; F again brings it all back.
    @Test func fPutsAwayEverythingButTheCanvas() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        let bar = MenuBarModel.built(by: AppDelegate())
        let toggle = try toggle(of: bar)
        #expect((toggle as? UIKeyCommand)?.input == "f" && (toggle as? UIKeyCommand)?.modifierFlags == [])
        #expect(controller.canPerformAction(toggle.action, withSender: toggle))
        #expect(try exitButton(in: controller).isHidden)

        controller.perform(toggle.action, with: toggle)
        #expect(session.canvasOnly)
        controller.updatePropertiesIfNeeded()
        controller.view.layoutIfNeeded()
        #expect(try chrome(of: controller).allSatisfy(\.isHidden))
        #expect(controller.navigationController?.isNavigationBarHidden == true)
        #expect(try !exitButton(in: controller).isHidden)
        let canvas = try #require(controller.activeTab?.canvas)
        try await eventually { canvas.convert(canvas.bounds, to: nil) == window.bounds }
        #expect(canvas.convert(canvas.bounds, to: nil) == window.bounds)
        #expect(canvas.backgroundColor == .black)
        let shown = try #require(toggle.copy() as? UICommand)
        controller.validate(shown)
        #expect(shown.state == .on)

        controller.perform(toggle.action, with: toggle)
        #expect(!session.canvasOnly)
        controller.updatePropertiesIfNeeded()
        controller.view.layoutIfNeeded()
        #expect(try chrome(of: controller).allSatisfy { !$0.isHidden })
        #expect(controller.navigationController?.isNavigationBarHidden == false)
        #expect(try exitButton(in: controller).isHidden)
        #expect(canvas.backgroundColor != .black)
    }

    /// The button in the corner brings everything back, for a finger without a keyboard.
    @Test func theButtonBringsItBack() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.canvasOnly = true
        controller.updatePropertiesIfNeeded()
        try exitButton(in: controller).sendActions(for: .primaryActionTriggered)
        #expect(!session.canvasOnly)
        controller.updatePropertiesIfNeeded()
        #expect(try chrome(of: controller).allSatisfy { !$0.isHidden })
    }

    /// Escape leaves it once there's nothing else for Escape to cancel, as on the Mac: a crop being set goes first.
    @Test func escapeLeavesItOnceNothingElseIsCancelled() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.canvasOnly = true
        session.selectTool(.crop)
        session.cropRect = CGRect(x: 10, y: 10, width: 50, height: 50)
        let escape = try #require(controller.keyCommands?.first { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty })
        let action = try #require(escape.action)
        #expect(controller.canPerformAction(action, withSender: escape))
        controller.perform(action, with: escape)
        #expect(session.cropRect == nil && session.canvasOnly)
        #expect(controller.canPerformAction(action, withSender: escape))
        controller.perform(action, with: escape)
        #expect(!session.canvasOnly)
        // With nothing to cancel and not fullscreen, Escape is the field's or nobody's.
        #expect(!controller.canPerformAction(action, withSender: escape))
    }

    /// Not while an F belongs elsewhere, as on the Mac: a field or text being typed, or an editor open.
    @Test func notWhileAnFBelongsElsewhere() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        let toggle = try toggle(of: MenuBarModel.built(by: AppDelegate()))
        session.beginLevels()
        try #require(session.levels != nil)
        #expect(!controller.canPerformAction(toggle.action, withSender: toggle))
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }

        let field = UITextField()
        controller.view.addSubview(field)
        defer { field.removeFromSuperview() }
        try #require(field.becomeFirstResponder())
        #expect(controller.isTyping)
        #expect(!controller.canPerformAction(toggle.action, withSender: toggle))
        field.resignFirstResponder()
        #expect(controller.canPerformAction(toggle.action, withSender: toggle))
    }
}
