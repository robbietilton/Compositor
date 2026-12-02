import UIKit
import UniformTypeIdentifiers

/// File › Export As…, as the Mac's sheet: the flattened canvas in a format and at a size, as it will be written, to look
/// over up to 800% before exporting. JPEG and PNG side by side, the other formats in a menu beside them. Handed the image
/// `encoded` already, it opens with it and its settings, ready to export. Export… offers the file in the share sheet
/// `share` makes of it and its format, which the dialog shows over itself from the button: whoever makes it sees to what
/// sharing the file does, and a sheet put away leaves the dialog as it was, to export again. `cancelled` hears Cancel.
final class ExportAsController: UIViewController, UIScrollViewDelegate, UIDocumentPickerDelegate {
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

    /// What the dialog writes from: the flattened canvas and the project. The 16-bit flattening a PNG at 16 bits is
    /// written from, and the HDR one an EXR is, are made the first time they're asked for, rather than as the dialog
    /// opens as on the Mac, and let go once the format doesn't read them, so a large project doesn't hold three
    /// flattenings to export one: an iPad Air 3 has about 1.8 GB for the app.
    final class Sources {
        let raster: ExportRaster
        /// The layers, which GIF, Channel Pack and PSD read; without them, none is offered.
        let snapshot: ProjectSnapshot?
        /// Whether the project has a 16-bit layer to keep, which a PNG can, at 16 bits a channel.
        let hasDeep: Bool
        /// Whether the project has an HDR layer: only then is EXR offered, the only format that keeps light brighter
        /// than white.
        let hasHDR: Bool
        private var deep: Task<ExportRaster, any Error>?
        private var hdr: Task<ExportRaster, any Error>?
        /// Whether the 16-bit flattening is held. Tests read it.
        var holdsDeep: Bool { deep != nil }

        init(raster: ExportRaster, snapshot: ProjectSnapshot? = nil) {
            self.raster = raster
            self.snapshot = snapshot
            hasDeep = snapshot?.images.values.contains { $0.deep != nil } ?? false
            hasHDR = snapshot?.images.values.contains { $0.isHDR } ?? false
        }

        /// Lets go of the flattenings `settings` don't read.
        func keepOnly(what settings: Settings) {
            if !settings.sixteenBit { deep = nil }
            if settings.format != .exr { hdr = nil }
        }

        /// The project flattened at 16 bits a channel, made once while it's read.
        func deepRaster() async throws -> ExportRaster {
            guard let snapshot, hasDeep else { return raster }
            let task = deep ?? Task { try await ImageExporter.shared.render(snapshot, sixteenBit: true) }
            deep = task
            return try await task.value
        }

        /// The project flattened in half floats, light brighter than white kept, made once while it's read.
        func hdrRaster() async throws -> ExportRaster {
            guard let snapshot, hasHDR else { return raster }
            let task = hdr ?? Task { try await ImageExporter.shared.render(snapshot, sixteenBit: true, hdr: true) }
            hdr = task
            return try await task.value
        }

        /// The formats these can be written as, in the Mac's order.
        var formats: [ExportFormat] { Self.formats(for: snapshot) }
        /// The formats a flattening of `snapshot`, or of a canvas alone, can be written as: EXR only with an HDR layer,
        /// GIF, Channel Pack and PSD only from the layers.
        static func formats(for snapshot: ProjectSnapshot?) -> [ExportFormat] {
            let hasHDR = snapshot?.images.values.contains { $0.isHDR } ?? false
            return ExportFormat.allCases.filter { ($0 != .exr || hasHDR) && (![.gif, .channelPack, .psd].contains($0) || snapshot != nil) }
        }

