import UIKit

/// The tools down the left, in the Mac's order, with the foreground and background colors under them. Tools that have
/// no touch interaction yet are shown, and dimmed, so the rail reads as the Mac's does.
final class ToolRailView: UIView, UIColorPickerViewControllerDelegate {
    var session: EditorSession? { didSet { if session !== oldValue { setNeedsUpdateProperties() } } }
    /// Shows the color picker and the mask's color choice over the window.
    weak var presenter: UIViewController?
    /// Whether the window can show them now: not while it shows anything else but an effect's panel, nor while an
    /// export is under way, as its commands that show something wait then: asked the moment they're asked for, as the
    /// window may have changed since it last looked.
    var canPresent: () -> Bool = { true }
    /// Whether their swatches are dimmed, as they are while the window can't show them: but not while what it shows is
    /// a picker the rail or the options bar opened, under which they can't be reached, and whose color they show as
    /// it's picked, until it begins to go.
    var dimsPickerControls = false { didSet { if dimsPickerControls != oldValue { setNeedsUpdateProperties() } } }
    /// A tool lent for the moment, shown in hand and tinted in place of the session's own, as Space lends the Hand
    /// while it's held; the session's tool stays as it is.
    var heldTool: NavigationTool? { didSet { if heldTool != oldValue { setNeedsUpdateProperties() } } }

    /// What a finger or Apple Pencil can do on the canvas so far.
    static let touchTools: Set<NavigationTool> = [.move, .marquee, .lasso, .wand, .crop, .brush, .spotHealing, .cloneStamp,
                                                    .blur, .gradient, .shape, .type, .eyedropper, .hand, .zoom]

