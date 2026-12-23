import SwiftUI
import UniformTypeIdentifiers

/// File › Export As…: the flattened canvas, or frame timelines driving it, sized and previewed as written.
struct ExportAsSheet: View {
    let raster: ExportRaster
    /// The same flattened at 16 bits a channel, when the document has a 16-bit layer to keep.
    let deepRaster: ExportRaster?
    /// The same flattened in half floats, when the document has an HDR layer: what an EXR is written from, the only
    /// format offered that keeps light brighter than white. Without one, EXR isn't offered.
    let hdrRaster: ExportRaster?
    /// The document's layers, which Channel Pack and GIF read; without it, neither is offered.
    let snapshot: ProjectSnapshot?
    private var formats: [ExportFormat] {
        ExportFormat.allCases.filter { ($0 != .exr || hdrRaster != nil) && (($0 != .channelPack && $0 != .gif && $0 != .psd) || snapshot != nil)
            && ($0 != .mov || hasMovie) }
    }
    private var hasMovie: Bool { snapshot?.movieLayers.isEmpty == false }
    let session: EditorSession
    /// Asks where a movie goes. It's written from here, as it takes a while, rather than handed to `finish`.
    let movieFile: () async -> URL?
    let finish: ((data: Data, format: ExportFormat)?) -> Void
    @State private var format: ExportFormat
    @State private var options: JPEGOptions
    @State private var gifOptions: GIFExportOptions
    @State private var width: Int
    @State private var height: Int
    /// Channel Pack's red, green, blue and alpha, in that order.
    @State private var channels: [ChannelPack.Source]
    /// Each document's last Channel Pack choices, while the app is open.
    @MainActor private static var channelChoices: [UUID: [ChannelPack.Source]] = [:]
    /// JPEG's quality from the last export, which the next one starts from.
    private static let qualityKey = "jpegExportQuality"

    init(raster: ExportRaster, deepRaster: ExportRaster? = nil, hdrRaster: ExportRaster? = nil, snapshot: ProjectSnapshot? = nil,
         session: EditorSession, format: ExportFormat, movieFile: @escaping () async -> URL? = { nil },
         finish: @escaping ((data: Data, format: ExportFormat)?) -> Void) {
        self.raster = raster
        self.snapshot = snapshot
        self.deepRaster = deepRaster
        self.hdrRaster = hdrRaster
        let layers = snapshot?.manifest.layers ?? []
        let remembered = snapshot.flatMap { Self.channelChoices[$0.manifest.documentID] }?
            .filter { if case .layer(let id) = $0 { layers.contains { $0.id == id } } else { true } }
        _channels = State(initialValue: remembered?.count == 4 ? remembered!
                          : ChannelPack.Channel.allCases.map { ChannelPack.defaultSource(for: $0, in: layers) })
        self.session = session
        self.movieFile = movieFile
        self.finish = finish
        var start = JPEGOptions()
        if let saved = UserDefaults.standard.object(forKey: Self.qualityKey) as? Double, saved.isFinite {
            start.quality = min(1, max(0, saved))
        }
        _options = State(initialValue: start)
        _gifOptions = State(initialValue: GIFExportOptions())
        _format = State(initialValue: (format == .exr && hdrRaster == nil) || ((format == .channelPack || format == .psd) && snapshot == nil)
                         || (format == .mov && snapshot?.movieLayers.isEmpty != false) ? .png : format)
        _width = State(initialValue: raster.image.width)
        _height = State(initialValue: raster.image.height)
    }