        /// Whether a layer has frames to play, which a GIF can loop.
        var hasAnimation: Bool {
            guard let snapshot else { return false }
            return snapshot.gifExportLayers.contains { (snapshot.animations[$0.id]?.frames.count ?? 0) > 1 }
        }
        /// The format a dialog opens on: `format`, or PNG for one these can't be written as, as the Mac's opens.
        func offered(_ format: ExportFormat) -> ExportFormat { Self.offered(format, for: snapshot) }
        static func offered(_ format: ExportFormat, for snapshot: ProjectSnapshot?) -> ExportFormat {
            formats(for: snapshot).contains(format) ? format : .png
        }

        /// Each channel of Channel Pack's from the source chosen last for this document while the app is open, or a
        /// layer named for it, as on the Mac.
        var channels: [ChannelPack.Source] {
            let layers = snapshot?.manifest.layers ?? []
            let remembered = snapshot.flatMap { ExportAsController.channelChoices[$0.manifest.documentID] }?
                .filter { if case .layer(let id) = $0 { layers.contains { $0.id == id } } else { true } }
            return remembered?.count == 4 ? remembered! : ChannelPack.Channel.allCases.map { ChannelPack.defaultSource(for: $0, in: layers) }
        }

        /// What a dialog opens with, on `format` or the one it falls back to.
        func startingSettings(_ format: ExportFormat) -> Settings {
            var settings = Settings(format: offered(format), raster: raster)
            settings.channels = channels
            return settings
        }
    }

    /// Each document's last Channel Pack choices, while the app is open, as on the Mac.
    static var channelChoices: [UUID: [ChannelPack.Source]] = [:]

    /// What's written depends on these, as on the Mac; a change makes a new preview.
    struct Settings: Equatable {
        var format: ExportFormat
        /// JPEG's quality, and the color under transparent areas of a JPEG or a PDF.
        var options: JPEGOptions
        var width: Int
        var height: Int
        /// A PNG at 16 bits a channel, from a project with a 16-bit layer.
        var sixteenBit = false
        /// Channel Pack's red, green, blue and alpha, in that order.
        var channels: [ChannelPack.Source] = []
        /// In this CMYK profile's inks, for print (JPEG, TIFF and PDF); nil for RGB.
        var cmyk: CMYKProfile?
        /// A GIF's loop, transparency and the color under transparent areas it doesn't keep.
        var gifOptions = GIFExportOptions()

        /// `format`, with the options the next export starts from, at `raster`'s size.
        init(format: ExportFormat, options: JPEGOptions = ExportAsController.startingOptions, raster: ExportRaster) {
            self.format = format
            self.options = options
            width = raster.image.width
            height = raster.image.height
        }

        /// The settings `format` reads, as the Mac's sheet counts them: 16 bits only for a PNG of a project with a 16-bit
        /// layer, and the channels only for Channel Pack.
        func read(by sources: Sources) -> Settings {
            var settings = self
            settings.sixteenBit = sixteenBit && format == .png && sources.hasDeep
            if format != .channelPack { settings.channels = [] }
            if !format.takesCMYK { settings.cmyk = nil }
            if format != .gif { settings.gifOptions = GIFExportOptions() }
            return settings
        }
    }

    /// A file written with `settings`, and how it looks: as decoded, for a JPEG, and over its background, for a PDF.
    struct Encoded {
        let settings: Settings
        let data: Data
        let preview: CGImage
        /// A GIF's frames' times, in seconds.
        var durations: [TimeInterval] = []
    }

    /// `raster` written with `settings`. `progress` hears it encode.
    static func encode(_ raster: ExportRaster, _ settings: Settings,
                       progress: (@Sendable (ImageExporter.Progress) -> Void)? = nil) async throws -> Encoded {
        try await encode(Sources(raster: raster), settings, progress: progress)
    }

