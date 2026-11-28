import UIKit

/// File › Export As…, as the Mac's sheet: the flattened canvas in a format and at a size, as it will be written, to look
/// over up to 800% before exporting. JPEG and PNG side by side, the other formats in a menu beside them. Handed the image
/// `encoded` already, it opens with it and its settings, ready to export. Export… offers the file in the share sheet
/// `share` makes of it and its format, which the dialog shows over itself from the button: whoever makes it sees to what
/// sharing the file does, and a sheet put away leaves the dialog as it was, to export again. `cancelled` hears Cancel.
final class ExportAsController: UIViewController, UIScrollViewDelegate {
    /// JPEG's quality from the last export, which the next one starts from, as on the Mac.
    static let qualityKey = "jpegExportQuality"
    /// The zooms the buttons and the View menu step through, as the Mac's preview has them. 1 is 100%: one pixel of the
    /// export to one of the screen, as the canvas counts it.
    static let steps: [CGFloat] = [0.25, 0.5, 1, 2, 4, 8]
    /// The settings a dialog starts from: the quality of the last export, over white.
    static var startingOptions: JPEGOptions {
        var start = JPEGOptions()
        if let saved = UserDefaults.standard.object(forKey: qualityKey) as? Double, saved.isFinite {
            start.quality = min(1, max(0, saved))
        }
        return start
    }

    /// The formats the dialog writes, in the Mac's order.
    static let formats: [ExportFormat] = [.png, .jpeg, .tiff, .pdf]
    /// The format a dialog opens on: `format`, or PNG for one it doesn't write, as the Mac's opens.
    static func offered(_ format: ExportFormat) -> ExportFormat { formats.contains(format) ? format : .png }

    /// What's written depends on these, as on the Mac; a change makes a new preview.
    struct Settings: Equatable {
        var format: ExportFormat
        /// JPEG's quality, and the color under transparent areas of a JPEG or a PDF.
        var options: JPEGOptions
        var width: Int
        var height: Int

        /// `format`, with the options the next export starts from, at `raster`'s size.
        init(format: ExportFormat, options: JPEGOptions = ExportAsController.startingOptions, raster: ExportRaster) {
            self.format = format
            self.options = options
            width = raster.image.width
            height = raster.image.height
        }
    }

    /// A file written with `settings`, and how it looks: as decoded, for a JPEG, and over its background, for a PDF.
    struct Encoded {
        let settings: Settings
        let data: Data
        let preview: CGImage
    }

    /// `raster` written with `settings`. `progress` hears it encode.
    static func encode(_ raster: ExportRaster, _ settings: Settings,
                       progress: (@Sendable (ImageExporter.Progress) -> Void)? = nil) async throws -> Encoded {
        let exporter = ImageExporter.shared
        let sized = try await exporter.resized(raster, width: settings.width, height: settings.height)
        let options = settings.options
        if settings.format == .jpeg {
            let encoded = try await exporter.jpeg(sized, options: options, progress: progress)
            return Encoded(settings: settings, data: encoded.data, preview: encoded.preview)
        }
        progress?(.encoding)
        let data: Data, preview: CGImage
        switch settings.format {
        case .tiff: (data, preview) = try await exporter.tiffData(sized)
        case .pdf:
            let background = CGColor(srgbRed: options.red, green: options.green, blue: options.blue, alpha: 1)
            data = try await exporter.pdfData(sized, background: background)
            preview = try await exporter.flattened(sized, over: background)
        default: (data, preview) = (try await exporter.pngData(sized), sized.image)
        }
        return Encoded(settings: settings, data: data, preview: preview)
    }