    /// What's written depends on these; a change makes a new preview.
    struct Settings: Equatable {
        var format: ExportFormat
        var options: JPEGOptions
        var gifOptions: GIFExportOptions
        var width: Int
        var height: Int
        var sixteenBit: Bool
        /// In this CMYK profile's inks, for print (JPEG, TIFF and PDF); nil for RGB.
        var cmyk: CMYKProfile?
        /// Channel Pack's sources; empty for the other formats.
        var channels: [ChannelPack.Source] = []
    }
    struct Encoded {
        let id = UUID()
        let settings: Settings
        let data: Data
        let preview: CGImage
        var durations: [TimeInterval] = []
    }
    private var settings: Settings {
        Settings(format: format, options: options, gifOptions: gifOptions, width: width, height: height, sixteenBit: sixteenBit && format == .png && deepRaster != nil,
                 cmyk: cmyk && takesCMYK ? profile : nil, channels: format == .channelPack ? channels : [])
    }
    /// The formats that can be written in a printer's inks.
    private var takesCMYK: Bool { format == .jpeg || format == .tiff || format == .pdf }
    /// CMYK for print: off each time, as most exports are for screens.
    @State private var cmyk = false
    /// The CMYK profile, as View › CMYK › Profile sets it.
    private var profile: CMYKProfile? { session.proofProfile ?? CMYK.chosen }
    /// A PNG at 16 bits a channel: off by default, it's about twice the size.
    @State private var sixteenBit = false
    @State private var result: Encoded?
    @State private var error: String?
    @State private var gifProgress: (completed: Int, total: Int)?
    @State private var gifPreviewImage: CGImage?
    @State private var gifPreviewIndex = 0
    @State private var isGIFPreviewPlaying = true
    @State private var movieQuality = MovieQuality.high
    /// About how many bytes the movie takes at High.
    @State private var movieSize: Int64 = 0
    @State private var movieJob: Task<Void, Never>?
    /// Nil until the movie has a place to go.
    @State private var movieProgress: Double?
    private var isReady: Bool { result?.settings == settings && error == nil }
    /// The preview's zoom, 1 being 100%; nil fits the whole image.
    @State private var zoom: Double?
    @Environment(\.displayScale) private var displayScale
    private var shownZoom: Double {
        zoom ?? JPEGPreview.fitZoom(width: width, height: height, in: JPEGPreview.frame, displayScale: displayScale)
    }