    /// The file `settings` write from `sources`. `progress` hears it encode, and `frames` a GIF's frames as each is
    /// encoded, with how many there are.
    static func encode(_ sources: Sources, _ settings: Settings,
                       progress: (@Sendable (ImageExporter.Progress) -> Void)? = nil,
                       frames: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> Encoded {
        let exporter = ImageExporter.shared
        let settings = settings.read(by: sources)
        let options = settings.options
        sources.keepOnly(what: settings)
        if settings.format == .gif {
            guard let snapshot = sources.snapshot else { throw ExportError.render }
            progress?(.encoding)
            let encoded = try await GIFExporter.shared.encode(snapshot, width: settings.width, height: settings.height,
                                                              options: settings.gifOptions, progress: frames)
            return Encoded(settings: settings, data: encoded.data, preview: encoded.preview, durations: encoded.durations)
        }
        // The layers' formats, from the project.
        if settings.format == .psd || settings.format == .channelPack {
            guard let snapshot = sources.snapshot else { throw ExportError.render }
            progress?(.encoding)
            let written = settings.format == .psd ? try await exporter.psdData(snapshot)
                : try await exporter.channelPack(snapshot, sources: settings.channels, width: settings.width, height: settings.height)
            return Encoded(settings: settings, data: written.data, preview: written.preview)
        }
        let source = settings.format == .exr ? try await sources.hdrRaster()
            : settings.sixteenBit ? try await sources.deepRaster() : sources.raster
        let sized = try await exporter.resized(source, width: settings.width, height: settings.height)
        if settings.format == .jpeg {
            let encoded = try await exporter.jpeg(sized, options: options, cmyk: settings.cmyk, progress: progress)
            return Encoded(settings: settings, data: encoded.data, preview: encoded.preview)
        }
        progress?(.encoding)
        let data: Data, preview: CGImage
        switch settings.format {
        case .tiff:
            let matte = CGColor(srgbRed: options.red, green: options.green, blue: options.blue, alpha: 1)
            (data, preview) = try await exporter.tiffData(sized, cmyk: settings.cmyk, matte: matte)
        case .pdf:
            let background = CGColor(srgbRed: options.red, green: options.green, blue: options.blue, alpha: 1)
            data = try await exporter.pdfData(sized, background: background, cmyk: settings.cmyk)
            if let cmyk = settings.cmyk {
                preview = try CMYK.convert(sized.image, to: cmyk, over: background)
            } else {
                preview = try await exporter.flattened(sized, over: background)
            }
        // Shown as everything is, brighter than white as white.
        case .exr: (data, preview) = (try await exporter.exrData(sized), try DeepLayer.dithered(sized.image))
        default: (data, preview) = (try await exporter.pngData(sized), sized.image)
        }
        return Encoded(settings: settings, data: data, preview: preview)
    }

    let sources: Sources
    var raster: ExportRaster { sources.raster }
    /// The project's editor, whose View › CMYK › Profile CMYK goes through, as on the Mac; without one, the profile
    /// last chosen.
    private weak var session: EditorSession?
    /// CMYK for print, through `profile`: off each time, as most exports are for screens.
    private(set) var wantsCMYK = false
    /// The CMYK profile, as View › CMYK › Profile sets it, or as Load Profile… here does.
    var profile: CMYKProfile? { session?.proofProfile ?? CMYK.chosen }
    private let share: (Data, ExportFormat) -> UIViewController?
    private let cancelled: () -> Void
    /// The settings as chosen, some of which the format may not read.
    private var chosen: Settings
    /// What's written: the settings the format reads.
    var settings: Settings { chosen.read(by: sources) }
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
    private lazy var sixteenBit = OptionControls.checkbox("16 bits per channel") { [weak self] on in self?.chooseSixteenBit(on) }
    private let changes = OptionControls.caption("", color: .secondaryLabel)
    private lazy var loop = OptionControls.segments(["Forever", "Once"]) { [weak self] index in self?.chooseLoop(forever: index == 0) }
    private lazy var keepsTransparency = OptionControls.checkbox("Keep transparent areas") { [weak self] on in
        self?.chooseKeepingTransparency(on)
    }
    private let frames = OptionControls.caption("", color: .secondaryLabel)
    /// Plays or pauses the GIF's frames in the preview.
    private(set) lazy var playButton = OptionControls.button(symbol: "pause.fill", label: "Pause animation preview") { [weak self] in
        self?.togglePlaying()
    }
    /// A GIF's frames playing in the preview, as they will, from `shownFrame`.
    private(set) var isPlaying = true
    private(set) var shownFrame = 0
    /// The GIF's frames as they play. Tests wait for it.
    private(set) var playing: Task<Void, Never>?
    /// How far a GIF's encoding has come: the frames done, of how many.
    private var frameProgress: (completed: Int, total: Int)?
    /// RGB or CMYK: one small menu, as few need CMYK.
    private let colorButton = PopUpButton()
    private(set) lazy var loadProfileButton = OptionControls.button("Load Profile…") { [weak self] in self?.loadProfile() }
    /// Channel Pack's red, green, blue and alpha, each a menu of the layers and black and white.
    private let channelButtons: [UIButton] = ChannelPack.Channel.allCases.map { channel in
        let button = PopUpButton()
        button.accessibilityLabel = channel.rawValue
        button.setHelp("What fills the \(channel.rawValue.lowercased()) channel: a layer or group read as grayscale, or solid black or white",
                       hint: "Shows the layers.")
        return button
    }
    private var sizeRow = UIView(), qualityRow = UIView(), depthRow = UIView(), changesRow = UIView(), colorRow = UIView(),
                channelRows: [UIView] = [], gifRows: [UIView] = [], backgroundRow = UIView(), pageRow = UIView()
    private lazy var fitButton = OptionControls.button("Fit") { [weak self] in self?.fitCanvas(nil) }
    private lazy var zoomInButton = OptionControls.button(symbol: "plus.magnifyingglass", label: "Zoom In") { [weak self] in self?.zoomIn(nil) }
    private lazy var zoomOutButton = OptionControls.button(symbol: "minus.magnifyingglass", label: "Zoom Out") { [weak self] in self?.zoomOut(nil) }
    private lazy var exportButton = OptionControls.button("Export…", prominent: true) { [weak self] in self?.export() }

    init(sources: Sources, session: EditorSession? = nil, format: ExportFormat, encoded: Encoded? = nil,
         share: @escaping (Data, ExportFormat) -> UIViewController?, cancelled: @escaping () -> Void) {
        self.sources = sources
        self.session = session
        self.share = share
        self.cancelled = cancelled
        chosen = sources.startingSettings(format)
        if let encoded {
            let channels = chosen.channels
            chosen = encoded.settings
            if chosen.channels.isEmpty { chosen.channels = channels }
        }
        result = encoded
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        isModalInPresentation = true
        preferredContentSize = CGSize(width: 660, height: 720)
    }
    convenience init(raster: ExportRaster, format: ExportFormat, encoded: Encoded? = nil,
                     share: @escaping (Data, ExportFormat) -> UIViewController?, cancelled: @escaping () -> Void) {
        self.init(sources: Sources(raster: raster), format: format, encoded: encoded, share: share, cancelled: cancelled)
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
        let header = OptionControls.row([title, UIView(), playButton, fitButton, zoomInButton, zoomOutButton])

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
        let captions = ["Format", "Size", "Background", "Page", "Depth", "Changes", "Color", "Loop", "Transparency", "Frames"]
            .map { OptionControls.caption($0) }
        let channelCaptions = ChannelPack.Channel.allCases.map { OptionControls.caption($0.rawValue) }
        let formats = sources.formats
        moreButton.setHelp("Other formats: " + (formats.contains(.gif) ? "TIFF, PDF and GIF" : "TIFF and PDF") + (formats.contains(.exr) ? ", EXR to keep light brighter than white" : "")
                           + (formats.contains(.psd) ? ", Channel Pack for game textures, and PSD to keep the layers for Photoshop" : ""),
                           hint: "Shows the other formats.")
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
        sixteenBit.setHelp("Keep the 16-bit layers' full precision, in a file about twice the size", hint: nil)
        depthRow = OptionControls.row([captions[4], sixteenBit, UIView()], spacing: 12)
        changes.numberOfLines = 0
        changes.text = sources.snapshot.flatMap { PSDWriter.summary(PSDWriter.notes(for: $0)) }
        changesRow = OptionControls.row([captions[5], changes], spacing: 12)
        (changesRow as? UIStackView)?.alignment = .firstBaseline
        colorButton.accessibilityLabel = "Color"
        colorButton.setHelp("CMYK writes a printer's inks through the profile in View › CMYK › Profile", hint: "Shows RGB and CMYK.")
        colorButton.onChoose = { [weak self] choice in self?.chooseCMYK(choice == "CMYK") }
        loadProfileButton.setHelp("Use a CMYK ICC profile, such as the one your printer gave you", hint: "Opens the files to choose a profile.")
        colorRow = OptionControls.row([captions[6], colorButton, loadProfileButton, UIView()], spacing: 12)
        (colorRow as? UIStackView)?.setCustomSpacing(10, after: colorButton)
        loop.setHelp(nil, hints: ["Loops the animation forever.", "Plays the animation once."])
        keepsTransparency.setHelp("GIF keeps fully transparent or opaque pixels; soft edges use a 50% threshold.", hint: nil)
        gifRows = [OptionControls.row([captions[7], loop, UIView()], spacing: 12),
                   OptionControls.row([captions[8], keepsTransparency, UIView()], spacing: 12),
                   OptionControls.row([captions[9], frames, UIView()], spacing: 12)]
        channelRows = zip(channelCaptions, channelButtons).map { OptionControls.row([$0, $1, UIView()], spacing: 12) }
        SliderField.alignCaptions([quality], with: captions + channelCaptions)
        let settingsRows = UIStackView(arrangedSubviews: [formatRow, sizeRow, changesRow, qualityRow, depthRow, colorRow] + channelRows
                                       + gifRows + [backgroundRow, pageRow])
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
        layOutPreview(width: format == .psd ? raster.image.width : settings.width,
                      height: format == .psd ? raster.image.height : settings.height)
        if let result {
            imageView.image = UIImage(cgImage: result.preview)
            refresh()
        } else {
            encode()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentingViewController == nil { playing?.cancel() }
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
        guard sources.formats.contains(format), format != chosen.format else { refresh(); return }
        chosen.format = format
        setScale(Double(settings.width) / Double(raster.image.width))
        encode()
    }

    func chooseQuality(_ value: Double) {
        // In hundredths, as the Mac's slider steps.
        let quality = (min(1, max(0, value)) * 100).rounded() / 100
        guard quality != chosen.options.quality else { return }
        chosen.options.quality = quality
        encode()
    }

    func chooseMatte(_ color: UIColor) {
        guard let sRGB = color.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = sRGB.components, c.count >= 3 else { return }
        // A GIF's color is its own, as on the Mac.
        if chosen.format == .gif {
            chosen.gifOptions.red = min(1, max(0, c[0]))
            chosen.gifOptions.green = min(1, max(0, c[1]))
            chosen.gifOptions.blue = min(1, max(0, c[2]))
        } else {
            chosen.options.red = min(1, max(0, c[0]))
            chosen.options.green = min(1, max(0, c[1]))
            chosen.options.blue = min(1, max(0, c[2]))
        }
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
        guard size != (chosen.width, chosen.height) else { refresh(); return }
        (chosen.width, chosen.height) = size
        encode()
    }
    private var scalePercent: Int { Int((Double(settings.width) / Double(raster.image.width) * 100).rounded()) }

    private func sizeField(_ name: String, set: @escaping (Double) -> Void) -> NumberField {
        let field = NumberField(caption: nil, width: 76, range: 1...Double(DocumentLimits.maxSide))
        field.field.accessibilityLabel = name
        field.onChange = set
        return field
    }

    /// A PNG at 16 bits a channel, or 8.
    func chooseSixteenBit(_ on: Bool) {
        guard on != chosen.sixteenBit else { return }
        chosen.sixteenBit = on
        encode()
    }

    /// A GIF that loops forever, or plays once.
    func chooseLoop(forever: Bool) {
        guard forever != chosen.gifOptions.loopsForever else { return }
        chosen.gifOptions.loopsForever = forever
        encode()
    }

    /// A GIF that keeps its transparent areas, or fills them with the background color.
    func chooseKeepingTransparency(_ on: Bool) {
        guard on != chosen.gifOptions.keepsTransparency else { return }
        chosen.gifOptions.keepsTransparency = on
        encode()
    }

    /// Plays the GIF's frames in the preview, from the first again once played through once, or pauses them.
    func togglePlaying() {
        guard let result, isReady, result.durations.count > 1 else { return }
        if !isPlaying, shownFrame == result.durations.count - 1, !result.settings.gifOptions.loopsForever {
            shownFrame = 0
            imageView.image = UIImage(cgImage: result.preview)
        }
        isPlaying.toggle()
        play()
    }

    /// The GIF's frames in the preview, as they'll play, while it's playing and up to date.
    private func play() {
        playing?.cancel()
        playing = nil
        refresh()
        guard isPlaying, isReady, let result, result.settings.format == .gif, result.durations.count > 1 else { return }
        let start = shownFrame
        playing = Task { [weak self] in
            do {
                try await GIFPreviewPlayback.play(durations: result.durations, startingAt: start,
                                                   loops: result.settings.gifOptions.loopsForever) { [weak self] index in
                    let image = try await GIFExporter.shared.preview(result.data, index: index)
                    try Task.checkCancellation()
                    self?.shownFrame = index
                    self?.imageView.image = UIImage(cgImage: image)
                }
                self?.isPlaying = false
                self?.refresh()
            } catch is CancellationError {
                // A setting changed, playback paused, or the dialog closed.
            } catch {
                self?.failure = error.localizedDescription
                self?.refresh()
            }
        }
    }

    /// CMYK through the profile, or RGB.
    func chooseCMYK(_ on: Bool) {
        wantsCMYK = on
        chosen.cmyk = on ? profile : nil
        if settings != result?.settings { encode() } else { refresh() }
    }

    /// Load Profile…: a CMYK ICC profile from Files, such as the one a printer gave, as on the Mac.
    func loadProfile() {
        guard presentedViewController == nil else { return }
        let types = ["icc", "icm"].map { UTType(filenameExtension: $0) ?? .data }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            let loaded = try CMYK.load(url)
            session?.proofProfile = loaded
            chosen.cmyk = wantsCMYK ? loaded : nil
            encode()
        } catch {
            failure = error.localizedDescription
            refresh()
        }
    }

    /// Fills Channel Pack's `channel` from `source`.
    func choose(_ source: ChannelPack.Source, for channel: ChannelPack.Channel) {
        guard let index = ChannelPack.Channel.allCases.firstIndex(of: channel), chosen.channels.count == 4,
              chosen.channels[index] != source else { return }
        chosen.channels[index] = source
        encode()
    }

    /// Offers what the preview shows, once it's up to date, in a share sheet over the dialog from its Export… button; not
    /// while the sheet, or anything else, is over the dialog.
    func export() {
        guard let result, isReady, presentedViewController == nil else { return }
        if result.settings.format == .jpeg { UserDefaults.standard.set(result.settings.options.quality, forKey: Self.qualityKey) }
        if result.settings.format == .channelPack, let snapshot = sources.snapshot {
            Self.channelChoices[snapshot.manifest.documentID] = result.settings.channels
        }
        guard let sheet = share(result.data, result.settings.format) else { return }
        sheet.popoverPresentationController?.sourceView = exportButton
        sheet.popoverPresentationController?.sourceRect = exportButton.bounds
        let presenting = Timing.begin("Share sheet")
        present(sheet, animated: true) { Timing.end(presenting) }
    }

    func cancel() {
        encoding?.cancel()
        playing?.cancel()
        cancelled()
    }

    /// Encodes the image with the settings as they are now, a moment after the last change, as the Mac's dialog does.
    private func encode() {
        encoding?.cancel()
        playing?.cancel()
        // The file made before is let go as the next is made, as a large project's PSD can be hundreds of megabytes;
        // the preview shows it until then.
        result = nil
        failure = nil
        frameProgress = nil
        let requested = settings, sources = sources
        encoding = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                let encoded = try await Self.encode(sources, requested) { completed, total in
                    await MainActor.run { [weak self] in
                        guard let self, self.settings == requested else { return }
                        self.frameProgress = (completed, total)
                        self.refresh()
                    }
                }
                try Task.checkCancellation()
                guard let self else { return }
                self.result = encoded
                self.imageView.image = UIImage(cgImage: encoded.preview)
                // A new GIF plays from its first frame.
                self.shownFrame = 0
                self.isPlaying = true
                // A Photoshop file keeps the document's size, whatever the size row says.
                self.layOutPreview(width: requested.format == .psd ? raster.image.width : requested.width,
                                   height: requested.format == .psd ? raster.image.height : requested.height)
            } catch is CancellationError {
                // A newer setting superseded this one.
            } catch {
                guard !Task.isCancelled else { return }
                self?.failure = error.localizedDescription
            }
            self?.play()
        }
        refresh()
    }

    /// The controls as the settings are, the rows the format reads, and how far the preview has come.
    private func refresh() {
        let format = settings.format
        formatSegments.selectedSegmentIndex = format == .jpeg ? 0 : format == .png ? 1 : UISegmentedControl.noSegment
        let others = sources.formats.filter { $0 != .jpeg && $0 != .png }, inMenu = others.contains(format)
        moreButton.configuration?.title = inMenu ? format.rawValue : "More"
        moreButton.configuration?.baseBackgroundColor = inMenu ? .tintColor : nil
        moreButton.configuration?.baseForegroundColor = inMenu ? .white : nil
        moreButton.menu = UIMenu(children: others.map { other in
            UIAction(title: other.rawValue, state: other == format ? .on : .off) { [weak self] _ in self?.choose(other) }
        })
        widthField.show(Double(settings.width))
        heightField.show(Double(settings.height))
        scaleButton.show([[25, 50, 75, 100, 200].map { "\($0)%" }], chosen: "\(scalePercent)%")
        quality.show(settings.options.quality)
        // A Photoshop file keeps every layer as it is, at the document's size.
        sizeRow.isHidden = format == .psd
        changesRow.isHidden = format != .psd || changes.text == nil
        qualityRow.isHidden = format != .jpeg
        depthRow.isHidden = format != .png || !sources.hasDeep
        sixteenBit.isSelected = chosen.sixteenBit
        for row in gifRows { row.isHidden = format != .gif }
        if format == .gif {
            loop.selectedSegmentIndex = chosen.gifOptions.loopsForever ? 0 : 1
            loop.isEnabled = sources.hasAnimation
            keepsTransparency.isSelected = chosen.gifOptions.keepsTransparency
            frames.text = gifSummary
        }
        let animated = format == .gif && (result?.durations.count ?? 0) > 1
        playButton.isHidden = !animated
        playButton.isEnabled = isReady
        playButton.configuration?.image = UIImage(systemName: isPlaying ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = isPlaying ? "Pause animation preview" : "Play animation preview"
        playButton.setHelp(isPlaying ? "Pause the animation preview." : "Play the animation preview.", hint: nil)
        let color = format == .gif ? (chosen.gifOptions.red, chosen.gifOptions.green, chosen.gifOptions.blue)
            : (chosen.options.red, chosen.options.green, chosen.options.blue)
        // Only when it's another color, as the format's changed: the well shows a color picked as it is.
        let shown = matte.selectedColor.flatMap(SwatchButton.paletteColor)
        if shown.map({ abs($0.red - color.0) + abs($0.green - color.1) + abs($0.blue - color.2) > 0.003 }) ?? true {
            matte.selectedColor = UIColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1)
        }
        colorRow.isHidden = !format.takesCMYK
        colorButton.show([["RGB", "CMYK"]], chosen: wantsCMYK ? "CMYK" : "RGB")
        loadProfileButton.isHidden = !wantsCMYK
        for (index, row) in channelRows.enumerated() {
            row.isHidden = format != .channelPack
            if format == .channelPack { showChannel(index) }
        }
        // JPEG has no transparency, a PDF's page shows through it, and ink has none either, so they fill it with a color.
        backgroundRow.isHidden = format != .jpeg && format != .pdf && !(format == .tiff && wantsCMYK)
            && !(format == .gif && !chosen.gifOptions.keepsTransparency)
        pageRow.isHidden = format != .pdf
        pageSize.text = page
        summary.text = switch format {
        case .psd: "Layers, folders and masks kept · sRGB"
        case .channelPack: "Each channel from a layer, read as grayscale · PNG"
        case .exr: "Brighter than white kept · Transparency kept"
        case .gif: "Up to 256 colors · sRGB"
        case _ where format.takesCMYK && wantsCMYK: "CMYK – \(profile?.name ?? "No profile")"
        case .png, .tiff: "Transparency kept · sRGB"
        default: "sRGB"
        }

        if let failure {
            status.text = failure
            status.textColor = .systemRed
        } else if isReady, let result {
            status.text = ByteCountFormatter.string(fromByteCount: Int64(result.data.count), countStyle: .file)
            status.textColor = .label
        } else {
            status.text = format == .gif ? frameProgress.map { "Encoding frame \(min($0.completed + 1, $0.total)) of \($0.total)…" } ?? "Updating…"
                : "Updating…"
            status.textColor = .secondaryLabel
        }
        updating.isHidden = isReady || failure != nil
        exportButton.isEnabled = isReady
    }

    /// The GIF's frames and how long they play, or that it's the still canvas, as the Mac says it.
    private var gifSummary: String {
        guard let snapshot = sources.snapshot, !snapshot.gifExportLayers.isEmpty else { return "1 frame · Still canvas" }
        guard let schedule = try? GIFExportSchedule(snapshot, options: chosen.gifOptions) else { return "—" }
        let count = "\(schedule.frames.count) \(schedule.frames.count == 1 ? "frame" : "frames")"
        return "\(count) · \(schedule.durations.reduce(0, +).formatted(.number.precision(.fractionLength(0...2)))) s"
    }

    /// Channel Pack's channel at `index` as chosen: its source's name, in a menu of black, white and the document's
    /// layers and groups, top first, but adjustment layers.
    private func showChannel(_ index: Int) {
        guard chosen.channels.count == 4 else { return }
        let channel = ChannelPack.Channel.allCases[index], current = chosen.channels[index]
        let layers = (sources.snapshot?.manifest.layers ?? []).reversed().filter { $0.adjustment == nil }
        func item(_ title: String, _ source: ChannelPack.Source) -> UIAction {
            UIAction(title: title, state: source == current ? .on : .off) { [weak self] _ in self?.choose(source, for: channel) }
        }
        let button = channelButtons[index]
        button.menu = UIMenu(children: [UIMenu(options: .displayInline, children: [item("Black", .black), item("White", .white)]),
                                        UIMenu(options: .displayInline, children: layers.map { item($0.name, .layer($0.id)) })])
        button.configuration?.title = switch current {
        case .black: "Black"
        case .white: "White"
        case .layer(let id): layers.first { $0.id == id }?.name ?? "Black"
        }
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

extension ExportFormat {
    /// Whether it can be written in a printer's inks: JPEG, TIFF and PDF.
    var takesCMYK: Bool { self == .jpeg || self == .tiff || self == .pdf }
}
