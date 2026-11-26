import UIKit

/// The bar under the tabs with the settings of the tool in hand, as the Mac's tool header: the tool's name, then
/// what it can be set to. A tool that doesn't work by touch yet says so. The bar scrolls when its settings outgrow
/// the window.
final class ToolOptionsBar: UIView {
    var session: EditorSession? {
        didSet {
            guard session !== oldValue else { return }
            shownKey = nil
            setNeedsUpdateProperties()
        }
    }
    /// Opens the foreground color's picker from the brush's Color swatch, as the rail's swatch does, when it can.
    var onChooseForeground: (UIView) -> Void = { _ in }
    /// The Shape bar's Fill (false) or Stroke (true) swatch was tapped: the window shows the picker over it.
    var onPickShapeColor: (_ stroke: Bool, _ source: UIView) -> Void = { _, _ in }
    /// Opens the font picker, or the text color's, from the Type bar.
    var onChooseFont: (UIView) -> Void = { _ in }
    var onChooseTextColor: (UIView) -> Void = { _ in }
    /// Whether the window can show the pickers now: not while it shows anything else but an effect's panel, nor while
    /// an export is under way, as its commands that show something wait then: asked the moment they're asked for, as
    /// the window may have changed since it last looked.
    var canPresent: () -> Bool = { true }
    /// Whether what opens them is dimmed, as it is while the window can't show them: but not while what it shows is a
    /// picker the bar or the rail opened, under which nothing in the bar can be reached, and whose color its swatches
    /// show as it's picked, until it begins to go.
    var dimsPickerControls = false { didSet { if dimsPickerControls != oldValue { setNeedsUpdateProperties() } } }
    /// Who draws, for whether Apple Pencil's pressure reaches the Brush.
    var input = DrawingInput.shared { didSet { setNeedsUpdateProperties() } }
    /// The pressure under the stroke going on in the tab's canvas, for the Brush's Size and Opacity to show live.
    var strokePressure: StrokePressure? { didSet { if strokePressure !== oldValue { setNeedsUpdateProperties() } } }
    /// Says something in the status line, as a caption's tap sets its field to follow the pressure or not.
    var onFlash: (String) -> Void = { _ in }
    /// Warns in the status line, as a tap on a caption whose field can't follow the pressure says so.
    var onWarn: (String) -> Void = { _ in }

    static let height: CGFloat = 50

    private let scroll = UIScrollView()
    private let content = UIStackView()
    /// What the bar was built for; it's built again when that changes, and only its values are updated otherwise.
    private var shownKey: Key?
    /// Puts the session's current values into the controls. Run on every update, so UIKit follows what they read.
    private var refreshers: [(EditorSession) -> Void] = []
    /// The modifier keys held, which Auto Select and the aspect-ratio lock show turned the other way, as on the Mac.
    var heldKeys: UIKeyModifierFlags = [] { didSet { if heldKeys != oldValue { setNeedsUpdateProperties() } } }
    /// Whether the bar being built has space of its own, which keeps what follows it at the bar's end.
    private var hasSpace = false

    private struct Key: Equatable {
        let tool: NavigationTool
        let brushMode: BrushToolMode
        let blurMode: BlurToolMode
        let maskSelected: Bool
        let hasDocument: Bool
        /// An ellipse shows Anti-alias and a rectangle doesn't; Wand and Object have settings of their own.
        let marqueeKind: LassoKind
        let wandMode: WandMode
        /// A line has a width and a rectangle a corner radius.
        let shapeKind: ShapeKind
        /// A selected shape or line shows its own controls.
        let shapeLayout: ShapeLayout?
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        content.spacing = 14
        content.alignment = .center
        scroll.addSubview(content)
        addSubview(scroll)
        for view in [scroll, content] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            content.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
            content.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            // At least as wide as the bar, so a trailing spacer can push Cancel and Apply to its end.
            content.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateProperties() {
        super.updateProperties()
        guard let session else { return }
        let key = Key(tool: session.tool, brushMode: session.brushMode, blurMode: session.blurMode,
                      maskSelected: session.isMaskSelected, hasDocument: session.document != nil,
                      marqueeKind: session.marqueeKind, wandMode: session.wandMode, shapeKind: session.shapeKind,
                      shapeLayout: session.tool == .shape ? ShapeLayout(session) : nil)
        if key != shownKey {
            shownKey = key
            build(for: session)
        }
        for refresh in refreshers { refresh(session) }
    }

    private func build(for session: EditorSession) {
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        refreshers = []
        hasSpace = false
        switch session.tool {
        case .move: buildTransform()
        case .marquee, .lasso, .wand: buildSelection(for: session)
        case .crop: buildCrop()
        case .gradient: buildGradient(for: session)
        case .shape: buildShape(for: session)
        case .type: buildType()
        case let tool where tool.isBrushTool && ToolRailView.touchTools.contains(tool): buildBrush(for: session)
        case .hand, .zoom: buildNavigation(zoom: session.tool == .zoom)
        case .eyedropper: buildEyedropper()
        case .idle: add(OptionControls.title("Select a tool"))
        case let tool:
            add(OptionControls.title(Self.name(of: tool)))
            add(OptionControls.caption("Not on iPad yet", color: .secondaryLabel))
        }
        // The room to spare goes after the settings, unless the bar's own space keeps its last controls at its end.
        if !hasSpace { add(UIView()) }
        scroll.contentOffset = .zero
        // Return or Escape in a field gives the keyboard back to the canvas, so a tool's key works straight away, as
        // on the Mac.
        for field in Self.numberFields(in: content) {
            field.onCommit = { [weak self] in self?.session?.canvasFocusRequest += 1 }
        }
    }

    private static func numberFields(in view: UIView) -> [NumberField] {
        view.subviews.flatMap { subview in ((subview as? NumberField).map { [$0] } ?? []) + numberFields(in: subview) }
    }

    private func add(_ view: UIView) { content.addArrangedSubview(view) }

    /// Space for the room the bar has to spare, so what's added after it sits at the bar's end, as on the Mac.
    private func addSpace() {
        add(UIView())
        hasSpace = true
    }

    /// The tool's name as the Mac's header shows it, without its key.
    static func name(of tool: NavigationTool) -> String {
        switch tool {
        case .marquee: "Marquee"
        case .lasso: "Lasso"
        case .wand: "Magic"
        case .crop: "Crop"
        case .spotHealing: "Spot Healing"
        case .cloneStamp: "Clone Stamp"
        case .gradient: "Gradient"
        case .shape: "Shape"
        case .type: "Type"
        default: tool.label.components(separatedBy: " (").first ?? tool.label
        }
    }

