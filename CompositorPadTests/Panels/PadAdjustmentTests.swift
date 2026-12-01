import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// Adjustments on iPad: adjustment layers and their editors, as the Mac's panels edit them.
@MainActor struct PadAdjustmentTests {
    /// A 200 × 100 canvas with one gray layer on it.
    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 200, height: 100), backingScale: 1, documentSize: nil)
        session.createDocument(width: 200, height: 100)
        let context = try BrushRaster.context(width: 200, height: 100, mask: false)
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        return session
    }

    /// The input triangles keep black and white a level apart, and the gray one sets gamma by where it stands between
    /// them: halfway is 1, a quarter of the way is 2.
    @Test func theLevelsTrianglesSetTheInputRange() {
        var range = LevelRange()
        range = LevelsEditorController.range(range, input: 0, at: 30.4)
        #expect(range.black == 30)
        range = LevelsEditorController.range(range, input: 2, at: 10)
        #expect(range.white == 31)
        range = LevelRange(black: 0, gamma: 1, white: 200)
        #expect(abs(LevelsEditorController.range(range, input: 1, at: 100).gamma - 1) < 0.0001)
        #expect(abs(LevelsEditorController.range(range, input: 1, at: 50).gamma - 2) < 0.0001)
    }

    /// A press grabs the nearest point within reach, or else adds one there; a dragged point keeps between its
    /// neighbors, and the end points move only up and down, as on the Mac.
    @Test func aCurveIsShapedAsOnTheMac() {
        var points = [CurvePoint(x: 0, y: 0), CurvePoint(x: 255, y: 255)]
        let added = CurveEditing.press(&points, x: 128, y: 160)
        #expect(added == 1)
        #expect(points.count == 3)
        #expect(CurveEditing.press(&points, x: 132, y: 150) == 1)
        #expect(points.count == 3)
        CurveEditing.drag(&points, index: 1, x: 300, y: 170)
        #expect(points[1] == CurvePoint(x: 254, y: 170))
        CurveEditing.drag(&points, index: 0, x: 60, y: 20)
        #expect(points[0] == CurvePoint(x: 0, y: 20))
        // No room right by an end.
        #expect(CurveEditing.press(&points, x: 0.5, y: 200, reach: 0) == nil)
    }

    /// A new Levels layer opens its editor on the pixels beneath it; OK keeps what was set, as one step to undo.
    @Test func aLevelsLayerIsEditedAndKept() async throws {
        let session = try session()
        session.addAdjustment(.levels)
        let id = try #require(session.adjustmentEditingID)
        await session.beginAdjustmentEditing(id)

        let editor = try #require(AdjustmentEditors.editor(for: session) as? LevelsEditorController)
        editor.loadViewIfNeeded()
        #expect(editor.isOpen)
        var settings = try #require(session.levels?.settings)
        settings.current = LevelsEditorController.range(settings.current, input: 0, at: 40)
        session.updateLevels(settings, preview: true)
        await session.commitLevels()

        #expect(!editor.isOpen)
        #expect(session.adjustmentEditingID == nil)
        #expect(session.document?.layers.first { $0.id == id }?.adjustment?.levels.ranges[0].black == 40)
        #expect(session.history.undoName == "Edit Levels Adjustment")
    }

    /// Cancel leaves a Hue/Saturation layer as it was.
    @Test func cancelLeavesTheLayerAsItWas() async throws {
        let session = try session()
        session.addAdjustment(.hsv)
        let id = try #require(session.adjustmentEditingID)
        await session.beginAdjustmentEditing(id)
        let editor = try #require(AdjustmentEditors.editor(for: session) as? HueSaturationEditorController)
        editor.loadViewIfNeeded()
        var settings = try #require(session.hueSaturation?.settings)
        settings.hue = 90
        session.updateHueSaturation(settings, preview: true)
        editor.cancel()

        #expect(session.hueSaturation == nil)
        #expect(session.document?.layers.first { $0.id == id }?.adjustment?.resolvedHSV.hue == 0)
    }

    /// Curves applied to a layer's own pixels opens the Curves editor, as Image › Curves does.
    @Test func curvesFromTheImageMenuOpensItsEditor() throws {
        let session = try session()
        session.beginFilter(.curves)
        #expect(AdjustmentEditors.editor(for: session) is CurvesEditorController)
        session.cancelFilter()
        #expect(AdjustmentEditors.editor(for: session) == nil)
    }

    /// An adjustment the iPad has no editor for yet can't be opened for editing, which would hold the project with
    /// nothing to close it; one it has can.
    @Test func onlyAdjustmentsWithAnEditorOpen() throws {
        let window = EditorWindowController()
        window.loadViewIfNeeded()
        let tab = try #require(window.activeTab)
        tab.session.createNewProject(width: 100, height: 100)
        tab.session.addAdjustment(.invert)
        #expect(!window.canPerformAction(#selector(EditorWindowController.editAdjustment(_:)), withSender: nil))
        tab.session.addAdjustment(.levels)
        tab.session.adjustmentEditingID = nil
        #expect(window.canPerformAction(#selector(EditorWindowController.editAdjustment(_:)), withSender: nil))
    }

    // MARK: Keys

    /// A window controller on the app's screen, its tab in front holding a 200 × 100 project with a gray layer, once
    /// it has appeared.
    private func shownWindow() async throws -> (window: UIWindow, controller: EditorWindowController, session: EditorSession) {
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
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        return (window, controller, session)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Presses the window's key for `input` with `flags`, as the keyboard does once the window takes it; false when it
    /// doesn't.
    @discardableResult
    private func press(_ input: String, _ flags: UIKeyModifierFlags = [], in controller: UIResponder) -> Bool {
        guard let command = controller.keyCommands?.first(where: { $0.input == input && $0.modifierFlags == flags }),
              let action = command.action, controller.canPerformAction(action, withSender: command) else { return false }
        controller.perform(action, with: command)
        return true
    }

    /// Escape cancels an adjustment's editor and Return applies it, as the Mac's do, though the keyboard is the
    /// canvas's beside it.
    @Test func escapeAndReturnAnswerTheEditor() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        controller.levels(nil)
        try await eventually { controller.presentedViewController is LevelsEditorController }
        try #require(controller.presentedViewController is LevelsEditorController)
        #expect(press(UIKeyCommand.inputEscape, in: controller))
        #expect(session.levels == nil)
        try await eventually { controller.presentedViewController == nil }

        controller.levels(nil)
        try await eventually { controller.presentedViewController is LevelsEditorController }
        var settings = try #require(session.levels?.settings)
        settings.current = LevelsEditorController.range(settings.current, input: 0, at: 40)
        session.updateLevels(settings, preview: true)
        #expect(press("\r", in: controller))
        try await eventually { session.levels == nil }
        #expect(session.history.undoName == "Levels")
        try await eventually { controller.presentedViewController == nil }
    }

    /// Option-P turns Levels' preview off and on, as on the Mac; Curves has no such key, and Escape cancels it too.
    @Test func optionPTurnsLevelsPreviewOffAndOn() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        controller.levels(nil)
        try await eventually { controller.presentedViewController is LevelsEditorController }
        #expect(session.levels?.preview == true)
        #expect(press("p", .alternate, in: controller))
        #expect(session.levels?.preview == false)
        #expect(press("p", .alternate, in: controller))
        #expect(session.levels?.preview == true)
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }

        controller.curves(nil)
        try await eventually { controller.presentedViewController is CurvesEditorController }
        #expect(!press("p", .alternate, in: controller))
        #expect(press(UIKeyCommand.inputEscape, in: controller))
        #expect(session.filterEdit == nil)
        try await eventually { controller.presentedViewController == nil }
    }

    /// The views of `type` in `view`, depth first.
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    /// The `index`th of the editor's fields that shows, with the keyboard, once the editor has settled.
    private func focusedField(_ index: Int, in editor: AdjustmentEditorController) async throws -> NumberField {
        func field() -> NumberField? {
            editor.view.layoutIfNeeded()
            let fields = views(NumberField.self, in: editor.view).filter { $0.window != nil && $0.field.bounds.width > 0 }
            return fields.indices.contains(index) ? fields[index] : nil
        }
        try await eventually { field()?.field.becomeFirstResponder() == true }
        let found = try #require(field())
        try #require(found.field.isFirstResponder)
        return found
    }

    /// Escape in one of the editor's own fields cancels it, as on the Mac, where the field passes it to Cancel.
    @Test func escapeInAnEditorsFieldCancelsIt() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.beginHueSaturation()
        try await eventually { controller.presentedViewController is HueSaturationEditorController }
        let editor = try #require(controller.presentedViewController as? HueSaturationEditorController)
        _ = try await focusedField(1, in: editor)
        #expect(press(UIKeyCommand.inputEscape, in: editor))
        #expect(session.hueSaturation == nil)
        try await eventually { controller.presentedViewController == nil }
    }

    /// Return in one of Hue/Saturation's fields applies it with the value typed, as on the Mac.
    @Test func returnInHueSaturationsFieldsAppliesIt() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.beginHueSaturation()
        try await eventually { controller.presentedViewController is HueSaturationEditorController }
        let editor = try #require(controller.presentedViewController as? HueSaturationEditorController)
        // Hue, Saturation, then Lightness.
        let lightness = try await focusedField(2, in: editor)
        lightness.field.text = "40"
        lightness.field.sendActions(for: .editingChanged)
        _ = lightness.field.delegate?.textFieldShouldReturn?(lightness.field)
        try await eventually { session.hueSaturation == nil }
        #expect(session.hueSaturation == nil)
        #expect(session.history.undoName == "Hue/Saturation")
        let context = try BrushRaster.copy(try #require(session.activeLayer?.asset?.image))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[50 * context.bytesPerRow + 100 * 4] > 160)
        try await eventually { controller.presentedViewController == nil }
    }

    /// Return in one of Levels' fields only ends the typing, as on the Mac, where the field keeps it.
    @Test func returnInLevelsFieldsKeepsItOpen() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        controller.levels(nil)
        try await eventually { controller.presentedViewController is LevelsEditorController }
        let editor = try #require(controller.presentedViewController as? LevelsEditorController)
        let field = try await focusedField(0, in: editor)
        _ = field.field.delegate?.textFieldShouldReturn?(field.field)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.levels != nil && controller.presentedViewController is LevelsEditorController)
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }
    }

    // MARK: Effects

    /// Levels, Hue/Saturation and Invert, applied to a layer's own pixels from the Image menu, keep its effects, as on
    /// the Mac.
    @Test func adjustingALayersPixelsKeepsItsEffects() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        let effects = LayerEffects(stroke: StrokeEffect(size: 4), shadow: ShadowEffect(distance: 20, blur: 10))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].effects = effects

        controller.levels(nil)
        try await eventually { controller.presentedViewController is LevelsEditorController }
        var levels = try #require(session.levels?.settings)
        levels.current = LevelsEditorController.range(levels.current, input: 0, at: 40)
        session.updateLevels(levels, preview: true)
        #expect(press("\r", in: controller))
        try await eventually { session.levels == nil }
        #expect(session.history.undoName == "Levels")
        #expect(session.activeLayer?.effects == effects)
        try await eventually { controller.presentedViewController == nil }

        controller.hueSaturation(nil)
        try await eventually { controller.presentedViewController is HueSaturationEditorController }
        var hue = try #require(session.hueSaturation?.settings)
        hue.lightness = 40
        session.updateHueSaturation(hue, preview: true)
        #expect(press("\r", in: controller))
        try await eventually { session.hueSaturation == nil }
        #expect(session.history.undoName == "Hue/Saturation")
        #expect(session.activeLayer?.effects == effects)
        try await eventually { controller.presentedViewController == nil }

        controller.invertPixels(nil)
        try await eventually { session.history.undoName == "Invert" }
        #expect(session.history.undoName == "Invert")
        #expect(session.activeLayer?.effects == effects)
    }

    // MARK: Layout

    /// The editor of `type` the window shows, once it shows it.
    private func editor<T: AdjustmentEditorController>(_ type: T.Type, over controller: EditorWindowController) async throws -> T {
        try await eventually { controller.presentedViewController is T }
        let editor = try #require(controller.presentedViewController as? T)
        editor.view.layoutIfNeeded()
        return editor
    }

    /// The titles of the buttons in the row holding the one titled `title`, in order.
    private func rowTitles(holding title: String, in editor: UIViewController) throws -> [String] {
        let button = try #require(views(UIButton.self, in: editor.view).first { $0.configuration?.title == title }, "\(title)")
        let row = try #require(button.superview as? UIStackView)
        return row.arrangedSubviews.compactMap { ($0 as? UIButton)?.configuration?.title }
    }

    /// The titles of every button in `editor`.
    private func buttonTitles(in editor: UIViewController) -> [String] {
        views(UIButton.self, in: editor.view).compactMap { $0.configuration?.title }
    }

    /// Whether `editor` shows a label reading `text`, none of its own or its containers' hidden.
    private func shows(_ text: String, in editor: UIViewController) -> Bool {
        views(UILabel.self, in: editor.view).contains { label in
            guard label.text == text else { return false }
            var view: UIView? = label
            while let current = view, current !== editor.view {
                if current.isHidden { return false }
                view = current.superview
            }
            return true
        }
    }

    /// Each editor lays out as its Mac panel: its own controls, then Preview in the row the Mac gives it, then Cancel and
    /// OK apart along the foot. Curves resets its curve among its own controls.
    @Test func editorsLayOutAsTheMac() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        controller.levels(nil)
        let levels = try await editor(LevelsEditorController.self, over: controller)
        #expect(try rowTitles(holding: "Preview", in: levels) == ["Preview", "Reset"])
        #expect(try rowTitles(holding: "OK", in: levels) == ["Cancel", "OK"])
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }

        session.beginHueSaturation()
        let hue = try await editor(HueSaturationEditorController.self, over: controller)
        #expect(try rowTitles(holding: "Preview", in: hue) == ["Colorize", "Preview", "Reset"])
        #expect(try rowTitles(holding: "OK", in: hue) == ["Cancel", "OK"])
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }

        controller.curves(nil)
        let curves = try await editor(CurvesEditorController.self, over: controller)
        #expect(try rowTitles(holding: "Preview", in: curves) == ["Preview"])
        #expect(try rowTitles(holding: "OK", in: curves) == ["Cancel", "OK"])
        let titles = buttonTitles(in: curves)
        #expect(titles.contains("Reset all") && titles.contains("Remove point") && !titles.contains("Reset"))
        session.cancelFilter()
        try await eventually { controller.presentedViewController == nil }
    }

    /// Hue/Saturation and Curves say when the selection limits them, as the Mac's do, but not on an adjustment layer,
    /// which a selection doesn't limit; Levels says which pixels its histogram reads instead.
    @Test func editorsSayWhenTheSelectionLimitsThem() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.selectAll()
        session.beginHueSaturation()
        let hue = try await editor(HueSaturationEditorController.self, over: controller)
        #expect(shows("Limited to the selection", in: hue))
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }

        controller.curves(nil)
        let curves = try await editor(CurvesEditorController.self, over: controller)
        #expect(shows("Limited to the selection", in: curves))
        session.cancelFilter()
        try await eventually { controller.presentedViewController == nil }

        controller.levels(nil)
        let levels = try await editor(LevelsEditorController.self, over: controller)
        #expect(!shows("Limited to the selection", in: levels))
        #expect(shows("Original pixels · selection and alpha-weighted histogram", in: levels))
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }

        session.addAdjustment(.hsv)
        let layer = try await editor(HueSaturationEditorController.self, over: controller)
        #expect(session.selection != nil && !shows("Limited to the selection", in: layer))
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    /// While OK applies the edit, Levels shows a spinner by it and Curves says "Applying…", as their Mac panels do, and
    /// neither takes a touch meanwhile.
    @Test func applyingShowsWhatTheMacShows() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        func spinning(_ editor: UIViewController) -> Bool {
            views(UIActivityIndicatorView.self, in: editor.view).contains { $0.isAnimating && !$0.isHidden }
        }
        controller.levels(nil)
        let levels = try await editor(LevelsEditorController.self, over: controller)
        #expect(!spinning(levels))
        session.levels?.committing = true
        try await eventually { spinning(levels) }
        #expect(spinning(levels) && !shows("Applying…", in: levels) && !levels.view.isUserInteractionEnabled)
        session.levels?.committing = false
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }

        controller.curves(nil)
        let curves = try await editor(CurvesEditorController.self, over: controller)
        #expect(!spinning(curves) && !shows("Applying…", in: curves))
        session.filterEdit?.committing = true
        try await eventually { shows("Applying…", in: curves) }
        #expect(spinning(curves) && shows("Applying…", in: curves) && !curves.view.isUserInteractionEnabled)
        session.filterEdit?.committing = false
        session.cancelFilter()
        try await eventually { controller.presentedViewController == nil }
    }

    /// Whether the editor's button titled `title` has its own height, not squashed to fit.
    private func keepsItsHeight(_ title: String, in editor: UIViewController) throws -> Bool {
        let button = try #require(views(UIButton.self, in: editor.view).first { $0.configuration?.title == title })
        return button.bounds.height >= button.intrinsicContentSize.height - 0.5
    }

    /// An editor given less room than it needs scrolls, its Cancel and OK still in view, as the keyboard or a short
    /// window would otherwise push them off; its controls keep their size.
    @Test func aTallEditorScrolls() throws {
        let session = try session()
        session.beginLevels()
        let editor = LevelsEditorController(session: session)
        editor.loadViewIfNeeded()
        editor.view.frame = CGRect(x: 0, y: 0, width: 440, height: 1200)
        editor.view.layoutIfNeeded()
        let tall = editor.preferredContentSize.height
        try #require(tall > 400)
        editor.view.frame.size.height = 300
        editor.view.layoutIfNeeded()
        let scroll = try #require(views(UIScrollView.self, in: editor.view).first)
        #expect(scroll.contentSize.height > scroll.bounds.height + 50)
        let ok = try #require(views(UIButton.self, in: editor.view).first { $0.configuration?.title == "OK" })
        #expect(ok.convert(ok.bounds, to: editor.view).maxY <= 300)
        #expect(try keepsItsHeight("Preview", in: editor) && keepsItsHeight("Reset", in: editor))
        // A little short, too.
        editor.view.frame.size.height = tall - 20
        editor.view.layoutIfNeeded()
        #expect(try keepsItsHeight("Preview", in: editor) && keepsItsHeight("Reset", in: editor))
        #expect(scroll.contentSize.height > scroll.bounds.height)
        #expect(editor.preferredContentSize.height == tall)
        session.cancelLevels()
    }

    /// An editor that scrolls leaves a drag that starts on a curve, a Levels triangle or a band handle to it, and
    /// doesn't hold the touch back first; the editor still scrolls from anywhere else.
    @Test func aScrollingEditorLeavesItsDragsToThem() throws {
        let session = try session()
        session.beginFilter(.curves)
        let editor = CurvesEditorController(session: session)
        editor.loadViewIfNeeded()
        let scroll = try #require(views(UIScrollView.self, in: editor.view).first)
        #expect(!scroll.delaysContentTouches)
        #expect(!scroll.touchesShouldCancel(in: try #require(views(CurveView.self, in: editor.view).first)))
        #expect(!scroll.touchesShouldCancel(in: LevelsHandlesView(count: 3)) && !scroll.touchesShouldCancel(in: BandView()))
        #expect(scroll.touchesShouldCancel(in: UIView()))
        session.cancelFilter()
    }

    /// The room the popover keeps for its arrow, at the editor's top, counts in the editor's height, so the controls
    /// don't scroll for it.
    @Test func theArrowsRoomCounts() async throws {
        let session = try session()
        session.beginLevels()
        let editor = LevelsEditorController(session: session)
        editor.additionalSafeAreaInsets.top = 13
        // In a window, where safe areas count.
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 1200)
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        editor.view.layoutIfNeeded()
        try #require(editor.view.safeAreaInsets.top >= 13)
        let tall = editor.preferredContentSize.height
        window.frame.size.height = tall
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        editor.view.layoutIfNeeded()
        try #require(editor.view.bounds.height == tall)
        let scroll = try #require(views(UIScrollView.self, in: editor.view).first)
        #expect(scroll.contentSize.height <= scroll.bounds.height + 0.5)
        #expect(try keepsItsHeight("Preview", in: editor))
        session.cancelLevels()
    }

    // MARK: Colored sliders

    /// Hue/Saturation's editor, open on the gray layer, laid out.
    private func hueSaturationEditor(_ session: EditorSession) throws -> (HueSaturationEditorController, [SliderField]) {
        session.beginHueSaturation()
        let editor = try #require(AdjustmentEditors.editor(for: session) as? HueSaturationEditorController)
        editor.loadViewIfNeeded()
        editor.view.frame = CGRect(x: 0, y: 0, width: 480, height: 600)
        editor.updatePropertiesIfNeeded()
        editor.view.layoutIfNeeded()
        let rows = views(SliderField.self, in: editor.view)
        try #require(rows.count == 3)
        return (editor, rows)
    }

    /// The Hue slider's track is the hue circle, centered on the range's color, as the Mac's: Reds on red, Greens on
    /// green, and red to red while colorizing.
    @Test func theHueTrackFollowsTheRange() throws {
        let session = try session()
        var (editor, rows) = try hueSaturationEditor(session)
        #expect(rows[0].track == .spectrum(0))
        var settings = try #require(session.hueSaturation?.settings)
        settings.range = .greens
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        #expect(rows[0].track == .spectrum(120))
        session.updateHueSaturation(.colorizeStart, preview: true)
        editor.updatePropertiesIfNeeded()
        rows = views(SliderField.self, in: editor.view)
        #expect(rows.first?.track == .spectrum(180))
        session.cancelHueSaturation()
    }

    /// The Saturation slider runs gray to red on Master, to the range's color on a range, and to the hue being set while
    /// colorizing; Lightness runs black to white.
    @Test func theSaturationAndLightnessTracks() throws {
        let session = try session()
        var (editor, rows) = try hueSaturationEditor(session)
        #expect(rows[1].track == .chroma && rows[2].track == .opposing(.black, .white))
        var settings = try #require(session.hueSaturation?.settings)
        settings.range = .blues
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        #expect(rows[1].track == .saturation(240))
        settings = .colorizeStart
        settings.hue = 30
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        rows = views(SliderField.self, in: editor.view)
        #expect(rows[1].track == .saturation(30))
        // Drawn: the system's track gives way to the colors, gray at the left end and orange at the right, past the thumb.
        let slider = try #require(views(GradientSlider.self, in: rows[1]).first)
        #expect(slider.colors == CameraRawSliderTrack.saturation(30).colors)
        editor.view.layoutIfNeeded()
        let track = slider.trackRect(forBounds: slider.bounds)
        let image = UIGraphicsImageRenderer(bounds: slider.bounds).image { slider.layer.render(in: $0.cgContext) }
        let left = try pixel(image, at: CGPoint(x: track.minX + 3, y: track.midY))
        let right = try pixel(image, at: CGPoint(x: track.maxX - 3, y: track.midY))
        #expect(abs(left.red - left.blue) < 0.08 && left.red > 0.4, "left \(left)")
        #expect(right.red > 0.8 && right.blue < 0.25, "right \(right)")
        session.cancelHueSaturation()
    }

    /// The three rows line up in columns, though Hue's has a unit: the sliders start and end together, so their thumbs
    /// stand one above another at no change, and the fields line up.
    @Test func theSlidersStartTogether() throws {
        let session = try session()
        let (editor, rows) = try hueSaturationEditor(session)
        let sliders = rows.compactMap { views(UISlider.self, in: $0).first }.map { $0.convert($0.bounds, to: editor.view) }
        let fields = rows.compactMap { views(UITextField.self, in: $0).first }.map { $0.convert($0.bounds, to: editor.view) }
        #expect(sliders.count == 3 && Set(sliders.map(\.minX)).count == 1 && Set(sliders.map(\.maxX)).count == 1, "\(sliders)")
        #expect(fields.count == 3 && Set(fields.map(\.minX)).count == 1 && Set(fields.map(\.width)).count == 1, "\(fields)")
        session.cancelHueSaturation()
    }

    /// A colored track changes at once, as the Mac's redraws: one that eased to its new colors or place would trail a
    /// drag that changes them, as Tint's Hue does Tint's Saturation track.
    @Test func aColoredTrackChangesAtOnce() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 100)
        let slider = GradientSlider()
        slider.frame = CGRect(x: 20, y: 20, width: 300, height: 34)
        window.addSubview(slider)
        window.isHidden = false
        defer { window.isHidden = true }
        slider.colors = CameraRawSliderTrack.chroma.colors
        slider.layoutIfNeeded()
        CATransaction.flush()
        func animating() -> [String] {
            ([slider.layer] + (slider.layer.sublayers ?? []) + slider.subviews.map(\.layer)).filter { $0 is CAGradientLayer }
                .flatMap { $0.animationKeys() ?? [] }
        }
        slider.colors = CameraRawSliderTrack.saturation(200).colors
        slider.frame.size.width = 200
        slider.layoutIfNeeded()
        #expect(animating().isEmpty, "\(animating())")
    }

    /// A double tap on a slider's caption or thumb puts that one value back, as a double-click does on the Mac: Hue to
    /// no change, and while colorizing Saturation to Photoshop's colorize start, 25. Elsewhere on the track it doesn't.
    @Test func aDoubleTapResetsOneValue() throws {
        let session = try session()
        var (editor, rows) = try hueSaturationEditor(session)
        var settings = try #require(session.hueSaturation?.settings)
        settings.hue = 30
        settings.lightness = 40
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        editor.view.layoutIfNeeded()
        let caption = try #require(views(UILabel.self, in: rows[0]).first)
        #expect(rows[0].resets(at: caption.convert(CGPoint(x: caption.bounds.midX, y: caption.bounds.midY), to: rows[0])))
        #expect(session.hueSaturation?.settings.hue == 0 && session.hueSaturation?.settings.lightness == 40)

        session.updateHueSaturation(.colorizeStart, preview: true)
        settings = try #require(session.hueSaturation?.settings)
        settings.saturation = 80
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        editor.view.layoutIfNeeded()
        rows = views(SliderField.self, in: editor.view)
        let slider = try #require(views(UISlider.self, in: rows[1]).first)
        let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: slider.trackRect(forBounds: slider.bounds), value: slider.value)
        let far = CGPoint(x: thumb.midX > slider.bounds.midX ? slider.bounds.minX + 4 : slider.bounds.maxX - 4, y: thumb.midY)
        #expect(!rows[1].resets(at: slider.convert(far, to: rows[1])))
        #expect(session.hueSaturation?.settings.saturation == 80)
        #expect(rows[1].resets(at: slider.convert(CGPoint(x: thumb.midX, y: thumb.midY), to: rows[1])))
        #expect(session.hueSaturation?.settings.saturation == 25)
        session.cancelHueSaturation()
    }

    /// Each row's slider, which VoiceOver reads, offers Reset among VoiceOver's actions, as Apple has an element's other
    /// actions offered: it puts that one value back, as a double tap on the caption or the thumb does, where VoiceOver's
    /// own double tap leaves it. A row turned off offers none, and its Reset does nothing. The sliders have no hint, as
    /// their name and value say it all.
    @Test func eachRowOffersReset() throws {
        let session = try session()
        let (editor, rows) = try hueSaturationEditor(session)
        let sliders = rows.compactMap { views(UISlider.self, in: $0).first }
        func offered() -> [[String]] { sliders.map { $0.accessibilityCustomActions?.map(\.name) ?? [] } }
        #expect(sliders.map(\.accessibilityLabel) == ["Hue", "Saturation", "Lightness"])
        #expect(sliders.allSatisfy { $0.accessibilityHint == nil })
        #expect(offered() == Array(repeating: ["Reset"], count: 3))
        var settings = try #require(session.hueSaturation?.settings)
        settings.hue = 30
        settings.lightness = 40
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        _ = sliders[2].accessibilityActivate()
        #expect(session.hueSaturation?.settings.lightness == 40)
        let reset = try #require(sliders[2].accessibilityCustomActions?.first)
        #expect(reset.actionHandler?(reset) == true)
        #expect(session.hueSaturation?.settings.lightness == 0 && session.hueSaturation?.settings.hue == 30)

        let hueReset = try #require(sliders[0].accessibilityCustomActions?.first)
        rows[0].isEnabled = false
        #expect(offered() == [[], ["Reset"], ["Reset"]])
        #expect(hueReset.actionHandler?(hueReset) == false)
        #expect(session.hueSaturation?.settings.hue == 30)
        rows[0].isEnabled = true
        #expect(offered() == Array(repeating: ["Reset"], count: 3))
        session.cancelHueSaturation()
    }

    /// A double tap on an Invert layer's thumbnail renames it, as on the Mac, where only an adjustment with settings
    /// opens an editor.
    @Test func anInvertThumbnailDoubleTapRenames() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        let controller = EditorWindowController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        let session = try #require(controller.activeTab?.session)
        session.createNewProject(width: 200, height: 100)
        session.addAdjustment(.invert)
        let id = try #require(session.activeLayerID)
        let panel = try #require(views(LayersPanelView.self, in: controller.view).first)
        panel.updatePropertiesIfNeeded()
        panel.layoutIfNeeded()
        let cell = try #require(views(LayerRowCell.self, in: panel).first { $0.layerID == id })
        cell.layoutIfNeeded()
        let thumbnail = try #require(views(UIControl.self, in: cell).first { $0.accessibilityLabel == "Select image: Invert" })
        cell.doubleTap(at: thumbnail.convert(CGPoint(x: thumbnail.bounds.midX, y: thumbnail.bounds.midY), to: cell.contentView))
        try await eventually { controller.presentedViewController is UIAlertController }
        #expect((controller.presentedViewController as? UIAlertController)?.title == "Rename Layer")
        #expect(session.adjustmentEditingID == nil)
        controller.dismiss(animated: false)
    }

    // MARK: The band editor

    /// The color range control under the sliders, as the Mac's and Photoshop's.
    private func spectrum(in editor: UIViewController) throws -> SpectrumView {
        try #require(views(SpectrumView.self, in: editor.view).first)
    }

    private func choose(_ range: ColorRange, in session: EditorSession, editor: UIViewController) throws {
        var settings = try #require(session.hueSaturation?.settings)
        settings.range = range
        session.updateHueSaturation(settings, preview: true)
        editor.updatePropertiesIfNeeded()
        editor.view.layoutIfNeeded()
    }

    /// Where `degrees` falls along the band, red in the middle, as the shared control places it.
    private func x(_ degrees: Double, on band: BandView) -> CGFloat {
        HueBandControl(width: band.bounds.width, metrics: .pad).mapping.x(of: degrees)
    }

    /// The control shows in Master too, its strips with an empty lane and no readouts, so the editor keeps its height
    /// between Master and a color, as Photoshop's; a color range adds the band and its readouts, above Apply outside
    /// this range. Colorize hides it.
    @Test func theBandShowsItsStripsInMasterAndTheBandForARange() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        let spectrum = try spectrum(in: editor)
        let readouts = views(UILabel.self, in: spectrum)
        #expect(!spectrum.isHidden && readouts.count == 2 && readouts.allSatisfy { $0.alpha == 0 })
        let height = spectrum.bounds.height
        try choose(.reds, in: session, editor: editor)
        #expect(!spectrum.isHidden && readouts.allSatisfy { $0.alpha == 1 } && spectrum.bounds.height == height)
        let invert = try #require(views(UIButton.self, in: editor.view).first { $0.configuration?.title == "Apply outside this range instead" })
        #expect(spectrum.convert(spectrum.bounds, to: editor.view).maxY <= invert.convert(invert.bounds, to: editor.view).minY)
        session.updateHueSaturation(.colorizeStart, preview: true)
        editor.updatePropertiesIfNeeded()
        #expect(spectrum.isHidden)
        session.cancelHueSaturation()
    }

    /// Above the band, its handles in degrees, as Photoshop reads them: the rising ramp on the left, the falling one on
    /// the right; Reds' are 315° / 345° and 15° \ 45°.
    @Test func theBandReadsItsHandles() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.reds, in: session, editor: editor)
        let readouts = views(UILabel.self, in: try spectrum(in: editor)).compactMap(\.text)
        #expect(readouts == ["315° / 345°", "15° \\ 45°"])
        session.cancelHueSaturation()
    }

    /// Red sits in the middle, so Reds is one band there rather than split at both ends.
    @Test func redIsInTheMiddle() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.reds, in: session, editor: editor)
        let band = try spectrum(in: editor).band
        #expect(abs(x(0, on: band) - band.bounds.width / 2) < 0.5)
        #expect(x(315, on: band) < x(345, on: band) && x(345, on: band) < x(15, on: band) && x(15, on: band) < x(45, on: band))
        session.cancelHueSaturation()
    }

    /// A handle keeps where it was taken, as a slider's knob does, and a drag moves it by the distance dragged; the
    /// range between the handles moves all four; beyond the band the nearest handle comes to the press; a handle stops
    /// at its neighbor rather than being refused.
    @Test func theBandsPartsDragAsPhotoshops() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.reds, in: session, editor: editor)
        let band = try spectrum(in: editor).band
        func current() throws -> HueBand { try #require(session.hueSaturation?.settings.band) }
        /// Lets go, and the editor shows the band as it's now, as it does before the next touch.
        func release() {
            band.release()
            editor.updatePropertiesIfNeeded()
        }
        // Range start: taken a little off it, it doesn't jump; dragged 5°, it moves 5°.
        band.press(at: x(346, on: band))
        #expect(try current().rangeStart == 345)
        band.drag(to: x(351, on: band))
        release()
        #expect(try current().rangeStart == 350)
        // The full strength between the capsules moves the whole band.
        band.press(at: x(2, on: band))
        band.drag(to: x(22, on: band))
        release()
        let moved = try current()
        #expect(moved == HueBand(falloffStart: 335, rangeStart: 10, rangeEnd: 35, falloffEnd: 65), "\(moved)")
        // Beyond the band, the nearest handle comes to the press.
        band.press(at: x(100, on: band))
        release()
        #expect(try current().falloffEnd == 100)
        // Range end dragged far past range start stops there.
        band.press(at: x(35, on: band))
        band.drag(to: x(300, on: band))
        release()
        let stopped = try current()
        #expect(stopped.rangeEnd == stopped.rangeStart)
        session.cancelHueSaturation()
    }

    /// With ⌘ held, a drag scrolls the strips, as Photoshop's Command-drag does, and leaves the band where it is.
    @Test func commandDragScrollsTheStrips() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.cyans, in: session, editor: editor)
        let band = try spectrum(in: editor).band
        let before = try #require(session.hueSaturation?.settings.band)
        let start = x(180, on: band)
        band.press(at: start, scrolls: true)
        band.drag(to: start - band.bounds.width / 2)
        band.release()
        #expect(session.hueSaturation?.settings.band == before)
        // Cyan has come to the middle.
        #expect(abs(HueBandControl(width: band.bounds.width, offset: band.offset, metrics: .pad).mapping.x(of: 180) - band.bounds.width / 2) < 1)
        session.cancelHueSaturation()
    }

    /// The strip under the lane shows each hue as the whole adjustment leaves it: Reds shifted by 60 shows red as
    /// yellow, and Saturation −100 shows it gray.
    @Test func theAfterStripShowsTheAdjustment() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.reds, in: session, editor: editor)
        let band = try spectrum(in: editor).band
        func colors() throws -> (before: PaletteColor, after: PaletteColor) {
            editor.updatePropertiesIfNeeded()
            editor.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: band.bounds).image { band.layer.render(in: $0.cgContext) }
            let control = HueBandControl(width: band.bounds.width, metrics: .pad)
            let top = band.drawingOrigin.y
            return (try pixel(image, at: CGPoint(x: x(0, on: band), y: top + control.beforeStrip.midY)),
                    try pixel(image, at: CGPoint(x: x(0, on: band), y: top + control.afterStrip.midY)))
        }
        var settings = try #require(session.hueSaturation?.settings)
        settings.hue = 60
        session.updateHueSaturation(settings, preview: true)
        var shown = try colors()
        #expect(shown.before.red > 0.9 && shown.before.green < 0.1, "before \(shown.before)")
        #expect(shown.after.red > 0.9 && shown.after.green > 0.9 && shown.after.blue < 0.1, "after \(shown.after)")
        settings.hue = 0
        settings.saturation = -100
        session.updateHueSaturation(settings, preview: true)
        shown = try colors()
        #expect(abs(shown.after.red - shown.after.green) < 0.05 && abs(shown.after.green - shown.after.blue) < 0.05, "after \(shown.after)")
        session.cancelHueSaturation()
    }

    /// Apply outside this range belongs to the range it was turned on for, and only one range can have it, as on the
    /// Mac: on another range the switch is off and can't be turned on, which would take it off the first.
    @Test func applyOutsideStaysWithItsRange() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.reds, in: session, editor: editor)
        let invert = try #require(views(UIButton.self, in: editor.view).first { $0.configuration?.title == "Apply outside this range instead" })
        invert.isSelected = true
        invert.sendActions(for: .primaryActionTriggered)
        editor.updatePropertiesIfNeeded()
        #expect(session.hueSaturation?.settings.invertedRange == .reds && invert.isSelected && invert.isEnabled)
        try choose(.greens, in: session, editor: editor)
        #expect(!invert.isSelected && !invert.isEnabled)
        #expect(session.hueSaturation?.settings.invertedRange == .reds)
        try choose(.reds, in: session, editor: editor)
        #expect(invert.isSelected && invert.isEnabled)
        session.cancelHueSaturation()
    }

    /// Apply outside this range has no VoiceOver hint while it can be turned on, as its name says what it does; on
    /// another range than the one that has it, its hint says why it can't be, as the Mac's help says.
    @Test func applyOutsideSaysWhyItCant() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.reds, in: session, editor: editor)
        let invert = try #require(views(UIButton.self, in: editor.view).first { $0.configuration?.title == "Apply outside this range instead" })
        #expect(invert.accessibilityHint == nil)
        invert.isSelected = true
        invert.sendActions(for: .primaryActionTriggered)
        try choose(.greens, in: session, editor: editor)
        #expect(invert.accessibilityHint == "Reds already applies outside its range, and only one range can at a time.")
        try choose(.reds, in: session, editor: editor)
        #expect(invert.accessibilityHint == nil)
        session.cancelHueSaturation()
    }

    // MARK: Eyedroppers and targeted adjustment

    /// A window with a red layer, and Hue/Saturation open over it.
    private func redUnderHueSaturation() async throws -> (window: UIWindow, controller: EditorWindowController, session: EditorSession,
                                                         editor: HueSaturationEditorController, canvas: PadCanvasView) {
        let (window, controller, session) = try await shownWindow()
        let context = try BrushRaster.context(width: 200, height: 100, mask: false)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        session.beginHueSaturation()
        let editor = try await editor(HueSaturationEditorController.self, over: controller)
        let canvas = try #require(views(PadCanvasView.self, in: controller.view).first)
        return (window, controller, session, editor, canvas)
    }

    /// Where the document's middle is on the canvas.
    private func middle(of session: EditorSession) throws -> CGPoint {
        let size = try #require(session.document?.size)
        return session.viewport.viewPoint(from: CGPoint(x: size.width / 2, y: size.height / 2), documentSize: size)
    }

    /// The editor's button labeled `label`, if it shows.
    private func shownButton(_ label: String, in editor: UIViewController) -> UIButton? {
        views(UIButton.self, in: editor.view).first { button in
            guard button.accessibilityLabel == label else { return false }
            var view: UIView? = button
            while let shown = view, shown !== editor.view {
                if shown.isHidden { return false }
                view = shown.superview
            }
            return true
        }
    }

    /// The Range row has the Mac's eyedroppers, for a color range, and its targeted adjustment, unless colorizing; each
    /// arms on a tap and disarms on another, and arming one disarms the other.
    @Test func theEyedroppersAndTargetedAdjustmentAreTheMacs() async throws {
        let (window, controller, session, editor, _) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        let droppers = ["Sample color", "Add color", "Remove color"]
        #expect(droppers.allSatisfy { shownButton($0, in: editor) == nil })
        #expect(shownButton("Targeted adjustment", in: editor) != nil)
        try choose(.greens, in: session, editor: editor)
        #expect(droppers.allSatisfy { shownButton($0, in: editor) != nil })
        let sample = try #require(shownButton("Sample color", in: editor))
        sample.sendActions(for: .primaryActionTriggered)
        #expect(session.hueSampleMode == .replace)
        try #require(shownButton("Targeted adjustment", in: editor)).sendActions(for: .primaryActionTriggered)
        #expect(session.hueTargeting && session.hueSampleMode == nil)
        sample.sendActions(for: .primaryActionTriggered)
        #expect(session.hueSampleMode == .replace && !session.hueTargeting)
        sample.sendActions(for: .primaryActionTriggered)
        #expect(session.hueSampleMode == nil)
        session.updateHueSaturation(.colorizeStart, preview: true)
        editor.updatePropertiesIfNeeded()
        #expect((droppers + ["Targeted adjustment"]).allSatisfy { shownButton($0, in: editor) == nil })
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    /// The eyedroppers and the targeted adjustment have VoiceOver hints in Apple's words, saying what each does without
    /// the Mac's click or drag, or the targeted adjustment's name, which the Mac's help starts with.
    @Test func theEyedroppersAndTargetedAdjustmentSayWhatTheyDo() throws {
        let session = try session()
        let (editor, _) = try hueSaturationEditor(session)
        try choose(.greens, in: session, editor: editor)
        func hint(_ label: String) throws -> String? {
            try #require(views(UIButton.self, in: editor.view).first { $0.accessibilityLabel == label }, "\(label)").accessibilityHint
        }
        #expect(try hint("Sample color") == "Centers the range on a color you pick in the image.")
        #expect(try hint("Add color") == "Widens the range to include a color you pick in the image.")
        #expect(try hint("Remove color") == "Narrows the range to exclude a color you pick in the image.")
        #expect(try hint("Targeted adjustment") == "Adjusts the saturation, or with Command the hue, of a color you pick in the image.")
        session.cancelHueSaturation()
    }

    /// With Sample armed, a touch on the canvas centers the range's band on the color there, as a click does on the Mac.
    @Test func aTouchSamplesTheBand() async throws {
        let (window, controller, session, editor, canvas) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        try choose(.greens, in: session, editor: editor)
        session.hueSampleMode = .replace
        #expect(canvas.hueSamplingBegan(at: try middle(of: session)))
        canvas.hueTargetEnded()
        #expect(session.hueSaturation?.settings.band == ColorRange.greens.defaultBand.centered(on: 0))
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    /// With the targeted adjustment armed, a drag across a color sets its range's saturation, a unit for every two
    /// points, as on the Mac; with ⌘ held, its hue.
    @Test func aDragTargetsTheColor() async throws {
        let (window, controller, session, _, canvas) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        session.hueTargeting = true
        let start = try middle(of: session)
        #expect(canvas.hueSamplingBegan(at: start))
        #expect(session.hueSaturation?.settings.range == .reds)
        canvas.hueTargetMoved(to: CGPoint(x: start.x + 40, y: start.y), keys: [])
        canvas.hueTargetEnded()
        #expect(session.hueSaturation?.settings.adjustments[.reds]?.saturation == 20)
        #expect(canvas.hueSamplingBegan(at: start))
        canvas.hueTargetMoved(to: CGPoint(x: start.x + 40, y: start.y), keys: .command)
        canvas.hueTargetEnded()
        #expect(session.hueSaturation?.settings.adjustments[.reds]?.hue == 20)
        #expect(session.hueSaturation?.settings.adjustments[.reds]?.saturation == 20)
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    /// A touch a second finger takes over, to zoom or move the canvas, puts Hue/Saturation back as it was: a pinch's first
    /// finger would otherwise have picked a range, or set one's band, where it landed.
    @Test func aPinchPutsBackWhatItsFirstFingerChanged() async throws {
        let (window, controller, session, editor, canvas) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        try choose(.greens, in: session, editor: editor)
        let before = try #require(session.hueSaturation?.settings)
        session.hueTargeting = true
        let start = try middle(of: session)
        #expect(canvas.hueSamplingBegan(at: start))
        canvas.hueTargetMoved(to: CGPoint(x: start.x + 40, y: start.y), keys: [])
        #expect(session.hueSaturation?.settings != before)
        canvas.hueTargetEnded(cancelled: true)
        #expect(session.hueSaturation?.settings == before)
        session.hueSampleMode = .replace
        #expect(canvas.hueSamplingBegan(at: start))
        #expect(session.hueSaturation?.settings != before)
        canvas.hueTargetEnded(cancelled: true)
        #expect(session.hueSaturation?.settings == before)
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    /// While a targeted adjustment's drag moves, the editor makes way for the canvas, as Progressive Blur's does for its
    /// line, and comes back once it stops; an eyedropper's touch, which doesn't drag, leaves it be.
    @Test func theEditorMakesWayForATargetedDrag() async throws {
        let (window, controller, session, editor, canvas) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        #expect(editor.madeWayNote == "Adjusting the color touched, previewing live")
        session.hueTargeting = true
        let start = try middle(of: session)
        #expect(canvas.hueSamplingBegan(at: start))
        editor.updatePropertiesIfNeeded()
        #expect(!editor.isCompact)
        canvas.hueTargetMoved(to: CGPoint(x: start.x + 40, y: start.y), keys: [])
        editor.updatePropertiesIfNeeded()
        #expect(editor.isCompact)
        #expect(views(UILabel.self, in: editor.view).contains { $0.text == "Adjusting the color touched, previewing live" })
        canvas.hueTargetEnded()
        editor.updatePropertiesIfNeeded()
        try await eventually { !editor.isCompact }
        #expect(!editor.isCompact)

        session.hueTargeting = false
        try choose(.greens, in: session, editor: editor)
        session.hueSampleMode = .replace
        #expect(canvas.hueSamplingBegan(at: start))
        canvas.hueTargetMoved(to: CGPoint(x: start.x + 40, y: start.y), keys: [])
        editor.updatePropertiesIfNeeded()
        #expect(!editor.isCompact)
        canvas.hueTargetEnded()
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    // MARK: Levels' eyedroppers

    /// Levels has the Mac's Sample eyedroppers, Black, Gray and White: a tap arms one and says what a touch on the image
    /// will do, another tap puts it away, and Reset does too.
    @Test func theLevelsEyedroppersAreTheMacs() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.beginLevels()
        let editor = try await editor(LevelsEditorController.self, over: controller)
        #expect(try rowTitles(holding: "Black", in: editor).suffix(3) == ["Black", "Gray", "White"])
        let black = try #require(shownButton("Black eyedropper", in: editor))
        let white = try #require(shownButton("White eyedropper", in: editor))
        #expect(black.accessibilityHint == "Sets the black point to a color you pick in the image.")
        #expect(try #require(shownButton("Gray eyedropper", in: editor)).accessibilityHint
                == "Sets the midtones to neutral gray from a color you pick in the image.")
        #expect(white.accessibilityHint == "Sets the white point to a color you pick in the image.")
        #expect(!shows("Tap the original layer to set black. Tap the eyedropper again to stop.", in: editor))
        let putAway = black.configuration

        black.sendActions(for: .primaryActionTriggered)
        #expect(session.levels?.sampleMode == .black)
        editor.updatePropertiesIfNeeded()
        #expect(black.accessibilityTraits.contains(.selected))
        #expect(shows("Tap the original layer to set black. Tap the eyedropper again to stop.", in: editor))
        white.sendActions(for: .primaryActionTriggered)
        #expect(session.levels?.sampleMode == .white)
        editor.updatePropertiesIfNeeded()
        #expect(!black.accessibilityTraits.contains(.selected) && white.accessibilityTraits.contains(.selected))
        // Put away, an eyedropper looks as it did before it was armed; armed, tinted.
        #expect(black.configuration == putAway && black.configuration != white.configuration)
        #expect(white.configuration?.baseForegroundColor == .tintColor)
        white.sendActions(for: .primaryActionTriggered)
        #expect(session.levels?.sampleMode == nil)
        editor.updatePropertiesIfNeeded()
        #expect(!shows("Tap the original layer to set white. Tap the eyedropper again to stop.", in: editor))
        black.sendActions(for: .primaryActionTriggered)
        editor.reset()
        #expect(session.levels?.sampleMode == nil)
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }
    }

    /// With an eyedropper armed, a touch on the image sets its level from the color there, as a click does on the Mac;
    /// without one, or with Space held, the canvas keeps the touch; one a pinch takes over puts the levels back.
    @Test func aTouchSetsTheLevelFromTheImage() async throws {
        let (window, controller, session) = try await shownWindow()
        defer { window.isHidden = true }
        session.beginLevels()
        _ = try await editor(LevelsEditorController.self, over: controller)
        let canvas = try #require(views(PadCanvasView.self, in: controller.view).first)
        let point = try middle(of: session)
        #expect(!canvas.levelsSamplingBegan(at: point))
        session.levels?.sampleMode = .black
        canvas.spaceHeld = true
        #expect(!canvas.levelsSamplingBegan(at: point))
        canvas.spaceHeld = false
        let before = try #require(session.levels?.settings)
        #expect(canvas.levelsSamplingBegan(at: point))
        canvas.levelsSamplingEnded(cancelled: true)
        #expect(session.levels?.settings == before)
        #expect(canvas.levelsSamplingBegan(at: point))
        canvas.levelsSamplingEnded(cancelled: false)
        // The gray layer's 128 becomes black in each channel.
        let ranges = try #require(session.levels?.settings.ranges)
        #expect((1...3).allSatisfy { abs(ranges[$0].black - 128) <= 1 })
        #expect(session.levels?.sampleMode == .black)
        session.cancelLevels()
        try await eventually { controller.presentedViewController == nil }
    }

    /// Space still pans: a touch with it held is the canvas's to move, not the eyedropper's.
    @Test func spaceStillPansOverTheEyedroppers() async throws {
        let (window, controller, session, editor, canvas) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        try choose(.greens, in: session, editor: editor)
        session.hueSampleMode = .replace
        canvas.spaceHeld = true
        #expect(!canvas.hueSamplingBegan(at: try middle(of: session)))
        #expect(session.hueSaturation?.settings.band == ColorRange.greens.defaultBand)
        canvas.spaceHeld = false
        session.cancelHueSaturation()
        try await eventually { controller.presentedViewController == nil }
    }

    /// OK and Cancel both put the eyedroppers and the targeted adjustment away.
    @Test func okAndCancelPutTheEyedroppersAway() async throws {
        let (window, controller, session, editor, _) = try await redUnderHueSaturation()
        defer { window.isHidden = true }
        try choose(.greens, in: session, editor: editor)
        try #require(shownButton("Sample color", in: editor)).sendActions(for: .primaryActionTriggered)
        #expect(press(UIKeyCommand.inputEscape, in: controller))
        try await eventually { controller.presentedViewController == nil }
        #expect(session.hueSampleMode == nil)
        session.beginHueSaturation()
        let again = try await self.editor(HueSaturationEditorController.self, over: controller)
        try #require(shownButton("Targeted adjustment", in: again)).sendActions(for: .primaryActionTriggered)
        #expect(session.hueTargeting)
        #expect(press("\r", in: controller))
        try await eventually { controller.presentedViewController == nil }
        #expect(!session.hueTargeting)
    }

    // MARK: Curves' channels

    /// Curves open on `channels`, the one shown `channel`, in an editor laid out 280 points wide.
    private func curvesEditor(_ channels: [[CurvePoint]], channel: LevelsChannel) throws -> (CurvesEditorController, EditorSession) {
        let session = try session()
        session.beginFilter(.curves)
        var settings = try #require(session.filterEdit?.settings)
        settings.curves.channels = channels
        settings.curves.channel = channel
        session.updateFilter(settings, preview: false)
        let editor = CurvesEditorController(session: session)
        editor.loadViewIfNeeded()
        editor.view.frame = CGRect(x: 0, y: 0, width: 280, height: 600)
        editor.view.layoutIfNeeded()
        editor.refresh()
        return (editor, session)
    }
    private static let straight = [CurvePoint(x: 0, y: 0), CurvePoint(x: 255, y: 255)]
    private static let raised = [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 200), CurvePoint(x: 255, y: 255)]

    /// The curve as it's drawn, at its points' size.
    private func drawn(_ curve: CurveView) -> UIImage {
        UIGraphicsImageRenderer(bounds: curve.bounds).image { curve.layer.render(in: $0.cgContext) }
    }

    /// Each channel's curve is drawn in its color, on RGB in white; a color channel's graph runs from its color, top
    /// left, to its opposite, bottom right, as the Mac's since 1.8.0 and Photoshop's.
    @Test func curvesDrawsEachChannelInItsColor() throws {
        let (editor, session) = try curvesEditor([Self.straight, Self.raised, Self.straight, Self.straight], channel: .red)
        defer { session.cancelFilter() }
        let curve = try #require(views(CurveView.self, in: editor.view).first)
        let width = curve.bounds.width, height = curve.bounds.height
        try #require(width > 100 && height > 100)
        var image = drawn(curve)
        // The raised red curve at input 128, in red.
        let onRed = try pixel(image, at: CGPoint(x: 128 / 255 * width, y: (1 - 200 / 255) * height))
        #expect(onRed.red > onRed.green + 0.4 && onRed.red > onRed.blue + 0.4, "red curve \(onRed)")
        // The graph: red at the top left, cyan at the bottom right.
        let topLeft = try pixel(image, at: CGPoint(x: 6, y: 20)), bottomRight = try pixel(image, at: CGPoint(x: width - 6, y: height - 20))
        #expect(topLeft.red > topLeft.green + 0.05 && topLeft.red > topLeft.blue + 0.05, "top left \(topLeft)")
        #expect(bottomRight.green > bottomRight.red + 0.05 && bottomRight.blue > bottomRight.red + 0.05, "bottom right \(bottomRight)")

        // On RGB, the changed red channel shows behind the white RGB curve; the graph is plain.
        var settings = try #require(session.filterEdit?.settings)
        settings.curves.channel = .rgb
        session.updateFilter(settings, preview: false)
        editor.refresh()
        image = drawn(curve)
        let behind = try pixel(image, at: CGPoint(x: 128 / 255 * width, y: (1 - 200 / 255) * height))
        #expect(behind.red > behind.green + 0.4, "red curve behind RGB \(behind)")
        let diagonal = try pixel(image, at: CGPoint(x: width / 2, y: height / 2))
        #expect(diagonal.red > 0.8 && diagonal.green > 0.8 && diagonal.blue > 0.8, "white RGB curve \(diagonal)")
        let corner = try pixel(image, at: CGPoint(x: 6, y: 20))
        #expect(abs(corner.red - corner.green) < 0.02 && abs(corner.green - corner.blue) < 0.02, "plain graph \(corner)")
    }

    /// The reset button on RGB is Reset all and straightens every channel, the color ones shown there included; on a
    /// color channel it's Reset curve and straightens just that one, as the Mac's since 1.8.0.
    @Test func curvesResetsAllOnRGBAndOneChannelOnAColor() throws {
        let (editor, session) = try curvesEditor([Self.raised, Self.raised, Self.raised, Self.straight], channel: .rgb)
        defer { session.cancelFilter() }
        func button(_ title: String) -> UIButton? {
            views(UIButton.self, in: editor.view).first { $0.configuration?.title == title }
        }
        #expect(button("Reset curve") == nil)
        try #require(button("Reset all")).sendActions(for: .primaryActionTriggered)
        #expect(session.filterEdit?.settings.curves.channels == Array(repeating: Self.straight, count: 4))

        var settings = try #require(session.filterEdit?.settings)
        settings.curves.channels = [Self.raised, Self.raised, Self.raised, Self.straight]
        settings.curves.channel = .green
        session.updateFilter(settings, preview: false)
        editor.refresh()
        #expect(button("Reset all") == nil)
        try #require(button("Reset curve")).sendActions(for: .primaryActionTriggered)
        #expect(session.filterEdit?.settings.curves.channels == [Self.raised, Self.raised, Self.straight, Self.straight])
    }

    /// The color at `point` in `image`, in its points.
    private func pixel(_ image: UIImage, at point: CGPoint) throws -> PaletteColor {
        let cgImage = try #require(image.cgImage)
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let scale = image.scale
        context.draw(cgImage, in: CGRect(x: -point.x * scale, y: -(CGFloat(cgImage.height) - point.y * scale), width: CGFloat(cgImage.width),
                                         height: CGFloat(cgImage.height)))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return PaletteColor(red: CGFloat(data[0]) / 255, green: CGFloat(data[1]) / 255, blue: CGFloat(data[2]) / 255)
    }
}
