import AppKit
import SwiftUI

/// The open filter's panel: its settings, Preview, and Cancel / OK.
struct FilterSheet: View {
    @Bindable var session: EditorSession
    private var edit: FilterEdit? { session.filterEdit }
    private var settings: FilterSettings { edit?.settings ?? FilterSettings() }
    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: edit?.preview ?? true)
    }

    @State private var showsExclusions = false
    private var isCameraRaw: Bool { edit?.kind == .cameraRaw }
    /// The widest slider title in the panel, so every slider starts and ends in the same place.
    @State private var labelWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch edit?.kind ?? .gaussianBlur {
            case .curves:
                CurvesControls(settings: Binding(get: { settings.curves }, set: { new in update { $0.curves = new } }))
            case .exposure:
                control("Exposure", \.exposure.exposure, range: ExposureSettings.exposureRange, unit: "", decimals: 2, logarithmic: false)
                control("Offset", \.exposure.offset, range: ExposureSettings.offsetRange, unit: "", decimals: 4, logarithmic: false)
                control("Gamma", \.exposure.gamma, range: ExposureSettings.gammaRange, unit: "", decimals: 2, logarithmic: true)
            case .gradientMap:
                GradientMapControls(settings: Binding(get: { settings.gradientMap }, set: { new in update { $0.gradientMap = new } }),
                                    pick: { session.openGradientMapColorPicker(highlights: $0) })
            case .blackWhite:
                // Each slider says how bright that family of colors becomes, as Photoshop's do.
                control("Reds", \.blackWhite.reds, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(0))
                control("Yellows", \.blackWhite.yellows, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(60))
                control("Greens", \.blackWhite.greens, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(120))
                control("Cyans", \.blackWhite.cyans, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(180))
                control("Blues", \.blackWhite.blues, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(240))
                control("Magentas", \.blackWhite.magentas, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(300))
                Toggle("Tint", isOn: flag(\.blackWhite.tint))
                    .help("Color the result while keeping its tones, for a sepia or a cyanotype")
                if settings.blackWhite.tint {
                    control("Hue", \.blackWhite.tintHue, range: 0...360, unit: "°", decimals: 0, logarithmic: false, track: .plain)
                    control("Saturation", \.blackWhite.tintSaturation, range: 0...100, unit: "%", decimals: 0, logarithmic: false,
                            track: .saturation(settings.blackWhite.tintHue))
                }
            case .cameraRaw:
                CameraRawControls(session: session)
                    .frame(maxHeight: .infinity, alignment: .top)
            case .colorBalance:
                Text("Shadows").font(.headline)
                control("Cyan / Red", \.colorBalance.shadowCyanRed, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.cyanRedTrack)
                control("Magenta / Green", \.colorBalance.shadowMagentaGreen, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.magentaGreenTrack)
                control("Yellow / Blue", \.colorBalance.shadowYellowBlue, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.yellowBlueTrack)
                Text("Midtones").font(.headline)
                control("Cyan / Red", \.colorBalance.midCyanRed, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.cyanRedTrack)
                control("Magenta / Green", \.colorBalance.midMagentaGreen, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.magentaGreenTrack)
                control("Yellow / Blue", \.colorBalance.midYellowBlue, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.yellowBlueTrack)
                Text("Highlights").font(.headline)
                control("Cyan / Red", \.colorBalance.highlightCyanRed, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.cyanRedTrack)
                control("Magenta / Green", \.colorBalance.highlightMagentaGreen, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.magentaGreenTrack)
                control("Yellow / Blue", \.colorBalance.highlightYellowBlue, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.yellowBlueTrack)
                Toggle("Preserve Luminosity", isOn: flag(\.colorBalance.preserveLuminosity))
                    .help("Put each pixel's brightness back afterwards, so only the color moves")
            case .grain:
                control("Amount", \.grain.amount, range: GrainSettings.amountRange, unit: "", decimals: 0, logarithmic: false)
                control("Size", \.grain.size, range: GrainSettings.sizeRange, unit: "px", decimals: 1, logarithmic: true)
                control("Roughness", \.grain.roughness, range: GrainSettings.roughnessRange, unit: "", decimals: 0, logarithmic: false)
            case .removeBackground:
                Text("Hide the background behind a layer mask, keeping the foreground subjects. The pixels stay, so the background can be painted back at any time.")
                    .fixedSize(horizontal: false, vertical: true)
                CompositorSegmentedPicker("Quality", selection: Binding(get: { settings.backgroundQuality },
                                                     set: { new in update { $0.backgroundQuality = new } }),
                                         options: BackgroundQuality.allCases) {
                    Text($0.rawValue)
                }
                .help("Basic is quick; Advanced refines the mask against the layer's own detail, for hair and fur")
                if settings.backgroundQuality == .advanced {
                    control("Refine", \.refineEdges, range: 0...40, unit: "px", decimals: 0, logarithmic: false)
                        .help("Pull the mask onto the image's own edges, which recovers hair and fur")
                    control("Contrast", \.matteContrast, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                        .help("Clear the haze that leaves background showing through thin areas")
                    control("Shift Edge", \.shiftEdge, range: -10...10, unit: "px", decimals: 0, logarithmic: false)
                        .help("Shrink the mask to drop the rim of background color around the subject, or grow it")
                }
            case .contentAwareFill:
                Text("Fill the selection using surrounding pixels from this layer.")
                    .fixedSize(horizontal: false, vertical: true)
                if let edit {
                    HStack {
                        Button("Exclude Areas…") { showsExclusions = true }
                            .popover(isPresented: $showsExclusions) {
                                FillExclusions(image: edit.previewSource, boxes: Binding(
                                    get: { settings.fillExclusions },
                                    set: { boxes in update { $0.fillExclusions = boxes } }))
                                    .frame(width: 440).padding(16)
                            }
                        if !settings.fillExclusions.isEmpty {
                            Button("Clear Exclusions") { update { $0.fillExclusions = [] } }
                        }
                    }
                }
            case .gaussianBlur:
                control("Radius", \.radius, range: 0.1...250, unit: "px", decimals: 1, logarithmic: true)
                Toggle("Preserve Transparency", isOn: flag(\.preserveTransparency))
                    .help("Blur only the colors, keeping the layer's outline and transparency as they are")
            case .progressiveBlur:
                Text("Click and drag two points on canvas")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Text("Shape")
                    CompositorSegmentedPicker("Shape", selection: flag(\.progressiveRadial),
                                             options: [false, true]) {
                        $0 ? Text("Radial") : Text("Linear")
                    }.fixedSize()
                    .help("Linear blurs along the line; Radial keeps the start sharp and blurs outwards")
                }
                control("From", \.progressiveFrom, range: 0...250, unit: "px", decimals: 1, logarithmic: false)
                    .help("The blur where the line starts")
                control("To", \.progressiveTo, range: 0...250, unit: "px", decimals: 1, logarithmic: false)
                    .help("The blur where the line ends, and past it")
                Toggle("Invert", isOn: flag(\.progressiveInverted))
                    .help("Swap From and To: blur the start and sharpen toward the end")
            case .rgbSplit:
                HStack(spacing: 10) {
                    Text("Shape")
                    CompositorSegmentedPicker("Shape", selection: flag(\.rgbSplitRadial),
                                             options: [false, true]) {
                        $0 ? Text("Radial") : Text("Linear")
                    }.fixedSize()
                    .help("Linear splits along one direction; Radial splits outwards from a center, sharp there")
                }
                if settings.rgbSplitRadial {
                    Text("Click or drag on the canvas to move the center")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                control("Distance", \.rgbSplitDistance, range: 0...200, unit: "px", decimals: 0, logarithmic: false)
                    .help("How far the colors spread apart, red one way and blue the other")
                control("Blur", \.rgbSplitBlur, range: 0...400, unit: "px", decimals: 0, logarithmic: false)
                    .help("Smear the split into streaks along its direction")
                if !settings.rgbSplitRadial {
                    control("Angle", \.rgbSplitAngle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
                        .help("Which way the colors spread")
                }
            case .lensEffects:
                lensEffectsControls
            case .rimLight:
                rimLightControls
            case .volumetricLight:
                volumetricLightControls
            case .motionBlur:
                control("Angle", \.angle, range: -90...90, unit: "°", decimals: 0, logarithmic: false)
                control("Distance", \.distance, range: 1...2000, unit: "px", decimals: 0, logarithmic: true)
            case .addNoise:
                control("Amount", \.amount, range: 0.1...400, unit: "%", decimals: 1, logarithmic: true)
                HStack(spacing: 10) {
                    Text("Distribution")
                    CompositorSegmentedPicker("Distribution", selection: flag(\.gaussian),
                                             options: [false, true]) {
                        $0 ? Text("Gaussian") : Text("Uniform")
                    }
                }
                Toggle("Monochromatic", isOn: flag(\.monochromatic))
            case .dither:
                ditherControls
            case .retroPrint:
                retroPrintControls
            case .scanlines:
                scanlinesControls
            case .pixelate:
                control("Cell Size", \.pixelSize, range: Pixelate.sizeRange, unit: "px", decimals: 0, logarithmic: true)
            case .vignette:
                HStack(spacing: 10) {
                    Text("Color").frame(width: labelWidth, alignment: .leading)
                    Spacer()
                    Button { session.openVignetteColorPicker() } label: {
                        ColorSwatch(color: Color(.sRGB, red: settings.vignetteColor.red,
                                                 green: settings.vignetteColor.green, blue: settings.vignetteColor.blue))
                    }
                    .buttonStyle(.plain)
                    .help("Choose the vignette color")
                }
                control("Amount", \.vignetteAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Blend the chosen color into the edges while keeping the center unchanged")
                control("Midpoint", \.vignetteMidpoint, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Roundness", \.vignetteRoundness, range: -100...100, unit: "", decimals: 0, logarithmic: false)
                control("Feather", \.vignetteFeather, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Highlights", \.vignetteHighlights, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Protect bright areas near the edge")
            case .sharpen:
                control("Amount", \.sharpenAmount, range: 0...300, unit: "%", decimals: 0, logarithmic: false)
                    .help("How strongly edges and fine detail are brought out")
                control("Radius", \.sharpenRadius, range: 0.1...20, unit: "px", decimals: 1, logarithmic: true)
                    .help("How fine the detail it sharpens: small for crisp texture, larger for a punchier look")
            case .reduceNoise:
                control("Strength", \.reduceNoiseLuminance, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much grain is smoothed from the picture's brightness")
                control("Preserve Details", \.reduceNoiseDetail, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much fine texture and edges are kept while the grain is smoothed")
                control("Color Noise", \.reduceNoiseColor, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much colored speckle is smoothed into the colors around it")
            case .bloomGlow:
                control("Amount", \.bloomAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Radius", \.bloomRadius, range: 1...150, unit: "px", decimals: 0, logarithmic: true)
                control("Threshold", \.bloomThreshold, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Raise the threshold to make only the brightest areas cast a glow")
            case .tonalContrast:
                control("Amount", \.tonalAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Shadows", \.tonalShadows, range: -100...100, unit: "%", decimals: 0, logarithmic: false)
                control("Midtones", \.tonalMidtones, range: -100...100, unit: "%", decimals: 0, logarithmic: false)
                control("Highlights", \.tonalHighlights, range: -100...100, unit: "%", decimals: 0, logarithmic: false)
                control("Radius", \.tonalRadius, range: 1...100, unit: "px", decimals: 0, logarithmic: true)
            case .lensCorrection:
                control("Remove Distortion", \.distortion, range: -100...100, unit: "", decimals: 0, logarithmic: false)
                Text("Positive straightens lines that bow outward (barrel); negative, lines that bow inward (pincushion).")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            // Not for an adjustment layer: its eye in the layers panel shows the picture without it.
            if session.adjustmentOriginal == nil {
                Toggle("Preview", isOn: Binding(get: { edit?.preview ?? true },
                                                set: { session.updateFilter(settings, preview: $0) }))
            }
            if let error = edit?.previewError {
                Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if session.adjustmentOriginal == nil && session.selection != nil {
                Text("Limited to the selection").font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Cancel") { session.cancelFilter() }.configuredNativeShortcut(.escape)
                // The utility beside the effect: the layer's own channels, unshifted, as layers for Export As › Channel Pack.
                // Not on an RGB Split adjustment layer, which has no pixels of its own to split.
                if edit?.kind == .rgbSplit, session.adjustmentOriginal == nil {
                    Button("Split to Layers") {
                        session.cancelFilter()
                        session.splitChannels()
                    }
                    .help("Split the layer's original channels into four grayscale layers, Red, Green, Blue and Alpha, for Export As › Channel Pack. Color under fully transparent pixels can't be recovered")
                }
                Spacer()
                // While the preview is being worked out (Remove Background's mask, Content-Aware Fill) OK waits, so
                // the panel says what it is waiting for rather than showing a disabled button and nothing else.
                // Only the slow filters say so: a quick preview (Dither, a blur) toggling this at every slider step would
                // make the panel flicker as it grows and shrinks.
                if edit?.committing == true || (edit?.preparing == true && edit?.kind.isAutomatic == true) {
                    ProgressView().controlSize(.small)
                    Text(edit?.committing == true ? "Applying…" : "Working…")
                        .font(.callout).foregroundStyle(.secondary)
                } else if edit?.kind == .volumetricLight, session.preparingDepth {
                    // The first time only: the depth model is downloading (about 2.6 MB).
                    ProgressView().controlSize(.small)
                    Text("Getting depth…").font(.callout).foregroundStyle(.secondary)
                } else if let edit, edit.preparing, edit.kind == .rimLight && !RimLighting.hasSubject(for: edit.hdrPreviewSource ?? edit.previewSource)
                            || edit.kind == .volumetricLight && !VolumetricLighting.hasLooked(for: edit.hdrPreviewSource ?? edit.previewSource) {
                    // Only the first preview, which finds the subject: relighting it afterwards is quick.
                    ProgressView().controlSize(.small)
                    Text("Finding the subject…").font(.callout).foregroundStyle(.secondary)
                }
                if edit?.kind == .volumetricLight {
                    Button("Extract Depth") { Task { await session.extractDepth() } }
                        .help("Close the filter and add the depth the haze goes by as a new layer: white is near, black is far")
                        .disabled(volumetricWaiting)
                }
                Button("OK") { Task { await session.commitFilter() } }
                    .configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
                    .disabled(edit?.kind.isAutomatic == true && (edit?.preparing == true || edit?.previewError != nil) || volumetricWaiting)
            }
        }
        .onPreferenceChange(LabelWidthKey.self) { labelWidth = max(60, $0) }
        .padding(24)
        // Volumetric Light's a little wider: Extract Depth shares the row with Cancel and OK.
        .frame(width: isCameraRaw ? FloatingPanelController.dockedWidth : edit?.kind == .volumetricLight ? 440 : 380)
        .frame(maxHeight: isCameraRaw ? .infinity : nil, alignment: .top)
        .fixedSize(horizontal: false, vertical: !isCameraRaw)

        .disabled(edit?.committing == true)
        // Filter colors preview live while the app's color picker is open.
        .onChange(of: session.colorPicker?.color) { _, _ in
            session.previewGradientMapColor()
            session.previewVignetteColor()
            session.previewRimLightColor()
            session.previewVolumetricLightColor()
            session.previewDitherColor()
        }
    }

    @ViewBuilder private var ditherControls: some View {
        let dither = settings.dither
        Picker("Style", selection: Binding(get: { dither.style }, set: { new in update { $0.dither.style = new } })) {
            ForEach(DitherStyle.groups.indices, id: \.self) { group in
                if group > 0 { Divider() }
                ForEach(DitherStyle.groups[group], id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        if dither.style.usesPixelSize {
        control("Pixel Size", \.dither.pixelSize, range: DitherSettings.pixelSizeRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Make each dithered pixel this many pixels across, for a chunky old-screen look")
        }
        if dither.style == .ascii {
            control("Text Size", \.dither.textSize, range: DitherSettings.textSizeRange, unit: "px", decimals: 0, logarithmic: false)
                .help("The height of each line of characters")
        }
        if dither.style.isHalftone {
            control("Cell Size", \.dither.cellSize, range: DitherSettings.cellSizeRange, unit: "px", decimals: 0, logarithmic: false)
        }
        if dither.style.isHalftone {
            control("Angle", \.dither.angle, range: -90...90, unit: "°", decimals: 0, logarithmic: false)
        }
        if dither.style == .ascii {
            HStack(spacing: 10) {
                Text("Characters")
                TextField("Characters", text: Binding(get: { dither.characters }, set: { new in update { $0.dither.characters = new } }))
                    .textFieldStyle(.roundedBorder).font(.body.monospaced())
            }
            .help("The characters to draw with, in any order: each spot gets the one whose ink best matches its tone")
        }
        if dither.style.hasTones {
            control("Tones", \.dither.levels, range: DitherSettings.levelsRange, unit: "", decimals: 0, logarithmic: false)
                .help("Tones per channel: 2 is pure black and white")
        }
        if dither.style.diffuses {
            control("Diffusion", \.dither.diffusion, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How much of each pixel's error spreads to its neighbors. Less gives flatter areas")
        }
        control("Density", \.dither.density, range: -100...100, unit: "", decimals: 0, logarithmic: false)
            .help("More ink (darker) or less before dithering")
        control("Contrast", \.dither.contrast, range: -100...100, unit: "", decimals: 0, logarithmic: false)
        // A menu, like Style: the three choices as segments are wider than the panel, which then flips between
        // squeezing the row and wrapping it, resizing itself at every slider step.
        Picker("Colors", selection: Binding(get: { dither.colors }, set: { new in update { $0.dither.colors = new } })) {
            ForEach(DitherColors.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .fixedSize()
        if dither.colors == .twoColors {
            HStack(spacing: 8) {
                Text("Dark")
                swatch(dither.dark, help: "Choose the dark color") { session.openDitherColorPicker(light: false) }
                Text("Light").padding(.leading, 10)
                swatch(dither.light, help: "Choose the light color") { session.openDitherColorPicker(light: true) }
                Spacer()
            }
        }
        if dither.pixelSize > 1, dither.style.usesPixelSize {
            Picker("Pixel Shape", selection: Binding(get: { dither.pixelShape }, set: { new in update { $0.dither.pixelShape = new } })) {
                ForEach(DitherPixelShape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            .help("Draw each chunky pixel as a solid square, or as a round dot like a dot-matrix screen")
        }
        if dither.style.drawsMarks {
            Toggle("Light on Dark", isOn: flag(\.dither.lightOnDark))
                .help("Draw the marks for the light tones on the dark color, like a glowing screen")
        }
    }

    @ViewBuilder private var retroPrintControls: some View {
        control("Dot Size", \.retroPrint.dotSize, range: RetroPrintSettings.dotRange, unit: "px", decimals: 1, logarithmic: true)
            .help("Spacing of the diagonal halftone dots in layer pixels")
        control("Ink", \.retroPrint.ink, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Strength of the halftone, deep shadows and warm paper highlights")
        control("Grain", \.retroPrint.grain, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Fine colored grain, strongest in the midtones")
        control("Color Separation", \.retroPrint.separation, range: RetroPrintSettings.separationRange, unit: "px", decimals: 1, logarithmic: false)
            .help("Offset the printing plates to give dots and edges colored fringes")
        control("Distress", \.retroPrint.distress, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Add flecks and fine scratches where the ink has worn away")
        control("Glow", \.retroPrint.glow, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Spread light from bright areas beneath the printed texture")
    }

    @ViewBuilder private var scanlinesControls: some View {
        let lines = settings.scanlines
        control("Line Spacing", \.scanlines.lineSpacing, range: ScanlinesSettings.lineSpacingRange, unit: "px", decimals: 0, logarithmic: false)
            .help("How far apart the screen's lines are")
        control("Thickness", \.scanlines.thickness, range: 5...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much of the gap a bright line fills; dimmer parts draw it thinner")
        control("Glow", \.scanlines.glow, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Light blooming around the lines, like a CRT's phosphors")
        control("Dots", \.scanlines.dots, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Break the lines into beads where the picture is darker than this, blending into solid lines where it's brighter")
        control("Displace", \.scanlines.displace, range: ScanlinesSettings.displaceRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Lift the lines where the picture is bright, or lower them when negative, so they swell into its shapes")
        control("Smoothness", \.scanlines.smoothness, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far the brightness is smoothed before it displaces the lines, from sharp ridges to rounded hills")
        control("Threshold", \.scanlines.threshold, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Draw no line where the picture is darker than this, leaving the screen dark")
        control("Wobble", \.scanlines.wobble, range: ScanlinesSettings.wobbleRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Make the lines waver sideways down the screen, like a CRT losing sync")
        control("Color Split", \.scanlines.split, range: ScanlinesSettings.splitRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Move the red and blue apart, for colored fringes on the lines")
        control("Density", \.scanlines.density, range: -100...100, unit: "", decimals: 0, logarithmic: false)
            .help("Darker or lighter before the lines are drawn")
        control("Contrast", \.scanlines.contrast, range: -100...100, unit: "", decimals: 0, logarithmic: false)
        control("Black Level", \.scanlines.blackLevel, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How bright the lines are where the picture is black, so they show even over black")
        Picker("Colors", selection: Binding(get: { lines.colors }, set: { new in update { $0.scanlines.colors = new } })) {
            ForEach(DitherColors.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .fixedSize()
        if lines.colors == .twoColors {
            HStack(spacing: 8) {
                Text("Dark")
                swatch(lines.dark, help: "Choose the screen's color") { session.openDitherColorPicker(light: false) }
                Text("Light").padding(.leading, 10)
                swatch(lines.light, help: "Choose the lines' color") { session.openDitherColorPicker(light: true) }
                Spacer()
            }
        }
    }

    private func swatch(_ color: AdjustmentColor, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ColorSwatch(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Lens Effects: which effect, then its own settings.
    /// Rim Light: Glow, then each light's color, angle, strength, width and choke, with room for up to three.
    /// Volumetric Light's first preview, while it fetches the depth model or finds the subject: Extract Depth and OK
    /// wait for it (the spinner says what for), and Cancel stays.
    private var volumetricWaiting: Bool {
        guard let edit, edit.kind == .volumetricLight else { return false }
        return session.preparingDepth || edit.preparing && !VolumetricLighting.hasLooked(for: edit.hdrPreviewSource ?? edit.previewSource)
    }

    @ViewBuilder private var volumetricLightControls: some View {
        let color = settings.volumetric.color
        HStack(spacing: 8) {
            Text("Click or drag on the canvas to move the light")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { session.openVolumetricLightColorPicker() } label: {
                ColorSwatch(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
            }
            .buttonStyle(.plain)
            .help("Choose the light's color")
        }
        control("Haze", \.volumetric.haze, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How thick the air is: haze lit by the light, thinner in front of the subject")
        control("Distance", \.volumetric.distance, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far into the scene the haze begins: low reaches up to the camera, high leaves all but the farthest parts clear")
        control("Depth Contrast", \.volumetric.depthContrast, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Spread out depths bunched together, such as a distant city, so the haze builds through them in steps; 0 keeps the depth as the model sees it")
        control("Size", \.volumetric.size, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How big the light is")
        control("Intensity", \.volumetric.intensity, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How bright the beams are")
        control("Length", \.volumetric.length, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far from the light the beams reach")
        control("Shafts", \.volumetric.shafts, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much the beams break up into separate shafts")
        Toggle("Keep Subject Clear", isOn: flag(\.volumetric.keepsSubjectClear))
            .help("Keep the subject clear of the haze; off, it's hazed by its own distance, so a figure far off is misted")
    }

    @ViewBuilder private var rimLightControls: some View {
        let rim = settings.rimLight
        control("Glow", \.rimLight.glow, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Let the lights glow in the air around the subject, blending them into the background")
        ForEach(Array(rim.lights.enumerated()), id: \.element.id) { index, light in
            Divider()
            HStack(spacing: 8) {
                Text("Light \(index + 1)").font(.headline)
                Spacer()
                let color = light.color
                Button { session.openRimLightColorPicker(index: index) } label: {
                    ColorSwatch(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
                }
                .buttonStyle(.plain)
                .help("Choose this light's color")
                if rim.lights.count > 1 {
                    Button {
                        // A color still being picked belongs to the lights as they were numbered.
                        if case .rimLight = session.colorPicker?.target { session.closeColorPicker(commit: true) }
                        update { $0.rimLight.lights.removeAll { $0.id == light.id } }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this light")
                }
            }
            control("Angle", \.rimLight[light: light.id].angle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
                .help("Where the light comes from, behind the subject: 0° from the right, 90° from above")
            control("Strength", \.rimLight[light: light.id].strength, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Width", \.rimLight[light: light.id].width, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the light wraps around the subject's edges")
            control("Choke", \.rimLight[light: light.id].choke, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How the light ends on the inside: low feathers it off softly from the edge, high holds it bright and ends it crisply")
        }
        if rim.lights.count < RimLightSettings.maximumLights {
            Button("Add Light") {
                if case .rimLight = session.colorPicker?.target { session.closeColorPicker(commit: true) }
                update { $0.rimLight.lights.append($0.rimLight.nextLight) }
            }
            .help("Light the subject from another side as well")
        }
    }

    @ViewBuilder private var lensEffectsControls: some View {
        HStack(spacing: 10) {
            Text("Effect")
            Picker("Effect", selection: Binding(get: { settings.lens.effect }, set: { new in update { $0.lens.effect = new } })) {
                ForEach(LensEffect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        switch settings.lens.effect {
        case .anamorphicFlare:
            control("Amount", \.lens.flareAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Length", \.lens.flareLength, range: 1...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the streaks reach across the picture")
            control("Threshold", \.lens.threshold, range: 50...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How bright a light has to be to flare; near 100, only the biggest, brightest spots")
            control("Blue", \.lens.flareBlue, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the lens's coatings turn each streak blue along its length; none keeps the light's own color")
        case .starburst:
            control("Amount", \.lens.starAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Length", \.lens.starLength, range: 2...40, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the spikes reach")
            control("Threshold", \.lens.threshold, range: 50...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How bright a light has to be to sparkle; near 100, only the biggest, brightest spots")
            control("Angle", \.lens.starAngle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
            HStack(spacing: 10) {
                Text("Points")
                CompositorSegmentedPicker("Points", selection: Binding(get: { settings.lens.starPoints }, set: { new in update { $0.lens.starPoints = new } }),
                                         options: LensEffectSettings.starPointChoices) {
                    Text("\($0)")
                }.fixedSize()
                .help("How many spikes each light has, as the lens's aperture blades make them")
            }
        case .mist:
            control("Strength", \.lens.mistStrength, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How much light scatters: a soft halo around bright areas, and gently lifted shadows")
            control("Size", \.lens.mistSize, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the light spreads")
        case .prism:
            control("Amount", \.lens.prismAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Copies", \.lens.prismCopies, range: 1...8, unit: "", decimals: 0, logarithmic: false)
                .help("How many times the picture echoes, each fainter")
            control("Offset", \.lens.prismOffset, range: 0...50, unit: "%", decimals: 0, logarithmic: false)
                .help("How far apart the copies are")
            control("Angle", \.lens.prismAngle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
                .help("Which way the copies step")
            control("Blur", \.lens.prismBlur, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("Soften the copies, more the farther they're pushed")
            control("Fringe", \.lens.prismFringe, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("Split each copy's red and blue apart, as glass does; 0 keeps the copies crisp")
            HStack(spacing: 10) {
                Text("Direction")
                CompositorSegmentedPicker("Direction", selection: Binding(get: { settings.lens.prismBothWays }, set: { new in update { $0.lens.prismBothWays = new } }),
                                         options: [false, true]) {
                    $0 ? Text("Both Ways") : Text("One Way")
                }.fixedSize()
                .help("Copies to one side of the picture, or out to both")
            }
        case .bokeh:
            control("Size", \.lens.bokehRadius, range: LensEffectSettings.bokehSizes, unit: "%", decimals: 1, logarithmic: false)
                .help("How far out of focus: the size of each disc")
            control("Brightness", \.lens.bokehBrightness, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How brightly lights open into discs")
            control("Ring", \.lens.bokehRing, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("Light gathered at each disc's rim, as some lenses draw it")
            HStack(spacing: 10) {
                Text("Shape")
                Picker("Shape", selection: Binding(get: { settings.lens.bokehShape }, set: { new in update { $0.lens.bokehShape = new } })) {
                    ForEach(BokehShape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                .help("The aperture's shape: round wide open, a hexagon of blades, an anamorphic oval, or a cat's eye toward the edges")
            }
        }
    }

    private func flag(_ key: WritableKeyPath<FilterSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } })
    }

    /// The setting put back to its filter's default, as a double-click on a colored slider does.
    static func resetting(_ key: WritableKeyPath<FilterSettings, Double>, in settings: FilterSettings) -> FilterSettings {
        var value = settings
        value[keyPath: key] = FilterSettings()[keyPath: key]
        return value
    }

    static let cyanRedTrack = CameraRawSliderTrack.opposing(NSColor(srgbRed: 0.10, green: 0.72, blue: 0.80, alpha: 1),
                                                            NSColor(srgbRed: 0.86, green: 0.18, blue: 0.20, alpha: 1))
    static let magentaGreenTrack = CameraRawSliderTrack.opposing(NSColor(srgbRed: 0.80, green: 0.22, blue: 0.70, alpha: 1),
                                                                 NSColor(srgbRed: 0.24, green: 0.70, blue: 0.30, alpha: 1))
    static let yellowBlueTrack = CameraRawSliderTrack.opposing(NSColor(srgbRed: 0.95, green: 0.82, blue: 0.18, alpha: 1),
                                                               NSColor(srgbRed: 0.22, green: 0.40, blue: 0.92, alpha: 1))

    /// A slider plus an exact field. Logarithmic sliders give the small values used most most of the travel.
    /// A colored track draws the slider as Camera Raw's, where a double-click on the title or knob resets it.
    private func control(_ title: String, _ key: WritableKeyPath<FilterSettings, Double>, range: ClosedRange<Double>,
                         unit: String, decimals: Int, logarithmic: Bool, track: CameraRawSliderTrack? = nil) -> some View {
        let step = pow(10, Double(decimals))
        let reset = { update { $0 = Self.resetting(key, in: $0) } }
        return HStack(spacing: 10) {
            Text(title).fixedSize()
                .background(GeometryReader { Color.clear.preference(key: LabelWidthKey.self, value: $0.size.width) })
                .frame(width: labelWidth, alignment: .leading)
                .onTapGesture(count: 2) { if track != nil { reset() } }
                .scrubbable(sensitivity: 1 / step,
                            value: Binding(get: { settings[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } }),
                            range: range)
            if let track {
                CameraRawSlider(value: settings[keyPath: key], range: range, track: track,
                                help: "\(title). Double-click to reset.",
                                onChange: { value in update { $0[keyPath: key] = (value * step).rounded() / step } },
                                onReset: reset)
            } else {
                AppSlider(value: Binding(get: { logarithmic ? log(settings[keyPath: key]) : settings[keyPath: key] },
                                      set: { value in update { $0[keyPath: key] = ((logarithmic ? exp(value) : value) * step).rounded() / step } }),
                       in: logarithmic ? log(range.lowerBound)...log(range.upperBound) : range)
            }
            TextField(title, value: Binding(get: { settings[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } }),
                      format: .number.precision(.fractionLength(0...decimals)))
                .frame(width: 56).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                // Up and Down step it by 1, or less where the range is narrow.
                .arrowSteps(ArrowStep.step(in: range), value: { settings[keyPath: key] }, change: { stepped in
                    update { $0[keyPath: key] = min(range.upperBound, max(range.lowerBound, (stepped * step).rounded() / step)) }
                })
                .unitSuffix(unit)
        }
    }
}

/// Gradient Map's two colors, the gradient they make, and Reverse. The colors are swatches like the
/// tool rail's, and open the app's own color picker.
struct GradientMapControls: View {
    @Binding var settings: GradientMapSettings
    /// Opens the color picker on an end: false for Shadows, true for Highlights.
    let pick: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let ends = settings.ends
            LinearGradient(colors: [color(ends.dark), color(ends.light)], startPoint: .leading, endPoint: .trailing)
                .frame(height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.black.opacity(0.35)) }
                .accessibilityHidden(true)
            HStack(spacing: 20) {
                swatch("Shadows", settings.shadows) { pick(false) }
                swatch("Highlights", settings.highlights) { pick(true) }
                Spacer()
            }
            Toggle("Reverse", isOn: $settings.reversed)
        }
    }

    private func color(_ value: AdjustmentColor) -> Color { Color(.sRGB, red: value.red, green: value.green, blue: value.blue) }

    private func swatch(_ title: String, _ value: AdjustmentColor, action: @escaping () -> Void) -> some View {
        return HStack(spacing: 8) {
            Button(action: action) {
                ColorSwatch(color: color(value))
            }
            .buttonStyle(.plain)
            .help("Choose the \(title.lowercased()) color")
            .accessibilityLabel("\(title) color")
            Text(title)
        }
    }
}

private struct LabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Work in the layer's pixel space even if it is rotated on the canvas.
private struct FillExclusions: View {
    let image: CGImage
    @Binding var boxes: [CGRect]
    @GestureState private var draft: CGRect?

    private func box(_ drag: DragGesture.Value, in size: CGSize) -> CGRect {
        let start = drag.startLocation, end = drag.location
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        return rect.standardized.intersection(CGRect(origin: .zero, size: size))
            .applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drag over anything the fill should avoid copying.").font(.callout)
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .background(.black.opacity(0.2))
                .overlay {
                    GeometryReader { proxy in
                        let size = proxy.size
                        Canvas { context, size in
                            for box in boxes + (draft.map { [$0] } ?? []) {
                                let path = Path(box.applying(CGAffineTransform(scaleX: size.width, y: size.height)))
                                context.fill(path, with: .color(.red.opacity(0.4)))
                                context.stroke(path, with: .color(.white), lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 2)
                            .updating($draft) { drag, state, _ in state = box(drag, in: size) }
                            .onEnded { drag in
                                let area = box(drag, in: size)
                                if !area.isEmpty { boxes.append(area) }
                            })
                    }
                }
                .frame(maxHeight: 300)
            HStack {
                Button("Undo Last") { boxes.removeLast() }
                Button("Clear All") { boxes = [] }
            }
            .disabled(boxes.isEmpty)
        }
        .padding(.top, 6)
    }
}