    // MARK: Transform

    private func buildTransform() {
        let title = OptionControls.title("Transform")
        // Command flips Auto Select while it's held, and Shift the lock, and they show it flipped, as on the Mac.
        let autoSelect = OptionControls.checkbox("Auto Select") { [weak self] in
            guard let self else { return }
            session?.transformAutoSelect = $0 != heldKeys.contains(.command)
        }
        // Hidden, a drag anywhere moves the layer, with no handle in the way.
        let controls = OptionControls.checkbox("Show Controls") { [weak self] in self?.session?.showsTransformControls = $0 }
        let x = transformField("X") { $0.origin.x = $1 }
        let y = transformField("Y") { $0.origin.y = $1 }
        let width = transformField("W", range: 1...30_000) { [weak self] value, number in self?.resize(&value, to: number, width: true) }
        let height = transformField("H", range: 1...30_000) { [weak self] value, number in self?.resize(&value, to: number, width: false) }
        let lock = OptionControls.symbolToggle("link", label: "Lock aspect ratio") { [weak self] in
            guard let self else { return }
            session?.locksTransformRatio = $0 != heldKeys.contains(.shift)
        }
        let scale = NumberField(caption: "Scale", unit: "%", width: 64, range: 0.1...30_000, format: NumberField.upToTwoDecimals)
        scale.live = true
        scale.onChange = { [weak self] number in
            guard let self, number > 0 else { return }
            let pixelSize = self.pixelSize
            self.change { $0 = $0.scaled(toPercent: number, pixelSize: pixelSize) }
        }
        scale.onFinish = { [weak self] in self?.finishFields() }
        let angle = transformField("Angle", unit: "°", width: 60, range: -360...360) { $0.rotation = $1.truncatingRemainder(dividingBy: 360) }
        let sampling = PopUpButton()
        sampling.accessibilityLabel = "Sampling"
        sampling.onChoose = { [weak self] name in
            guard let mode = LayerSampling(rawValue: name) else { return }
            self?.change { $0.sampling = mode }
            self?.finishFields()
        }
        // The Mac's symbols, side by side in one pill.
        let flipH = OptionControls.iconButton(UIImage(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right"),
                                              label: "Flip Horizontal") { [weak self] in
            self?.change { $0.flipX.toggle() }
            self?.finishFields()
        }
        let flipV = OptionControls.iconButton(UIImage(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down"),
                                              label: "Flip Vertical") { [weak self] in
            self?.change { $0.flipY.toggle() }
            self?.finishFields()
        }
        let flips = ButtonPill([flipH, flipV])
        let cancel = OptionControls.button("Cancel") { [weak self] in self?.session?.cancelTransform() }
        let apply = OptionControls.button("Apply", prominent: true) { [weak self] in self?.session?.commitTransform() }
        let pending = OptionControls.row([cancel, apply])

        for view in [title, autoSelect, controls, x, y, width, height, lock, scale, angle, sampling, flips] as [UIView] { add(view) }
        content.setCustomSpacing(6, after: width)
        content.setCustomSpacing(6, after: height)
        addSpace()
        add(pending)

        refreshers.append { [weak self] session in
            guard let self else { return }
            title.text = session.transformTargetsMask ? "Transform Mask" : "Transform"
            autoSelect.isSelected = session.transformAutoSelect != self.heldKeys.contains(.command)
            autoSelect.isEnabled = session.document != nil
            controls.isSelected = session.showsTransformControls
            controls.isEnabled = session.document != nil
            lock.isSelected = session.locksTransformRatio != self.heldKeys.contains(.shift)
            let value = self.shownTransform
            x.show(value.origin.x)
            y.show(value.origin.y)
            width.show(value.size.width)
            height.show(value.size.height)
            scale.show(value.scalePercent(pixelSize: self.pixelSize))
            angle.show(value.rotation)
            sampling.show([LayerSampling.allCases.map(\.rawValue)], chosen: value.sampling.rawValue)
            // Numbers describe an ordinary transform; while distorted, the handles are the controls.
            let editable = (session.canTransform || session.transformEdit != nil) && session.transformEdit?.corners == nil
            for field in [x, y, width, height, scale, angle] { field.isEnabled = editable }
            for control in [lock, sampling] as [UIControl] { control.isEnabled = editable }
            flips.isEnabled = editable
            // Only an edit that waits for them (typed values, a distortion) has anything to cancel or apply; a drag
            // applies itself when it's let go.
            let waiting = session.transformEdit?.persistent == true
            pending.alpha = waiting ? 1 : 0
            pending.isUserInteractionEnabled = waiting
        }
    }

    /// The transform the fields show: the one being edited, else the active layer's.
    private var shownTransform: LayerTransform {
        guard let session else { return LayerTransform(origin: .zero, size: CGSize(width: 1, height: 1)) }
        return session.transformEdit?.draft ?? session.activeLayer.map { session.editedTransform(for: $0) }
            ?? LayerTransform(origin: .zero, size: CGSize(width: 1, height: 1))
    }

    /// 100% scale: the layer's pixels (a blank layer's size before this edit, so typing doesn't compound).
    private var pixelSize: CGSize { session?.transformPixelSize ?? session?.activeLayer?.size ?? shownTransform.size }

    private func transformField(_ caption: String, unit: String? = nil, width: CGFloat = 70,
                                range: ClosedRange<Double> = -30_000...30_000,
                                set: @escaping (inout LayerTransform, CGFloat) -> Void) -> NumberField {
        let field = NumberField(caption: caption, unit: unit, width: width, range: range, format: NumberField.upToTwoDecimals)
        field.live = true
        field.onChange = { [weak self] number in self?.change { set(&$0, CGFloat(number)) } }
        field.onFinish = { [weak self] in self?.finishFields() }
        return field
    }

    /// A value typed or scrubbed shows on the canvas as it changes and is applied, as one undo step, once the field is
    /// done with it, as on the Mac: a transform never resamples the layer's pixels, so there is nothing to confirm. An
    /// edit already waiting for Apply takes it as part of that edit.
    private func change(_ update: (inout LayerTransform) -> Void) {
        guard let session else { return }
        if session.transformEdit == nil {
            session.beginTransform(persistent: false)
            session.transformEdit?.fromFields = true
        }
        guard var value = session.transformEdit?.draft else { return }
        update(&value)
        session.previewTransform(value)
    }

    private func finishFields() {
        if session?.transformEdit?.fromFields == true { session?.commitTransform() }
    }

    private func resize(_ value: inout LayerTransform, to number: CGFloat, width: Bool) {
        guard number >= 1 else { return }
        let locked = session?.locksTransformRatio == true
        if width {
            if locked { value.size.height *= number / value.size.width }
            value.size.width = number
        } else {
            if locked { value.size.width *= number / value.size.height }
            value.size.height = number
        }
    }

    // MARK: Brushes

    private func buildBrush(for session: EditorSession) {
        let tool = session.tool
        let name = tool == .spotHealing ? "Spot Healing" : tool == .cloneStamp ? "Clone Stamp" : tool == .blur ? "Smear"
            : session.brushMode == .erase ? "Eraser" : "Brush"
        add(OptionControls.title(name))

        if tool == .brush {
            let modes = BrushToolMode.allCases
            let picker = OptionControls.segments(modes.map(\.rawValue)) { [weak self] in self?.session?.brushMode = modes[$0] }
            add(picker)
            refreshers.append { picker.selectedSegmentIndex = modes.firstIndex(of: $0.brushMode) ?? 0 }
        }
        if tool == .blur {
            let modes = BlurToolMode.allCases
            let picker = OptionControls.segments(modes.map(\.rawValue)) { [weak self] in self?.session?.blurMode = modes[$0] }
            add(picker)
            refreshers.append { picker.selectedSegmentIndex = modes.firstIndex(of: $0.blurMode) ?? 0 }
        }
        if tool == .spotHealing {
            let modes = SpotHealingMode.allCases
            let picker = OptionControls.segments(modes.map(\.rawValue)) { [weak self] in self?.session?.spotHealingMode = modes[$0] }
            add(picker)
            refreshers.append { picker.selectedSegmentIndex = modes.firstIndex(of: $0.spotHealingMode) ?? 0 }
        }
        if tool == .cloneStamp {
            // Aligned keeps the source moving with the brush between strokes; off, every stroke starts at the source.
            let aligned = OptionControls.checkbox("Aligned") { [weak self] in self?.session?.cloneSettings.aligned = $0 }
            add(aligned)
            refreshers.append { aligned.isSelected = $0.cloneSettings.aligned }
            let sample = OptionControls.segments(["This Layer", "All Layers"]) { [weak self] in
                self?.session?.cloneSettings.sampleAllLayers = $0 == 1
            }
            add(sample)
            refreshers.append { sample.selectedSegmentIndex = $0.cloneSettings.sampleAllLayers ? 1 : 0 }
        }

        let size = NumberField(caption: "Size", unit: "px", width: 56, range: 1...2000)
        size.onChange = { [weak self] in self?.session?.brushSettings.diameter = CGFloat($0) }
        add(size)
        if tool == .brush, let caption = size.caption {
            followPressure(caption, setting: \.pressureSize, name: "size", field: "Size",
                           on: "a light touch paints a thinner line", off: "every stroke paints the same width",
                           hint: "Pen pressure sets the size: a light touch paints a thinner line")
            size.onLockedTap = { [weak self] in self?.onFlash(Self.lockedMessage(name: "size", field: "Size")) }
        } else {
            noteNoPressure(size.caption, field: "Size", tool: name)
        }
        refreshers.append { [weak self] session in
            let settings = session.brushSettings
            // Under a stroke, what it paints at now; at rest, the setting, the most the pressure reaches.
            let follows = self?.followsPressure(\.pressureSize, in: session) == true
            let live = follows ? self?.strokePressure?.value : nil
            size.isLocked = follows
            size.show(Double(settings.diameter), live: live.map { Double(settings.diameter * settings.dynamics($0).scale) })
        }

        let hardness = SliderField(caption: "Hardness", unit: "%", sliderRange: 0...1, fieldRange: 0...1, fieldScale: 100, sensitivity: 0.01)
        hardness.onChange = { [weak self] in self?.session?.brushSettings.hardness = CGFloat($0) }
        add(hardness)
        refreshers.append { session in
            hardness.show(Double(session.brushSettings.hardness))
            // A pencil is always hard, so Hardness has nothing to do with Anti-alias off.
            hardness.isEnabled = !(session.tool == .brush && !session.brushSettings.antialiased)
        }
        noteNoPressure(hardness.caption, field: "Hardness", tool: tool == .brush ? nil : name)

        let opacity = SliderField(caption: tool == .blur ? "Strength" : "Opacity", unit: "%", sliderRange: 0.01...1,
                                  fieldRange: 0.01...1, fieldScale: 100, sensitivity: 0.01)
        opacity.onChange = { [weak self] in self?.session?.brushSettings.opacity = CGFloat($0) }
        add(opacity)
        if tool == .brush {
            // Turned on, from 100%, so that the pressure reaches the whole range, whatever the field was set to.
            followPressure(opacity.caption, setting: \.pressureOpacity, name: "opacity", field: "Opacity",
                           on: "a light touch paints fainter, up to 100%", off: "every stroke paints the same",
                           hint: "Pen pressure sets the opacity: a light touch paints fainter, up to the brush’s Opacity",
                           turningOn: { $0.opacity = 1 })
            opacity.onLockedTap = { [weak self] in self?.onFlash(Self.lockedMessage(name: "opacity", field: "Opacity")) }
        } else {
            noteNoPressure(opacity.caption, field: tool == .blur ? "Strength" : "Opacity", tool: name)
        }
        refreshers.append { [weak self] session in
            let settings = session.brushSettings
            // Under a stroke, what it paints at now; at rest, the setting, the most the pressure reaches.
            let follows = self?.followsPressure(\.pressureOpacity, in: session) == true
            let live = follows ? self?.strokePressure?.value : nil
            opacity.isLocked = follows
            opacity.show(Double(settings.opacity), live: live.map { Double(settings.opacity * settings.dynamics($0).strength) })
        }

        // Blur softens by a radius of its own, apart from how strongly it lays the softening down. The slider covers
        // everyday radii; typing or scrubbing reaches up to 50.
        if tool == .blur, session.blurMode == .blur {
            let radius = SliderField(caption: "Radius", unit: "px", sliderRange: 0.5...20, fieldRange: 0.5...50, sensitivity: 0.1,
                                     format: { abs($0 - $0.rounded()) < 0.05 ? String(Int($0.rounded())) : String(format: "%.1f", $0) })
            radius.onChange = { [weak self] in self?.session?.brushSettings.blurRadius = CGFloat($0) }
            add(radius)
            refreshers.append { radius.show(Double($0.brushSettings.blurRadius)) }
            noteNoPressure(radius.caption, field: "Radius", tool: name)
        }
        // Paint and Erase only: healing, cloning and smearing have their own feel.
        if tool == .brush {
            let smoothing = SliderField(caption: "Smoothing", sliderRange: 0...100, fieldRange: 0...100, sensitivity: 1)
            smoothing.onChange = { [weak self] in self?.session?.brushSettings.smoothing = CGFloat($0) }
            add(smoothing)
            refreshers.append { smoothing.show(Double($0.brushSettings.smoothing)) }
            noteNoPressure(smoothing.caption, field: "Smoothing", tool: nil)
            let antialias = OptionControls.checkbox("Anti-alias") { [weak self] in self?.session?.brushSettings.antialiased = $0 }
            antialias.setHelp("Smooth edges; turn off for hard pixel edges, like a pencil",
                              hint: "Turned off, paints hard pixel edges, like a pencil.")
            add(antialias)
            refreshers.append { antialias.isSelected = $0.brushSettings.antialiased }
        }

        if session.isMaskSelected {
            let paint = OptionControls.segments(["Black · Hide", "White · Reveal"]) { [weak self] in self?.session?.maskPaintWhite = $0 == 1 }
            add(paint)
            refreshers.append { paint.selectedSegmentIndex = $0.maskPaintWhite ? 1 : 0 }
        }
        addSpace()
        // Until Clone Stamp has a source, as the Mac's bar says, where its Option-click sets it.
        if tool == .cloneStamp {
            let hint = OptionControls.caption("Tap where to copy from", color: .secondaryLabel)
            add(hint)
            refreshers.append { hint.isHidden = $0.cloneSource != nil }
        }
        if session.isMaskSelected { add(OptionControls.caption("Mask", color: .secondaryLabel)) }

        refreshers.append { [weak self] session in
            self?.content.isUserInteractionEnabled = !session.showsBusy
            self?.content.alpha = session.showsBusy ? 0.5 : 1
        }
    }

    // MARK: Apple Pencil's pressure

    /// Makes `caption` a toggle for `setting` while Apple Pencil's pressure reaches the Brush, as Photoshop's buttons
    /// beside Size and Opacity are: purple while the pressure sets the field, and a tap says in the status line, whole,
    /// what sets it now. Otherwise it's the caption it was. Built either way, so a mode switched doesn't build the bar
    /// again, which would scroll it back. `turningOn` changes the settings as the tap turns the pressure on.
    private func followPressure(_ caption: FieldCaption, setting: WritableKeyPath<BrushSettings, Bool>, name: String,
                                field: String, on: String, off: String, hint: String,
                                turningOn: ((inout BrushSettings) -> Void)? = nil) {
        caption.toggleHint = hint
        caption.onToggle = { [weak self] in
            guard let self, let session else { return }
            // A value being typed goes in first, so what the tap sets wins over it, rather than it going in as the lock
            // takes the keyboard.
            endEditing(true)
            session.brushSettings[keyPath: setting].toggle()
            if session.brushSettings[keyPath: setting] { turningOn?(&session.brushSettings) }
            onFlash(session.brushSettings[keyPath: setting]
                ? "Apple Pencil’s pressure sets the \(name): \(on)" : "The \(field) field sets the \(name): \(off)")
        }
        refreshers.append { [weak self] session in
            caption.isToggle = self?.input.followsPressure == true
            caption.isOn = session.brushSettings[keyPath: setting]
        }
    }

    /// Makes a tap on `caption`, in Pressure Sensitivity, warn that its field doesn't follow Apple Pencil's pressure:
    /// only the Brush's Size and Opacity do. `tool` is the bar's title, said for a tool other than the Brush.
    private func noteNoPressure(_ caption: FieldCaption?, field: String, tool: String?) {
        guard let caption else { return }
        caption.onNote = { [weak self] in self?.onWarn(Self.noPressureMessage(field: field, tool: tool)) }
        refreshers.append { [weak self] _ in caption.isNote = self?.input.followsPressure == true }
    }

    /// What a tap on a caption whose field doesn't follow the pressure says, whole: that it doesn't, and what does.
    static func noPressureMessage(field: String, tool: String?) -> String {
        if let tool { "\(tool)’s \(field) doesn’t follow Apple Pencil’s pressure · Only the Brush’s Size and Opacity do" }
        else { "\(field) doesn’t follow Apple Pencil’s pressure · Only Size and Opacity do" }
    }

    /// Whether Apple Pencil's pressure sets `setting`'s field: in Pressure Sensitivity, with the Brush, whose fields
    /// alone follow it, set to.
    private func followsPressure(_ setting: KeyPath<BrushSettings, Bool>, in session: EditorSession) -> Bool {
        session.tool == .brush && input.followsPressure && session.brushSettings[keyPath: setting]
    }

    /// What a tap on a field the pressure sets says: what sets it, and how to set it by hand.
    static func lockedMessage(name: String, field: String) -> String {
        "Apple Pencil’s pressure sets the \(name) · Tap the \(field) label to set it yourself"
    }

    // MARK: Selections

    private func buildSelection(for session: EditorSession) {
        let tool = session.tool
        add(OptionControls.title(Self.name(of: tool)))
        // The outline's shape, or how the Magic tool selects; changing it drops an outline being drawn.
        if tool == .marquee {
            let kinds = LassoKind.marqueeChoices
            let picker = OptionControls.segments(kinds.map(\.rawValue)) { [weak self] index in
                self?.session?.cancelLasso()
                self?.session?.marqueeKind = kinds[index]
            }
            add(picker)
            refreshers.append { picker.selectedSegmentIndex = kinds.firstIndex(of: $0.marqueeKind) ?? 0 }
        } else if tool == .wand {
            let modes = WandMode.allCases
            let picker = OptionControls.segments(modes.map(\.rawValue)) { [weak self] index in
                self?.session?.cancelLasso()
                self?.session?.wandMode = modes[index]
            }
            add(picker)
            refreshers.append { picker.selectedSegmentIndex = modes.firstIndex(of: $0.wandMode) ?? 0 }
        } else {
            let kinds = LassoKind.lassoChoices
            let picker = OptionControls.segments(kinds.map(\.rawValue)) { [weak self] index in
                self?.session?.cancelLasso()
                self?.session?.lassoKind = kinds[index]
            }
            add(picker)
            refreshers.append { picker.selectedSegmentIndex = kinds.firstIndex(of: $0.lassoKind) ?? 0 }
        }
        // New, Add or Subtract. On a keyboard, Shift and Option choose for one outline, and this shows them held.
        let modes = SelectionMode.allCases
        let mode = OptionControls.segments(modes.map(\.rawValue)) { [weak self] in self?.session?.selectionModeChoice = modes[$0] }
        add(mode)
        refreshers.append { mode.selectedSegmentIndex = modes.firstIndex(of: $0.displayedSelectionMode) ?? 0 }

        if tool == .wand, session.wandMode == .wand {
            let tolerance = NumberField(caption: "Tolerance", width: 44, range: 0...255)
            tolerance.onChange = { [weak self] in self?.session?.wandSettings.tolerance = Int($0.rounded()) }
            let sizes = WandSampleSize.allCases
            let sample = PopUpButton()
            sample.accessibilityLabel = "Sample Size"
            sample.onChoose = { [weak self] title in
                if let size = sizes.first(where: { $0.title == title }) { self?.session?.wandSettings.sampleSize = size }
            }
            let layers = OptionControls.segments(["This Layer", "All Layers"]) { [weak self] in self?.session?.wandSettings.sampleAllLayers = $0 == 1 }
            let contiguous = OptionControls.checkbox("Contiguous") { [weak self] in self?.session?.wandSettings.contiguous = $0 }
            for view in [tolerance, sample, layers, contiguous] as [UIView] { add(view) }
            refreshers.append { session in
                tolerance.show(Double(session.wandSettings.tolerance))
                sample.show([sizes.map(\.title)], chosen: session.wandSettings.sampleSize.title)
                layers.selectedSegmentIndex = session.wandSettings.sampleAllLayers ? 1 : 0
                contiguous.isSelected = session.wandSettings.contiguous
            }
        }
        if tool == .wand, session.wandMode == .object {
            let layers = OptionControls.segments(["This Layer", "All Layers"]) { [weak self] in
                self?.session?.objectSelectionSettings.sampleAllLayers = $0 == 1
            }
            // Positive values tighten the detected outline, negative ones loosen it.
            let edge = NumberField(caption: "Edge", unit: "px", width: 40, range: -10...10)
            edge.onChange = { [weak self] in self?.session?.objectSelectionSettings.edgeOffset = Int($0.rounded()) }
            for view in [layers, edge] as [UIView] { add(view) }
            refreshers.append { session in
                layers.selectedSegmentIndex = session.objectSelectionSettings.sampleAllLayers ? 1 : 0
                edge.show(Double(session.objectSelectionSettings.edgeOffset))
            }
        }
        // Rectangles land on whole pixels, so smoothing doesn't apply, as in Photoshop; ellipses curve.
        if tool != .marquee || session.marqueeKind == .ellipse {
            let antialias = OptionControls.checkbox("Anti-alias") { [weak self] in self?.session?.selectionAntialiased = $0 }
            add(antialias)
            refreshers.append { antialias.isSelected = $0.selectionAntialiased }
        }
        add(modifyControls())
        addSpace()
        let empty = OptionControls.caption("Empty selection", color: .secondaryLabel)
        let deselect = OptionControls.button("Deselect") { [weak self] in self?.session?.deselect() }
        add(empty)
        add(deselect)

        refreshers.append { [weak self] session in
            empty.isHidden = session.selection?.isEmpty != true
            deselect.isHidden = session.selection == nil
            deselect.isEnabled = session.canEditSelection
            let usable = !session.showsBusy && session.document != nil
            self?.content.isUserInteractionEnabled = usable
            self?.content.alpha = usable ? 1 : 0.5
        }
    }

    /// The Mac's Gradient bar: the gradient's shape and colors, Reverse and Opacity, and while a gradient waits for them,
    /// Cancel and Apply.
    private func buildGradient(for session: EditorSession) {
        let shapes = GradientShape.allCases
        let shape = OptionControls.segments(shapes.map(\.rawValue)) { [weak self] in self?.session?.gradientSettings.shape = shapes[$0] }
        let swatch = GradientSwatch()
        let styles = GradientStyle.allCases
        let style = PopUpButton()
        style.accessibilityLabel = "Colors"
        style.onChoose = { [weak self] name in
            guard let style = GradientStyle(rawValue: name) else { return }
            self?.session?.gradientSettings.style = style
        }
        let reverse = OptionControls.checkbox("Reverse") { [weak self] in self?.session?.gradientSettings.reversed = $0 }
        let opacity = SliderField(caption: "Opacity", unit: "%", sliderRange: 0.01...1, fieldRange: 0.01...1, fieldScale: 100,
                                  sensitivity: 0.01)
        opacity.onChange = { [weak self] in self?.session?.gradientSettings.opacity = CGFloat($0) }
        let cancel = OptionControls.button("Cancel") { [weak self] in self?.session?.cancelGradient() }
        let apply = OptionControls.button("Apply", prominent: true) { [weak self] in
            guard let session = self?.session else { return }
            Task { await session.commitGradient() }
        }
        let pending = OptionControls.row([cancel, apply])

        for view in [OptionControls.title("Gradient"), shape, swatch, style, reverse, opacity] as [UIView] { add(view) }
        addSpace()
        if session.isMaskSelected { add(OptionControls.caption("Mask", color: .secondaryLabel)) }
        add(pending)

        refreshers.append { [weak self] session in
            shape.selectedSegmentIndex = shapes.firstIndex(of: session.gradientSettings.shape) ?? 0
            swatch.colors = session.gradientColors(mask: false)
            style.show([styles.map(\.rawValue)], chosen: session.gradientSettings.style.rawValue)
            reverse.isSelected = session.gradientSettings.reversed
            opacity.show(Double(session.gradientSettings.opacity))
            let waiting = session.gradientEdit != nil
            pending.alpha = waiting ? 1 : 0
            pending.isUserInteractionEnabled = waiting
            let usable = !session.showsBusy && session.document != nil
            self?.content.isUserInteractionEnabled = usable
            self?.content.alpha = usable ? 1 : 0.5
        }
    }

    /// The Mac's Shape bar: the shape, the foreground color it's filled with, then a line's width, or a rectangle's
    /// corner radius and Smooth Corners.
    /// What the Shape bar shows, as the Mac's: a selected rectangle or ellipse takes the fill, stroke and radius, unless
    /// Line is chosen; that bar is the line being drawn, then the line just created.
    struct ShapeLayout: Equatable {
        let showsLine: Bool
        let showsStroke: Bool
        let showsRadius: Bool

        init(_ session: EditorSession) {
            let editsSelection = session.editingShapeLayer != nil && session.shapeKind != .line
            let editsLine = session.editingLineLayer != nil && (session.shapeKind == .line || session.editingShapeLayer == nil)
            showsLine = session.shapeKind == .line || editsLine
            showsStroke = !showsLine && (editsSelection || session.shapeKind != .line)
            if showsLine { showsRadius = false }
            else if let kind = session.editingShapeLayer?.liveShape?.style.kind { showsRadius = kind == .rectangle }
            else { showsRadius = session.shapeKind == .rectangle }
        }
    }

    /// The Mac's Shape bar: the kind, then Fill (a line's Color), a rectangle's or ellipse's Stroke and its width, a
    /// line's Width, Style and Cap, a rectangle's Radius and Smooth Corners. With a shape selected it shows and changes
    /// that shape, each change one step to undo, a drag across a slider or caption one step too; otherwise it sets the
    /// next shape.
    private func buildShape(for session: EditorSession) {
        let kinds = ShapeKind.allCases
        let kind = OptionControls.segments(kinds.map(\.rawValue)) { [weak self] index in
            self?.session?.cancelShape()
            self?.session?.shapeKind = kinds[index]
        }
        add(OptionControls.title("Shape"))
        add(kind)
        refreshers.append { kind.selectedSegmentIndex = kinds.firstIndex(of: $0.shapeKind) ?? 0 }
        let layout = ShapeLayout(session)
        let editsLine = session.editingLineLayer != nil && (session.shapeKind == .line || session.editingShapeLayer == nil)
        let editsSelection = session.editingShapeLayer != nil && session.shapeKind != .line

        let fill = ColorSwatchButton()
        fill.accessibilityLabel = "Fill color"
        fill.addAction(UIAction { [weak self, weak fill] _ in
            guard let self, let fill else { return }
            self.onPickShapeColor(false, fill)
        }, for: .primaryActionTriggered)
        let fillHelp = editsLine ? "Color of the selected line"
            : session.shapeKind == .line ? "Color of the next line"
            : editsSelection ? "Fill color of the selected shape"
            : "Shapes fill with the foreground color; tap to change it"
        fill.setHelp(fillHelp, hint: fillHelp + ".")
        add(OptionControls.row([OptionControls.caption(layout.showsStroke ? "Fill" : "Color", color: .secondaryLabel), fill],
                               spacing: 8))
        refreshers.append { [weak self] session in
            fill.color = session.displayedShapeFill
            fill.isEnabled = session.canEditPalette && self?.dimsPickerControls != true
        }

        /// A slider and field the selected shape's style follows, a drag across either one step to undo.
        func styleField(_ caption: String, slider: ClosedRange<Double>, field: ClosedRange<Double>,
                        set: @escaping (EditorSession, Double) -> Void, value: @escaping (EditorSession) -> Double) -> SliderField {
            let control = SliderField(caption: caption, unit: "px", sliderRange: slider, fieldRange: field, sensitivity: 1)
            control.onStart = { [weak self] in self?.session?.beginShapeStyleEdit() }
            control.onFinish = { [weak self] in self?.session?.finishShapeStyleEdit() }
            control.onChange = { [weak self] in
                guard let session = self?.session else { return }
                set(session, $0.rounded())
            }
            refreshers.append { control.show(value($0)) }
            return control
        }

        if layout.showsStroke {
            let stroke = ColorSwatchButton()
            stroke.accessibilityLabel = "Stroke color"
            stroke.addAction(UIAction { [weak self, weak stroke] _ in
                guard let self, let stroke else { return }
                self.onPickShapeColor(true, stroke)
            }, for: .primaryActionTriggered)
            stroke.setHelp("Stroke drawn inside the shape, in pixels. 0 draws none", hint: "Opens the color picker for the stroke.")
            // The slider covers everyday widths; typing or scrubbing reaches up to 5000.
            let width = styleField("Width", slider: 0...50, field: 0...5000,
                                   set: { $0.setDisplayedStrokeWidth($1) }, value: { $0.displayedStrokeWidth })
            add(OptionControls.row([OptionControls.caption("Stroke", color: .secondaryLabel), stroke], spacing: 8))
            add(width)
            refreshers.append { [weak self] session in
                stroke.color = session.displayedShapeStroke
                stroke.isEnabled = session.canEditPalette && self?.dimsPickerControls != true
            }
        }
        if layout.showsLine {
            add(styleField("Width", slider: 1...50, field: 1...5000,
                           set: { $0.setDisplayedLineWidth($1) }, value: { $0.displayedLineWidth }))
            let style = menuButton("Style", hint: editsLine ? "Dashes of the selected line; they grow with its width."
                                                            : "Solid, dashed or dotted; dashes grow with the line's width.")
            let cap = menuButton("Cap", hint: editsLine ? "How this line's ends are finished."
                                                        : "How the line's ends, and each of its dashes and dots, are finished.")
            // Captioned, as the Mac's pickers are.
            add(OptionControls.row([OptionControls.caption("Style", color: .secondaryLabel), style], spacing: 8))
            add(OptionControls.row([OptionControls.caption("Cap", color: .secondaryLabel), cap], spacing: 8))
            refreshers.append { [weak self] session in
                let current = session.displayedLineStyle
                style.configuration?.image = Self.lineSample(style: current)
                style.menu = UIMenu(children: ShapeLineStyle.allCases.map { option in
                    UIAction(title: option.rawValue, image: Self.lineSample(style: option), state: option == current ? .on : .off) { _ in
                        self?.session?.setDisplayedLineStyle(option)
                    }
                })
                let currentCap = session.displayedLineCap
                cap.configuration?.image = Self.lineSample(cap: currentCap)
                // Named beside its drawing, as the Mac's Cap is: the ends alone are hard to tell apart.
                cap.configuration?.title = currentCap.rawValue
                cap.menu = UIMenu(children: ShapeLineCap.allCases.map { option in
                    UIAction(title: option.rawValue, image: Self.lineSample(cap: option), state: option == currentCap ? .on : .off) { _ in
                        self?.session?.setDisplayedLineCap(option)
                    }
                })
            }
        }
        if layout.showsRadius {
            add(styleField("Radius", slider: 0...200, field: 0...5000,
                           set: { $0.setDisplayedCornerRadius($1) }, value: { $0.displayedCornerRadius }))
            // Squircle corners at 60% smoothing; square corners have nothing to smooth, so at a radius of 0 it's dimmed.
            let smooth = OptionControls.checkbox("Smooth Corners") { [weak self] in self?.session?.setDisplayedShapeSmoothing($0) }
            add(smooth)
            refreshers.append { session in
                smooth.isSelected = session.displayedShapeSmoothing
                smooth.isEnabled = session.displayedCornerRadius > 0
                if smooth.isEnabled {
                    // Its name says what it does, so only the dimmed state has a hint: why it can't be turned on.
                    smooth.setHelp("Use smooth squircle corners at 60% smoothing, matching Figma's iOS setting", hint: nil)
                } else {
                    smooth.setHelp("Set a radius above 0 to use smooth corners.", hint: "Smooth corners need a radius above 0.")
                }
            }
        }

        refreshers.append { [weak self] session in
            let usable = !session.showsBusy && session.document != nil
            self?.content.isUserInteractionEnabled = usable
            self?.content.alpha = usable ? 1 : 0.5
        }
    }

    /// A button showing its choice as a drawing, whose menu offers the others, named `label` for VoiceOver; marked as
    /// opening a menu, as the Mac's pop-up buttons are.
    private func menuButton(_ label: String, hint: String) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        configuration.indicator = .popup
        configuration.imagePadding = 6
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = OptionControls.controlFont
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = label
        button.accessibilityHint = hint
        return button
    }

    /// The Mac's drawings for the Line menus, as template images the menus tint.
    private static var lineSamples: [String: UIImage] = [:]
    static func lineSample(style: ShapeLineStyle) -> UIImage {
        lineSample("style." + style.rawValue, size: LineSampleDrawing.styleSize) { LineSampleDrawing.drawStyle(style, in: $0) }
    }
    static func lineSample(cap: ShapeLineCap) -> UIImage {
        lineSample("cap." + cap.rawValue, size: LineSampleDrawing.capSize) { LineSampleDrawing.drawCap(cap, in: $0) }
    }
    private static func lineSample(_ key: String, size: CGSize, draw: (CGContext) -> Void) -> UIImage {
        if let image = lineSamples[key] { return image }
        let image = UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            context.setStrokeColor(UIColor.black.cgColor)
            context.setFillColor(UIColor.black.cgColor)
            draw(context)
        }.withRenderingMode(.alwaysTemplate)
        lineSamples[key] = image
        return image
    }

