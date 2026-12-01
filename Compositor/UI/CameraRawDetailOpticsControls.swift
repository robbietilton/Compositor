import AppKit
import SwiftUI

struct CameraRawDetailControls: View {
    @Bindable var session: EditorSession
    private var settings: FilterSettings { session.filterEdit?.settings ?? FilterSettings() }
    private var raw: CameraRawSettings { settings.cameraRaw }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sharpening").font(.subheadline)
            sharpenSlider("Amount", \.sharpenAmount, range: CameraRawDetailSettings.sharpenAmountRange, decimals: 0, reset: 0,
                          help: "Controls how strong the sharpening is.")
            sharpenSlider("Radius", \.sharpenRadius, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 10,
                          help: "How far from each edge the sharpening reaches, in pixels.")
            sharpenSlider("Detail", \.sharpenDetail, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 25,
                          help: "Emphasizes fine texture over broader edges.")
            sharpenSlider("Masking", \.sharpenMasking, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                          maskingPreview: true, help: "Limits sharpening to stronger edges. Hold Option to see the mask.")
            Text("Noise Reduction").font(.subheadline)
            slider("Luminance", \.noiseLuminance, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                   help: "Smooths grain and noise in brightness.")
            Group {
                slider("Luminance Detail", \.noiseLuminanceDetail, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 50,
                       help: "Preserves fine texture while luminance noise is reduced.")
                slider("Luminance Contrast", \.noiseLuminanceContrast, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                       help: "Keeps local contrast after luminance smoothing.")
            }
            .opacity(raw.detail.noiseLuminance > 0 ? 1 : 0.45)
            .disabled(raw.detail.noiseLuminance <= 0)
            slider("Color", \.noiseColor, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                   help: "Smooths colored speckles.")
            Group {
                slider("Color Detail", \.noiseColorDetail, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 50,
                       help: "Preserves colored edges while color noise is reduced.")
                slider("Color Smoothness", \.noiseColorSmoothness, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 50,
                       help: "Makes the color smoothing softer or tighter.")
            }
            .opacity(raw.detail.noiseColor > 0 ? 1 : 0.45)
            .disabled(raw.detail.noiseColor <= 0)
        }
    }

    private func sharpenSlider(_ title: String, _ key: WritableKeyPath<CameraRawDetailSettings, Double>, range: ClosedRange<Double>,
                               decimals: Int, reset: Double, maskingPreview: Bool = false, help: String) -> some View {
        let step = pow(10, Double(decimals))
        let value = raw.detail[keyPath: key]
        return HStack(spacing: 10) {
            Text(title).frame(minWidth: CameraRawControls.labelWidth, alignment: .leading).help(help)
                .scrubbable(sensitivity: 1 / step,
                            value: Binding(get: { raw.detail[keyPath: key] },
                                           set: { assignDetail(key, $0, maskingPreview: false) }), range: range)
            CameraRawSlider(value: value, range: range, track: .plain, help: help,
                            onChange: { rawValue in
                                let stepped = (rawValue * step).rounded() / step
                                assignDetail(key, stepped, maskingPreview: maskingPreview)
                            },
                            onReset: { assignDetail(key, reset, maskingPreview: false) })
            CameraRawNumberField(title: title, value: raw.detail[keyPath: key], range: range, decimals: decimals,
                                 help: help, inputs: session.filterEdit?.numericInputs) {
                assignDetail(key, $0, maskingPreview: false)
            }
        }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<CameraRawDetailSettings, Double>, range: ClosedRange<Double>,
                        decimals: Int, reset: Double, help: String) -> some View {
        sharpenSlider(title, key, range: range, decimals: decimals, reset: reset, help: help)
    }

    private func assignDetail(_ key: WritableKeyPath<CameraRawDetailSettings, Double>, _ newValue: Double, maskingPreview: Bool) {
        if maskingPreview {
            session.filterEdit?.cameraRawSharpenMask = NSEvent.modifierFlags.contains(.option)
        } else {
            session.filterEdit?.cameraRawSharpenMask = false
        }
        update { settings in settings.cameraRaw.detail[keyPath: key] = newValue }
    }

    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: session.filterEdit?.preview ?? true)
    }
}