    var body: some View { sheet.roundedControls().panelSurface() }
    @ViewBuilder private var sheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Export As").font(.title2.bold()).modifier(PanelTitleColor())
                Spacer()
                if format == .gif, let result, result.durations.count > 1 {
                    Button {
                        if !isGIFPreviewPlaying, gifPreviewIndex == result.durations.count - 1, !gifOptions.loopsForever {
                            gifPreviewIndex = 0
                            gifPreviewImage = result.preview
                        }
                        isGIFPreviewPlaying.toggle()
                    } label: { Image(systemName: isGIFPreviewPlaying ? "pause.fill" : "play.fill").foregroundStyle(.white) }
                        .disabled(!isReady)
                        .help(isGIFPreviewPlaying ? "Pause the animation preview." : "Play the animation preview.")
                        .accessibilityLabel(isGIFPreviewPlaying ? "Pause animation preview" : "Play animation preview")
                }
                Button("Fit") { zoom = nil }.disabled(zoom == nil)
                    .help("Show the whole image (⌘0)")
                Button { zoomBy(1) } label: { Image(systemName: "plus.magnifyingglass") }
                    .disabled(JPEGPreview.step(from: shownZoom, in: 1) == nil)
                    .help("Zoom in (⌘+), now \(percent). At 100% each pixel of the export is one pixel of the screen")
                Button { zoomBy(-1) } label: { Image(systemName: "minus.magnifyingglass") }
                    .disabled(JPEGPreview.step(from: shownZoom, in: -1) == nil)
                    .help("Zoom out (⌘−), now \(percent)")
            }
            .padding(.bottom, -8)
            ZStack {
                Color(white: 0.12)
                if let result {
                    JPEGPreview(image: result.settings.format == .gif ? gifPreviewImage ?? result.preview : result.preview,
                                pixelWidth: result.settings.width, pixelHeight: result.settings.height, zoom: $zoom)
                }
                if !isReady && error == nil {
                    ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }.frame(width: JPEGPreview.frame.width, height: JPEGPreview.frame.height).clipped()
                .help("Enabled masks apply here, as on the canvas. Drag or scroll to move around; double-click switches between Fit and 100%.")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Format")
                    // The everyday formats side by side, JPEG first; the rest (PDF, and EXR with an HDR layer) in a menu beside them,
                    // which takes the chosen one's name.
                    HStack(spacing: 12) {
                        CompositorSegmentedPicker("Format", selection: $format,
                                                 options: [ExportFormat.jpeg, .png]) {
                            Text($0.rawValue)
                        }.fixedSize()
                        moreFormats
                    }
                }
                // A Photoshop file keeps every layer as it is, at the document's size.
                if format != .psd {
                GridRow {
                    Text("Size")
                    HStack(spacing: 6) {
                        sizeField(width, set: setWidth).help("Width in pixels; the height follows, keeping the proportions")
                        Text("×").foregroundStyle(.secondary)
                        sizeField(height, set: setHeight).help("Height in pixels; the width follows, keeping the proportions")
                        Text("px").foregroundStyle(.secondary)
                        Menu("\(scalePercent)%") {
                            ForEach([25, 50, 75, 100, 200], id: \.self) { percent in
                                Button("\(percent)%") { setScale(Double(percent) / 100) }
                            }
                        }
                        .fixedSize().help("Scale the export: the document stays as it is")
                    }
                }
                }
                if format == .psd, let notes = snapshot.flatMap({ PSDWriter.summary(PSDWriter.notes(for: $0)) }) {
                    GridRow {
                        Text("Changes")
                        Text(notes).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 420, alignment: .leading)
                    }
                }
                if format == .jpeg || format == .webp {
                    GridRow {
                        Text("Quality")
                        HStack {
                            AppSlider(value: $options.quality, in: 0...1, step: 0.01).frame(width: 300)
                            // WebP at 100% is lossless: every pixel kept, as in a PNG.
                            Text(format == .webp && options.quality >= 1 ? "Lossless" : "\(Int((options.quality * 100).rounded()))%")
                                .monospacedDigit().frame(width: format == .webp ? 60 : 45, alignment: .trailing)
                        }
                        .help(format == .webp ? "At 100%, WebP is lossless: every pixel is kept, as in a PNG." : "")
                    }
                }
                if format == .mov {
                    GridRow {
                        Text("Quality")
                        Picker("Quality", selection: $movieQuality) {
                            ForEach(MovieQuality.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        .help("Medium and Low make a smaller file at the same size in pixels")
                    }
                }
                if format == .png, deepRaster != nil {
                    GridRow {
                        Text("Depth")
                        Toggle("16 bits per channel", isOn: $sixteenBit)
                            .toggleStyle(.checkbox)
                            .help("Keep the 16-bit layers' full precision, in a file about twice the size")
                    }
                }
                if takesCMYK {
                    GridRow {
                        Text("Color")
                        HStack(spacing: 10) {
                            colorMenu
                            // CMYK goes through View › CMYK › Profile's profile, named under the settings; a printer's own
                            // can be loaded here too.
                            if cmyk {
                                Button("Load Profile…") { loadProfile() }
                                    .help("Use a CMYK ICC profile, such as the one your printer gave you")
                            }
                        }
                    }
                }
                if format == .channelPack {
                    ForEach(Array(ChannelPack.Channel.allCases.enumerated()), id: \.offset) { index, channel in
                        GridRow {
                            Text(channel.rawValue)
                            channelPicker(index, channel: channel)
                        }
                    }
                }
                if format == .pdf {
                    GridRow {
                        Text("Page")
                        Text(pageSize).foregroundStyle(.secondary)
                    }
                }
                if format == .gif {
                    GridRow {
                        Text("Loop")
                        CompositorSegmentedPicker("Loop", selection: $gifOptions.loopsForever,
                                                 options: [true, false]) {
                            $0 ? Text("Forever") : Text("Once")
                        }.fixedSize()
                            .disabled(!gifHasAnimation)
                    }
                    GridRow {
                        Text("Transparency")
                        Toggle("Keep transparent areas", isOn: $gifOptions.keepsTransparency)
                            .toggleStyle(.checkbox)
                            .help("GIF keeps fully transparent or opaque pixels; soft edges use a 50% threshold.")
                    }
                    GridRow {
                        Text("Frames")
                        Text(gifSummary).foregroundStyle(.secondary)
                    }
                }
                // JPEG has no transparency, and a PDF's page shows through it, so both fill it with a color.
                if format == .jpeg || format == .pdf || format == .mov || (format == .tiff && cmyk) || (format == .gif && !gifOptions.keepsTransparency) {
                    // The swatch has no text to line up by.
                    GridRow(alignment: .center) {
                        Text("Background")
                        DialogColorSwatch(title: "Export Background", color: format == .gif ? gifMatte : matte, session: session)
                            .help("Color that fills transparent areas")
                    }
                }
            }
            HStack(spacing: 12) {
                Text(format == .psd ? "Layers, folders and masks kept · sRGB"
                     : format == .channelPack ? "Each channel from a layer, read as grayscale · PNG"
                     : format == .gif ? "Up to 256 colors · sRGB" : format == .mov ? "Plays the longest movie layer, with its sound" : format == .exr ? "Brighter than white kept · Transparency kept"
                     : takesCMYK && cmyk ? "CMYK – \(profile?.name ?? "No profile")"
                     : format == .png || format == .tiff ? "Transparency kept · sRGB" : "sRGB")
                    .foregroundStyle(.secondary)
                Spacer()
                if let movieProgress {
                    ProgressView(value: movieProgress).frame(width: 140)
                } else if isReady, format == .mov {
                    if movieSize > 0 {
                        Text("About " + ByteCountFormatter.string(fromByteCount: Int64(Double(movieSize) * movieQuality.share), countStyle: .file))
                            .monospacedDigit().help("An estimate: plain footage takes less, busy footage can take more")
                    }
                } else if isReady, let result {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(result.data.count), countStyle: .file)).monospacedDigit()
                } else if error == nil {
                    Text(format == .gif ? gifProgress.map { "Encoding frame \(min($0.completed + 1, $0.total)) of \($0.total)…" } ?? "Updating…" : "Updating…")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Button("Cancel") {
                    if let movieJob { return movieJob.cancel() }
                    DialogColorSwatch.closePicker(session); finish(nil)
                }.configuredNativeShortcut(.escape)
                Button("Export…") {
                    DialogColorSwatch.closePicker(session)
                    if format == .jpeg || format == .webp { UserDefaults.standard.set(options.quality, forKey: Self.qualityKey) }
                    if format == .channelPack, let snapshot { Self.channelChoices[snapshot.manifest.documentID] = channels }
                    if format == .mov { return exportMovie() }
                    if let result { finish((result.data, result.settings.format)) }
                }
                    .configuredNativeShortcut(.return)
                    .disabled(!isReady || movieJob != nil)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).frame(maxWidth: JPEGPreview.frame.width, alignment: .leading) }
        }
        .padding(24)
        .onAppear {
            setScale(Double(width) / Double(raster.image.width))
            session.previewZoom = { command in
                switch command {
                case .zoomIn: zoomBy(1)
                case .zoomOut: zoomBy(-1)
                case .fit: zoom = nil
                case .actual: zoom = 1
                }
            }
        }
        .onDisappear { session.previewZoom = nil }
        .onChange(of: format) { setScale(Double(width) / Double(raster.image.width)) }
        .task(id: settings) {
            let requested = settings
            error = nil
            gifProgress = nil
            do {
                try await Task.sleep(for: .milliseconds(200))
                if requested.format == .gif, let snapshot {
                    let encoded = try await GIFExporter.shared.encode(snapshot, width: requested.width, height: requested.height,
                        options: requested.gifOptions) { completed, total in
                            await MainActor.run {
                                if settings == requested { gifProgress = (completed, total) }
                            }
                        }
                    try Task.checkCancellation()
                    gifPreviewIndex = 0
                    gifPreviewImage = encoded.preview
                    isGIFPreviewPlaying = true
                    result = Encoded(settings: requested, data: encoded.data, preview: encoded.preview, durations: encoded.durations)
                    return
                }
                if requested.format == .psd, let snapshot {
                    let written = try await ImageExporter.shared.psdData(snapshot)
                    try Task.checkCancellation()
                    result = Encoded(settings: requested, data: written.data, preview: written.preview)
                    return
                }
                if requested.format == .channelPack, let snapshot {
                    let packed = try await ImageExporter.shared.channelPack(snapshot, sources: requested.channels,
                                                                            width: requested.width, height: requested.height)
                    try Task.checkCancellation()
                    result = Encoded(settings: requested, data: packed.data, preview: packed.preview)
                    return
                }
                let source = requested.format == .exr ? hdrRaster ?? raster : requested.sixteenBit ? deepRaster ?? raster : raster
                let sized = try await ImageExporter.shared.resized(source, width: requested.width, height: requested.height)
                let data: Data, preview: CGImage
                switch requested.format {
                case .jpeg:
                    let encoded = try await ImageExporter.shared.jpeg(sized, options: requested.options, cmyk: requested.cmyk)
                    (data, preview) = (encoded.data, encoded.preview)
                case .webp: (data, preview) = try await ImageExporter.shared.webp(sized, quality: requested.options.quality)
                case .tiff:
                    let matte = CGColor(srgbRed: requested.options.red, green: requested.options.green, blue: requested.options.blue, alpha: 1)
                    (data, preview) = try await ImageExporter.shared.tiffData(sized, cmyk: requested.cmyk, matte: matte)
                case .png, .channelPack: (data, preview) = (try await ImageExporter.shared.pngData(sized), sized.image)
                // Shown as everything is, brighter than white as white.
                case .exr: (data, preview) = (try await ImageExporter.shared.exrData(sized), try DeepLayer.dithered(sized.image))
                // The frame the document is on; the movie is written once it has a place to go.
                case .mov:
                    let background = CGColor(srgbRed: requested.options.red, green: requested.options.green,
                                             blue: requested.options.blue, alpha: 1)
                    let size = try await MovieExporter.estimatedSize(snapshot ?? { throw ExportError.render }(), width: requested.width, height: requested.height)
                    try Task.checkCancellation()
                    movieSize = size
                    (data, preview) = (Data(), try await ImageExporter.shared.flattened(sized, over: background))
                case .pdf:
                    let background = CGColor(srgbRed: requested.options.red, green: requested.options.green,
                                             blue: requested.options.blue, alpha: 1)
                    data = try await ImageExporter.shared.pdfData(sized, background: background, cmyk: requested.cmyk)
                    if let cmyk = requested.cmyk {
                        preview = try CMYK.convert(sized.image, to: cmyk, over: background)
                    } else {
                        preview = try await ImageExporter.shared.flattened(sized, over: background)
                    }
                case .gif, .psd: return
                }
                try Task.checkCancellation()
                result = Encoded(settings: requested, data: data, preview: preview)
            } catch is CancellationError {
                // A newer setting superseded this preview.
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
        .task(id: GIFPreviewRequest(resultID: result?.id, isPlaying: isGIFPreviewPlaying, isReady: isReady)) {
            guard isReady, isGIFPreviewPlaying, let result, result.settings.format == .gif,
                  result.durations.count > 1 else { return }
            do {
                try await GIFPreviewPlayback.play(durations: result.durations, startingAt: gifPreviewIndex,
                                                   loops: result.settings.gifOptions.loopsForever) { index in
                    let image = try await GIFExporter.shared.preview(result.data, index: index)
                    try Task.checkCancellation()
                    gifPreviewIndex = index
                    gifPreviewImage = image
                }
                isGIFPreviewPlaying = false
            } catch is CancellationError {
                // A setting changed, playback paused, or the dialog closed.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func exportMovie() {
        guard let snapshot else { return }
        let requested = settings, quality = movieQuality
        error = nil
        movieJob = Task {
            defer { (movieJob, movieProgress) = (nil, nil) }
            guard let url = await movieFile() else { return }
            movieProgress = 0
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await MovieExporter.export(snapshot, width: requested.width, height: requested.height, quality: quality,
                    over: CGColor(srgbRed: requested.options.red, green: requested.options.green, blue: requested.options.blue, alpha: 1),
                    to: url) { done in await MainActor.run { if movieProgress != nil { movieProgress = done } } }
                finish(nil)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private struct GIFPreviewRequest: Equatable {
        let resultID: UUID?
        let isPlaying: Bool
        let isReady: Bool
    }
    private var gifSchedule: GIFExportSchedule? { snapshot.flatMap { try? GIFExportSchedule($0, options: gifOptions) } }
    private var gifHasAnimation: Bool {
        guard let snapshot else { return false }
        return snapshot.gifExportLayers.contains { (snapshot.animations[$0.id]?.frames.count ?? 0) > 1 }
    }
    private var gifSummary: String {
        guard !(snapshot?.gifExportLayers ?? []).isEmpty else { return "1 frame · Still canvas" }
        guard let schedule = gifSchedule else { return "—" }
        let count = "\(schedule.frames.count) \(schedule.frames.count == 1 ? "frame" : "frames")"
        let durations = schedule.durations
        return "\(count) · \(durations.reduce(0, +).formatted(.number.precision(.fractionLength(0...2)))) s"
    }

    /// RGB or CMYK: one small menu, as few need CMYK. The profile CMYK goes through is View › CMYK › Profile's, named in
    /// the line under the settings.
    private var colorMenu: some View {
        Menu(cmyk ? "CMYK" : "RGB") {
            Toggle("RGB", isOn: Binding(get: { !cmyk }, set: { if $0 { cmyk = false } }))
            Toggle("CMYK", isOn: Binding(get: { cmyk }, set: { if $0 { cmyk = true } }))
        }
        .menuStyle(.button).buttonStyle(.bordered).fixedSize()
        .help("CMYK writes a printer's inks through the profile in View › CMYK › Profile")
    }

    private func loadProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data, UTType(filenameExtension: "icm") ?? .data]
        panel.message = "Choose a CMYK ICC profile, such as the one your printer gave you"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { session.proofProfile = try CMYK.load(url) }
        catch { self.error = error.localizedDescription }
    }

    /// Animation formats, TIFF, PDF, and EXR with an HDR layer: a menu beside PNG and JPEG, blue with the chosen one's name while it's chosen,
    /// as the selected segment beside it would be.
    @ViewBuilder private var moreFormats: some View {
        let others = formats.filter { $0 != .png && $0 != .jpeg }
        let chosen = others.contains(format)
        let menu = Menu {
            Picker("More formats", selection: $format) {
                ForEach(others, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(chosen ? format.rawValue : "More")
        }
        .menuStyle(.button).fixedSize()
        .help("Other formats: WebP for the web, TIFF, PDF and GIF\(others.contains(.exr) ? ", EXR to keep light brighter than white" : ""), Channel Pack for game textures, and PSD to keep the layers for Photoshop")
        if chosen { menu.buttonStyle(.borderedProminent) } else { menu.buttonStyle(.bordered) }
    }

    /// A channel's source: one of the document's layers or groups, top first, or solid black or white.
    private func channelPicker(_ index: Int, channel: ChannelPack.Channel) -> some View {
        let layers = snapshot?.manifest.layers ?? []
        return Picker(channel.rawValue, selection: $channels[index]) {
            Text("Black").tag(ChannelPack.Source.black)
            Text("White").tag(ChannelPack.Source.white)
            Divider()
            ForEach(layers.reversed().filter { $0.adjustment == nil }, id: \.id) { layer in
                Text(layer.name).tag(ChannelPack.Source.layer(layer.id))
            }
        }
        .labelsHidden().frame(width: 260)
        .help("What fills the \(channel.rawValue.lowercased()) channel: a layer or group read as grayscale, or solid black or white")
    }

    private func sizeField(_ value: Int, set: @escaping (Int) -> Void) -> some View {
        TextField("", value: Binding(get: { value }, set: set), format: .number.grouping(.never))
            .frame(width: 64).multilineTextAlignment(.trailing)
            .arrowSteps(value: { Double(value) }, change: { set(max(1, Int($0.rounded()))) })
    }
    /// Both sides follow one, keeping the canvas's proportions, within the export limits.
    private func setWidth(_ value: Int) { setScale(Double(value) / Double(raster.image.width)) }
    private func setHeight(_ value: Int) { setScale(Double(value) / Double(raster.image.height)) }
    private func setScale(_ scale: Double) {
        let maximumSide = DocumentLimits.maxSide
        let largest = min(Double(maximumSide) / Double(max(raster.image.width, raster.image.height)),
                          (Double(DocumentLimits.maxSurfacePixels) / Double(raster.image.width * raster.image.height)).squareRoot())
        let clamped = min(largest, max(0.01, scale.isFinite ? scale : 1))
        width = max(1, Int((Double(raster.image.width) * clamped).rounded()))
        height = max(1, Int((Double(raster.image.height) * clamped).rounded()))
    }
    private var scalePercent: Int { Int((Double(width) / Double(raster.image.width) * 100).rounded()) }
    /// The PDF page: the export's pixels at the document's resolution.
    private var pageSize: String {
        let dpi = raster.resolution > 0 ? raster.resolution : 72
        let inches = { (pixels: Int) in (Double(pixels) / dpi).formatted(.number.precision(.fractionLength(0...2))) }
        return "\(inches(width)) × \(inches(height)) in at \(Int(dpi.rounded())) DPI"
    }
    private var percent: String { "\(Int((shownZoom * 100).rounded()))%" }
    private func zoomBy(_ direction: Int) {
        if let next = JPEGPreview.step(from: shownZoom, in: direction) { zoom = next }
    }
    private var matte: Binding<PaletteColor> {
        Binding(get: { PaletteColor(red: options.red, green: options.green, blue: options.blue) },
                set: { options.red = $0.red; options.green = $0.green; options.blue = $0.blue })
    }
    private var gifMatte: Binding<PaletteColor> {
        Binding(get: { PaletteColor(red: gifOptions.red, green: gifOptions.green, blue: gifOptions.blue) },
                set: { gifOptions.red = $0.red; gifOptions.green = $0.green; gifOptions.blue = $0.blue })
    }
}

/// The export, fitted or zoomed (1 is 100%: one image pixel per screen pixel, as the canvas counts it), where it
/// can be dragged or scrolled around. Double-click switches between Fit and 100%.
struct JPEGPreview: View {
    static let frame = CGSize(width: 560, height: 330)
    static let steps: [Double] = [0.25, 0.5, 1, 2, 4, 8]
    let image: CGImage
    /// The exported image's size, which the preview may have been decoded smaller than.
    let pixelWidth: Int
    let pixelHeight: Int
    @Binding var zoom: Double?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var position = ScrollPosition()
    @State private var offset = CGPoint.zero
    @State private var dragStart: CGPoint?

    /// The zoom at which the whole image fits `frame`.
    static func fitZoom(width: Int, height: Int, in frame: CGSize, displayScale: CGFloat) -> Double {
        let points = CGSize(width: CGFloat(width) / max(1, displayScale), height: CGFloat(height) / max(1, displayScale))
        return Double(min(frame.width / points.width, frame.height / points.height))
    }
    /// The next zoom step past `zoom` in `direction` (1 in, −1 out), or nil at the end.
    static func step(from zoom: Double, in direction: Int) -> Double? {
        direction > 0 ? steps.first { $0 > zoom * 1.001 } : steps.last { $0 < zoom * 0.999 }
    }

    var body: some View {
        GeometryReader { geometry in
            if let zoom {
                let size = shownSize(zoom)
                ScrollView([.horizontal, .vertical]) {
                    // Nearest-neighbor from 100% up, so each pixel of the JPEG and its artifacts shows as it is.
                    Image(decorative: image, scale: 1).resizable().interpolation(zoom >= 1 ? .none : .high)
                        .frame(width: size.width, height: size.height)
                        .background { checkerboard }
                        .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                }
                .scrollIndicators(.visible)
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGPoint.self, of: { $0.contentOffset }) { _, new in offset = new }
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        let start = dragStart ?? offset
                        dragStart = start
                        position.scrollTo(point: CGPoint(x: start.x - drag.translation.width, y: start.y - drag.translation.height))
                    }
                    .onEnded { _ in dragStart = nil })
                .onTapGesture(count: 2) { self.zoom = nil }
                .onAppear { keepCentered(from: nil, to: zoom, in: geometry.size) }
                .onChange(of: zoom) { old, new in keepCentered(from: old, to: new, in: geometry.size) }
                .pointerStyle(dragStart == nil ? .grabIdle : .grabActive)
            } else {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .background { checkerboard }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { self.zoom = 1 }
            }
        }
    }

    /// The canvas's checkerboard behind the image, 10-point squares of two grays, so a transparent PNG shows where its
    /// edges are and what's see-through. A small tile repeated, however far the preview is zoomed.
    private var checkerboard: Image {
        return colorScheme == .light ? Self.lightCheckerboard : Self.darkCheckerboard
    }
    private static let lightCheckerboard = grayCheckerboard(CompositorAppearance.lightCheckerboard)
    private static let darkCheckerboard = grayCheckerboard(CompositorAppearance.darkCheckerboard)

    private static func grayCheckerboard(_ tones: (base: CGFloat, alternate: CGFloat)) -> Image {
        checkerboardTile((NSColor(white: tones.base, alpha: 1), NSColor(white: tones.alternate, alpha: 1)))
    }

    private static func checkerboardTile(_ tones: (base: NSColor, alternate: NSColor)) -> Image {
        let tile = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            tones.base.setFill()
            NSRect(x: 0, y: 0, width: 20, height: 20).fill()
            tones.alternate.setFill()
            NSRect(x: 0, y: 10, width: 10, height: 10).fill()
            NSRect(x: 10, y: 0, width: 10, height: 10).fill()
            return true
        }
        return Image(nsImage: tile).resizable(resizingMode: .tile)
    }

    /// The image's size on screen at `zoom`, in points.
    private func shownSize(_ zoom: Double) -> CGSize {
        CGSize(width: CGFloat(pixelWidth) / max(1, displayScale) * zoom, height: CGFloat(pixelHeight) / max(1, displayScale) * zoom)
    }

    /// Zooming keeps the middle of the view on the same part of the image; coming from Fit, it starts at the center.
    private func keepCentered(from old: Double?, to new: Double?, in view: CGSize) {
        guard let new else { return }
        let size = shownSize(new)
        var middle = CGPoint(x: size.width / 2, y: size.height / 2)
        if let old {
            let before = shownSize(old)
            let fx = before.width > 0 ? (offset.x + min(view.width, before.width) / 2) / before.width : 0.5
            let fy = before.height > 0 ? (offset.y + min(view.height, before.height) / 2) / before.height : 0.5
            middle = CGPoint(x: fx * size.width, y: fy * size.height)
        }
        position.scrollTo(point: CGPoint(x: min(max(0, middle.x - view.width / 2), max(0, size.width - view.width)),
                                         y: min(max(0, middle.y - view.height / 2), max(0, size.height - view.height))))
    }
}