    /// The Mac's Type bar: the font, its size and color, the alignment, tracking and leading; then Cancel and Done while
    /// text is being typed, or Edit Text for a text layer. The font and color apply to the letters selected, or to all
    /// of them; the rest to the whole text.
    private func buildType() {
        var fontConfiguration = UIButton.Configuration.gray()
        fontConfiguration.cornerStyle = .capsule
        fontConfiguration.image = UIImage(systemName: "chevron.up.chevron.down",
                                          withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        fontConfiguration.imagePlacement = .trailing
        fontConfiguration.imagePadding = 6
        fontConfiguration.titleLineBreakMode = .byTruncatingTail
        fontConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 10)
        fontConfiguration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = OptionControls.controlFont
            return attributes
        }
        let font = UIButton(configuration: fontConfiguration)
        font.accessibilityLabel = "Font"
        font.widthAnchor.constraint(equalToConstant: 200).isActive = true
        font.addAction(UIAction { [weak self, weak font] _ in
            guard let self, let font, canPresent() else { return }
            onChooseFont(font)
        }, for: .primaryActionTriggered)

        let size = NumberField(caption: "Size", unit: "px", width: 56, range: 1...2000)
        size.onChange = { [weak self] value in self?.session?.changeTextStyle { $0.fontSize = CGFloat(value) } }
        let color = ColorSwatchButton()
        color.accessibilityLabel = "Text color"
        color.addAction(UIAction { [weak self, weak color] _ in
            guard let self, let color, canPresent() else { return }
            onChooseTextColor(color)
        }, for: .primaryActionTriggered)
        let alignments = TextAlignment.allCases
        let alignment = UISegmentedControl(items: alignments.map { alignment -> UIImage in
            let image = UIImage(systemName: alignment == .left ? "text.alignleft" : alignment == .center ? "text.aligncenter" : "text.alignright")
                ?? UIImage()
            image.accessibilityLabel = "Align " + alignment.rawValue.lowercased()
            return image
        })
        alignment.addAction(UIAction { [weak self, weak alignment] _ in
            guard let alignment, alignment.selectedSegmentIndex >= 0 else { return }
            self?.session?.changeTextStyle { $0.alignment = alignments[alignment.selectedSegmentIndex] }
        }, for: .valueChanged)
        let tracking = NumberField(caption: "Tracking", width: 52, range: -100...1000)
        tracking.onChange = { [weak self] value in self?.session?.changeTextStyle { $0.tracking = CGFloat(value) } }
        // 0 means Auto: the field is left empty, so its placeholder shows.
        let leading = NumberField(caption: "Leading", width: 56, range: 0...5000, format: { $0 > 0 ? String(Int($0.rounded())) : "" })
        leading.field.placeholder = "Auto"
        leading.onChange = { [weak self] value in self?.session?.changeTextStyle { $0.leading = CGFloat(value) } }
        let cancel = OptionControls.button("Cancel") { [weak self] in self?.session?.cancelText() }
        let done = OptionControls.button("Done", prominent: true) { [weak self] in _ = self?.session?.finishText() }
        let edit = OptionControls.button("Edit Text") { [weak self] in self?.session?.editActiveText() }