struct CameraRawOpticsControls: View {
    @Bindable var session: EditorSession
    private var settings: FilterSettings { session.filterEdit?.settings ?? FilterSettings() }
    private var raw: CameraRawSettings { settings.cameraRaw }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Remove Chromatic Aberration", isOn: binding(\.removeChromaticAberration))
                .help("Pulls red and blue fringes apart toward the center to reduce color edging.")
            Toggle("Generic Lens Correction", isOn: binding(\.enableLensProfile))
                .help("Applies a generic distortion and vignetting correction. This is not a camera-specific lens profile.")
            if raw.optics.enableLensProfile {
                Text("Applies a generic distortion and vignetting correction. This is not a camera-specific lens profile.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                opticsSlider("Distortion", \.profileDistortion, range: CameraRawOpticsSettings.unitRange, reset: 100,
                             help: "How much of the generic distortion correction is applied.")
                opticsSlider("Vignetting", \.profileVignetting, range: CameraRawOpticsSettings.unitRange, reset: 100,
                             help: "How much of the generic vignetting correction is applied.")
            }
            Text("Manual").font(.subheadline)
            opticsSlider("Distortion", \.distortion, range: CameraRawOpticsSettings.toneRange, reset: 0,
                         help: "Straightens barrel or pincushion bending.")
            HStack(spacing: 10) {
                Text("Defringe").frame(minWidth: CameraRawControls.labelWidth, alignment: .leading)
                    .help("Click a purple or green fringe to set its hue range.")
                Button {
                    session.filterEdit?.samplesDefringe.toggle()
                    session.brushRevision += 1
                } label: {
                    Image(systemName: "eyedropper")
                }
                .buttonStyle(.borderless)
                .tint(session.filterEdit?.samplesDefringe == true ? Color.accentColor : Color.secondary)
                .help("Click a purple or green fringe to set its hue range.")
            }
            if session.filterEdit?.samplesDefringe == true {
                Text("Click the fringe on the layer. Click the eyedropper again to stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            opticsSlider("Purple Amount", \.purpleAmount, range: CameraRawOpticsSettings.unitRange, reset: 0,
                         help: "Weakens purple fringes inside the purple hue range.")
            hueRange("Purple Hue", low: \.purpleHueLow, high: \.purpleHueHigh,
                     help: "Hue range where purple defringe runs.")
            opticsSlider("Green Amount", \.greenAmount, range: CameraRawOpticsSettings.unitRange, reset: 0,
                         help: "Weakens green fringes inside the green hue range.")
            hueRange("Green Hue", low: \.greenHueLow, high: \.greenHueHigh,
                     help: "Hue range where green defringe runs.")
            opticsSlider("Vignetting", \.vignetteAmount, range: CameraRawOpticsSettings.toneRange, reset: 0,
                         help: "Brightens or darkens the corners to counter lens falloff.")
            opticsSlider("Midpoint", \.vignetteMidpoint, range: CameraRawOpticsSettings.unitRange, reset: 50,
                         help: "Moves the vignette correction inward or outward.")
            Text("Lens Blur").font(.subheadline)
                .padding(.top, 2)
            lensBlurControls
            Text("Lens Profile").font(.subheadline)
                .padding(.top, 2)
            CameraRawLensProfileControls(session: session)
        }
    }

    /// Optics › Lens Blur. New controls only; every control above keeps its place.
    private var lensBlurControls: some View {
        let blur = raw.optics.lensBlur
        let depthReady = DepthModel.isReady
        return VStack(alignment: .leading, spacing: 8) {
            lensBlurSlider("Amount", \.amount, range: CameraRawLensBlurSettings.unitRange, reset: 0,
                           help: "Blurs outside the focus region in the aperture's own shape. Zero leaves the picture alone.")
            Picker("Focus", selection: Binding(get: { blur.focusMode },
                                               set: { value in setFocusMode(value) })) {
                ForEach(CameraRawLensBlurFocusMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .help("Focus Region keeps a circle sharp around one point. Depth Focus sharpens one depth and blurs everything in front of or behind it, using the picture's own depth estimate.")
            .accessibilityIdentifier("lensBlurFocusModePicker")
            Picker("Aperture", selection: Binding(get: { blur.aperture },
                                                  set: { value in update { $0.cameraRaw.optics.lensBlur.aperture = value } })) {
                ForEach(BokehShape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .help("The shape out-of-focus lights open into: Round, Hexagon, an anamorphic Oval, or Cat's Eye toward the edges.")
            if blur.focusMode == .depthFocus {
                depthFocusControls(blur: blur, depthReady: depthReady)
            } else {
                Group {
                    lensBlurSlider("Focus Range", \.focusRange, range: CameraRawLensBlurSettings.unitRange, reset: 35,
                                   help: "How wide the sharp region is. 100 keeps the whole frame sharp.")
                    lensBlurSlider("Falloff", \.falloff, range: CameraRawLensBlurSettings.unitRange, reset: 40,
                                   help: "How gradually the sharp region gives way to the blur.")
                    lensBlurSlider("Highlights", \.highlights, range: CameraRawLensBlurSettings.unitRange, reset: 50,
                                   help: "Gathers more of each disc's light at its rim, as fast lenses draw it.")
                }
                .opacity(blur.amount > 0 ? 1 : 0.45)
                .disabled(blur.amount <= 0)
                HStack(spacing: 10) {
                    Button {
                        session.filterEdit?.movesCameraRawLensBlurFocus.toggle()
                        session.brushRevision += 1
                    } label: {
                        Label("Move Focus", systemImage: "scope")
                    }
                    .buttonStyle(.borderless)
                    .tint(session.filterEdit?.movesCameraRawLensBlurFocus == true ? Color.accentColor : Color.secondary)
                    .help("Click or drag on the preview to move the sharp region.")
                    .accessibilityLabel("Move Focus Region")
                    Spacer(minLength: 0)
                }
                .opacity(blur.amount > 0 ? 1 : 0.45)
                .disabled(blur.amount <= 0)
            }
            Text(CameraRawLensBlur.drawsApertures
                 ? "Out-of-focus light is drawn as the aperture's own discs."
                 : "This Mac has no Metal device, so a Gaussian blur stands in for the aperture's discs.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Lens Blur › Depth Focus: the focal depth, its band, and whether an estimate is available.
    @ViewBuilder private func depthFocusControls(blur: CameraRawLensBlurSettings, depthReady: Bool) -> some View {
        Group {
            lensBlurSlider("Focal Depth", \.depthFocalDistance, range: CameraRawLensBlurSettings.unitRange, reset: 50,
                           help: "Which depth stays sharp, from the frame's farthest (0) to its nearest (100). A relative estimate, not a distance in meters.")
            lensBlurSlider("Depth Range", \.depthRange, range: CameraRawLensBlurSettings.unitRange, reset: 25,
                           help: "How much depth either side of the focal distance stays sharp.")
            lensBlurSlider("Falloff", \.falloff, range: CameraRawLensBlurSettings.unitRange, reset: 40,
                           help: "How gradually the sharp band gives way to the blur.")
            lensBlurSlider("Highlights", \.highlights, range: CameraRawLensBlurSettings.unitRange, reset: 50,
                           help: "Gathers more of each disc's light at its rim, as fast lenses draw it.")
        }
        .opacity(blur.amount > 0 && depthReady ? 1 : 0.45)
        .disabled(blur.amount <= 0 || !depthReady)
        HStack(spacing: 10) {
            Button {
                session.selectCameraRawLensBlurDepthFocus()
            } label: {
                Label("Set Focus", systemImage: "scope")
            }
            .buttonStyle(.borderless)
            .tint(session.filterEdit?.picksCameraRawLensBlurDepth == true ? Color.accentColor : Color.secondary)
            .help("Click on the preview to put the sharp band at that point's depth.")
            .accessibilityLabel("Set Depth Focus")
            .disabled(!depthReady)
            Toggle("Show Depth", isOn: Binding(
                get: { session.filterEdit?.visualizesLensBlurDepth == true },
                set: { shown in
                    session.filterEdit?.visualizesLensBlurDepth = shown
                    if let edit = session.filterEdit { session.updateFilter(edit.settings, preview: edit.preview) }
                }))
            .toggleStyle(.button)
            .help("Shows the depth estimate Depth Focus reads, from far (dark) to near (light). Preview only.")
            .accessibilityIdentifier("lensBlurShowDepth")
            Spacer(minLength: 0)
        }
        .opacity(blur.amount > 0 ? 1 : 0.45)
        .disabled(blur.amount <= 0)
        depthStatus(depthReady: depthReady)
    }

    /// Depth Focus's model status: never a silent claim that a radial blur is depth-aware.
    @ViewBuilder private func depthStatus(depthReady: Bool) -> some View {
        if depthReady {
            Text("Depth Focus reads this picture's own depth estimate. It is relative: 0 is farthest and 100 nearest, "
                 + "not a measured distance.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if session.preparingDepth {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Preparing the depth model…").font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Depth Focus needs the depth model, which is not installed. Preparing it downloads about 3 MB "
                     + "once, then it is kept on this Mac. Until then the picture keeps its own pixels.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Prepare Depth Model") {
                    Task { await session.prepareCameraRawLensBlurDepth() }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .accessibilityIdentifier("lensBlurPrepareDepthModel")
                .help("Downloads and installs the depth model now. Nothing is downloaded until you press this.")
            }
        }
    }

    private func setFocusMode(_ mode: CameraRawLensBlurFocusMode) {
        update { settings in
            settings.cameraRaw.optics.lensBlur.focusMode = mode
        }
        // Depth Focus needs one estimate, and a render made without it would look like a radial blur that does nothing.
        if mode == .depthFocus, DepthModel.isReady {
            Task { await session.prepareCameraRawLensBlurDepth() }
        }
    }

    private func lensBlurSlider(_ title: String, _ key: WritableKeyPath<CameraRawLensBlurSettings, Double>,
                                range: ClosedRange<Double>, reset: Double, help: String) -> some View {
        let value = raw.optics.lensBlur[keyPath: key]
        return HStack(spacing: 10) {
            Text(title).frame(minWidth: CameraRawControls.labelWidth, alignment: .leading).help(help)
            CameraRawSlider(value: value, range: range, track: .plain, help: help,
                            onChange: { rawValue in
                                update { $0.cameraRaw.optics.lensBlur[keyPath: key] = rawValue.rounded() }
                            },
                            onReset: { update { $0.cameraRaw.optics.lensBlur[keyPath: key] = reset } })
            CameraRawNumberField(title: title, value: raw.optics.lensBlur[keyPath: key], range: range, decimals: 0,
                                 help: help, inputs: session.filterEdit?.numericInputs) { newValue in
                update { $0.cameraRaw.optics.lensBlur[keyPath: key] = newValue }
            }
        }
    }

    private func binding(_ key: WritableKeyPath<CameraRawOpticsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { raw.optics[keyPath: key] }, set: { newValue in update { $0.cameraRaw.optics[keyPath: key] = newValue } })
    }

    private func opticsSlider(_ title: String, _ key: WritableKeyPath<CameraRawOpticsSettings, Double>, range: ClosedRange<Double>,
                              reset: Double, help: String) -> some View {
        let value = raw.optics[keyPath: key]
        return HStack(spacing: 10) {
            Text(title).frame(minWidth: CameraRawControls.labelWidth, alignment: .leading).help(help)
                .scrubbable(sensitivity: 1,
                            value: Binding(get: { raw.optics[keyPath: key] },
                                           set: { newValue in update { $0.cameraRaw.optics[keyPath: key] = newValue } }), range: range)
            CameraRawSlider(value: value, range: range, track: .plain, help: help,
                            onChange: { rawValue in
                                let stepped = range.lowerBound < 0 ? rawValue : rawValue.rounded()
                                update { $0.cameraRaw.optics[keyPath: key] = stepped }
                            },
                            onReset: { update { $0.cameraRaw.optics[keyPath: key] = reset } })
            CameraRawNumberField(title: title, value: raw.optics[keyPath: key], range: range, decimals: 0,
                                 help: help, inputs: session.filterEdit?.numericInputs) { newValue in
                update { $0.cameraRaw.optics[keyPath: key] = newValue }
            }
        }
    }

    private func hueRange(_ title: String, low: WritableKeyPath<CameraRawOpticsSettings, Double>,
                          high: WritableKeyPath<CameraRawOpticsSettings, Double>, help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).help(help)
            HStack(spacing: 8) {
                Text("Low").font(.caption2).help("Start of the hue range, in degrees.")
                CameraRawSlider(value: raw.optics[keyPath: low], range: CameraRawOpticsSettings.hueRange, track: .plain,
                                help: "Start of the hue range, in degrees.",
                                onChange: { value in update { $0.cameraRaw.optics[keyPath: low] = value.rounded() } },
                                onReset: { update { $0.cameraRaw.optics[keyPath: low] = title.contains("Purple") ? 270 : 60 } })
                Text("High").font(.caption2).help("End of the hue range, in degrees.")
                CameraRawSlider(value: raw.optics[keyPath: high], range: CameraRawOpticsSettings.hueRange, track: .plain,
                                help: "End of the hue range, in degrees.",
                                onChange: { value in update { $0.cameraRaw.optics[keyPath: high] = value.rounded() } },
                                onReset: { update { $0.cameraRaw.optics[keyPath: high] = title.contains("Purple") ? 310 : 120 } })
            }
        }
        .padding(.leading, CameraRawControls.labelWidth + 10)
    }

    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: session.filterEdit?.preview ?? true)
    }
}
