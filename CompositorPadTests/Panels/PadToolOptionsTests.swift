import CoreGraphics
import Testing
import UIKit
@testable import Compositor

/// The tool options bar: what a tool's bar ends with stays at the end when the bar has room to spare, as on the Mac.
@MainActor struct PadToolOptionsTests {
    /// A 400 × 300 canvas with one layer on it.
    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 400, height: 300), backingScale: 1, documentSize: nil)
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        return session
    }

    /// `session`'s bar, `width` points wide and laid out.
    private func bar(for session: EditorSession, width: CGFloat) -> ToolOptionsBar {
        let bar = ToolOptionsBar(frame: CGRect(x: 0, y: 0, width: width, height: ToolOptionsBar.height))
        bar.session = session
        bar.updatePropertiesIfNeeded()
        bar.layoutIfNeeded()
        return bar
    }

    /// The views of `type` in `view`, depth first.
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in ((subview as? T).map { [$0] } ?? []) + views(type, in: subview) }
    }

    /// How far `view` ends from the bar's right edge.
    private func gap(after view: UIView, in bar: ToolOptionsBar) -> CGFloat {
        bar.bounds.maxX - view.convert(view.bounds, to: bar).maxX
    }

    /// Painting on a mask, the Brush bar says so at its end.
    @Test func theBrushBarSaysMaskAtItsEnd() throws {
        let session = try session()
        session.addMask(revealing: true)
        session.isMaskSelected = true
        session.selectTool(.brush)
        let bar = bar(for: session, width: 2400)
        let mask = try #require(views(UILabel.self, in: bar).first { $0.text == "Mask" })
        #expect(abs(gap(after: mask, in: bar) - 18) < 1)
    }

    /// A transform waiting for them has Cancel and Apply at the Transform bar's end.
    @Test func applySitsAtTheTransformBarsEnd() throws {
        let session = try session()
        session.selectTool(.move)
        session.beginTransform()
        let bar = bar(for: session, width: 2400)
        let apply = try #require(views(UIButton.self, in: bar).first { $0.configuration?.title == "Apply" })
        #expect(abs(gap(after: apply, in: bar) - 18) < 1)
    }

    /// With a selection, Deselect sits at the selection tools' bar's end.
    @Test func deselectSitsAtTheSelectionBarsEnd() throws {
        let session = try session()
        session.selectTool(.marquee)
        session.selectAll()
        let bar = bar(for: session, width: 2400)
        let deselect = try #require(views(UIButton.self, in: bar).first { $0.configuration?.title == "Deselect" })
        #expect(abs(gap(after: deselect, in: bar) - 18) < 1)
    }

    /// Expand, Contract and Feather share one Size, 5 px to begin with, as the Mac's bar has since 1.6.4.
    @Test func expandContractAndFeatherShareOneSize() throws {
        let session = try session()
        session.selectTool(.marquee)
        session.setSelection(DocumentSelection(path: CGPath(rect: CGRect(x: 100, y: 100, width: 100, height: 50), transform: nil),
                                               antialiased: false, feather: 0), name: "Select")
        let bar = bar(for: session, width: 2400)
        let sizes = views(NumberField.self, in: bar).filter { $0.caption?.text == "Size" }
        #expect(sizes.count == 1)
        let size = try #require(sizes.first)
        #expect(size.field.text == "5")
        size.onChange(12)
        #expect(session.selectionModifyAmount == 12)
        func tap(_ title: String) throws {
            let button = try #require(views(UIButton.self, in: bar).first { $0.accessibilityLabel == title || $0.configuration?.title == title })
            button.sendActions(for: .primaryActionTriggered)
        }
        try tap("Feather")
        #expect(session.selection?.feather == 12)
        try tap("Expand")
        let box = try #require(session.selection?.path.boundingBoxOfPath)
        #expect(abs(box.width - 124) < 1 && abs(box.height - 74) < 1)
    }

    /// Expand, Contract and Feather are the Mac's icons, side by side in one pill, each named for VoiceOver.
    @Test func expandContractAndFeatherAreTheMacsIconsInOnePill() throws {
        let session = try session()
        session.selectTool(.marquee)
        session.selectAll()
        let bar = bar(for: session, width: 2400)
        let buttons = try ["Expand", "Contract", "Feather"].map { name in
            try #require(views(UIButton.self, in: bar).first { $0.accessibilityLabel == name })
        }
        for (button, name) in zip(buttons, ["expand", "contract", "feather"]) {
            #expect(button.configuration?.title == nil)
            #expect(button.configuration?.image == UIImage(named: "bar.selection.\(name)"))
            #expect(button.configuration?.image != nil)
        }
        let pill = try #require(buttons[0].superview)
        #expect(buttons.allSatisfy { $0.superview === pill })
        #expect(pill.layer.cornerRadius == pill.bounds.height / 2)
    }

    /// The Brush bar has Anti-alias, as the Mac's has since 1.6.7: off, it paints hard pixel edges like a pencil and
    /// Hardness, which a pencil hasn't, is dimmed. Neither the Brush's bar nor Spot Healing's has a color swatch, which
    /// the tool rail already has.
    @Test func theBrushBarHasAntiAliasAndNoSwatch() throws {
        let session = try session()
        session.selectTool(.brush)
        let bar = bar(for: session, width: 2400)
        let antialias = try #require(views(UIButton.self, in: bar).first { $0.configuration?.title == "Anti-alias" })
        #expect(antialias.isSelected && session.brushSettings.antialiased)
        let hardness = try #require(views(SliderField.self, in: bar).first { $0.caption.text == "Hardness" })
        #expect(hardness.isEnabled)
        // A tap, which turns the box off before the action, as UIKit does.
        antialias.isSelected = false
        antialias.sendActions(for: .primaryActionTriggered)
        bar.setNeedsUpdateProperties()
        bar.updatePropertiesIfNeeded()
        #expect(!session.brushSettings.antialiased && !antialias.isSelected)
        #expect(!hardness.isEnabled)
        #expect(!views(UIControl.self, in: bar).contains { $0.accessibilityLabel == "Foreground color" })
        session.selectTool(.spotHealing)
        let healing = self.bar(for: session, width: 2400)
        #expect(!views(UIControl.self, in: healing).contains { $0.accessibilityLabel == "Foreground color" })
        #expect(!views(UIButton.self, in: healing).contains { $0.configuration?.title == "Anti-alias" })
    }

    /// The tool bars give sizes, radii and widths without a unit, as the Mac's have since 1.6.15.
    @Test func theToolBarsGiveSizesWithoutAUnit() throws {
        let session = try session()
        func check(_ caption: String, _ what: String) {
            let labels = views(UILabel.self, in: bar(for: session, width: 2400)).compactMap(\.text)
            #expect(labels.contains(caption) && !labels.contains("px"), "\(what): \(labels)")
        }
        session.selectTool(.brush)
        check("Size", "brush")
        session.selectTool(.blur)
        session.blurMode = .blur
        check("Radius", "blur")
        session.selectTool(.wand)
        session.wandMode = .object
        check("Edge", "object")
        session.selectTool(.shape)
        session.shapeKind = .rectangle
        check("Radius", "rectangle")
        session.shapeKind = .line
        check("Width", "line")
        session.selectTool(.type)
        check("Size", "type")
        session.selectTool(.marquee)
        session.selectAll()
        check("Size", "selection")
    }

    /// Up and Down step every field the Mac's tool bars step, a unit of what the field shows (a pixel, a percent, a
    /// degree), Shift ten; the others (the Crop bar's sizes, say) leave the arrows to the field, as the Mac's do.
    @Test func theBarsFieldsStepWithTheArrowsAsTheMacs() throws {
        let session = try session()
        /// What Up and Down step each named field of the bar by, nil where they don't.
        func steps() -> [String: Double?] {
            let bar = bar(for: session, width: 2400)
            var steps: [String: Double?] = [:]
            for row in views(SliderField.self, in: bar) { steps[row.caption.text ?? ""] = row.arrowStep }
            for field in views(NumberField.self, in: bar) where field.caption != nil || field.field.accessibilityLabel != nil {
                steps[field.caption?.text ?? field.field.accessibilityLabel ?? ""] = field.arrowStep
            }
            return steps
        }
        func check(_ captions: [String], _ what: String) {
            let found = steps()
            for caption in captions { #expect(found[caption] == .some(1), "\(what) \(caption): \(found)") }
        }
        session.selectTool(.brush)
        check(["Size", "Hardness", "Opacity", "Smoothing"], "brush")
        session.selectTool(.blur)
        session.blurMode = .blur
        check(["Size", "Hardness", "Strength", "Radius"], "blur")
        session.selectTool(.gradient)
        check(["Opacity"], "gradient")
        session.selectTool(.wand)
        session.wandMode = .wand
        check(["Tolerance"], "wand")
        session.wandMode = .object
        check(["Edge"], "object")
        session.selectTool(.marquee)
        session.selectAll()
        check(["Size"], "selection")
        session.selectTool(.shape)
        session.shapeKind = .rectangle
        check(["Width", "Radius"], "rectangle")
        session.shapeKind = .line
        check(["Width"], "line")
        session.selectTool(.type)
        check(["Size", "Tracking", "Leading"], "type")
        session.selectTool(.move)
        check(["X", "Y", "W", "H", "Angle", "Scale"], "transform")
        session.selectTool(.zoom)
        check(["Zoom percentage"], "zoom")
    }

    /// The Type bar's color is captioned, as the Mac's has been since 1.6.15: "Color", just before its swatch.
    @Test func theTypeBarCaptionsItsColor() throws {
        let session = try session()
        session.selectTool(.type)
        let bar = bar(for: session, width: 2400)
        let swatch = try #require(views(SwatchButton.self, in: bar).first { $0.accessibilityLabel == "Text color" })
        let caption = try #require(views(UILabel.self, in: bar).first { $0.text == "Color" })
        let all = views(UIView.self, in: bar)
        let at = try #require(all.firstIndex { $0 === caption }), swatchAt = try #require(all.firstIndex { $0 === swatch })
        #expect(at < swatchAt)
        #expect(!all[(at + 1)..<swatchAt].contains { $0 is UIControl })
    }

    /// Every color to tap is drawn alike, as the Mac's since 1.6.15: a 30-point square with rounded corners, its color
    /// to the edge, and a thin light outline that keeps a color matching what's behind it in sight. The Shape and Type
    /// bars' and the rail's.
    @Test func everySwatchIsTheMacsRoundedSquare() throws {
        let session = try session()
        session.selectTool(.shape)
        session.shapeKind = .rectangle
        var swatches = views(SwatchButton.self, in: bar(for: session, width: 2400))
        #expect(swatches.contains { $0.accessibilityLabel == "Fill color" })
        session.selectTool(.type)
        swatches += views(SwatchButton.self, in: bar(for: session, width: 2400))
        #expect(swatches.contains { $0.accessibilityLabel == "Text color" })
        let rail = ToolRailView(frame: CGRect(x: 0, y: 0, width: 56, height: 1600))
        rail.layoutIfNeeded()
        swatches += views(SwatchButton.self, in: rail)
        #expect(swatches.contains { $0.accessibilityLabel == "Background color" })
        for swatch in swatches {
            let name = swatch.accessibilityLabel ?? "?"
            #expect(swatch.bounds.size == CGSize(width: 30, height: 30), "\(name)")
            #expect(swatch.layer.cornerRadius == 8 && swatch.layer.cornerCurve == .continuous, "\(name)")
            #expect(swatch.layer.borderWidth == 1, "\(name)")
            #expect(swatch.layer.borderColor.map { UIColor(cgColor: $0) } == UIColor(white: 1, alpha: 0.26), "\(name)")
            #expect(swatch.subviews.isEmpty, "\(name)")
            swatch.color = PaletteColor(red: 1, green: 0, blue: 0)
            #expect(swatch.backgroundColor == UIColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), "\(name)")
        }
    }

    /// Flip Horizontal and Flip Vertical are the Mac's symbols side by side in one pill, as on the Mac since 1.6.4,
    /// and flip the layer.
    @Test func theTransformBarsFlipsShareAPill() throws {
        let session = try session()
        session.selectTool(.move)
        session.beginTransform()
        let bar = bar(for: session, width: 2400)
        let flips = try ["Flip Horizontal", "Flip Vertical"].map { name in
            try #require(views(UIButton.self, in: bar).first { $0.accessibilityLabel == name })
        }
        #expect(flips[0].configuration?.title == nil && flips[0].configuration?.image != nil)
        let pill = try #require(flips[0].superview as? ButtonPill)
        #expect(flips[1].superview === pill)
        flips[0].sendActions(for: .primaryActionTriggered)
        #expect(session.transformEdit?.draft.flipX == true)
    }

    /// A gradient waiting for them has Cancel and Apply at the Gradient bar's end.
    @Test func applySitsAtTheGradientBarsEnd() throws {
        let session = try session()
        session.selectTool(.gradient)
        session.beginGradient(at: CGPoint(x: 10, y: 10))
        session.moveGradient(end: CGPoint(x: 200, y: 10))
        let bar = bar(for: session, width: 2400)
        let apply = try #require(views(UIButton.self, in: bar).first { $0.configuration?.title == "Apply" })
        #expect(abs(gap(after: apply, in: bar) - 18) < 1)
    }

    /// The Crop bar has Cancel and Apply Crop at its end.
    @Test func applyCropSitsAtTheCropBarsEnd() throws {
        let session = try session()
        session.selectTool(.crop)
        let bar = bar(for: session, width: 1032)
        let apply = try #require(views(UIButton.self, in: bar).first { $0.configuration?.title == "Apply Crop" })
        #expect(abs(gap(after: apply, in: bar) - 18) < 1)
    }

    /// The Shape bar has the Mac's controls in the Mac's order: the shape, the swatch of the color it's filled with, then
    /// a line's width, or a rectangle's radius and Smooth Corners, which is dimmed at a radius of 0 and says why.
    @Test func theShapeBarOffersSmoothCornersAsTheMacs() throws {
        let session = try session()
        session.selectTool(.shape)
        session.shapeKind = .rectangle
        let bar = bar(for: session, width: 2400)
        func smoothCorners() -> UIButton? { views(UIButton.self, in: bar).first { $0.configuration?.title == "Smooth Corners" } }
        /// Whether the views `shown` come in this order along the bar.
        func inOrder(_ shown: UIView...) -> Bool {
            let all = views(UIView.self, in: bar)
            let places = shown.compactMap { view in all.firstIndex { $0 === view } }
            return places.count == shown.count && places == places.sorted()
        }
        let kinds = try #require(views(UISegmentedControl.self, in: bar).first)
        let swatch = try #require(views(SwatchButton.self, in: bar).first)
        let radius = try #require(views(SliderField.self, in: bar).first { views(UILabel.self, in: $0).first?.text == "Radius" })
        let smooth = try #require(smoothCorners())
        #expect(inOrder(kinds, swatch, radius, smooth))
        #expect(swatch.accessibilityLabel == "Fill color" && views(UILabel.self, in: bar).contains { $0.text == "Fill" })
        #expect(!smooth.isEnabled && !smooth.isSelected)
        #expect(smooth.accessibilityHint == "Smooth corners need a radius above 0.")

        session.shapeCornerRadius = 12
        bar.setNeedsUpdateProperties()
        bar.updatePropertiesIfNeeded()
        #expect(smooth.isEnabled && smooth.accessibilityHint == nil)
        smooth.isSelected = true
        smooth.sendActions(for: .primaryActionTriggered)
        #expect(session.shapeSmoothing)
        session.beginShape(at: CGPoint(x: 10, y: 10))
        #expect(session.shapeDraft?.smoothing == true)
        session.cancelShape()
        // Back at 0 it stays on, dimmed, as the Mac's checkbox does.
        session.shapeCornerRadius = 0
        bar.setNeedsUpdateProperties()
        bar.updatePropertiesIfNeeded()
        #expect(!smooth.isEnabled && smooth.isSelected)

        session.shapeKind = .line
        bar.setNeedsUpdateProperties()
        bar.updatePropertiesIfNeeded()
        #expect(smoothCorners() == nil)
        let width = try #require(views(SliderField.self, in: bar).first { views(UILabel.self, in: $0).first?.text == "Width" })
        let lineKinds = try #require(views(UISegmentedControl.self, in: bar).first)
        let lineSwatch = try #require(views(SwatchButton.self, in: bar).first)
        #expect(inOrder(lineKinds, lineSwatch, width))
        // Its slider runs 1–50, as the Mac's; typing reaches further.
        #expect(views(UISlider.self, in: width).first.map { [$0.minimumValue, $0.maximumValue] } == [1, 50])
    }

    /// Each ratio the Crop bar offers but Free holds the frame to a shape, Canvas to the canvas's own: a name the session
    /// didn't know would leave the frame free.
    @Test func everyRatioTheCropBarOffersHoldsTheFrame() throws {
        let session = try session()
        session.selectTool(.crop)
        let bar = bar(for: session, width: 1032)
        let ratio = try #require(views(PopUpButton.self, in: bar).first { $0.accessibilityLabel == "Ratio" })
        let titles = (ratio.menu?.children ?? []).flatMap { ($0 as? UIMenu)?.children ?? [$0] }.map(\.title)
        #expect(titles == ["Free", "Canvas", "1:1", "4:3", "16:9", "2.39:1", "3:4", "9:16"])
        for title in titles {
            ratio.onChoose(title)
            #expect((session.cropRatio == nil) == (title == "Free"), "\(title)")
        }
        ratio.onChoose("Canvas")
        #expect(session.cropRatio == 4.0 / 3)
    }

    /// A live field, which applies each keystroke that makes a number, keeps what's being typed when the value it
    /// applied comes back to it: "1." stays "1.", for the "5" that makes 1.5.
    @Test func aLiveFieldKeepsWhatsBeingTyped() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        let number = NumberField(caption: "Scale", width: 60, range: 0...100, format: NumberField.upTo(2))
        number.live = true
        var applied: [Double] = []
        number.onChange = { value in
            applied.append(value)
            number.show(value)
        }
        number.show(1)
        number.frame = CGRect(x: 10, y: 10, width: 200, height: 34)
        window.addSubview(number)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try #require(number.field.becomeFirstResponder())
        for text in ["1", "1.", "1.5"] {
            number.field.text = text
            number.field.sendActions(for: .editingChanged)
            #expect(number.field.text == text)
        }
        #expect(applied == [1, 1, 1.5])
        // A value from elsewhere, as Undo, replaces it.
        number.show(3)
        #expect(number.field.text == "3")
        number.field.resignFirstResponder()
        #expect(applied == [1, 1, 1.5])
    }
}
