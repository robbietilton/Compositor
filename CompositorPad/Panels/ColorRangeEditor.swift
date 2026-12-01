import UIKit

/// Select › Color Range…, as the Mac's panel: the eyedroppers, the selection in black and white, Fuzziness and Invert,
/// with the selection changing on the canvas as they do. A touch on the canvas picks a color with the eyedropper chosen;
/// Shift adds one and Option takes one away, whichever is chosen. OK keeps the selection as one step to undo, and Cancel
/// puts back the one there was.
final class ColorRangeEditorController: AdjustmentEditorController {
    private lazy var droppers = HueSampleMode.allCases.map { mode in
        HueSaturationEditorController.samplingButton(mode.symbol, badge: mode.badge, label: mode.rawValue + " color",
                                                     help: mode.colorRangeHelp, hint: mode.colorRangeHint) { [weak self] in
            self?.session.colorRange?.sampleMode = mode
        }
    }
    /// The selection in black and white, white where selected, shaped like the canvas: black until a color is picked.
    let preview = UIImageView()
    private let previewFrame = UIView()
    private var previewSize: [NSLayoutConstraint] = []
    /// What a touch on the canvas does now.
    let hint = SizeDialogController.note()
    private let fuzziness = SliderField(caption: "Fuzziness", sliderRange: ColorRangeEdit.fuzzinessRange,
                                        fieldRange: ColorRangeEdit.fuzzinessRange, sensitivity: 1, sliderWidth: nil)
    private lazy var invert = OptionControls.checkbox("Invert") { [weak self] in self?.setInvert($0) }
    private let error = SizeDialogController.note()

    init(session: EditorSession) { super.init(session: session, title: "Color Range") }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var edit: ColorRangeEdit? { session.colorRange }

    override var isOpen: Bool { edit != nil }
    /// No Preview or Reset: the selection always shows, as on the Mac.
    override func previewRow(preview: UIView, reset: UIView) -> [UIView] { [] }
    /// It makes the selection, so says nothing of one limiting it.
    override var notesSelection: Bool { false }
    override func cancel() { session.cancelColorRange() }
    override func commit() { session.commitColorRange() }

    override func viewDidLoad() {
        super.viewDidLoad()
        preview.contentMode = .scaleToFill
        preview.layer.magnificationFilter = .trilinear
        previewFrame.backgroundColor = .black
        previewFrame.layer.borderColor = UIColor(white: 1, alpha: 0.2).cgColor
        previewFrame.layer.borderWidth = 1
        previewFrame.addSubview(preview)
        preview.translatesAutoresizingMaskIntoConstraints = false
        previewFrame.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: previewFrame.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: previewFrame.trailingAnchor),
            preview.topAnchor.constraint(equalTo: previewFrame.topAnchor),
            preview.bottomAnchor.constraint(equalTo: previewFrame.bottomAnchor),
        ])
        let centered = UIStackView(arrangedSubviews: [previewFrame])
        centered.axis = .vertical
        centered.alignment = .center
        preview.isAccessibilityElement = true
        preview.accessibilityLabel = "Selection preview"
        fuzziness.onChange = { [weak self] in self?.setFuzziness($0) }
        fuzziness.setHelp("How far a color may be from the picked ones and still be selected", hint: nil)
        invert.setHelp("Select everything except those colors, such as all but a green screen", hint: nil)
        error.textColor = .systemOrange
        for view in [OptionControls.row(droppers + [UIView()], spacing: 6), centered, hint, fuzziness,
                     OptionControls.row([invert, UIView()]), error] as [UIView] {
            content.addArrangedSubview(view)
        }
        for view in [centered, hint, error] { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
    }

    func setFuzziness(_ value: Double) {
        let clamped = min(ColorRangeEdit.fuzzinessRange.upperBound, max(ColorRangeEdit.fuzzinessRange.lowerBound, value.rounded()))
        guard let edit, edit.fuzziness != clamped else { return }
        edit.fuzziness = clamped
        session.updateColorRange()
    }

    func setInvert(_ on: Bool) {
        guard let edit, edit.invert != on else { return }
        edit.invert = on
        session.updateColorRange()
    }

    override func refresh() {
        guard let edit else { return }
        for (mode, dropper) in zip(HueSampleMode.allCases, droppers) {
            HueSaturationEditorController.arm(dropper, edit.effectiveMode == mode)
        }
        // The canvas's shape, as large as fits the Mac's preview.
        let size = CGSize(width: edit.image.width, height: edit.image.height)
        let scale = min(ColorRangeEdit.previewSize.width / size.width, ColorRangeEdit.previewSize.height / size.height)
        let shown = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        if previewSize.first?.constant != shown.width || previewSize.last?.constant != shown.height {
            NSLayoutConstraint.deactivate(previewSize)
            previewSize = [previewFrame.widthAnchor.constraint(equalToConstant: shown.width),
                           previewFrame.heightAnchor.constraint(equalToConstant: shown.height)]
            NSLayoutConstraint.activate(previewSize)
        }
        preview.image = edit.preview.map { UIImage(cgImage: $0, scale: 2, orientation: .up) }
        hint.text = edit.hasColors ? "Add colors with the + eyedropper or Shift, and take them away with − or Option."
                                   : "Tap the image to pick the color to select."
        fuzziness.show(edit.fuzziness)
        invert.isSelected = edit.invert
        error.text = edit.error
        error.isHidden = edit.error == nil
    }
}

private extension HueSampleMode {
    /// The Mac panel's help for each eyedropper.
    var colorRangeHelp: String {
        switch self {
        case .replace: "Click the image to select that color"
        case .add: "Click the image to add that color to the selection"
        case .remove: "Click the image to take that color out of the selection"
        }
    }
    /// What each does, as VoiceOver's hint says it, without the Mac's click.
    var colorRangeHint: String {
        switch self {
        case .replace: "Selects a color you pick in the image."
        case .add: "Adds a color you pick in the image to the selection."
        case .remove: "Takes a color you pick in the image out of the selection."
        }
    }
}