        for view in [OptionControls.title("Type"), font, size, color, alignment, tracking, leading] as [UIView] { add(view) }
        addSpace()
        add(OptionControls.row([cancel, done, edit]))

        refreshers.append { [weak self] session in
            let style = session.currentTextStyle
            // The face of the letters selected, or before the caret; none when they're in more than one.
            var name = style.fontName
            if let draft = session.textDraft {
                let selection = draft.selection
                name = selection.length == 0 ? draft.style.fontName(at: max(0, selection.location - 1))
                    : draft.style.uniformFontName(in: selection) ?? "Multiple"
            }
            font.configuration?.title = name
            font.isEnabled = self?.dimsPickerControls != true
            size.show(Double(style.fontSize))
            color.color = session.typeColor
            color.isEnabled = session.canEditPalette && self?.dimsPickerControls != true
            alignment.selectedSegmentIndex = alignments.firstIndex(of: style.alignment) ?? 0
            tracking.show(Double(style.tracking))
            leading.show(Double(style.leading))
            let editing = session.textDraft != nil
            cancel.isHidden = !editing
            done.isHidden = !editing
            edit.isHidden = editing
            edit.isEnabled = session.activeLayer?.liveText != nil && session.canEditLayers
            let usable = !session.showsBusy && session.document != nil
            self?.content.isUserInteractionEnabled = usable
            self?.content.alpha = usable ? 1 : 0.5
        }
    }

