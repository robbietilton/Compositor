import UIKit

/// View › Grid Settings…, as the Mac's panel: the layout grid's color, style and opacity, and how far apart its lines
/// are. Every change shows on the canvas at once through the session's `gridPreview`; OK keeps them, and Cancel puts
/// back what was there. It comes up as a popover over the canvas, which stays in view as the Mac's panel leaves it.
final class GridSettingsController: SizeDialogController {
    private let session: EditorSession
    private let finish: ((LayoutGrid, GridAppearance)?) -> Void
    private(set) var spacing: Int
    private(set) var subdivisions: Int
    private(set) var appearance: GridAppearance

    private let preset = PopUpButton()
    private let well = UIColorWell()
    private let style = PopUpButton()
    private let opacity = SliderField(caption: "Opacity", unit: "%", sliderRange: 1...100, fieldRange: 1...100, sensitivity: 0.5,
                                      sliderWidth: 160)
    private lazy var spacingField = Self.intField("Gridline every", unit: "pixels", range: LayoutGrid.spacingRange, sensitivity: 1) {
        [weak self] in self?.setSpacing($0)
    }
    private lazy var subdivisionsField = Self.intField("Subdivisions", range: LayoutGrid.subdivisionRange, sensitivity: 0.2) {
        [weak self] in self?.setSubdivisions($0)
    }
    /// What a subdivision comes to, or what can be used.
    let note = SizeDialogController.note()

    init(session: EditorSession, finish: @escaping ((LayoutGrid, GridAppearance)?) -> Void) {
        self.session = session
        self.finish = finish
        spacing = session.layoutGrid.spacing
        subdivisions = session.layoutGrid.subdivisions
        appearance = session.gridAppearance
        super.init(title: "Grid Settings", confirm: "OK")
        modalPresentationStyle = .popover
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The rows' captions, which share the widest one's width, as the Mac's panel lines its rows up.
    private static let captions = ["Color", "Style", "Opacity", "Gridline every", "Subdivisions"]
    private static var gridCaptionWidth: CGFloat {
        captions.map { ceil(OptionControls.caption($0).intrinsicContentSize.width) }.max() ?? 0
    }

    private static func intField(_ caption: String, unit: String? = nil, range: ClosedRange<Int>, sensitivity: Double,
                                 onChange: @escaping (Int) -> Void) -> NumberField {
        let field = NumberField(caption: caption, unit: unit, width: 70,
                                range: Double(range.lowerBound)...Double(range.upperBound), sensitivity: sensitivity)
        field.live = true
        field.onChange = { onChange(Int($0.rounded())) }
        field.alignCaption(width: gridCaptionWidth)
        return field
    }

    private static func caption(_ text: String) -> UILabel {
        let label = OptionControls.caption(text, color: .secondaryLabel)
        label.widthAnchor.constraint(equalToConstant: gridCaptionWidth).isActive = true
        return label
    }

    override var footerButtons: [UIView] {
        [OptionControls.button("Restore Defaults") { [weak self] in self?.restoreDefaults() }]
    }

    override func viewDidLoad() {
        preset.accessibilityLabel = "Color"
        preset.onChoose = { [weak self] in self?.choosePreset(GridAppearance.Preset(rawValue: $0) ?? .lightGray) }
        well.title = "Grid Color"
        well.accessibilityLabel = "Choose a custom grid color"
        well.supportsAlpha = false
        well.addAction(UIAction { [weak self] _ in
            guard let self, let color = self.well.selectedColor else { return }
            self.pickCustomColor(color)
        }, for: .valueChanged)
        style.accessibilityLabel = "Style"
        style.onChoose = { [weak self] in self?.chooseStyle(GridAppearance.Style(rawValue: $0) ?? .lines) }
        opacity.onChange = { [weak self] in self?.setOpacity(Int($0.rounded())) }
        // Its caption as wide as the others: measured against them, which aren't shown.
        SliderField.alignCaptions([opacity], with: Self.captions.map { OptionControls.caption($0) })
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true
        for view in [OptionControls.row([Self.caption("Color"), preset, well]), OptionControls.row([Self.caption("Style"), style]),
                     opacity, divider, spacingField, subdivisionsField, note] as [UIView] {
            content.addArrangedSubview(view)
        }
        for view in [divider, note] { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        super.viewDidLoad()
    }

    private var grid: LayoutGrid { LayoutGrid(spacing: spacing, subdivisions: subdivisions) }

    /// As the Mac's panel takes them: subdivisions no finer than a pixel.
    var valid: Bool {
        LayoutGrid.spacingRange.contains(spacing) && LayoutGrid.subdivisionRange.contains(subdivisions) && subdivisions <= spacing
    }

    override func refresh() {
        preset.show([GridAppearance.Preset.allCases.map(\.rawValue)], chosen: appearance.preset.rawValue)
        let color = appearance.color
        well.selectedColor = UIColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
        style.show([GridAppearance.Style.allCases.map(\.rawValue)], chosen: appearance.style.rawValue)
        opacity.show(Double(appearance.opacity))
        spacingField.show(Double(spacing))
        subdivisionsField.show(Double(subdivisions))
        if valid {
            note.text = "A subdivision every \(Double(grid.step).formatted(.number.precision(.fractionLength(0...2)))) pixels."
            note.textColor = .secondaryLabel
        } else {
            note.text = "Use gridlines every \(LayoutGrid.spacingRange.lowerBound)–\(LayoutGrid.spacingRange.upperBound.formatted()) pixels "
                + "and \(LayoutGrid.subdivisionRange.lowerBound)–\(LayoutGrid.subdivisionRange.upperBound) subdivisions, no more than "
                + "the pixels between gridlines."
            note.textColor = .systemOrange
        }
        confirmButton.isEnabled = valid
    }

    /// Shows what's set on the canvas, when it can be used, and in the fields.
    private func changed() {
        if valid, session.gridPreview != nil { session.gridPreview = (grid, appearance) }
        refresh()
    }

    func setSpacing(_ value: Int) {
        spacing = value
        changed()
    }
    func setSubdivisions(_ value: Int) {
        subdivisions = value
        changed()
    }
    func choosePreset(_ choice: GridAppearance.Preset) {
        appearance.preset = choice
        changed()
    }
    func chooseStyle(_ choice: GridAppearance.Style) {
        appearance.style = choice
        changed()
    }
    func setOpacity(_ value: Int) {
        appearance.opacity = min(max(value, GridAppearance.opacityRange.lowerBound), GridAppearance.opacityRange.upperBound)
        changed()
    }
    /// A color picked in the well, which makes it the Custom color.
    func pickCustomColor(_ color: UIColor) {
        guard let picked = SwatchButton.paletteColor(color), picked != appearance.color else { return }
        appearance.customColor = picked
        appearance.preset = .custom
        changed()
    }
    /// The Mac's defaults, but the Custom color, which is kept for when Custom is chosen again.
    func restoreDefaults() {
        spacing = LayoutGrid().spacing
        subdivisions = LayoutGrid().subdivisions
        let defaults = GridAppearance()
        appearance.preset = defaults.preset
        appearance.style = defaults.style
        appearance.opacity = defaults.opacity
        changed()
    }

    override func confirm() {
        guard valid else { return }
        finish((grid, appearance))
    }
    override func cancel() { finish(nil) }
}
