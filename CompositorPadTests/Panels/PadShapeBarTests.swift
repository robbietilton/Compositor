import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// The Shape bar, as the Mac's since 1.6.12: a rectangle's or ellipse's Fill, Stroke and its width, a rectangle's Radius
/// and Smooth Corners, a line's Color, Width, Style and Cap. With a shape selected it shows and changes that shape;
/// otherwise it sets the next one. Fill and Stroke pick their colors in the system's picker, the canvas following.
@MainActor struct PadShapeBarTests {
    /// A 400 × 300 canvas with one layer on it, and the Shape tool in hand.
    private func session(_ kind: ShapeKind = .rectangle) throws -> EditorSession {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 400, height: 300), backingScale: 1, documentSize: nil)
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        session.selectTool(.shape)
        session.shapeKind = kind
        return session
    }

    /// A shape dragged out from (40, 40) to (200, 160), selected, as the Shape tool leaves it.
    private func drawShape(in session: EditorSession) throws -> UUID {
        session.beginShape(at: CGPoint(x: 40, y: 40))
        session.dragShape(to: CGPoint(x: 200, y: 160), square: false, fromCenter: false)
        session.finishShape()
        let id = try #require(session.activeLayerID)
        #expect(session.activeLayer?.liveShape != nil)
        return id
    }

    private func bar(for session: EditorSession) -> ToolOptionsBar {
        let bar = ToolOptionsBar(frame: CGRect(x: 0, y: 0, width: 2400, height: ToolOptionsBar.height))
        bar.session = session
        bar.updatePropertiesIfNeeded()
        bar.layoutIfNeeded()
        return bar
    }

    private func refresh(_ bar: ToolOptionsBar) {
        bar.setNeedsUpdateProperties()
        bar.updatePropertiesIfNeeded()
        bar.layoutIfNeeded()
    }

    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    private func labels(in bar: UIView) -> [String] { views(UILabel.self, in: bar).compactMap(\.text) }

    private func field(_ caption: String, in bar: UIView) -> SliderField? {
        views(SliderField.self, in: bar).first { $0.caption.text == caption }
    }

    private func control(_ label: String, in bar: UIView) -> UIControl? {
        views(UIControl.self, in: bar).first { $0.accessibilityLabel == label }
    }

    /// Whether the views come in this order along the bar.
    private func inOrder(_ shown: UIView..., in bar: UIView) -> Bool {
        let all = views(UIView.self, in: bar)
        let places = shown.compactMap { view in all.firstIndex { $0 === view } }
        return places.count == shown.count && places == places.sorted()
    }

    /// A rectangle's bar: Fill, then Stroke with its width, then Radius and Smooth Corners, as the Mac's.
    @Test func aRectanglesBarHasFillStrokeAndRadius() throws {
        let session = try session()
        let bar = bar(for: session)
        let fill = try #require(control("Fill color", in: bar))
        let stroke = try #require(control("Stroke color", in: bar))
        let width = try #require(field("Width", in: bar))
        let radius = try #require(field("Radius", in: bar))
        #expect(labels(in: bar).contains("Fill") && labels(in: bar).contains("Stroke"))
        #expect(inOrder(fill, stroke, width, radius, in: bar))
        // The slider covers everyday widths, 0–50; typing reaches 5000, as on the Mac.
        #expect(views(UISlider.self, in: width).first.map { [$0.minimumValue, $0.maximumValue] } == [0, 50])
        width.onChange(12)
        #expect(session.shapeStrokeWidth == 12)

        session.shapeKind = .ellipse
        refresh(bar)
        #expect(control("Stroke color", in: bar) != nil && field("Radius", in: bar) == nil)
    }

    /// A line's bar: Color, Width, Style and Cap, and no stroke, as the Mac's.
    @Test func aLinesBarHasColorWidthStyleAndCap() throws {
        let session = try session(.line)
        let bar = bar(for: session)
        #expect(labels(in: bar).contains("Color") && !labels(in: bar).contains("Fill"))
        #expect(control("Fill color", in: bar) != nil && control("Stroke color", in: bar) == nil)
        let width = try #require(field("Width", in: bar))
        #expect(views(UISlider.self, in: width).first.map { [$0.minimumValue, $0.maximumValue] } == [1, 50])
        let style = try #require(control("Style", in: bar) as? UIButton)
        let cap = try #require(control("Cap", in: bar) as? UIButton)
        #expect(inOrder(width, style, cap, in: bar))
        let styles = try #require(style.menu?.children.compactMap { $0 as? UIAction })
        #expect(styles.map(\.title) == ShapeLineStyle.allCases.map(\.rawValue) && styles.allSatisfy { $0.image != nil })
        let caps = try #require(cap.menu?.children.compactMap { $0 as? UIAction })
        #expect(caps.map(\.title) == ShapeLineCap.allCases.map(\.rawValue))
        let dashed = try #require(styles.first { $0.title == ShapeLineStyle.dashed.rawValue })
        dashed.performWithSender(nil, target: nil)
        #expect(session.shapeLineStyle == .dashed)
    }

    /// Style and Cap are captioned before their menus, the Cap's naming its choice beside its drawing, and both show
    /// they open a menu, as the Mac's pop-up buttons do.
    @Test func aLinesStyleAndCapAreCaptionedAsTheMacs() throws {
        let session = try session(.line)
        let bar = bar(for: session)
        let style = try #require(control("Style", in: bar) as? UIButton)
        let cap = try #require(control("Cap", in: bar) as? UIButton)
        let captions = views(UILabel.self, in: bar).filter { $0.text == "Style" || $0.text == "Cap" }
        #expect(captions.map(\.text) == ["Style", "Cap"])
        if captions.count == 2 { #expect(inOrder(captions[0], style, captions[1], cap, in: bar)) }
        #expect(cap.configuration?.title == session.displayedLineCap.rawValue && style.configuration?.title == nil)
        #expect(style.configuration?.indicator == .popup && cap.configuration?.indicator == .popup)
        session.setDisplayedLineCap(.round)
        refresh(bar)
        #expect(cap.configuration?.title == ShapeLineCap.round.rawValue)
    }

    /// With a rectangle selected, the bar shows its stroke and radius and changes them, each change one step to undo.
    @Test func theBarChangesTheSelectedRectangle() throws {
        let session = try session()
        let id = try drawShape(in: session)
        let bar = bar(for: session)
        func style() -> LayerShapeStyle? { session.document?.layers.first { $0.id == id }?.liveShape?.style }
        let width = try #require(field("Width", in: bar))
        width.onChange(6)
        #expect(style()?.strokeWidth == 6)
        let radius = try #require(field("Radius", in: bar))
        radius.onChange(10)
        #expect(style()?.cornerRadius == 10)
        session.undo()
        #expect(style()?.cornerRadius == 0 && style()?.strokeWidth == 6)
        session.undo()
        #expect((style()?.strokeWidth ?? 0) == 0)
        // What the bar shows comes back with them.
        refresh(bar)
        #expect(field("Width", in: bar).flatMap { views(NumberField.self, in: $0).first?.field.text } == "0")
    }

    /// A slider dragged across the selected shape's stroke width is one step to undo, as on the Mac.
    @Test func aDragAcrossTheStrokeWidthIsOneStep() throws {
        let session = try session()
        let id = try drawShape(in: session)
        let bar = bar(for: session)
        let width = try #require(field("Width", in: bar))
        width.onStart()
        for value in [2.0, 5, 9] { width.onChange(value) }
        width.onFinish()
        #expect(session.document?.layers.first { $0.id == id }?.liveShape?.style.strokeWidth == 9)
        session.undo()
        #expect((session.document?.layers.first { $0.id == id }?.liveShape?.style.strokeWidth ?? 0) == 0)
    }

    /// The Fill swatch shows the color the next shape will be, which a fill picked in the bar sets until the
    /// foreground changes.
    @Test func theFillSwatchShowsTheNextShapesColor() throws {
        let session = try session()
        let bar = bar(for: session)
        let fill = try #require(control("Fill color", in: bar) as? ColorSwatchButton)
        session.shapeFillChoice = (PaletteColor(red: 0, green: 0, blue: 1), session.foregroundColor)
        refresh(bar)
        #expect(fill.color == PaletteColor(red: 0, green: 0, blue: 1))
    }

    // MARK: Picking colors in the window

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
        session.createNewProject(width: 400, height: 300)
        session.selectTool(.shape)
        session.shapeKind = .rectangle
        return (window, controller, session)
    }

    private func cleanUp(_ window: UIWindow, _ controller: EditorWindowController) async {
        controller.presentedViewController?.dismiss(animated: false)
        for tab in controller.tabs { await tab.close() }
        window.isHidden = true
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Taps the window's Fill or Stroke swatch and waits for the picker it shows.
    private func pick(_ label: String, in controller: EditorWindowController) async throws -> UIColorPickerViewController {
        controller.updatePropertiesIfNeeded()
        let bar = try #require(views(ToolOptionsBar.self, in: controller.view).first)
        bar.updatePropertiesIfNeeded()
        let swatch = try #require(control(label, in: bar))
        swatch.sendActions(for: .primaryActionTriggered)
        controller.updatePropertiesIfNeeded()
        try await eventually { controller.presentedViewController is UIColorPickerViewController }
        return try #require(controller.presentedViewController as? UIColorPickerViewController)
    }

    private func choose(_ color: UIColor, in picker: UIColorPickerViewController) {
        picker.selectedColor = color
        picker.delegate?.colorPickerViewController?(picker, didSelect: color, continuously: false)
    }

    /// A tap off the picker, which is its OK.
    private func tapOff(_ picker: UIColorPickerViewController) {
        if let presentation = picker.presentationController {
            presentation.delegate?.presentationControllerDidDismiss?(presentation)
        }
        picker.dismiss(animated: false)
    }

    /// The selected rectangle's Fill: the canvas shows the color as it's picked, and a tap off the picker keeps it as
    /// one step to undo.
    @Test func pickingTheSelectedShapesFillPreviewsItAndKeepsIt() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { Task { await cleanUp(window, controller) } }
        let id = try drawShape(in: session)
        let picker = try await pick("Fill color", in: controller)
        guard case .shapeFill(let layerID) = session.colorPicker?.target else { Issue.record("Not the shape's fill"); return }
        #expect(layerID == id)
        choose(UIColor(red: 1, green: 0, blue: 0, alpha: 1), in: picker)
        #expect(session.shapeColorPreview?.layerID == id)
        tapOff(picker)
        #expect(session.colorPicker == nil && session.shapeColorPreview == nil)
        let color = try #require(session.document?.layers.first { $0.id == id }?.liveShape?.style)
        #expect(color.red > 0.95 && color.green < 0.05 && color.blue < 0.05)
        session.undo()
        let back = try #require(session.document?.layers.first { $0.id == id }?.liveShape?.style)
        #expect(back.red < 0.95)
    }

    /// Escape puts the color back, as the Mac picker's Cancel does: nothing to undo, nothing left previewed.
    @Test func escapePutsTheShapesColorBack() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { Task { await cleanUp(window, controller) } }
        let id = try drawShape(in: session)
        let before = try #require(session.document?.layers.first { $0.id == id }?.liveShape?.style)
        let picker = try await pick("Stroke color", in: controller)
        choose(UIColor(red: 0, green: 1, blue: 0, alpha: 1), in: picker)
        let command = try #require(controller.keyCommands?.first { $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty })
        let action = try #require(command.action)
        try #require(controller.canPerformAction(action, withSender: command))
        controller.perform(action, with: command)
        #expect(session.colorPicker == nil && session.shapeColorPreview == nil)
        #expect(session.document?.layers.first { $0.id == id }?.liveShape?.style == before)
        controller.updatePropertiesIfNeeded()
        try await eventually { controller.presentedViewController == nil }
        #expect(controller.presentedViewController == nil)
    }

    /// With no shape selected, Fill sets the foreground, starting from the color the swatch shows, and leaves no
    /// picking behind once the picker goes.
    @Test func fillWithNothingSelectedSetsTheForeground() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { Task { await cleanUp(window, controller) } }
        // The new canvas's own layer is no shape.
        #expect(session.editingShapeLayer == nil)
        let picker = try await pick("Fill color", in: controller)
        choose(UIColor(red: 0, green: 0, blue: 1, alpha: 1), in: picker)
        tapOff(picker)
        #expect(session.colorPicker == nil)
        #expect(session.foregroundColor.blue > 0.95 && session.foregroundColor.red < 0.05)
    }

    /// Undo while the picker is up ends the picking without keeping it, and the picker goes.
    @Test func undoEndsTheShapesPicking() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { Task { await cleanUp(window, controller) } }
        let id = try drawShape(in: session)
        let picker = try await pick("Fill color", in: controller)
        choose(UIColor(red: 1, green: 0, blue: 0, alpha: 1), in: picker)
        session.undo()
        controller.updatePropertiesIfNeeded()
        try await eventually { controller.presentedViewController == nil }
        #expect(session.colorPicker == nil && session.shapeColorPreview == nil)
        #expect(controller.presentedViewController == nil)
        _ = id
    }
}