    /// The frame's shapes in the Crop bar, grouped by shape as the Mac's are: free and the canvas's own proportions,
    /// square, wide, tall.
    static let cropRatios = [["Free", "Canvas"], ["1:1"], ["4:3", "16:9", "2.39:1"], ["3:4", "9:16"]]

    /// The Mac's Crop bar: the frame's ratio and size, then Cancel and Apply Crop.
    private func buildCrop() {
        let ratio = PopUpButton()
        ratio.accessibilityLabel = "Ratio"
        ratio.onChoose = { [weak self] choice in
            guard let session = self?.session else { return }
            session.cropRatioChoice = choice
            session.changeCropRatio()
        }
        let size = OptionControls.caption("", color: .secondaryLabel)
        size.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        let cancel = OptionControls.button("Cancel") { [weak self] in self?.session?.cancelCrop() }
        let apply = OptionControls.button("Apply Crop", prominent: true) { [weak self] in
            guard let session = self?.session else { return }
            Task { await session.commitCrop() }
        }
        add(OptionControls.title("Crop"))
        add(OptionControls.row([OptionControls.caption("Ratio", color: .secondaryLabel), ratio]))
        add(size)
        addSpace()
        add(OptionControls.row([cancel, apply]))

        refreshers.append { [weak self] session in
            // A ratio that isn't one of these is listed too, as the Mac lists one typed in as Custom.
            let chosen = session.cropRatioChoice
            ratio.show(Self.cropRatios + (Self.cropRatios.joined().contains(chosen) ? [] : [[chosen]]), chosen: chosen)
            size.text = session.cropRect.map { "\(Int($0.width)) × \(Int($0.height)) px" }
            size.isHidden = session.cropRect == nil
            cancel.isEnabled = session.cropRect != nil
            apply.isEnabled = session.cropRect != nil
            let usable = !session.showsBusy && session.document != nil
            self?.content.isUserInteractionEnabled = usable
            self?.content.alpha = usable ? 1 : 0.5
        }
    }

