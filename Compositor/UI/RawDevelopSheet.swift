import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A RAW file holds more range than a layer can, so the choice of what to keep is made here rather
/// than assumed. The preview develops at screen size while the sliders move; the import then
/// develops the full frame once.
struct RawDevelopSheet: View {
    let session: EditorSession
    let url: URL
    @State private var settings: RawDevelopSettings
    @State private var preview: CGImage?
    @State private var working = true
    @State private var revision = 0
    @State private var solvingBalance = false
    @State private var profileIssue: String?
    /// Why the chosen decoder cannot be used here, or nil. Shown rather than silently developing with another one.
    @State private var decoderIssue: String?
    /// The decoders this file genuinely offers; RAW 9 appears only when the read-back proved it.
    @State private var availableDecoders: [RawDecoderChoice] = [.systemDefault]

    init(session: EditorSession, url: URL, settings: RawDevelopSettings) {
        self.session = session
        self.url = url
        _settings = State(initialValue: settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Develop “\(url.lastPathComponent)”")
                .font(.title2.bold())
                .modifier(PanelTitleColor())
                .lineLimit(1)
                .frame(width: 560, alignment: .leading)
                .help(url.lastPathComponent)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35))
                if let preview {
                    Image(decorative: preview, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if session.rawImporting {
                    // Import pressed: the full frame takes a second or more to develop.
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.regular)
                        Text("Importing…").foregroundStyle(.secondary)
                    }
                    .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                } else if working { ProgressView().controlSize(.small) }
            }
            .frame(width: 560, height: 340)

            Group {
                slider("Exposure", value: $settings.exposure, range: -3...3, unit: " EV", precision: 2)
                decoderRow
                whiteBalanceModeRow
                slider("Temperature", value: $settings.temperature, range: 2000...50000, unit: " K", precision: 0)
                slider("Tint", value: $settings.tint, range: -150...150, unit: "", precision: 0)
                slider("Boost", value: $settings.boost, range: 0...1, unit: "", precision: 2)
                colorProfileRow
                rawDetailsRow
                slider("Noise Reduction", value: $settings.noiseReduction, range: 0...1, unit: "", precision: 2)
                    .disabled(!settings.supportsNoiseReduction)
                    .help(settings.supportsNoiseReduction ? "Smooths grain, at the cost of fine detail"
                                                          : "Not available for this camera")
                colorNoiseRow
                HStack(spacing: 20) {
                    Toggle("Lens Correction", isOn: $settings.lensCorrection)
                        .disabled(!settings.supportsLensCorrection)
                        .help(settings.supportsLensCorrection ? "Removes the lens's distortion and vignetting"
                                                              : "This file has no lens profile")
                    Toggle("Highlight Recovery", isOn: $settings.highlightRecovery)
                        .disabled(!settings.supportsHighlightRecovery)
                        .help(settings.supportsHighlightRecovery ? "Brings back detail in bright areas the camera partly clipped"
                                                                 : "Not available for this camera")
                }
                .padding(.leading, 120)

                HStack {
                    Button("Reset") { settings.reset() }.disabled(settings.isAsShot)
                    Spacer()
                    Button("Cancel") { session.finishRawDevelop(nil) }.keyboardShortcut(.cancelAction)
                    // Imports, then opens the Camera Raw Filter on the new layer, as Photoshop opens a RAW in Camera Raw.
                    Button("Camera Raw…") { session.finishRawDevelop(settings, openingCameraRaw: true) }
                        .help("Import, then open the Camera Raw Filter")
                    Button("Import") { session.finishRawDevelop(settings) }.keyboardShortcut(.defaultAction)
                }
                .roundedControls()
            }
            .disabled(session.rawImporting)
        }
        .padding(24).fixedSize()
        .panelSurface()
        .toggleStyle(.checkbox)
        .interactiveDismissDisabled(session.rawImporting)
        .task(id: revision) { await refreshPreview() }
        .onChange(of: settings) { _, _ in revision += 1 }
        .task { availableDecoders = RawImporter.availableDecoders(at: url) }
    }

    /// Develops a screen-sized copy. `task(id:)` cancels the previous one, so dragging a slider
    /// doesn't queue up a frame per pixel moved. A decoder that the file does not offer is reported rather than
    /// silently developed with a different one (M12.5).
    private func refreshPreview() async {
        if revision > 0 { try? await Task.sleep(for: .milliseconds(60)) }
        guard !Task.isCancelled else { return }
        working = true
        defer { working = false }
        let current = settings
        let file = url
        let image: CGImage?
        do {
            image = try await RawImporter.Queue.shared.develop(file, settings: current, limit: 800)
        } catch {
            decoderIssue = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        guard !Task.isCancelled else { return }
        decoderIssue = nil
        if let image { preview = image }
    }

    /// Raw Details at import: the decoder's own reconstruction, at the amounts it already applies. A toggle rather
    /// than offsets here, because the import sheet's job is to bring the frame in; the amounts are set when the frame
    /// is refined, in the RAW Develop editor on the layer.
    private var rawDetailsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Raw Details").frame(width: 110, alignment: .leading)
                Toggle("Decoder detail reconstruction", isOn: Binding(get: { settings.rawDetail.enabled },
                                                                     set: { settings.rawDetail.enabled = $0 }))
                    .disabled(!settings.supportsRawDetail)
                    .help(settings.supportsRawDetail
                          ? "Asks the RAW decoder for its own detail reconstruction, on the sensor data before it becomes "
                            + "pixels. Off leaves the camera's own decode exactly as it was."
                          : "This file's decoder does not offer detail reconstruction.")
                    .accessibilityIdentifier("rawImportRawDetails")
                Spacer(minLength: 0)
            }
            // Under RAW 9 two of the four amounts are gone while sharpness and contrast remain, so the group stays
            // usable and says which of its controls the selected decoder cannot apply (M12.5).
            if settings.supportsRawDetail, !settings.unavailableRawDetailControls.isEmpty {
                Text("\(settings.decoder.label) does not offer "
                     + settings.unavailableRawDetailControls.map(\.rawValue).joined(separator: ", ")
                     + " here. Those amounts are kept and return with System Default.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 120)
            }
        }
    }

    /// As Shot / Auto / Custom. Auto solves the frame's neutral through the decoder's own sensor model, so the
    /// solved Kelvin is absolute for this camera rather than a shifted version of whatever it started at.
    private var whiteBalanceModeRow: some View {
        HStack(spacing: 10) {
            Text("White Balance").frame(width: 110, alignment: .leading)
            Picker("White Balance", selection: Binding(get: { settings.whiteBalanceMode },
                                                      set: setWhiteBalanceMode)) {
                ForEach(RawWhiteBalanceMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 150)
            .help("As Shot is the camera's own reading. Auto solves the frame's neutral. Custom follows the Kelvin and Tint sliders.")
            .accessibilityIdentifier("rawImportWhiteBalanceMode")
            if solvingBalance {
                ProgressView().controlSize(.mini)
            } else {
                Text(String(format: "As Shot %.0f K", settings.asShotTemperatureAbsolute))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    /// The photographic profile at import: the decoder's own rendering, a linear decode, or an ICC profile.
    private var colorProfileRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Profile").frame(width: 110, alignment: .leading)
                Picker("Profile", selection: Binding(get: { settings.colorProfile.kind }, set: setProfileKind)) {
                    ForEach(RawColorProfileKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 150)
                .help("Camera Default is the decoder's own rendering for this camera. Linear removes its tone curve. ICC Profile interprets the developed pixels through a profile you choose.")
                .accessibilityIdentifier("rawImportColorProfileKind")
                Button("Choose ICC…") { chooseICCProfile() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Reads an ICC profile from disk and keeps it inside this project.")
                Spacer(minLength: 0)
            }
            if settings.colorProfile.kind == .icc {
                slider("Strength", value: Binding(get: { Float(settings.colorProfile.strength) },
                                                  set: { settings.colorProfile.strength = Double($0) }),
                       range: 0...100, unit: "%", precision: 0)
            }
            if let profileIssue {
                Text(profileIssue).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func setWhiteBalanceMode(_ mode: RawWhiteBalanceMode) {
        settings.whiteBalanceMode = mode
        switch mode {
        case .asShot:
            settings.temperature = settings.asShotTemperatureAbsolute
            settings.tint = settings.asShotTintAbsolute
        case .custom:
            break
        case .auto:
            solvingBalance = true
            let file = url
            let start = (temperature: settings.temperature, tint: settings.tint)
            Task {
                let solved = await Task.detached(priority: .userInitiated) {
                    RawImporter.solveWhiteBalance(file, startingAt: start)
                }.value
                if let solved {
                    settings.whiteBalanceMode = .custom
                    settings.temperature = solved.temperature
                    settings.tint = solved.tint
                }
                solvingBalance = false
            }
        }
    }

    private func setProfileKind(_ kind: RawColorProfileKind) {
        settings.colorProfile.kind = kind
        if kind != .icc { settings.colorProfile.iccData = nil }
        // An ICC profile without bytes would decode as Camera Default, so say so rather than look applied.
        profileIssue = kind == .icc && settings.colorProfile.iccData == nil
            ? "Choose an ICC profile. A DCP is refused: it needs Adobe's own profile data." : nil
    }

    private func chooseICCProfile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.message = "Choose an ICC profile. A DCP profile is refused: it needs Adobe's own profile data."
        let icc = UTType(filenameExtension: "icc"), icm = UTType(filenameExtension: "icm"), dcp = UTType(filenameExtension: "dcp")
        panel.allowedContentTypes = [icc, icm, dcp].compactMap { $0 }
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        do {
            settings.colorProfile = try RawColorProfile.read(url: chosen).profile
            profileIssue = nil
        } catch {
            profileIssue = error.localizedDescription
        }
    }

    /// Which decoder develops this file. A per-file choice, not a preference: it is stored in the project with the
    /// development settings, so a frame reopens with the decoder it was developed with. RAW 9 is offered only where
    /// this file genuinely decoded with it, established by asking the filter which version it ended up on rather
    /// than by what the API's camera list reports (M12.5).
    private var decoderRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Decoder").frame(width: 110, alignment: .leading)
                Picker("Decoder", selection: Binding(get: { settings.decoder }, set: setDecoder)) {
                    ForEach(availableDecoders, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 150)
                .help("System Default is the decoder every earlier version used. Apple RAW 9 is offered only where "
                      + "this file develops with it, and demosaics the sensor data differently.")
                .accessibilityIdentifier("rawImportDecoder")
                if settings.decoder == .appleRAW9, !settings.effectiveDecoderVersion.isEmpty {
                    Text("version \(settings.effectiveDecoderVersion)")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("rawImportDecoderEffective")
                }
                Spacer(minLength: 0)
            }
            if !availableDecoders.contains(.appleRAW9) {
                Text("Apple RAW 9 is not offered for this file: this file's decoder has no RAW 9 version to develop with.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 120)
            } else if settings.decoder == .appleRAW9, let note = decoderLimitations {
                Text(note).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 120)
            }
            if let decoderIssue {
                Text(decoderIssue).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 120)
                    .accessibilityIdentifier("rawImportDecoderIssue")
            }
        }
    }

    /// What RAW 9 does not offer on this file, named rather than only disabled, so the missing sliders have a reason.
    private var decoderLimitations: String? {
        var lost: [String] = []
        if !settings.supportsColorNoiseReduction { lost.append("Color Noise Reduction") }
        lost.append(contentsOf: settings.unavailableRawDetailControls.map(\.rawValue))
        guard !lost.isEmpty else { return nil }
        return "RAW 9 does not offer \(lost.joined(separator: ", ")) on this file. Amounts already set are kept and "
            + "return when you switch back to System Default."
    }

    /// Switches decoder, re-reading this version's capabilities rather than carrying the previous decoder's flags
    /// across. A version the file did not honour is refused with the reason, so the picker never shows RAW 9 over
    /// another decoder's pixels.
    private func setDecoder(_ choice: RawDecoderChoice) {
        guard choice != settings.decoder else { return }
        guard let capabilities = RawImporter.capabilities(at: url, decoder: choice) else {
            if case let .notOffered(message) = RawImporter.availability(of: choice, at: url) { decoderIssue = message }
            else { decoderIssue = "\(choice.label) could not be applied to this file." }
            return
        }
        decoderIssue = nil
        var next = settings
        next.decoder = choice
        RawImporter.applyCapabilities(capabilities, to: &next)
        settings = next
    }

    /// The decoder's chroma reduction, at the sensor stage. Under RAW 9 this file's decoder does not offer it, and
    /// saying so is more useful than a slider that would silently do nothing (M12.5).
    private var colorNoiseRow: some View {
        slider("Color Noise", value: $settings.colorNoiseReduction, range: 0...1, unit: "", precision: 2)
            .disabled(!settings.supportsColorNoiseReduction)
            .help(settings.supportsColorNoiseReduction
                  ? "Removes color mottle at the sensor stage, where it is separate from luminance detail."
                  : RawDecoderCopy.unavailable("Color Noise Reduction"))
            .accessibilityIdentifier("rawImportColorNoise")
    }

    private func slider(_ title: String, value: Binding<Float>, range: ClosedRange<Float>,
                        unit: String, precision: Int) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 110, alignment: .leading)
            AppSlider(value: value, in: range).frame(width: 300)
            Text(String(format: "%.\(precision)f%@", value.wrappedValue, unit))
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
    }
}

extension View {
    func rawDevelopSheet(_ session: EditorSession) -> some View {
        sheet(isPresented: Binding(
            get: { session.showsRawDevelop },
            set: { if !$0 { session.finishRawDevelop(nil) } }
        )) {
            if let develop = session.rawDevelop {
                RawDevelopSheet(session: session, url: develop.url, settings: develop.settings)
            }
        }
    }
}