    private let tools = NavigationTool.allCases.filter { $0 != .idle }
    private var buttons: [NavigationTool: UIButton] = [:]
    private let foreground = SwatchButton(),
                background = SwatchButton()
    private var pickingBackground = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.14, alpha: 1)
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 8
        column.alignment = .center
        for tool in tools {
            var configuration = UIButton.Configuration.plain()
            configuration.baseForegroundColor = .label
            configuration.contentInsets = .zero
            let button = UIButton(configuration: configuration)
            button.accessibilityLabel = tool.label
            button.setHelp(tool.label, hint: nil)
            button.layer.cornerRadius = 9
            button.layer.cornerCurve = .continuous
            button.addAction(UIAction { [weak self] _ in self?.session?.selectTool(tool) }, for: .primaryActionTriggered)
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 44), button.heightAnchor.constraint(equalToConstant: 44)])
            buttons[tool] = button
            column.addArrangedSubview(button)
        }
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false

        // The two colors overlap as on the Mac, background behind and below, the foreground set off from it by a gap
        // of the rail's color; reset and swap side by side beneath them, as on the Mac since 1.6.15.
        let swatches = UIView()
        swatches.translatesAutoresizingMaskIntoConstraints = false
        let gap = UIView()
        gap.backgroundColor = backgroundColor
        gap.layer.cornerRadius = foreground.layer.cornerRadius + 2
        gap.layer.cornerCurve = .continuous
        gap.isUserInteractionEnabled = false
        gap.translatesAutoresizingMaskIntoConstraints = false
        for (swatch, isBackground) in [(background, true), (foreground, false)] {
            swatch.accessibilityLabel = isBackground ? "Background color" : "Foreground color"
            swatch.addAction(UIAction { [weak self] _ in self?.chooseColor(background: isBackground) }, for: .primaryActionTriggered)
            if !isBackground { swatches.addSubview(gap) }
            swatches.addSubview(swatch)
            swatch.translatesAutoresizingMaskIntoConstraints = false
        }
        let reset = Self.smallButton(image: Self.defaultColorsIcon, label: "Reset colors") { [weak self] in self?.session?.resetPaletteColors() }
        let swap = Self.smallButton(image: UIImage(systemName: "arrow.left.arrow.right",
                                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)),
                                    label: "Swap colors") { [weak self] in self?.session?.swapPaletteColors() }
        let resetAndSwap = UIStackView(arrangedSubviews: [reset, swap])
        resetAndSwap.translatesAutoresizingMaskIntoConstraints = false
        swatches.addSubview(resetAndSwap)
        let side = SwatchButton.side, offset = side / 2
        NSLayoutConstraint.activate([
            swatches.widthAnchor.constraint(equalToConstant: 56),
            foreground.leadingAnchor.constraint(equalTo: swatches.leadingAnchor, constant: (56 - side - offset) / 2),
            foreground.topAnchor.constraint(equalTo: swatches.topAnchor),
            background.leadingAnchor.constraint(equalTo: foreground.leadingAnchor, constant: offset),
            background.topAnchor.constraint(equalTo: foreground.topAnchor, constant: offset),
            gap.topAnchor.constraint(equalTo: foreground.topAnchor, constant: -2), gap.bottomAnchor.constraint(equalTo: foreground.bottomAnchor, constant: 2),
            gap.leadingAnchor.constraint(equalTo: foreground.leadingAnchor, constant: -2), gap.trailingAnchor.constraint(equalTo: foreground.trailingAnchor, constant: 2),
            resetAndSwap.topAnchor.constraint(equalTo: background.bottomAnchor, constant: 2),
            resetAndSwap.centerXAnchor.constraint(equalTo: swatches.centerXAnchor),
            resetAndSwap.bottomAnchor.constraint(equalTo: swatches.bottomAnchor),
        ] + [reset, swap].flatMap { [$0.widthAnchor.constraint(equalToConstant: 28), $0.heightAnchor.constraint(equalToConstant: 28)] })
        column.addArrangedSubview(swatches)
        column.setCustomSpacing(18, after: buttons[tools.last!]!)

        addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -10),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            column.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            widthAnchor.constraint(equalToConstant: 60),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateProperties() {
        super.updateProperties()
        guard let session else { return }
        for tool in tools {
            guard let button = buttons[tool] else { continue }
            let selected = (heldTool ?? session.tool) == tool
            let held = heldTool == tool
            button.configuration?.image = Self.image(for: tool, in: session)
            button.configuration?.baseForegroundColor = held ? .tintColor : .label
            button.backgroundColor = held ? UIColor.tintColor.withAlphaComponent(0.22) : selected ? UIColor(white: 1, alpha: 0.12) : .clear
            button.layer.borderWidth = selected ? 1 : 0
            button.layer.borderColor = (held ? UIColor.tintColor.withAlphaComponent(0.5) : UIColor(white: 1, alpha: 0.14)).cgColor
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            let available = Self.touchTools.contains(tool)
            button.isEnabled = available && session.document != nil
            button.alpha = available ? 1 : 0.35
        }
        foreground.color = session.paletteColor(background: false)
        background.color = session.paletteColor(background: true)
        for swatch in [foreground, background] { swatch.isEnabled = session.canEditPalette && !dimsPickerControls }
    }

    /// The Mac rail's icons: SF Symbols, the Marquee's following its shape and the Brush's its mode, and the Mac's own
    /// icons where SF Symbols has nothing to match, drawn into the rail's assets by scripts/rail-icons.swift.
    static func image(for tool: NavigationTool, in session: EditorSession) -> UIImage? {
        switch tool {
        case .cloneStamp: UIImage(named: "rail.cloneStamp")
        case .gradient: UIImage(named: "rail.gradient")
        case .lasso where session.lassoKind == .polygonal: UIImage(named: "rail.lasso.polygonal")
        case .wand where session.wandMode == .object: UIImage(named: "rail.wand.object")
        default: UIImage(systemName: symbol(for: tool, in: session),
                         withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize(for: tool)))
        }
    }

    static func symbol(for tool: NavigationTool, in session: EditorSession) -> String {
        tool == .marquee && session.marqueeKind == .ellipse ? "circle.dashed" : session.symbol(for: tool)
    }

    /// SF Symbols look larger or smaller than one another at one size: the rail draws its symbols at 19 points, and these
    /// a little smaller or larger, so they look as large as the rest.
    private static func pointSize(for tool: NavigationTool) -> CGFloat {
        switch tool {
        case .marquee, .shape, .type: 17
        case .wand: 21
        case .blur: 23
        default: 19
        }
    }

    // MARK: Colors

    /// Picks the foreground or background color, with the picker pointing at `anchor` (the color's swatch by default).
    func chooseColor(background: Bool, from anchor: UIView? = nil) {
        guard let session, let presenter, canPresent() else { return }
        let source = anchor ?? (background ? self.background : foreground)
        // A mask paints in black or white only; the Mac asks which, as this does.
        if session.isMaskSelected {
            let sheet = UIAlertController(title: background ? "Mask background" : "Mask foreground", message: nil,
                                          preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "Black · Hide", style: .default) { _ in session.setPaletteColor(.black, background: background) })
            sheet.addAction(UIAlertAction(title: "White · Reveal", style: .default) { _ in session.setPaletteColor(.white, background: background) })
            sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            sheet.popoverPresentationController?.sourceView = source
            presenter.present(sheet, animated: true)
            return
        }
        pickingBackground = background
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        let current = session.paletteColor(background: background)
        picker.selectedColor = UIColor(srgbRed: current.red, green: current.green, blue: current.blue, alpha: 1)
        picker.delegate = self
        picker.modalPresentationStyle = .popover
        picker.popoverPresentationController?.sourceView = source
        presenter.present(picker, animated: true)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        guard let sRGB = color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = sRGB.components, c.count >= 3 else { return }
        session?.setPaletteColor(PaletteColor(red: min(1, max(0, c[0])), green: min(1, max(0, c[1])), blue: min(1, max(0, c[2]))),
                                 background: pickingBackground)
    }

    private static func smallButton(image: UIImage?, label: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = image
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        return button
    }

    /// A small square split corner to corner into black and white, the colors Reset goes back to, as the Mac's.
    static let defaultColorsIcon: UIImage = {
        let side: CGFloat = 11
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            let shape = UIBezierPath(roundedRect: rect.insetBy(dx: 0.375, dy: 0.375), cornerRadius: 3.5)
            shape.addClip()
            UIColor.black.setFill(); context.fill(rect)
            let white = UIBezierPath()
            white.move(to: CGPoint(x: side, y: 0)); white.addLine(to: CGPoint(x: side, y: side)); white.addLine(to: CGPoint(x: 0, y: side)); white.close()
            UIColor.white.setFill(); white.fill()
            UIColor(white: 1, alpha: 0.5).setStroke(); shape.lineWidth = 0.75; shape.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }()
}