    /// Expand, Contract and Feather, sharing one pixel amount (1–500, 5 to begin with), as on the Mac; all disabled
    /// without a selection.
    private func modifyControls() -> UIView {
        let size = NumberField(caption: "Size", unit: "px", width: 44, range: 1...500)
        size.onChange = { [weak self] in self?.session?.selectionModifyAmount = Int($0.rounded()) }
        // The Mac's icons, drawn by scripts/rail-icons.swift.
        let pill = ButtonPill(EditorSession.SelectionAmountOperation.allCases.map { operation in
            let button = OptionControls.iconButton(UIImage(named: "bar.selection.\(operation.rawValue.lowercased())"),
                                                   label: operation.rawValue) { [weak self] in
                guard let session = self?.session else { return }
                session.modifySelection(operation, by: session.selectionModifyAmount)
            }
            button.setHelp("\(operation.rawValue) the selection by this many pixels",
                           hint: "\(operation.rawValue)s the selection by the Size's pixels.")
            return button
        })
        refreshers.append { session in
            size.show(Double(session.selectionModifyAmount))
            size.isEnabled = session.canModifySelection
            pill.isEnabled = session.canModifySelection
        }
        return OptionControls.row([size, pill], spacing: 8)
    }

    // MARK: Eyedropper

    private func buildEyedropper() {
        add(OptionControls.title("Eyedropper"))
        let ring = OptionControls.checkbox("Sample Ring") { [weak self] in self?.session?.showsSampleRing = $0 }
        add(ring)
        refreshers.append { ring.isSelected = $0.showsSampleRing }
    }