    let raster: ExportRaster
    private let share: (Data, ExportFormat) -> UIViewController?
    private let cancelled: () -> Void
    private(set) var settings: Settings
    var options: JPEGOptions { settings.options }
    var format: ExportFormat { settings.format }
    /// The latest encoding, and the settings it was made with.
    private(set) var result: Encoded?
    private var failure: String?
    /// The encoding in progress, which a newer setting cancels. Tests wait for it.
    private(set) var encoding: Task<Void, Never>?
    /// Whether what the preview shows is what the settings write.
    var isReady: Bool { result?.settings == settings && failure == nil }
    /// Whether the preview fits the whole image, as it does until it's zoomed.
    private var fits = true
    /// The export's size the preview is laid out for, in pixels.
    private var shownPixels = CGSize.zero

    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let updating = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private lazy var formatSegments = OptionControls.segments(["JPEG", "PNG"]) { [weak self] index in
        self?.choose(index == 0 ? .jpeg : .png)
    }
    /// The formats past JPEG and PNG, in a menu that takes the chosen one's name, blue as the chosen segment would be.
    private(set) lazy var moreButton: UIButton = {
        var configuration = UIButton.Configuration.gray()
        configuration.cornerStyle = .capsule
        configuration.indicator = .popup
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 8)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = OptionControls.controlFont
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.showsMenuAsPrimaryAction = true
        button.setHelp("Other formats: TIFF and PDF", hint: "Shows the other formats.")
        return button
    }()
    private lazy var widthField = sizeField("Width") { [weak self] in self?.setWidth($0) }
    private lazy var heightField = sizeField("Height") { [weak self] in self?.setHeight($0) }
    private let scaleButton = PopUpButton()
    private let quality = SliderField(caption: "Quality", unit: "%", sliderRange: 0...1, fieldRange: 0...1, fieldScale: 100,
                                      sensitivity: 0.005, sliderWidth: nil)
    private let matte = UIColorWell()
    private let pageSize = OptionControls.caption("", color: .secondaryLabel)
    private let summary = OptionControls.caption("", color: .secondaryLabel)
    private let status = OptionControls.caption("")
    private var sizeRow = UIView(), qualityRow = UIView(), backgroundRow = UIView(), pageRow = UIView()
    private lazy var fitButton = OptionControls.button("Fit") { [weak self] in self?.fitCanvas(nil) }
    private lazy var zoomInButton = OptionControls.button(symbol: "plus.magnifyingglass", label: "Zoom In") { [weak self] in self?.zoomIn(nil) }
    private lazy var zoomOutButton = OptionControls.button(symbol: "minus.magnifyingglass", label: "Zoom Out") { [weak self] in self?.zoomOut(nil) }
    private lazy var exportButton = OptionControls.button("Export…", prominent: true) { [weak self] in self?.export() }

    init(raster: ExportRaster, format: ExportFormat, encoded: Encoded? = nil,
         share: @escaping (Data, ExportFormat) -> UIViewController?, cancelled: @escaping () -> Void) {
        self.raster = raster
        self.share = share
        self.cancelled = cancelled
        settings = encoded?.settings ?? Settings(format: Self.offered(format), raster: raster)
        result = encoded
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        isModalInPresentation = true
        preferredContentSize = CGSize(width: 660, height: 680)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Export As"
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.accessibilityTraits.insert(.header)
        fitButton.setHelp("Show the whole image (⌘0)", hint: "Shows the whole image.")
        let header = OptionControls.row([title, UIView(), fitButton, zoomInButton, zoomOutButton])

        imageView.layer.minificationFilter = .trilinear
        scroll.addSubview(imageView)
        scroll.delegate = self
        scroll.maximumZoomScale = Self.steps.last ?? 8
        scroll.contentInsetAdjustmentBehavior = .never
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let preview = UIView()
        preview.backgroundColor = UIColor(white: 0.12, alpha: 1)
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 8
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        updating.layer.cornerRadius = 8
        updating.clipsToBounds = true
        updating.contentView.addSubview(spinner)
        for view in [scroll, updating] { preview.addSubview(view) }
        for view in [scroll, updating, spinner] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: preview.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: preview.topAnchor), scroll.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
            updating.centerXAnchor.constraint(equalTo: preview.centerXAnchor), updating.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            updating.widthAnchor.constraint(equalToConstant: 56), updating.heightAnchor.constraint(equalToConstant: 56),
            spinner.centerXAnchor.constraint(equalTo: updating.contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: updating.contentView.centerYAnchor),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 330),
        ])
        preview.setContentHuggingPriority(.defaultLow, for: .vertical)

        // The settings, captions in a column as the Mac's grid has them; each format shows the rows it reads.
        let captions = ["Format", "Size", "Background", "Page"].map { OptionControls.caption($0) }
        formatSegments.setHelp(nil, hints: ["Exports a JPEG.", "Exports a PNG."])
        let formatRow = OptionControls.row([captions[0], formatSegments, moreButton, UIView()], spacing: 12)
        widthField.setHelp("Width in pixels; the height follows, keeping the proportions", hint: nil)
        heightField.setHelp("Height in pixels; the width follows, keeping the proportions", hint: nil)
        scaleButton.onChoose = { [weak self] choice in
            if let percent = Double(choice.dropLast()) { self?.setScale(percent / 100) }
        }
        scaleButton.setHelp("Scale the export: the document stays as it is", hint: "Scales the export.")
        scaleButton.accessibilityLabel = "Scale"
        sizeRow = OptionControls.row([captions[1], widthField, OptionControls.caption("×", color: .secondaryLabel), heightField,
                                      OptionControls.caption("px", color: .secondaryLabel), scaleButton, UIView()], spacing: 6)
        (sizeRow as? UIStackView)?.setCustomSpacing(12, after: captions[1])
        quality.onChange = { [weak self] value in self?.chooseQuality(value) }
        qualityRow = quality
        matte.title = "Export Background"
        matte.supportsAlpha = false
        matte.selectedColor = UIColor(srgbRed: options.red, green: options.green, blue: options.blue, alpha: 1)
        matte.accessibilityLabel = "Background"
        matte.setHelp("Color that fills transparent areas", hint: nil)
        matte.addAction(UIAction { [weak self] _ in
            guard let self, let color = self.matte.selectedColor else { return }
            self.chooseMatte(color)
        }, for: .valueChanged)
        backgroundRow = OptionControls.row([captions[2], matte, UIView()], spacing: 12)
        pageRow = OptionControls.row([captions[3], pageSize, UIView()], spacing: 12)
        SliderField.alignCaptions([quality], with: captions)
        let settingsRows = UIStackView(arrangedSubviews: [formatRow, sizeRow, qualityRow, backgroundRow, pageRow])
        settingsRows.axis = .vertical
        settingsRows.spacing = 12

        status.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        let cancel = OptionControls.button("Cancel") { [weak self] in self?.cancel() }
        let footer = OptionControls.row([summary, UIView(), status, cancel, exportButton], spacing: 12)

        let stack = UIStackView(arrangedSubviews: [header, preview, settingsRows, footer])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(8, after: header)
        view.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
        ])
        layOutPreview(width: settings.width, height: settings.height)
        if let result {
            imageView.image = UIImage(cgImage: result.preview)
            refresh()
        } else {
            encode()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.minimumZoomScale = min(fitZoom, Self.steps[0])
        if fits { scroll.zoomScale = fitZoom }
        zoomChanged()
    }

    // The dialog takes the keyboard while it's open: Return exports and Escape cancels, as the Mac's default and cancel
    // buttons, and the View menu's zoom commands zoom the preview rather than the canvas.
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(returnKey(_:))),
         UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeKey(_:)))]
    }
    /// Return in a size field puts the size typed in, as the Mac's field takes it, rather than exporting the size before it.
    @objc private func returnKey(_ command: UIKeyCommand) {
        if [widthField, heightField].contains(where: { $0.field.isFirstResponder }) {
            view.endEditing(true)
            becomeFirstResponder()
        } else {
            export()
        }
    }
    @objc private func escapeKey(_ command: UIKeyCommand) { cancel() }
    /// While the share sheet is over the dialog, the keys and the zoom commands aren't the dialog's: Return would export
    /// again under it, and Escape cancel what it shares.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if presentedViewController != nil, Self.keysAndZooms.contains(action) { return false }
        return super.canPerformAction(action, withSender: sender)
    }
    private static let keysAndZooms: Set<Selector> = [#selector(returnKey(_:)), #selector(escapeKey(_:)), #selector(zoomIn(_:)),
                                                      #selector(zoomOut(_:)), #selector(fitCanvas(_:)), #selector(actualPixels(_:))]
    @objc func zoomIn(_ sender: Any?) { step(1) }
    @objc func zoomOut(_ sender: Any?) { step(-1) }
    @objc func fitCanvas(_ sender: Any?) {
        fits = true
        scroll.setZoomScale(fitZoom, animated: true)
    }
    @objc func actualPixels(_ sender: Any?) { zoom(to: 1) }

    // MARK: The settings

    /// Writes `format` from now on, at the same size, as the Mac's does when the format changes.
    func choose(_ format: ExportFormat) {
        guard Self.formats.contains(format), format != settings.format else { refresh(); return }
        settings.format = format
        setScale(Double(settings.width) / Double(raster.image.width))
        encode()
    }

    func chooseQuality(_ value: Double) {
        // In hundredths, as the Mac's slider steps.
        let quality = (min(1, max(0, value)) * 100).rounded() / 100
        guard quality != settings.options.quality else { return }
        settings.options.quality = quality
        encode()
    }

    func chooseMatte(_ color: UIColor) {
        guard let sRGB = color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = sRGB.components, c.count >= 3 else { return }
        settings.options.red = min(1, max(0, c[0]))
        settings.options.green = min(1, max(0, c[1]))
        settings.options.blue = min(1, max(0, c[2]))
        encode()
    }

    /// Both sides follow one, keeping the canvas's proportions, within the export limits, as on the Mac.
    func setWidth(_ value: Double) { setScale(value / Double(raster.image.width)) }
    func setHeight(_ value: Double) { setScale(value / Double(raster.image.height)) }
    func setScale(_ scale: Double) {
        let width = raster.image.width, height = raster.image.height
        let largest = min(Double(DocumentLimits.maxSide) / Double(max(width, height)),
                          (Double(DocumentLimits.maxSurfacePixels) / Double(width * height)).squareRoot())
        let clamped = min(largest, max(0.01, scale.isFinite ? scale : 1))
        let size = (max(1, Int((Double(width) * clamped).rounded())), max(1, Int((Double(height) * clamped).rounded())))
        guard size != (settings.width, settings.height) else { refresh(); return }
        (settings.width, settings.height) = size
        encode()
    }
    private var scalePercent: Int { Int((Double(settings.width) / Double(raster.image.width) * 100).rounded()) }

    private func sizeField(_ name: String, set: @escaping (Double) -> Void) -> NumberField {
        let field = NumberField(caption: nil, width: 76, range: 1...Double(DocumentLimits.maxSide))
        field.field.accessibilityLabel = name
        field.onChange = set
        return field
    }

    /// Offers what the preview shows, once it's up to date, in a share sheet over the dialog from its Export… button; not
    /// while the sheet, or anything else, is over the dialog.
    func export() {
        guard let result, isReady, presentedViewController == nil else { return }
        if result.settings.format == .jpeg { UserDefaults.standard.set(result.settings.options.quality, forKey: Self.qualityKey) }
        guard let sheet = share(result.data, result.settings.format) else { return }
        sheet.popoverPresentationController?.sourceView = exportButton
        sheet.popoverPresentationController?.sourceRect = exportButton.bounds
        let presenting = Timing.begin("Share sheet")
        present(sheet, animated: true) { Timing.end(presenting) }
    }

    func cancel() {
        encoding?.cancel()
        cancelled()
    }

    /// Encodes the image with the settings as they are now, a moment after the last change, as the Mac's dialog does.
    private func encode() {
        encoding?.cancel()
        failure = nil
        let requested = settings, raster = raster
        encoding = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                let encoded = try await Self.encode(raster, requested)
                try Task.checkCancellation()
                guard let self else { return }
                self.result = encoded
                self.imageView.image = UIImage(cgImage: encoded.preview)
                self.layOutPreview(width: requested.width, height: requested.height)
            } catch is CancellationError {
                // A newer setting superseded this one.
            } catch {
                guard !Task.isCancelled else { return }
                self?.failure = error.localizedDescription
            }
            self?.refresh()
        }
        refresh()
    }

    /// The controls as the settings are, the rows the format reads, and how far the preview has come.
    private func refresh() {
        let format = settings.format
        formatSegments.selectedSegmentIndex = format == .jpeg ? 0 : format == .png ? 1 : UISegmentedControl.noSegment
        let others = Self.formats.filter { $0 != .jpeg && $0 != .png }, chosen = others.contains(format)
        moreButton.configuration?.title = chosen ? format.rawValue : "More"
        moreButton.configuration?.baseBackgroundColor = chosen ? .tintColor : nil
        moreButton.configuration?.baseForegroundColor = chosen ? .white : nil
        moreButton.menu = UIMenu(children: others.map { other in
            UIAction(title: other.rawValue, state: other == format ? .on : .off) { [weak self] _ in self?.choose(other) }
        })
        widthField.show(Double(settings.width))
        heightField.show(Double(settings.height))
        scaleButton.show([[25, 50, 75, 100, 200].map { "\($0)%" }], chosen: "\(scalePercent)%")
        quality.show(settings.options.quality)
        qualityRow.isHidden = format != .jpeg
        // JPEG has no transparency, and a PDF's page shows through it, so both fill it with a color.
        backgroundRow.isHidden = format != .jpeg && format != .pdf
        pageRow.isHidden = format != .pdf
        pageSize.text = page
        summary.text = format == .png || format == .tiff ? "Transparency kept · sRGB" : "sRGB"

        if let failure {
            status.text = failure
            status.textColor = .systemRed
        } else if isReady, let result {
            status.text = ByteCountFormatter.string(fromByteCount: Int64(result.data.count), countStyle: .file)
            status.textColor = .label
        } else {
            status.text = "Updating…"
            status.textColor = .secondaryLabel
        }
        updating.isHidden = isReady || failure != nil
        exportButton.isEnabled = isReady
    }

    /// The PDF's page: the export's pixels at the document's resolution, as the Mac says it.
    private var page: String {
        let dpi = raster.resolution > 0 ? raster.resolution : 72
        let inches = { (pixels: Int) in (Double(pixels) / dpi).formatted(.number.precision(.fractionLength(0...2))) }
        return "\(inches(settings.width)) × \(inches(settings.height)) in at \(Int(dpi.rounded())) DPI"
    }

    // MARK: Zooming the preview

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { zoomChanged() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        fits = abs(scale - fitZoom) < 0.001
        zoomChanged()
    }

    /// Lays the preview out for an export `width` × `height` pixels, at 100% its pixels in points of this screen: still
    /// fitting the whole image if it did, or at the same zoom.
    private func layOutPreview(width: Int, height: Int) {
        let pixels = CGSize(width: width, height: height)
        guard pixels != shownPixels else { return }
        shownPixels = pixels
        let zoom = scroll.zoomScale
        scroll.zoomScale = 1
        let scale = max(1, traitCollection.displayScale)
        imageView.frame = CGRect(x: 0, y: 0, width: pixels.width / scale, height: pixels.height / scale)
        scroll.contentSize = imageView.frame.size
        scroll.minimumZoomScale = min(fitZoom, Self.steps[0])
        scroll.zoomScale = fits ? fitZoom : min(max(zoom, scroll.minimumZoomScale), scroll.maximumZoomScale)
        zoomChanged()
    }

    /// The zoom at which the whole image fits the preview.
    private var fitZoom: CGFloat {
        let image = imageView.bounds.size, preview = scroll.bounds.size
        guard image.width > 0, image.height > 0, preview.width > 0, preview.height > 0 else { return 1 }
        return min(preview.width / image.width, preview.height / image.height)
    }

    /// The next zoom step past the current zoom, in `direction` (1 in, −1 out).
    private func step(_ direction: Int) {
        let zoom = scroll.zoomScale
        guard let next = direction > 0 ? Self.steps.first(where: { $0 > zoom * 1.001 }) : Self.steps.last(where: { $0 < zoom * 0.999 })
        else { return }
        self.zoom(to: next)
    }

    /// Zooms to `zoom` keeping `point` of the image, or the one in the middle of the preview, where it is on screen.
    private func zoom(to zoom: CGFloat, around point: CGPoint? = nil) {
        fits = false
        let middle = point ?? imageView.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), from: scroll)
        let size = CGSize(width: scroll.bounds.width / zoom, height: scroll.bounds.height / zoom)
        scroll.zoom(to: CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height),
                    animated: true)
    }

    /// A double tap switches between the whole image and 100% where it lands, as a double click does on the Mac.
    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if fits { zoom(to: 1, around: gesture.location(in: imageView)) } else { fitCanvas(nil) }
    }

    /// Keeps a preview smaller than the view in its middle, shows the pixels from 100% up as they are, and enables the
    /// buttons that can zoom further.
    private func zoomChanged() {
        let content = scroll.contentSize, preview = scroll.bounds.size
        scroll.contentInset = UIEdgeInsets(top: max(0, (preview.height - content.height) / 2), left: max(0, (preview.width - content.width) / 2),
                                           bottom: 0, right: 0)
        imageView.layer.magnificationFilter = scroll.zoomScale >= 0.999 ? .nearest : .linear
        let zoom = scroll.zoomScale
        fitButton.isEnabled = !fits
        zoomInButton.isEnabled = Self.steps.contains { $0 > zoom * 1.001 }
        zoomOutButton.isEnabled = Self.steps.contains { $0 < zoom * 0.999 }
    }
}