    // MARK: Hand and Zoom

    private func buildNavigation(zoom: Bool) {
        add(OptionControls.title(zoom ? "Zoom" : "Pan"))
        guard zoom else { return }
        let field = NumberField(caption: nil, unit: "%", width: 76, range: 0.1...3200, sensitivity: 1, format: { value in
            String(format: "%.2f", value).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        })
        field.field.accessibilityLabel = "Zoom percentage"
        field.onChange = { [weak self] percent in
            guard let session = self?.session, !session.isProjectBusy else { return }
            session.zoom(to: CGFloat(percent / 100))
        }
        add(field)
        refreshers.append { session in
            field.show(Double(session.viewport.zoom * 100))
            field.isEnabled = session.document != nil && !session.showsBusy
        }
    }
}

/// A color as the Mac's swatches draw it: a rounded rectangle with a white inner and a black outer edge.
/// A gradient's colors from end to end over a checkerboard, so transparency reads as transparency, as the Mac's
/// Gradient bar shows them.
final class GradientSwatch: UIView {
    var colors: [CGColor] = [] { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        layer.cornerRadius = 3
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.borderWidth = 1
        layer.borderColor = UIColor(white: 0, alpha: 0.5).cgColor
        widthAnchor.constraint(equalToConstant: 56).isActive = true
        heightAnchor.constraint(equalToConstant: 18).isActive = true
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.setFillColor(UIColor.white.cgColor)
        context.fill(bounds)
        let tile: CGFloat = 4
        context.setFillColor(UIColor(white: 0.5, alpha: 0.45).cgColor)
        for row in 0..<Int(ceil(bounds.height / tile)) {
            for column in 0..<Int(ceil(bounds.width / tile)) where (row + column).isMultiple(of: 2) {
                context.fill(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
            }
        }
        guard colors.count >= 2,
              let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)
        else { return }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: bounds.width, y: 0), options: [])
    }
}

final class ColorSwatchButton: UIControl {
    var color = PaletteColor.black {
        didSet { fill.backgroundColor = UIColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1) }
    }
    private let fill = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        fill.isUserInteractionEnabled = false
        fill.layer.cornerRadius = 4
        fill.layer.borderWidth = 1
        fill.layer.borderColor = UIColor.white.cgColor
        layer.cornerRadius = 5
        layer.borderWidth = 1
        layer.borderColor = UIColor.black.cgColor
        addSubview(fill)
        fill.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 44), heightAnchor.constraint(equalToConstant: 26),
            fill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1), fill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            fill.topAnchor.constraint(equalTo: topAnchor, constant: 1), fill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { alpha = isEnabled ? 1 : 0.4 } }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        if let touch, bounds.contains(touch.location(in: self)) { sendActions(for: .primaryActionTriggered) }
    }
}
