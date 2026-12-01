import AppKit
import CoreImage
import Observation

/// Filters from the Filter menu. Each runs on the active image layer, inside the selection if
/// there is one, with a live preview and one undo step on OK.
nonisolated enum FilterKind: String, CaseIterable, Sendable {
    case gaussianBlur = "Gaussian Blur"
    case motionBlur = "Motion Blur"
    case progressiveBlur = "Progressive Blur"
    case sharpen = "Sharpen"
    case reduceNoise = "Reduce Noise"
    case addNoise = "Add Noise"
    case vignette = "Vignette"
    case bloomGlow = "Bloom / Glow"
    case dither = "Dither"
    case scanlines = "Scanlines"
    case rgbSplit = "RGB Split"
    case lensEffects = "Lens Effects"
    case tonalContrast = "Tonal Contrast"
    case volumetricLight = "Volumetric Light"
    case rimLight = "Rim Light"
    case lensCorrection = "Lens Correction"
    case cameraRaw = "Camera Raw Filter"
    case removeBackground = "Remove Background"
    case contentAwareFill = "Content-Aware Fill"
    case curves = "Curves"
    case exposure = "Exposure"
    case gradientMap = "Gradient Map"
    case grain = "Grain"
    case blackWhite = "Black & White"
    case colorBalance = "Color Balance"
    var isAutomatic: Bool { self == .contentAwareFill || self == .removeBackground }
    /// The Filter menu's own filters, which Last Filter can run again; not Content-Aware Fill or the Image menu's.
    var repeatsAsLastFilter: Bool { self != .contentAwareFill && !isImageAdjustment }
    /// Filters made wholly in Core Image, which works at 16 bits as readily as at 8: a 16-bit layer runs them once, on its
    /// 16-bit pixels, rather than three times through `DeepLayer.run`.
    var runsAtSixteenBits: Bool {
        self == .gaussianBlur || self == .motionBlur || self == .progressiveBlur || self == .bloomGlow || self == .lensEffects
            || self == .sharpen || self == .rimLight || self == .volumetricLight
    }
    /// Filters whose output channels each depend on all three input channels (Camera Raw's color, and the ones that work
    /// from brightness), which a 16-bit layer runs the slower, channel-by-channel way (`DeepLayer.run`).
    var mixesChannels: Bool { self == .cameraRaw || self == .tonalContrast || self == .scanlines || self == .reduceNoise }
    /// For the color adjustments whose channels mix, their color lookup, to apply to a 16-bit layer
    /// (`LayerAdjustment.sixteenBitLookup`); nil for the rest.
    func sixteenBitLookup(_ settings: FilterSettings) -> (cube: Data, dimension: Int)? {
        var adjustment: LayerAdjustment
        switch self {
        case .blackWhite: adjustment = LayerAdjustment(kind: .blackWhite); adjustment.blackWhite = settings.blackWhite
        case .colorBalance: adjustment = LayerAdjustment(kind: .colorBalance); adjustment.colorBalance = settings.colorBalance
        case .gradientMap: adjustment = LayerAdjustment(kind: .gradientMap); adjustment.gradientMap = settings.gradientMap
        default: return nil
        }
        return adjustment.sixteenBitLookup
    }
    /// Color adjustments: in the Image menu (and editable as adjustment layers), not under Filter.
    var isImageAdjustment: Bool {
        self == .curves || self == .exposure || self == .gradientMap || self == .grain
            || self == .blackWhite || self == .colorBalance
    }
}

/// Remove Background's two ways of working: Apple's own subject mask on its own, or that mask refined against the
/// layer's detail, which recovers hair and fur but takes longer.
nonisolated enum BackgroundQuality: String, CaseIterable, Sendable {
    case basic = "Basic"
    case advanced = "Advanced"
}

/// Every filter's settings; each filter reads only its own.
nonisolated struct FilterSettings: Equatable, Sendable {
    /// Gaussian Blur radius in layer pixels (the blur's standard deviation), 0.1–250.
    var radius: Double = 5
    /// Gaussian Blur keeps every pixel's transparency: only the colors blur, from the layer's own pixels, so its
    /// outline stays where it is instead of softening and spreading.
    var preserveTransparency = false
    /// Motion Blur direction in degrees, counterclockwise from horizontal as in Photoshop, −90–90.
    var angle: Double = 0
    /// Motion Blur streak length in layer pixels, 1–2000.
    var distance: Double = 10
    /// Progressive Blur: the blur at the start of its line and at its end, in layer pixels (a Gaussian blur's radius),
    /// 0–250, changing evenly between them.
    var progressiveFrom: Double = 0
    var progressiveTo: Double = 20
    /// Where it runs, in document coordinates, set by dragging on the canvas: `progressiveFrom` at `progressiveStart`,
    /// `progressiveTo` at `progressiveEnd` and past it. Nil until the filter places it on the layer.
    var progressiveStart: CGPoint?
    var progressiveEnd: CGPoint?
    /// Radial: from the start outwards to the circle through the end, rather than along the line.
    var progressiveRadial = false
    /// From and To the other way round.
    var progressiveInverted = false
    /// Add Noise strength as Photoshop's percentage, 0.1–400.
    var amount: Double = 10
    /// Add Noise distribution: Gaussian (more speckled) instead of Uniform.
    var gaussian = false
    /// Add Noise changes brightness only, the same amount on every channel.
    var monochromatic = false
    /// Standalone vignette: edge color, strength, and shape of its falloff.
    var vignetteAmount: Double = 35
    var vignetteColor = AdjustmentColor(red: 0, green: 0, blue: 0)
    var vignetteMidpoint: Double = 50
    var vignetteRoundness: Double = 100
    var vignetteFeather: Double = 60
    var vignetteHighlights: Double = 25
    /// Bloom / Glow: strength and blur radius in layer pixels.
    var bloomAmount: Double = 40
    var bloomRadius: Double = 24
    /// Sharpen: how much of the detail to add back, 0–300%, and how fine it is, 0.1–20 layer pixels.
    var sharpenAmount: Double = 100
    var sharpenRadius: Double = 1
    /// Reduce Noise, as Camera Raw's noise reduction: how much grain is smoothed from the brightness, how much fine
    /// texture is kept from it, and how much colored speckle is smoothed, each 0–100.
    var reduceNoiseLuminance: Double = 50
    var reduceNoiseDetail: Double = 50
    var reduceNoiseColor: Double = 50
    /// Tonal Contrast: one local-detail radius and separate tonal strengths.
    var tonalAmount: Double = 50
    var tonalRadius: Double = 16
    var tonalShadows: Double = 40
    var tonalMidtones: Double = 60
    var tonalHighlights: Double = 30
    /// RGB Split: how far the spectrum spreads (red one way, blue the other, green staying), and how far it smears into
    /// streaks, in layer pixels; for Radial, at `rgbSplitReach` from the center, less nearer it and more beyond.
    var rgbSplitDistance: Double = 10
    var rgbSplitBlur: Double = 0
    /// Linear's direction, in degrees counterclockwise from horizontal.
    var rgbSplitAngle: Double = 0
    /// Radial: outwards from `rgbSplitCenter` (document coordinates, set by clicking the canvas) instead of along the
    /// angle. Reach is how far from the center the full distance applies, in document pixels: half the layer's
    /// visible diagonal when the filter opens.
    var rgbSplitRadial = false
    var rgbSplitCenter: CGPoint?
    var rgbSplitReach: Double = 1000
    /// Lens Correction's Remove Distortion, −100–100: positive straightens barrel distortion
    /// (lines bowing outward), negative straightens pincushion (lines bowing inward).
    var distortion: Double = 0
    var lens = LensEffectSettings()
    var rimLight = RimLightSettings()
    var volumetric = VolumetricLightSettings()
    var curves = CurvesSettings()
    var exposure = ExposureSettings()
    var gradientMap = GradientMapSettings()
    var grain = GrainSettings()
    var blackWhite = BlackWhiteSettings()
    var colorBalance = ColorBalanceSettings()
    var dither = DitherSettings()
    var scanlines = ScanlinesSettings()
    var cameraRaw = CameraRawSettings()
    /// Remove Background: Basic is the quick subject mask; Advanced refines it (see the three settings below).
    var backgroundQuality: BackgroundQuality = .basic
    /// Remove Background: how far the mask is pulled onto the image's own edges (0 off, in layer pixels).
    var refineEdges: Double = 12
    /// Remove Background: pushes the mask's grays toward black and white, 0–100, clearing haze in thin areas.
    var matteContrast: Double = 25
    /// Remove Background: contracts (negative) or expands (positive) the mask edge, in layer pixels.
    var shiftEdge: Double = 0
    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        var result = self
        result.radius = clamp(radius, 0.1...250, 5)
        result.angle = clamp(angle, -90...90, 0)
        result.distance = clamp(distance, 1...2000, 10)
        result.progressiveFrom = clamp(progressiveFrom, 0...250, 0)
        result.progressiveTo = clamp(progressiveTo, 0...250, 20)
        result.amount = clamp(amount, 0.1...400, 10)
        result.vignetteAmount = clamp(vignetteAmount, 0...100, 35)
        result.vignetteColor = vignetteColor.clamped
        result.vignetteMidpoint = clamp(vignetteMidpoint, 0...100, 50)
        result.vignetteRoundness = clamp(vignetteRoundness, -100...100, 100)
        result.vignetteFeather = clamp(vignetteFeather, 0...100, 60)
        result.vignetteHighlights = clamp(vignetteHighlights, 0...100, 25)
        result.bloomAmount = clamp(bloomAmount, 0...100, 40)
        result.sharpenAmount = clamp(sharpenAmount, 0...300, 100)
        result.sharpenRadius = clamp(sharpenRadius, 0.1...20, 1)
        result.reduceNoiseLuminance = clamp(reduceNoiseLuminance, 0...100, 50)
        result.reduceNoiseDetail = clamp(reduceNoiseDetail, 0...100, 50)
        result.reduceNoiseColor = clamp(reduceNoiseColor, 0...100, 50)
        result.bloomRadius = clamp(bloomRadius, 1...150, 24)
        result.tonalAmount = clamp(tonalAmount, 0...100, 50)
        result.tonalRadius = clamp(tonalRadius, 1...100, 16)
        result.tonalShadows = clamp(tonalShadows, -100...100, 40)
        result.tonalMidtones = clamp(tonalMidtones, -100...100, 60)
        result.tonalHighlights = clamp(tonalHighlights, -100...100, 30)
        result.distortion = clamp(distortion, -100...100, 0)
        result.rgbSplitDistance = clamp(rgbSplitDistance, 0...200, 10)
        result.rgbSplitBlur = clamp(rgbSplitBlur, 0...400, 0)
        result.rgbSplitAngle = clamp(rgbSplitAngle, -180...180, 0)
        result.rgbSplitReach = clamp(rgbSplitReach, 1...100_000, 1000)
        result.refineEdges = clamp(refineEdges, 0...40, 12)
        result.matteContrast = clamp(matteContrast, 0...100, 25)
        result.shiftEdge = clamp(shiftEdge, -10...10, 0)
        result.exposure = exposure.normalized
        result.gradientMap = gradientMap.normalized
        result.grain = grain.normalized
        result.dither = dither.normalized
        result.scanlines = scanlines.normalized
        result.lens = lens.normalized
        result.rimLight = rimLight.normalized
        result.volumetric = volumetric.normalized
        result.cameraRaw = cameraRaw.normalized
        return result
    }
}

/// Sides of a layer, in its own pixels (top is row 0).
nonisolated struct LayerSides: OptionSet, Sendable {
    let rawValue: Int
    static let left = Self(rawValue: 1), right = Self(rawValue: 2), top = Self(rawValue: 4), bottom = Self(rawValue: 8)
}

nonisolated struct FilterJob: @unchecked Sendable {
    let kind: FilterKind
    var image: CGImage
    let settings: FilterSettings
    /// Pixels in `image` per original layer pixel, so a downscaled preview blurs proportionally less.
    let scale: CGFloat
    let selection: SelectionClip?
    let mapping: CGAffineTransform
    /// Add Noise's random pattern: the same seed gives the same grain.
    var seed: UInt32 = 0
    /// Lens Effects' measure, in this image's pixels: the whole document's longer side, when the image is only part of
    /// it. Nil: the image's own.
    var lensSide: CGFloat?
    /// Vignette on an empty layer: the canvas, in the document, which it frames and fills. Otherwise the vignette
    /// frames the layer's own pixels and recolors only those.
    var canvas: CGRect? = nil
    /// The image's sides at the canvas's edge, which Gaussian and Motion Blur carry on past instead of fading.
    var canvasSides: LayerSides = []
    /// Canvas-space origin used by live adjustment layers so partial redraws keep one noise field.
    var noiseOrigin: CGPoint = .zero
    /// A 16-bit layer's pixels, for a filter that works in Core Image (`FilterKind.runsAtSixteenBits`): rendered at 16 bits.
    var sixteenBit = false
    /// Canonical 16-bit pixels for Camera Raw when the native table grade path is eligible.
    var deepGradeSource: CGImage? = nil
    /// Width and height of the 16-bit grade buffer for this request. Used so an older resolution cannot present.
    var gradePixelWidth = 0
    var gradePixelHeight = 0
    /// Camera Raw's Option-drag clipping view. Preview only; committing leaves this nil.
    var cameraRawClipping: CameraRawClipping? = nil
    /// Persistent histogram clipping indicators. Preview only; committing leaves these off.
    var showsShadowClipping = false
    var showsHighlightClipping = false
    /// What Camera Raw's adaptive sliders read from `image`, when known already: measured once for a session's previews.
    var cameraRawBrightness: CameraRawTables.Brightness? = nil
    /// Preview only: the CPU remains the reference for OK, export, and unsupported GPU paths.
    var cameraRawUsesGPU = false
    /// Point-color range preview. −1 leaves the grade alone.
    var visualizesPointColor = -1
    /// Option-drag on Sharpening Masking. Preview only.
    var showsSharpenMask = false
    /// What the calibrated Lensfun pass needs from the layer: its lens metadata, the installed database
    /// and the double-correction policy facts. Nil database or metadata keeps the pass off; the policy
    /// facts decide whether it may run at all.
    var lensMetadata: LensMetadata? = nil
    var lensfunDatabase: LensfunDatabase? = nil
    var lensPolicySource: CameraRawLensCorrectionPolicy.Source = .renderedImage
    /// Whether the decoder's own correction is in these pixels right now.
    var appleCorrectionActive = false
    /// Crop After Transform editing on the canvas: the job renders uncropped so the rectangle can be
    /// drawn over the whole corrected picture. Preview only; committing leaves this nil.
    var editsCameraRawCrop = false
    /// Lens Blur › Depth Focus: the frame's depth estimate, computed once per preview source so a slider move
    /// never runs the model again. Nil asks the render to work it out (or, without the model, leaves the
    /// picture alone).
    var lensBlurDepth: DepthMap? = nil
    /// Preview only: Lens Blur shows the depth estimate it reads. Never committed.
    var visualizesLensBlurDepth = false
    /// Preview only: the local mask painted over the picture while its overlay is shown. Never committed.
    var visualizesLocalMask: UUID? = nil
    /// Identifies this preview request so a newer one can discard it.
    var requestID: UInt64 = 0
    var sourceRevision: UInt64 = 0
    var layerID: UUID?
    /// Sharpen-mask, point-color, clipping, and depth views. Not a photograph, and never committed.
    var diagnosticOverlay = false
    var trace: CameraRawRenderTrace?
}

nonisolated enum PixelFilter {
    /// `image` cropped to the pixels that are actually there, with the transform that keeps them in place: a blur
    /// is given generous room to spread, and whatever it leaves empty is cut away again.
    static func trimmed(_ image: CGImage, placed: LayerTransform) throws -> (image: CGImage, transform: LayerTransform) {
        guard let crop = try trimCrop(image), let cropped = image.cropping(to: crop) else { return (image, placed) }
        return (cropped, trimmedTransform(placed, crop: crop, width: image.width, height: image.height))
    }
    /// The part of `image` with anything in it, or nil when that's all of it (or nothing).
    static func trimCrop(_ image: CGImage) throws -> CGRect? {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: full, mask: false, context: context)
        guard let data = context.data else { throw ExportError.render }
        var edges = [Int](repeating: 0, count: 4)
        brush_alpha_bounds(data.assumingMemoryBound(to: UInt8.self), image.width, image.height, context.bytesPerRow, &edges)
        let crop = CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
        return crop.width >= 1 && crop.height >= 1 && crop != full ? crop : nil
    }
    /// The transform placing `crop` of an image `width` × `height` that was placed by `placed`.
    static func trimmedTransform(_ placed: LayerTransform, crop: CGRect, width: Int, height: Int) -> LayerTransform {
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        var result = placed
        result.size = CGSize(width: crop.width * placed.size.width / full.width,
                             height: crop.height * placed.size.height / full.height)
        let toDocument = BrushRaster.pixelToDocument(placed, width: width, height: height)
        let middle = CGPoint(x: crop.midX, y: crop.midY).applying(toDocument)
        result.origin = CGPoint(x: middle.x - result.size.width / 2, y: middle.y - result.size.height / 2)
        return result
    }

    /// `CIMotionBlur`'s radius per pixel of streak length. Photoshop smears evenly along the whole
    /// distance; Core Image tapers like a Gaussian whose spread is about its radius (measured on a
    /// single dot). An even streak of length d spreads d / √12, so this radius matches its spread.
    static let motionRadiusPerPixel = 1 / 12.0.squareRoot()
    /// Remove Distortion at ±100 moves the image's corners by this share of their distance from the center.
    static let lensStrength = 0.35

    /// The image with its edge pixels carried on past `sides`, as Photoshop's blurs do at the canvas's edge: there
    /// is nothing clear beyond it to blur into, so a picture filling the canvas keeps solid edges. Past its other
    /// sides it stays clear, and a blur spreads into that.
    static func extending(_ image: CIImage, past sides: LayerSides, of extent: CGRect) -> CIImage {
        guard !sides.isEmpty else { return image }
        // Far enough for any blur; Core Image's y axis points up, so the layer's top is the extent's maxY.
        let far: CGFloat = 100_000
        var region = extent
        if sides.contains(.left) { region.origin.x -= far; region.size.width += far }
        if sides.contains(.right) { region.size.width += far }
        if sides.contains(.bottom) { region.origin.y -= far; region.size.height += far }
        if sides.contains(.top) { region.size.height += far }
        return image.clampedToExtent().cropped(to: region)
    }

    /// RGB Split: the layer dispersed on the GPU (see `MetalDispersion`), in the job's pixels.
    static func rgbSplit(_ job: FilterJob, settings: FilterSettings) throws -> CGImage {
        let width = job.image.width, height = job.image.height
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(job.image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        let distance = settings.rgbSplitDistance * job.scale, blur = settings.rgbSplitBlur * job.scale
        guard distance > 0 || blur > 0 else { return job.image }
        guard let gpu = MetalDispersion.shared else { throw ExportError.render }
        // The center and reach, from the document into this image's pixels (rows top-down).
        let toPixels = job.mapping.inverted()
        let center = settings.rgbSplitCenter?.applying(toPixels) ?? CGPoint(x: Double(width) / 2, y: Double(height) / 2)
        let reach = settings.rgbSplitReach * hypot(toPixels.a, toPixels.b)
        let angle = settings.rgbSplitAngle * .pi / 180
        let sides = job.canvasSides
        // Enough samples that neighbors sit a pixel or two apart, within what the GPU does at once.
        let spread = settings.rgbSplitRadial ? distance * 2 : distance, smear = settings.rgbSplitRadial ? blur * 2 : blur
        try gpu.run(context, MetalDispersion.Parameters(
            center: SIMD2(Float(center.x), Float(center.y)),
            // Rows run top-down here, so up on screen is a smaller row.
            direction: SIMD2(Float(cos(angle)), Float(-sin(angle))),
            distance: Float(distance), blur: Float(blur), reach: Float(reach), radial: settings.rgbSplitRadial ? 1 : 0,
            sides: (sides.contains(.left) ? 1 : 0) | (sides.contains(.right) ? 2 : 0) | (sides.contains(.top) ? 4 : 0)
                | (sides.contains(.bottom) ? 8 : 0),
            spectral: distance > 0 ? UInt32(min(32, max(3, Int(spread)))) : 1,
            smear: blur > 0 ? UInt32(min(24, max(2, Int(smear / 2)))) : 1))
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// Reduce Noise on 8-bit premultiplied RGBA, in place: Camera Raw's noise reduction on its own, its contrast and color
    /// smoothness at their defaults. The filter, and a Reduce Noise layer on the canvas (`GPUReduceNoise`).
    static func reduceNoise(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, settings: FilterSettings,
                            scale: CGFloat) {
        _ = MetalNonlocalMeans.installed
        adjust_camera_raw_detail(pixels, width, height, bytesPerRow, 0, 0, 0, 0, settings.reduceNoiseLuminance, settings.reduceNoiseDetail,
                                 0, settings.reduceNoiseColor, 50, 50, scale)
    }

    static func run(_ job: FilterJob) throws -> CGImage {
        try runResult(job).image
    }

    /// Filter pixels plus optional Camera Raw Expand to Fit placement metadata.
    static func runResult(_ job: FilterJob) throws -> (image: CGImage, geometryExpansion: CameraRawGeometryExpansion?) {
        let settings = job.settings.normalized
        let width = job.image.width, height = job.image.height
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        // Not clamped: a blur softens the layer's edges and spreads into the room made for it, rather than
        // smearing the border outwards and stopping at it.
        let edges = CIImage(cgImage: job.image)
        let image: CGImage
        var geometryExpansion: CameraRawGeometryExpansion?
        switch job.kind {
        case .curves: image = try settings.curves.apply(job.image)
        case .exposure: image = try settings.exposure.apply(job.image)
        case .gradientMap: image = try settings.gradientMap.apply(job.image)
        case .blackWhite: image = try settings.blackWhite.apply(job.image)
        case .colorBalance: image = try settings.colorBalance.apply(job.image)
        case .cameraRaw:
            // Selection blend needs a matching footprint; Expand to Fit applies only to the full layer.
            var rawSettings = settings.cameraRaw
            if job.selection != nil { rawSettings.geometry.framingMode = .keepOriginalSize }
            if let deep = job.deepGradeSource, DeepLayer.isHDR(deep),
               let hdrPlan = {
                   let plan = CameraRawGradePlan.make(settings: rawSettings, hasSelection: job.selection != nil,
                                                      lensfunSelected: job.lensfunDatabase != nil && rawSettings.optics.lensProfile.provider == .lensfun,
                                                      sharpenMask: job.showsSharpenMask,
                                                      visualizesLensBlurDepth: job.visualizesLensBlurDepth,
                                                      visualizesLocalMask: job.visualizesLocalMask != nil,
                                                      sourceIsHDR: true)
                   return plan.route == .nativeHDR && plan.legacyReason == nil ? plan : nil
               }(),
               job.cameraRawClipping == nil, job.visualizesPointColor < 0, !job.showsSharpenMask {
                job.trace?.route = CameraRawGradePlan.Route.nativeHDR.rawValue
                var graded = try rawSettings.applyNativeHDRGrade(deep, scale: job.scale, seed: job.seed,
                                                                brightness: job.cameraRawBrightness,
                                                                lensBlurDepth: job.lensBlurDepth,
                                                                lensMetadata: job.lensMetadata,
                                                                lensfunDatabase: job.lensfunDatabase,
                                                                policySource: job.lensPolicySource,
                                                                appleCorrectionActive: job.appleCorrectionActive,
                                                                trace: job.trace)
                if let selection = job.selection {
                    graded = try PixelAdjust.blend(graded, over: deep, through: selection, pixelToDocument: job.mapping,
                                                   isMask: false, sixteenBit: true)
                }
                image = graded
                geometryExpansion = nil
            } else if let deep = job.deepGradeSource, !DeepLayer.isHDR(deep),
               CameraRawGradePlan.make(settings: rawSettings, hasSelection: job.selection != nil,
                                       lensfunSelected: job.lensfunDatabase != nil && rawSettings.optics.lensProfile.provider == .lensfun,
                                       sharpenMask: job.showsSharpenMask,
                                       visualizesLensBlurDepth: job.visualizesLensBlurDepth,
                                       visualizesLocalMask: job.visualizesLocalMask != nil,
                                       sourceIsHDR: false).route == .native16,
               job.cameraRawClipping == nil, job.visualizesPointColor < 0, !job.showsSharpenMask {
                job.trace?.route = CameraRawGradePlan.Route.native16.rawValue
                var graded = try rawSettings.applyNativeSixteenBitGrade(deep, scale: job.scale, seed: job.seed,
                                                                        brightness: job.cameraRawBrightness,
                                                                        lensBlurDepth: job.lensBlurDepth,
                                                                        lensMetadata: job.lensMetadata,
                                                                        lensfunDatabase: job.lensfunDatabase,
                                                                        policySource: job.lensPolicySource,
                                                                        appleCorrectionActive: job.appleCorrectionActive,
                                                                        trace: job.trace)
                if let selection = job.selection {
                    graded = try PixelAdjust.blend(graded, over: deep, through: selection, pixelToDocument: job.mapping,
                                                   isMask: false, sixteenBit: true)
                }
                image = try DeepLayer.dithered(graded)
                geometryExpansion = nil
            } else if let deep = job.deepGradeSource, DeepLayer.isHDR(deep) {
                let plan = CameraRawGradePlan.make(settings: rawSettings, hasSelection: job.selection != nil,
                                                   lensfunSelected: job.lensfunDatabase != nil && rawSettings.optics.lensProfile.provider == .lensfun,
                                                   sharpenMask: job.showsSharpenMask,
                                                   visualizesLensBlurDepth: job.visualizesLensBlurDepth,
                                                   visualizesLocalMask: job.visualizesLocalMask != nil,
                                                   sourceIsHDR: true)
                if let reason = plan.legacyReason {
                    throw LayerCorrectionError.unsupported("HDR Camera Raw does not support \(reason).")
                }
                if plan.route == .legacy8 {
                    throw LayerCorrectionError.unsupported("HDR Camera Raw does not support \(plan.legacyReason ?? "this preview overlay").")
                }
                throw LayerCorrectionError.unsupported("HDR Camera Raw could not render this configuration.")
            } else {
                let legacy = CameraRawGradePlan.make(settings: rawSettings, hasSelection: job.selection != nil,
                                                     lensfunSelected: job.lensfunDatabase != nil && rawSettings.optics.lensProfile.provider == .lensfun,
                                                     sharpenMask: job.showsSharpenMask,
                                                     visualizesLensBlurDepth: job.visualizesLensBlurDepth,
                                                     visualizesLocalMask: job.visualizesLocalMask != nil,
                                                     sourceIsHDR: DeepLayer.isHDR(job.deepGradeSource ?? job.image))
                job.trace?.route = legacy.route.rawValue
                job.trace?.legacyReason = legacy.legacyReason
                let raw = try rawSettings.applyResult(job.image, clipping: job.cameraRawClipping, scale: job.scale, seed: job.seed,
                                                      visualizePointColor: job.visualizesPointColor, sharpenMask: job.showsSharpenMask,
                                                      brightness: job.cameraRawBrightness, usesGPU: job.cameraRawUsesGPU,
                                                      lensMetadata: job.lensMetadata, lensfunDatabase: job.lensfunDatabase,
                                                      policySource: job.lensPolicySource,
                                                      appleCorrectionActive: job.appleCorrectionActive,
                                                      lensBlurDepth: job.lensBlurDepth,
                                                      visualizesLensBlurDepth: job.visualizesLensBlurDepth,
                                                      visualizesLocalMask: job.visualizesLocalMask)
                image = raw.image
                geometryExpansion = job.selection == nil ? raw.expansion : nil
            }
        // Grain sits in layer pixels; the job's seed gives each application its own pattern.
        case .grain: image = try settings.grain.apply(job.image, unitsPerPixel: 1 / job.scale, seed: job.seed)
        case .dither: image = try settings.dither.apply(job.image)
        case .scanlines: image = try settings.scanlines.apply(job.image)
        case .removeBackground:
            image = try SubjectRemoval.run(job.image, settings: settings)
        case .contentAwareFill:
            image = try ContentFill.run(job)
        case .gaussianBlur:
            let source = settings.preserveTransparency ? edges : extending(edges, past: job.canvasSides, of: extent)
            var blurred = source.applyingGaussianBlur(sigma: settings.radius * job.scale)
            if settings.preserveTransparency {
                // Each color from the layer's own pixels: dividing by the blurred alpha takes out the pull of the
                // clear ones around them, which would otherwise darken and thin the colors near the outline. Then
                // the original alpha, so the outline doesn't move.
                blurred = blurred.unpremultiplyingAlpha().settingAlphaOne(in: extent)
                    .applyingFilter("CIBlendWithAlphaMask", parameters: [
                        kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: edges,
                    ])
            }
            image = try render(blurred.cropped(to: extent), job: job)
        case .progressiveBlur:
            image = try render(progressivelyBlurred(edges, job: job, settings: settings, extent: extent).cropped(to: extent), job: job)
        case .rgbSplit: image = try rgbSplit(job, settings: settings)
        case .lensEffects:
            let side = job.lensSide ?? CGFloat(max(job.image.width, job.image.height))
            image = try render(settings.lens.apply(to: CIImage(cgImage: job.image), side: side), job: job)
        case .rimLight:
            image = try render(RimLighting.apply(to: CIImage(cgImage: job.image), source: job.image, settings: settings.rimLight), job: job)
        case .volumetricLight:
            // The light from the document into this image's pixels (rows top-down), then Core Image's (y up).
            let pixel = settings.volumetric.center?.applying(job.mapping.inverted())
                ?? VolumetricLighting.brightestPoint(in: job.image)
            image = try render(VolumetricLighting.apply(to: CIImage(cgImage: job.image), source: job.image, settings: settings.volumetric,
                                                        light: CGPoint(x: pixel.x, y: Double(height) - pixel.y)), job: job)
        case .motionBlur:
            // Core Image's y axis points up, so its counterclockwise angle matches Photoshop's.
            let streaked = extending(edges, past: job.canvasSides, of: extent).applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: settings.distance * job.scale * motionRadiusPerPixel,
                kCIInputAngleKey: settings.angle * .pi / 180,
            ])
            image = try render(streaked.cropped(to: extent), job: job)
        case .addNoise:
            // C, not Core Image: its random generator is uniform only, and Gaussian noise is needed too.
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            guard let data = context.data else { throw ExportError.render }
            noise_add_at(data.assumingMemoryBound(to: UInt8.self), width, height, context.bytesPerRow,
                         Float(settings.amount), settings.gaussian ? 1 : 0, settings.monochromatic ? 1 : 0, job.seed,
                         Int64(job.noiseOrigin.x.rounded(.down)), Int64(job.noiseOrigin.y.rounded(.down)))
            guard let noisy = context.makeImage() else { throw ExportError.render }
            image = noisy
        case .vignette:
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            guard let data = context.data else { throw ExportError.render }
            // The canvas in this image's pixels; bottom-up, as the context's rows are.
            let frame = job.canvas.map { $0.applying(job.mapping.inverted()) } ?? extent
            adjust_colored_vignette(data.assumingMemoryBound(to: UInt8.self), width, height, context.bytesPerRow,
                                    frame.minX, CGFloat(height) - frame.maxY, frame.width, frame.height, job.canvas == nil ? 0 : 1,
                                    settings.vignetteAmount, settings.vignetteMidpoint, settings.vignetteRoundness,
                                    settings.vignetteFeather, settings.vignetteHighlights,
                                    settings.vignetteColor.red, settings.vignetteColor.green, settings.vignetteColor.blue)
            guard let result = context.makeImage() else { throw ExportError.render }
            image = result
        case .sharpen:
            // An unsharp mask: the difference from a blur of `sharpenRadius` added back, `sharpenAmount` percent of it.
            // Edge pixels carry on past the canvas's sides, so the picture's border doesn't darken.
            let sharpened = extending(edges, past: job.canvasSides, of: extent).applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: settings.sharpenRadius * job.scale,
                kCIInputIntensityKey: settings.sharpenAmount / 100,
            ])
            image = try render(sharpened.cropped(to: extent), job: job)
        case .reduceNoise:
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            guard let data = context.data else { throw ExportError.render }
            reduceNoise(data.assumingMemoryBound(to: UInt8.self), width: width, height: height, bytesPerRow: context.bytesPerRow,
                        settings: settings, scale: job.scale)
            guard let result = context.makeImage() else { throw ExportError.render }
            image = result
        case .bloomGlow:
            let bloomed = edges.applyingFilter("CIBloom", parameters: [
                kCIInputRadiusKey: settings.bloomRadius * job.scale,
                kCIInputIntensityKey: settings.bloomAmount / 50,
            ])
            image = try render(bloomed.cropped(to: extent), job: job)
        case .tonalContrast:
            let blurred = edges.applyingGaussianBlur(sigma: settings.tonalRadius * job.scale)
            let base = try PixelAdjust.render(blurred.cropped(to: extent), width: width, height: height, isMask: false)
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            let baseContext = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            BrushRaster.draw(base, in: extent, mask: false, context: baseContext)
            guard let data = context.data, let baseData = baseContext.data else { throw ExportError.render }
            adjust_tonal_contrast(data.assumingMemoryBound(to: UInt8.self),
                                  baseData.assumingMemoryBound(to: UInt8.self),
                                  width, height, context.bytesPerRow, baseContext.bytesPerRow,
                                  settings.tonalAmount, settings.tonalShadows,
                                  settings.tonalMidtones, settings.tonalHighlights)
            guard let result = context.makeImage() else { throw ExportError.render }
            image = result
        case .lensCorrection:
            // The warp is relative to the image's own size, so a downscaled preview bends the same way.
            let source = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: source)
            let destination = try BrushRaster.context(width: width, height: height, mask: false)
            guard let from = source.data, let into = destination.data else { throw ExportError.render }
            lens_distort(from.assumingMemoryBound(to: UInt8.self), into.assumingMemoryBound(to: UInt8.self),
                         width, height, source.bytesPerRow, settings.distortion / 100 * lensStrength)
            guard let corrected = destination.makeImage() else { throw ExportError.render }
            image = corrected
        }
        guard let selection = job.selection else { return (image, geometryExpansion) }
        let blended = try PixelAdjust.blend(image, over: job.image, through: selection, pixelToDocument: job.mapping, isMask: false,
                                            sixteenBit: job.sixteenBit)
        return (blended, nil)
    }

    /// A filter's preview on an HDR layer's pixels (`hdr`, at the preview's size), made the way OK makes the result: the
    /// Core Image filters on them as they are, Exposure exactly, the rest with highlights divided down to within white
    /// and multiplied back (`DeepLayer.normalizing`) — run once here, where OK runs them several times and reads
    /// between, too slow for every slider move and too fine to see.
    static func previewHDR(_ job: FilterJob, from hdr: CGImage) throws -> CGImage {
        var run = job
        run.image = hdr
        if job.kind.runsAtSixteenBits {
            run.sixteenBit = true
            return try PixelFilter.run(run)
        }
        if job.kind == .exposure {
            let result = try DeepLayer.exposure(hdr, job.settings.exposure)
            guard let selection = job.selection else { return result }
            return try PixelAdjust.blend(result, over: hdr, through: selection, pixelToDocument: job.mapping, isMask: false, sixteenBit: true)
        }
        return try DeepLayer.normalizing(hdr) { normal in
            run.image = normal
            return try PixelFilter.run(run)
        }
    }

    /// Progressive Blur: sharp at the start of its line, blurring to the full amount at the end (or, radial, outwards from
    /// the start to the circle through the end), by a mask Core Image blurs through. Past the canvas's edge the layer's
    /// edge pixels carry on, as Gaussian Blur's do.
    static func progressivelyBlurred(_ edges: CIImage, job: FilterJob, settings: FilterSettings, extent: CGRect) -> CIImage {
        // The line in the image's pixels, then in Core Image's, whose y axis points up.
        let toPixels = job.mapping.inverted()
        func point(_ document: CGPoint) -> CGPoint {
            let pixel = document.applying(toPixels)
            return CGPoint(x: pixel.x, y: extent.height - pixel.y)
        }
        let start = point(settings.progressiveStart ?? CGPoint(x: extent.midX, y: extent.minY).applying(job.mapping))
        var end = point(settings.progressiveEnd ?? CGPoint(x: extent.midX, y: extent.maxY).applying(job.mapping))
        if hypot(end.x - start.x, end.y - start.y) < 1 { end = CGPoint(x: start.x, y: start.y - 1) }
        // The mask gives each place its share of the strongest blur: From's at the start, To's at the end.
        var from = settings.progressiveFrom, to = settings.progressiveTo
        if settings.progressiveInverted { swap(&from, &to) }
        let strongest = max(from, to)
        guard strongest > 0 else { return edges }
        func share(_ radius: Double) -> CIColor { CIColor(red: radius / strongest, green: radius / strongest, blue: radius / strongest) }
        let mask = settings.progressiveRadial
            ? CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(cgPoint: start), "inputRadius0": 0,
                "inputRadius1": hypot(end.x - start.x, end.y - start.y), "inputColor0": share(from), "inputColor1": share(to)])!.outputImage!
            : CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: start), "inputPoint1": CIVector(cgPoint: end),
                "inputColor0": share(from), "inputColor1": share(to)])!.outputImage!
        return extending(edges, past: job.canvasSides, of: extent).applyingFilter("CIMaskedVariableBlur", parameters: [
            "inputMask": mask, kCIInputRadiusKey: strongest * job.scale,
        ])
    }

    /// A Core Image filter's result, at 16 bits for a 16-bit layer's pixels.
    private static func render(_ image: CIImage, job: FilterJob) throws -> CGImage {
        let width = job.image.width, height = job.image.height
        if job.sixteenBit { return try DeepLayer.render(image, width: width, height: height, hdr: DeepLayer.isHDR(job.image)) }
        return try PixelAdjust.render(image, width: width, height: height, isMask: false)
    }
}

@Observable
final class FilterEdit {
    let kind: FilterKind
    /// Filter › Last Filter, applied straight away with the settings it had.
    var repeating = false
    let layerID: UUID
    let original: ImportedImage
    let transform: LayerTransform
    let selection: SelectionClip?
    var mapping: CGAffineTransform
    var previewSource: CGImage
    /// An HDR layer's pixels at the preview's size and grid, which its preview is made from, as OK makes the result from
    /// the layer's own: from `previewSource`, clipped to white, a blur or Exposure would preview something else.
    var hdrPreviewSource: CGImage?
    var previewScale: CGFloat
    var previewMapping: CGAffineTransform
    /// A filter reaching past the layer's edge — Content-Aware Fill over a selection, a blur spreading outwards —
    /// works on the layer's pixels padded out, and on the transform placing that larger grid.
    var grownImage: CGImage? = nil
    var grownTransform: LayerTransform? = nil
    /// Where the layer's own pixels sit within `grownImage`, so a 16-bit layer's pixels can be padded the same way.
    var grownInside: CGRect? = nil
    /// How far the padding reaches beyond the layer on every side, in layer pixels.
    var grownMargin: CGFloat = 0
    /// The layer's sides at or past the canvas's edge, where Gaussian and Motion Blur carry its edge pixels on rather
    /// than spreading into clear ones: they're given no padding.
    private(set) var canvasSides: LayerSides = []
    var settings: FilterSettings
    var preview = true
    var committing = false
    var previewError: String?
    var preparing = false
    /// Add Noise's grain, fixed while the panel is open so changing Amount doesn't reshuffle it.
    var seed = UInt32.random(in: .min ... .max)
    /// Camera Raw panel eyes. Off drops that group's amounts from the preview and from OK, without clearing the sliders.
    var showsCameraRawLight = true
    var showsCameraRawColor = true
    var showsCameraRawEffects = true
    var showsCameraRawCurve = true
    var showsCameraRawMixer = true
    var showsCameraRawGrading = true
    var showsCameraRawDetail = true
    var showsCameraRawOptics = true
    var showsCameraRawGeometry = true
    var showsCameraRawCalibration = true
    var cameraRawCurvePage: CameraRawCurvePage = .parametric
    var cameraRawPointChannel: CameraRawPointChannel = .rgb
    var cameraRawMixerPage: CameraRawMixerPage = .hsl
    var cameraRawMixerTab: CameraRawMixerTab = .hue
    var cameraRawMixerSwatch = 0
    var cameraRawPointIndex = 0
    var cameraRawGradePage: CameraRawGradePage = .threeWay
    var targetsCameraRawCurve = false
    var targetsCameraRawMixer = false
    var samplesPointColor = false
    var cameraRawDrag: CameraRawDrag?
    var pointColorVisualizeIndex: Int {
        let points = settings.cameraRaw.mixer.points
        guard points.indices.contains(cameraRawPointIndex), points[cameraRawPointIndex].visualize else { return -1 }
        return cameraRawPointIndex
    }
    /// White-balance eyedropper, armed from the Color section.
    var samplesWhiteBalance = false
    /// Defringe eyedropper, armed from Optics. Sets purple or green hue range from the clicked fringe.
    var samplesDefringe = false
    /// Lens Blur's focus region is being dragged on the preview from the Optics section.
    var movesCameraRawLensBlurFocus = false
    /// Lens Blur › Depth Focus: show the depth estimate instead of the picture. Preview only.
    var visualizesLensBlurDepth = false
    /// Lens Blur › Depth Focus: the next click on the preview sets the focal distance from that point's depth.
    var picksCameraRawLensBlurDepth = false
    /// Local masks: which one the panel edits, and whether its coverage is painted on the preview.
    var selectedLocalMaskID: UUID?
    /// The preset the panel's Presets section is showing controls for, if any.
    var selectedCameraRawPresetID: UUID?
    var showsLocalMaskOverlay = false
    /// The selected mask's own overlay is shown while the mask is being drawn or sampled, so the region being set is
    /// visible without the panel's toggle.
    var previewsSelectedLocalMask: Bool { showsLocalMaskOverlay || samplesLocalMask || drawsLocalMask || drawsLocalMaskBrush }
    /// The eyedropper is armed to set the selected mask's Color Range sample, which replaces the raster kinds.
    var samplesLocalMask = false
    /// The next click adds an Object Selection mask from the foreground under it.
    var picksLocalMaskObject = false
    /// The next click adds a Color Range mask sampled there.
    var picksLocalMaskColor = false
    /// A gradient pair is being dragged on the preview for the selected mask.
    var drawsLocalMask = false
    /// The gradient handle grabbed at the press point.
    var localMaskGradientHandle: CameraRawLocalMaskGradientHandle?
    /// Where the gradient was when the drag began, so Escape can put it back exactly.
    var localMaskGradientOriginal: (start: CGPoint, end: CGPoint)?
    /// Brush painting is armed for the selected mask's coverage. Paint adds coverage; erase removes it.
    var drawsLocalMaskBrush = false
    /// The brush mode the panel set while `drawsLocalMaskBrush` is true: `.paint` adds coverage, `.erase` removes it.
    var localMaskBrushMode: BrushToolMode = .paint
    /// The in-progress brush stroke painting the selected mask's coverage, or nil when no stroke is live.
    var localMaskBrushStroke: CameraRawLocalMaskBrush?
    /// The mask coverage captured when the brush stroke began, so the stroke paints onto it and Escape can restore it.
    var localMaskBrushStrokeBase: CGImage?
    /// The mask as it was when the brush stroke began, so Escape can restore it exactly.
    var localMaskBrushStrokeOriginalMask: CameraRawLocalMask?
    /// Where the current brush stroke began on the preview, in normalized coordinates.
    var localMaskBrushStrokeStart: CGPoint?
    /// Miniature's focus region is being dragged on the preview from the Geometry section.
    var movesCameraRawMiniatureFocus = false
    /// The Miniature focus center captured when a canvas drag began, so Escape can put it back exactly.
    var cameraRawMiniatureDragOriginalCenter: CGPoint?
    /// Crop After Transform's rectangle is being drawn or dragged on the preview from the Geometry section.
    var editsCameraRawCrop = false
    /// The handle grabbed on the canvas, or a new rectangle being drawn from the press point.
    var cameraRawCropDragTarget: CameraRawCropDragTarget?
    /// The crop scalars captured when a canvas drag began, so Escape can put them back exactly.
    var cameraRawCropDragOriginalScalars: [Double]?
    /// Camera, lens, focal length and aperture of the layer being edited, for Optics › Lens Profile. Empty when the
    /// layer came from a file with no tags.
    var lensMetadata = LensMetadata()
    /// The optional Lensfun database, captured when the edit began: a mid-edit import does not swap the
    /// profile under the photograph; the next edit sees the new database.
    var lensfunDatabase: LensfunDatabase?
    /// The layer's retained RAW development, if it has any: what decides whether the decoder's lens correction can
    /// still be taken back out. Nil for a JPEG, TIFF or any other rendered layer.
    var rawDevelopment: RawDevelopmentPersistentState?
/// Guided Upright: drag lines on the preview.
var drawingCameraRawGeometryGuide = false
var cameraRawGuideDraft: (start: CGPoint, end: CGPoint)?
/// When endpoint dragging is in progress: the index of the guide in `geometry.guides`, and whether
/// the endpoint being dragged is the end (true) or the start (false).
var cameraRawDraggingGuideIndex: Int?
var cameraRawDraggingEndpoint: Bool = false
/// The original guide coordinates captured when an endpoint drag begins, so Escape can restore them exactly.
var cameraRawDragOriginalGuide: CameraRawGeometryGuide?
    /// Guided lines set aside while Auto is searching, so a miss or a return to Guided does not lose them.
    var cameraRawManualGuides: [CameraRawGeometryGuide]?
    /// True after Auto upright has searched the preview, so the panel can say when nothing was found.
    var cameraRawUprightDetectionAttempted = false
    /// Horizon › Horizontal / Vertical Reference: drag one line on the preview to define the reference.
    /// Reuses the Guided Upright guide hit-testing and coordinate mapping; it never feeds the perspective solver.
    var drawingCameraRawHorizonReference = false
    /// Advanced Perspective Tools: the selected tool is armed to draw on the preview. Only one of this,
    /// Guided Upright drawing and Horizon reference drawing may be armed at a time.
    var drawingCameraRawPerspectiveTool = false
    /// The unfinished guide for the active advanced tool, normalized like a guide. Nil when nothing is in progress.
    var cameraRawPerspectiveDraft: (start: CGPoint, end: CGPoint)?
    /// The handle being dragged, and the point it had when the drag began so Escape can put it back exactly.
    var cameraRawPerspectiveDragTarget: CameraRawPerspectiveDragTarget?
    var cameraRawPerspectiveDragOriginalPoint: CGPoint?
    /// The last committed corner of an unfinished rectangle, so cancelling restores the real corner count.
    var cameraRawPerspectiveCornerDraft: CGPoint?
    /// The reference line being drawn, normalized image coordinates like a guide.
    var cameraRawHorizonReferenceDraft: (start: CGPoint, end: CGPoint)?
    /// Which Horizon reference mode the line belongs to. Captured when drawing starts so a mode change cannot
    /// redirect a stroke half-way through.
    var cameraRawHorizonDrawingMode: CameraRawHorizonMode?
    /// Set while Option is held on Exposure, Highlights, Shadows, Whites, or Blacks.
    var cameraRawClipping: CameraRawClipping?
    /// Set while Option is held on Sharpening Masking.
    var cameraRawSharpenMask = false
    /// Histogram clipping indicators. They paint the preview and are not baked in on OK.
    var showsShadowClipping = false
    var showsHighlightClipping = false
    /// Histogram, or the vectorscope chosen from its context menu.
    var cameraRawScopeMode: CameraRawScopeMode = .histogram
    var cameraRawScope: CameraRawScope?
    /// RGB of the pixel under the pointer, in the adjusted preview.
    var cameraRawReadout: (red: Int, green: Int, blue: Int)?
    /// Vignette on an empty layer: the canvas it frames and fills.
    @ObservationIgnored var canvas: CGRect?
    /// The layer had no pixels yet (an empty layer); the filter started it from clear ones.
    @ObservationIgnored var startedEmpty = false
    @ObservationIgnored var preparedPreview: CGImage?
    /// Target correction-stack node ID for Camera Raw Full / Geometry editing.
    var cameraRawTargetNodeID: UUID? = nil
    /// Where `preparedPreview` goes: the grown layer it was made from, or nil for the layer's own place. A blur grows
    /// the layer as it gets bigger; the last preview stays up where it belongs until the next one replaces it.
    @ObservationIgnored var preparedTransform: LayerTransform?
    /// The grown layer `pending` is made from.
    @ObservationIgnored var pendingTransform: LayerTransform?
    /// Reject a render started before the blur's padded pixel grid changed.
    @ObservationIgnored var previewSourceVersion: UInt64 = 0
    /// Camera Raw's adaptive sliders read the picture before any change, which stays the same while the panel is open:
    /// measured once from the preview's source, again only when that changes.
    @ObservationIgnored private var cameraRawBrightness: (version: UInt64, value: CameraRawTables.Brightness)?
    var previewBrightness: CameraRawTables.Brightness? {
        guard let cached = cameraRawBrightness, cached.version == previewSourceVersion else { return nil }
        return cached.value
    }
    func cachePreviewBrightness(_ value: CameraRawTables.Brightness) {
        cameraRawBrightness = (previewSourceVersion, value)
    }
    /// The settings `preparedPreview` was made with, for the automatic filters that have settings of their own.
    @ObservationIgnored var preparedSettings: FilterSettings?
    @ObservationIgnored var pending: FilterJob?
    @ObservationIgnored var previewTask: Task<Void, Never>?
    /// Typed numeric fields flush here before OK reads the grade.
    let numericInputs = CameraRawNumericInputs()
    /// Bumped every time a preview is requested or abandoned, so an older result can be recognized.
    var latestRequestID: UInt64 = 0
    /// Bumped when the panel writes settings. A render keeps the revision it started with.
    var settingsRevision: UInt64 = 0
    /// The canvas is showing a diagnostic overlay rather than the photograph.
    var preparedIsDiagnostic = false
    /// While a slider is actively dragged at full zoom, previews grade a smaller deep buffer than the viewport alone would choose.
    var cameraRawSliderInteracting = false
    /// Recent preview traces, newest last. Capped so a long drag does not retain every frame.
    var renderTraces: [CameraRawRenderTrace] = []
    /// Application-level preview latency markers (seconds since reference date).
    @ObservationIgnored var cameraRawControlChangedAt: CFAbsoluteTime = 0
    @ObservationIgnored var cameraRawPreviewRequestedAt: CFAbsoluteTime = 0

    func stampedPreviewJob() -> FilterJob {
        latestRequestID &+= 1
        var job = previewJob
        job.requestID = latestRequestID
        job.sourceRevision = previewSourceVersion
        job.layerID = layerID
        if kind == .cameraRaw, let deep = job.deepGradeSource {
            job.gradePixelWidth = deep.width
            job.gradePixelHeight = deep.height
            activeGradePixelWidth = deep.width
            activeGradePixelHeight = deep.height
        } else if kind == .cameraRaw {
            job.gradePixelWidth = previewSource.width
            job.gradePixelHeight = previewSource.height
            activeGradePixelWidth = previewSource.width
            activeGradePixelHeight = previewSource.height
        }
        job.diagnosticOverlay = job.showsSharpenMask || job.visualizesPointColor >= 0 || job.visualizesLensBlurDepth
            || job.visualizesLocalMask != nil || job.cameraRawClipping != nil
            || job.showsShadowClipping || job.showsHighlightClipping
        return job
    }

    /// Interactive Camera Raw preview scale from viewport zoom and whether a slider is being dragged.
    /// At 100% zoom or more, dragging uses a half-size grade so the first preview updates faster; settle restores full size.
    static func cameraRawInteractivePreviewFactor(viewportZoom: CGFloat, sliderInteracting: Bool = false) -> CGFloat {
        guard viewportZoom.isFinite, viewportZoom > 0 else { return 1 }
        if viewportZoom >= 1 {
            return sliderInteracting ? 0.5 : 1
        }
        return viewportZoom
    }

    /// Resizes the preview grid and native deep grade source when the canvas zoom changes mid-edit.
    func applyCameraRawPreviewResolution(viewportZoom: CGFloat) throws {
        guard kind == .cameraRaw else { return }
        cameraRawViewportZoom = viewportZoom
        let factor = Self.cameraRawInteractivePreviewFactor(viewportZoom: viewportZoom,
                                                            sliderInteracting: cameraRawSliderInteracting)
        let placed = grownTransform ?? transform
        let base = grownImage ?? original.image
        guard factor < 1 else {
            guard previewScale < 1 || previewSource.width != base.width else { return }
            let ready = try Self.prepared(kind: kind, from: base, placed: placed, cameraRawFactor: 1)
            mapping = ready.mapping
            previewSource = ready.previewSource
            previewScale = 1
            previewMapping = ready.previewMapping
            previewSourceVersion &+= 1
            return
        }
        let width = max(1, Int(CGFloat(base.width) * factor))
        let height = max(1, Int(CGFloat(base.height) * factor))
        guard previewSource.width != width || previewSource.height != height else { return }
        guard let scaled = try? DeepLayer.scaled(base, width: width, height: height) else { throw ExportError.render }
        previewSource = scaled
        previewScale = CGFloat(width) / CGFloat(base.width)
        previewMapping = BrushRaster.pixelToDocument(placed, width: width, height: height)
        previewSourceVersion &+= 1
    }

    func remember(_ trace: CameraRawRenderTrace) {
        renderTraces.append(trace)
        if renderTraces.count > 16 { renderTraces.removeFirst(renderTraces.count - 16) }
        trace.logAcceptedFields()
    }
    /// Volumetric Light's first preview, held for the depth model (`beginFilter`).
    @ObservationIgnored var waitsForDepth = false
    /// Previews render from a copy no larger than this on its longest side.
    static let previewLimit: CGFloat = 2048
    /// Last viewport zoom used for an adaptive Camera Raw preview. 1 or more keeps full resolution.
    var cameraRawViewportZoom: CGFloat = 1
    var activeGradePixelWidth = 0
    var activeGradePixelHeight = 0

    /// `growingTo`: a document area the layer's grid should cover (Content-Aware Fill's selection on the canvas).
    /// A blur grows the grid by its own reach instead, and again if its amount is raised.
    init(kind: FilterKind, layer: ImageLayer, selection: SelectionClip?, settings: FilterSettings, growingTo area: CGRect? = nil,
         canvas: CGSize? = nil, lensfunDatabase: LensfunDatabase? = nil) throws {
        guard let asset = layer.asset else { throw ProjectError.invalid }
        self.kind = kind
        self.settings = settings.normalized
        layerID = layer.id; original = asset; transform = layer.transform; self.selection = selection
        lensMetadata = asset.lensMetadata
        self.lensfunDatabase = lensfunDatabase
        rawDevelopment = layer.rawDevelopment
        let ready = try Self.prepared(kind: kind, from: asset.image, placed: layer.transform)
        mapping = ready.mapping
        previewSource = ready.previewSource
        previewScale = ready.previewScale
        previewMapping = ready.previewMapping
        hdrPreviewSource = try Self.hdrPreview(of: asset, inside: nil, grid: nil, size: ready.previewSource)
        // A rotated layer's sides don't run along the canvas's, so it has none at its edge.
        if let canvas, kind == .gaussianBlur || kind == .motionBlur || kind == .progressiveBlur, layer.transform.rotation == 0 {
            let inPixels = CGRect(origin: .zero, size: canvas).applying(ready.mapping.inverted())
            let width = CGFloat(asset.image.width), height = CGFloat(asset.image.height)
            if inPixels.minX >= -0.5 { canvasSides.insert(.left) }
            if inPixels.maxX <= width + 0.5 { canvasSides.insert(.right) }
            if inPixels.minY >= -0.5 { canvasSides.insert(.top) }
            if inPixels.maxY <= height + 0.5 { canvasSides.insert(.bottom) }
        }
        if let area {
            let toPixels = BrushRaster.pixelToDocument(layer.transform, width: asset.image.width, height: asset.image.height).inverted()
            try grow(to: area.applying(toPixels).integral)
        }
        try growForBlur()
    }

    /// The room a blur needs around the layer: about three standard deviations, or half a streak.
    static func blurMargin(_ kind: FilterKind, _ settings: FilterSettings) -> CGFloat {
        switch kind {
        case .gaussianBlur: return settings.preserveTransparency ? 0 : CGFloat(settings.radius * 3 + 2)
        case .motionBlur: return CGFloat(settings.distance / 2 + 2)
        // Radial reaches farther than its distance past `rgbSplitReach` from the center.
        case .rgbSplit: return CGFloat((settings.rgbSplitDistance + settings.rgbSplitBlur) * (settings.rgbSplitRadial ? 2 : 1) + 2)
        case .progressiveBlur: return CGFloat(max(settings.progressiveFrom, settings.progressiveTo) * 3 + 2)
        case .bloomGlow: return CGFloat(settings.bloomRadius * 3 + 2)
        default: return 0
        }
    }

    /// Pads the layer out so the blur has somewhere to spread; only ever grows, so easing the amount back off
    /// doesn't rebuild anything.
    func growForBlur() throws {
        let margin = Self.blurMargin(kind, settings)
        guard margin > grownMargin else { return }
        let bounds = CGRect(x: 0, y: 0, width: original.image.width, height: original.image.height)
        let room = margin.rounded(.up)
        var target = bounds
        if !canvasSides.contains(.left) { target.origin.x -= room; target.size.width += room }
        if !canvasSides.contains(.right) { target.size.width += room }
        if !canvasSides.contains(.top) { target.origin.y -= room; target.size.height += room }
        if !canvasSides.contains(.bottom) { target.size.height += room }
        try grow(to: target)
        // Measured over the padded sides only, or a side left unpadded would have every change pad it again.
        grownMargin = room
    }

    /// The layer's pixels drawn into a grid covering `extent` (layer pixels), with the transform that places it.
    private func grow(to extent: CGRect) throws {
        let bounds = CGRect(x: 0, y: 0, width: original.image.width, height: original.image.height)
        let target = bounds.union(extent).integral
        guard target != bounds else { return }
        guard target.width <= DocumentLimits.maxSideExtent, target.height <= DocumentLimits.maxSideExtent, target.width * target.height <= DocumentLimits.maxSurfaceExtent else { throw ProjectError.tooLarge }
        let context = try BrushRaster.context(width: Int(target.width), height: Int(target.height), mask: false)
        let inside = bounds.offsetBy(dx: -target.minX, dy: -target.minY)
        if let raster = original.raster { raster.draw(in: inside, context: context) }
        else { BrushRaster.draw(original.image, in: inside, mask: false, context: context) }
        guard let image = context.makeImage() else { throw ExportError.render }
        let toDocument = BrushRaster.pixelToDocument(transform, width: original.image.width, height: original.image.height)
        var expanded = transform
        expanded.size = CGSize(width: target.width * transform.size.width / bounds.width,
                               height: target.height * transform.size.height / bounds.height)
        let middle = CGPoint(x: target.midX, y: target.midY).applying(toDocument)
        expanded.origin = CGPoint(x: middle.x - expanded.size.width / 2, y: middle.y - expanded.size.height / 2)
        grownImage = image
        grownTransform = expanded
        grownInside = inside
        grownMargin = min(bounds.minX - target.minX, bounds.minY - target.minY,
                          target.maxX - bounds.maxX, target.maxY - bounds.maxY)
        try prepare(from: image, placed: expanded)
    }

    /// What the filter and its preview read: the full-size grid, and a copy no larger than `previewLimit` for
    /// everything but the filters that must be made at full size.
    private static func prepared(kind: FilterKind, from source: CGImage, placed: LayerTransform,
                               cameraRawFactor: CGFloat = 1) throws
        -> (mapping: CGAffineTransform, previewSource: CGImage, previewScale: CGFloat, previewMapping: CGAffineTransform) {
        let mapping = BrushRaster.pixelToDocument(placed, width: source.width, height: source.height)
        // Camera Raw keeps native detail throughout slider drags unless viewport zoom scales it down.
        // Noise, grain, dither and scanlines also need full-size pixels: made on a smaller copy they would look coarser once enlarged.
        let factor: CGFloat
        if kind == .cameraRaw {
            factor = cameraRawFactor
        } else if [.addNoise, .grain, .dither, .scanlines, .contentAwareFill, .removeBackground].contains(kind) {
            factor = 1
        } else {
            factor = min(1, previewLimit / CGFloat(max(source.width, source.height)))
        }
        guard factor < 1 else { return (mapping, source, 1, mapping) }
        let w = max(1, Int(CGFloat(source.width) * factor)), h = max(1, Int(CGFloat(source.height) * factor))
        let context = try BrushRaster.context(width: w, height: h, mask: false)
        BrushRaster.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h), mask: false, context: context)
        guard let small = context.makeImage() else { throw ExportError.render }
        return (mapping, small, CGFloat(w) / CGFloat(source.width),
                BrushRaster.pixelToDocument(placed, width: w, height: h))
    }
    private func prepare(from source: CGImage, placed: LayerTransform) throws {
        let ready = try Self.prepared(kind: kind, from: source, placed: placed)
        mapping = ready.mapping
        previewSource = ready.previewSource
        previewScale = ready.previewScale
        previewMapping = ready.previewMapping
        hdrPreviewSource = try Self.hdrPreview(of: original, inside: grownInside,
                                               grid: CGSize(width: source.width, height: source.height), size: ready.previewSource)
        previewSourceVersion &+= 1
    }

    /// An HDR layer's pixels laid out as `size` (the preview's source) is: padded onto `grid` at `inside` when the layer
    /// has grown, then scaled to its size. Nil for any other layer.
    private static func hdrPreview(of asset: ImportedImage, inside: CGRect?, grid: CGSize?, size: CGImage) throws -> CGImage? {
        guard asset.isHDR, let deep = try DeepLayer.flattened(asset) else { return nil }
        guard let grid, let inside else { return try DeepLayer.hdrPreview(of: asset, matching: size) }
        let whole = try DeepLayer.padded(deep, to: grid, inside: inside)
        guard whole.width != size.width || whole.height != size.height else { return whole }
        let context = try DeepLayer.context(width: size.width, height: size.height, hdr: true)
        context.interpolationQuality = .high
        BrushRaster.draw(whole, in: CGRect(x: 0, y: 0, width: size.width, height: size.height), mask: false, context: context)
        return context.makeImage()
    }

    func previewImage(for id: UUID) -> CGImage? { preview && id == layerID ? preparedPreview : nil }
    /// Sliders as they will be rendered: a hidden Camera Raw group contributes nothing.
    func renderSettings() -> FilterSettings {
        var value = settings
        if kind == .cameraRaw {
            value.cameraRaw = value.cameraRaw.applying(showsLight: showsCameraRawLight, showsColor: showsCameraRawColor,
                                                        showsEffects: showsCameraRawEffects, showsCurve: showsCameraRawCurve,
                                                        showsMixer: showsCameraRawMixer, showsGrading: showsCameraRawGrading,
                                                        showsDetail: showsCameraRawDetail, showsOptics: showsCameraRawOptics,
                                                        showsGeometry: showsCameraRawGeometry, showsCalibration: showsCameraRawCalibration)
            // Never silently expand a 16-bit/HDR layer through an 8-bit surface.
            if !CameraRawGeometrySettings.supportsExpandToFit(on: original, settings: value.cameraRaw) {
                if value.cameraRaw.geometry.framingMode == .expandToFit {
                    value.cameraRaw.geometry.framingMode = .keepOriginalSize
                }
                if !value.cameraRaw.geometry.anamorphic.isIdentity {
                    value.cameraRaw.geometry.anamorphic = CameraRawAnamorphicSettings()
                }
                if !value.cameraRaw.crop.isNoCrop {
                    value.cameraRaw.crop = CameraRawGeometryCropRequest()
                }
            }
        }
        return value
    }
    var previewJob: FilterJob {
        var job = FilterJob(kind: kind, image: previewSource, settings: renderSettings(), scale: previewScale, selection: selection,
                            mapping: previewMapping, seed: seed)
        job.canvas = canvas
        job.canvasSides = canvasSides
        job.cameraRawClipping = cameraRawClipping
        job.showsShadowClipping = showsShadowClipping
        job.showsHighlightClipping = showsHighlightClipping
        job.visualizesPointColor = pointColorVisualizeIndex
        job.showsSharpenMask = cameraRawSharpenMask
        if kind == .cameraRaw {
            job.cameraRawBrightness = previewBrightness
            job.cameraRawUsesGPU = previewSource.width * previewSource.height >= MetalCameraRawLookup.minimumPixels
            job.lensMetadata = lensMetadata
            job.lensfunDatabase = lensfunDatabase
            job.lensPolicySource = lensCorrectionSource
            job.appleCorrectionActive = appleLensCorrectionActive
            // Crop editing draws over the whole corrected picture, so its job must render uncropped.
            job.editsCameraRawCrop = editsCameraRawCrop
            job.visualizesLensBlurDepth = visualizesLensBlurDepth
            // The selected mask's overlay paints its region instead of showing the mask's own grade, so it is a
            // preview of coverage: only asked for while the panel shows it.
            job.visualizesLocalMask = previewsSelectedLocalMask ? selectedLocalMaskID : nil
            // Depth Focus reads one estimate per preview source; the renderer asks for it only when it is needed.
            if settings.cameraRaw.optics.lensBlur.needsDepth
                || (visualizesLensBlurDepth && settings.cameraRaw.optics.lensBlur.focusMode == .depthFocus) {
                job.lensBlurDepth = lensBlurDepth
            }
            if let deep = try? DeepLayer.flattened(original) {
                if DeepLayer.isHDR(deep),
                   let scaled = try? DeepLayer.scaledHDR(deep, width: previewSource.width, height: previewSource.height) {
                    job.deepGradeSource = scaled
                } else if let scaled = try? DeepLayer.scaled(deep, width: previewSource.width, height: previewSource.height) {
                    job.deepGradeSource = scaled
                }
            }
        }
        return job
    }

    /// Identity of the canonical pixels the depth model reads; excludes zoom and blur sliders.
    private struct LensBlurDepthCacheKey: Equatable {
        var layerID: UUID
        var deepSourceID: ObjectIdentifier?
        var width: Int
        var height: Int
        var depthModelRevision: String
    }

  /// The depth estimate Depth Focus reads, computed once from the layer's canonical pixels — not the zoomed preview grid.
  /// Asking with the model not yet loaded gives nil, and the picture keeps its own pixels until the user prepares it.
    @ObservationIgnored private var cachedLensBlurDepth: (key: LensBlurDepthCacheKey, depth: DepthMap)?
    private func lensBlurDepthCacheKey(for deep: CGImage) -> LensBlurDepthCacheKey {
        LensBlurDepthCacheKey(layerID: layerID, deepSourceID: original.deep.map { ObjectIdentifier($0) },
                              width: deep.width, height: deep.height, depthModelRevision: DepthModel.installedRevision)
    }

    /// Stable description of which canonical source owns the cached depth estimate.
    var lensBlurDepthCacheIdentity: String? {
        guard let deep = try? DeepLayer.flattened(original) else { return nil }
        let key = lensBlurDepthCacheKey(for: deep)
        return "\(key.layerID)-\(ObjectIdentifier(deep))-\(key.width)x\(key.height)-\(key.depthModelRevision)"
    }

    /// Whether Depth Focus can be committed: amount zero, a radial blur, or a valid depth map when the model is ready.
    var hasValidLensBlurDepthForCommit: Bool {
        let blur = renderSettings().cameraRaw.optics.lensBlur
        guard blur.needsDepth else { return true }
        guard DepthModel.isReady else { return false }
        guard let depth = lensBlurDepth, depth.isValidForLensBlur else { return false }
        return true
    }

    var lensBlurDepth: DepthMap? {
        guard let deep = try? DeepLayer.flattened(original) else { return nil }
        let key = lensBlurDepthCacheKey(for: deep)
        if let cached = cachedLensBlurDepth, cached.key == key { return cached.depth }
        guard DepthModel.isReady else { return nil }
        guard let depth = DepthModel.depth(for: deep), depth.isValidForLensBlur else { return nil }
        cachedLensBlurDepth = (key, depth)
        return depth
    }

    /// The depth at a normalized point of the preview, for the panel's readout and its click-to-focus. Nil without
    /// a model.
    func lensBlurDepth(atNormalizedX x: Double, y: Double) -> Double? {
        guard let map = lensBlurDepth else { return nil }
        return CameraRawLensBlur.focalDistance(forDepthAtX: x, y: y, in: previewSource, depth: map)
    }

    /// Drops the held estimate so the next render asks the model again, after it was prepared or released.
    func invalidateLensBlurDepth() {
        cachedLensBlurDepth = nil
    }

    /// Restores a depth map saved on a correction stack node so re-edit previews match persisted Depth Focus.
    func adoptPersistedLensBlurDepth(_ map: DepthMap) {
        guard map.isValidForLensBlur, let deep = try? DeepLayer.flattened(original) else { return }
        cachedLensBlurDepth = (lensBlurDepthCacheKey(for: deep), map)
    }
}

extension EditorSession {
    var canContentAwareFill: Bool {
        canAdjustColors && !isMaskSelected && selection?.isEmpty == false && filterEdit == nil && hueSaturation == nil
    }
    /// `repeating` is Last Filter: the settings go on as they are, without a preview or the panel.
    func beginFilter(_ kind: FilterKind, repeating: Bool = false) {
        if kind == .contentAwareFill && !canContentAwareFill { return }
        guard filterEdit == nil, hueSaturation == nil, kind == .vignette ? canVignette : canAdjustColors else { NSSound.beep(); return }
        if gradientEdit != nil {
            Task { await commitGradient(); beginFilter(kind) }
            return
        }
        commitTransform(); cancelCrop(); cancelLasso()
        // The edit snapshots the Lensfun database; a database installed on disk but not read in this
        // session must be read now, so the first edit sees it instead of waiting for a panel to open.
        if kind == .cameraRaw { lensfunDatabase.ensureLoadedForEdit() }
        guard var layer = activeLayer, let document else { return }
        // Destructive filters (Camera Raw included) refuse editable ReShape; bake is explicit.
        if let message = reshapeDestructiveRefusal(for: layer) {
            brushError = message
            return
        }
        pauseGIFForEditing(for: layer.id)
        layer = pixelEditingLayer(for: layer)
        do {
            // An empty layer has no pixels until something is put on it; Vignette starts it with clear ones.
            let startedEmpty = layer.asset == nil
            if startedEmpty {
                let width = max(1, Int(layer.transform.size.width.rounded())), height = max(1, Int(layer.transform.size.height.rounded()))
                guard let clear = try BrushRaster.context(width: width, height: height, mask: false).makeImage() else { throw ExportError.render }
                layer.asset = ImportedImage(image: clear, thumbnail: try PixelAdjust.thumbnail(of: clear), name: layer.name)
            }
            var settings = filterSettings
            // RAW import seeds focal / sensor onto the asset for Camera Raw volume Auto.
            if kind == .cameraRaw, !repeating, let asset = layer.asset {
                if asset.focalLengthMm > 0 { settings.cameraRaw.geometry.focalLengthMm = asset.focalLengthMm }
                if asset.sensorWidthMm > 0 { settings.cameraRaw.geometry.sensorWidthMm = asset.sensorWidthMm }
            }
            // Progressive Blur starts sharp at the top of the layer's visible part, blurring to its foot; Last Filter
            // keeps the line it had.
            if kind == .progressiveBlur, !repeating {
                let shown = CGRect(origin: layer.transform.origin, size: layer.transform.size)
                    .intersection(CGRect(origin: .zero, size: document.size))
                let area = shown.isNull || shown.isEmpty ? CGRect(origin: .zero, size: document.size) : shown
                settings.progressiveStart = CGPoint(x: area.midX, y: area.minY + area.height * 0.35)
                settings.progressiveEnd = CGPoint(x: area.midX, y: area.maxY)
            }
            // RGB Split's center starts in the middle of the layer's visible part, reaching to its corners.
            if kind == .rgbSplit, !repeating {
                let shown = CGRect(origin: layer.transform.origin, size: layer.transform.size)
                    .intersection(CGRect(origin: .zero, size: document.size))
                let area = shown.isNull || shown.isEmpty ? CGRect(origin: .zero, size: document.size) : shown
                settings.rgbSplitCenter = CGPoint(x: area.midX, y: area.midY)
                settings.rgbSplitReach = max(1, hypot(area.width, area.height) / 2)
            }
            // Volumetric Light starts on the layer's brightest spot: a window, the sky, a lamp.
            if kind == .volumetricLight, !repeating, let image = layer.asset?.image {
                settings.volumetric.center = VolumetricLighting.brightestPoint(in: image)
                    .applying(BrushRaster.pixelToDocument(layer.transform, width: image.width, height: image.height))
            }
            // Gradient Map starts from the foreground and background colors, as in Photoshop.
            if kind == .gradientMap {
                settings.gradientMap = GradientMapSettings(shadows: AdjustmentColor(foregroundColor), highlights: AdjustmentColor(backgroundColor))
            }
            // Content-Aware Fill extends the layer over any of the selection on the canvas past its edge; Vignette on
            // an empty layer covers the whole canvas, which it frames and fills.
            let canvas = CGRect(origin: .zero, size: document.size)
            let fillsCanvas = kind == .vignette && startedEmpty
            let area = kind == .contentAwareFill
                ? selection.map { $0.path.boundingBoxOfPath.intersection(canvas) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
                : fillsCanvas ? canvas : nil
            let edit = try FilterEdit(kind: kind, layer: layer, selection: selection?.clip(canvas: document.size), settings: settings,
                                      growingTo: area, canvas: document.size, lensfunDatabase: lensfunDatabase.database)
            if fillsCanvas { edit.canvas = canvas }
            edit.startedEmpty = startedEmpty
            edit.repeating = repeating
            filterEdit = edit
            if kind == .cameraRaw {
                try edit.applyCameraRawPreviewResolution(viewportZoom: viewport.zoom)
            }
            // Volumetric Light's depth model, downloaded the first time: the first preview waits for it, so the fog
            // doesn't draw from its own guess and then jump to the depth. Fetching and compiling it takes about 3 seconds;
            // a slow connection holds it only 5: then the fog guesses until the model is here, and redraws.
            // Without a connection it fails at once, and the fog guesses straight away.
            let waitsForDepth = kind == .volumetricLight && !repeating && !DepthModel.isReady
            if waitsForDepth {
                preparingDepth = true
                edit.waitsForDepth = true
                let guess = Task<Bool, Never> { [weak self, weak edit] in
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled, let self, let edit, self.filterEdit === edit, !edit.committing else { return false }
                    edit.waitsForDepth = false
                    self.updateFilter(edit.settings, preview: edit.preview)
                    return true
                }
                Task { [weak self, weak edit] in
                    let ready = await DepthModel.prepare()
                    guess.cancel()
                    let guessed = await guess.value
                    guard let self else { return }
                    self.preparingDepth = false
                    edit?.waitsForDepth = false
                    if ready || !guessed, let edit, self.filterEdit === edit, !edit.committing {
                        self.updateFilter(edit.settings, preview: edit.preview)
                    }
                }
            }
            if kind == .cameraRaw, edit.previewSource.width * edit.previewSource.height >= MetalCameraRawLookup.minimumPixels {
                Task.detached(priority: .utility) { _ = MetalCameraRawLookup.shared }
            }
            // An automatic filter commits what its preview made, so it still needs one.
            if !waitsForDepth { updateFilter(edit.settings, preview: !repeating || kind.isAutomatic) }
        } catch { brushError = error.localizedDescription }
    }

    /// Filter › Last Filter (⌘F): the last filter applied, again, with the same settings and no panel, as in Photoshop.
    var canRepeatLastFilter: Bool {
        guard let lastFilter, filterEdit == nil, hueSaturation == nil else { return false }
        return lastFilter == .vignette ? canVignette : canAdjustColors
    }
    func repeatLastFilter() async {
        guard let kind = lastFilter, canRepeatLastFilter else { NSSound.beep(); return }
        if gradientEdit != nil { await commitGradient() }
        beginFilter(kind, repeating: true)
        guard let edit = filterEdit, edit.repeating else { return }
        await commitFilter()
        // Nothing to apply (a zero amount), or it couldn't be: don't leave it open with no panel to close it.
        if filterEdit === edit { cancelFilter() }
    }

    /// RGB Split's Radial center, clicked or dragged on the canvas (document coordinates).
    func moveRGBSplitCenter(to point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .rgbSplit, edit.settings.rgbSplitRadial, !edit.committing else { return }
        var settings = edit.settings
        settings.rgbSplitCenter = point
        updateFilter(settings, preview: edit.preview)
    }

    /// Volumetric Light's light, clicked or dragged on the canvas (document coordinates).
    func moveVolumetricLight(to point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .volumetricLight, !edit.committing else { return }
        var settings = edit.settings
        settings.volumetric.center = point
        updateFilter(settings, preview: edit.preview)
    }

    /// Progressive Blur's line, dragged on the canvas: either end moved (document coordinates).
    func moveProgressiveBlur(start: CGPoint? = nil, end: CGPoint? = nil) {
        guard let edit = filterEdit, edit.kind == .progressiveBlur, !edit.committing else { return }
        var settings = edit.settings
        if let start { settings.progressiveStart = start }
        if let end { settings.progressiveEnd = end }
        updateFilter(settings, preview: edit.preview)
    }

    func beginCameraRawSliderInteraction() {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.cameraRawSliderInteracting else { return }
        edit.cameraRawSliderInteracting = true
        do { try edit.applyCameraRawPreviewResolution(viewportZoom: edit.cameraRawViewportZoom) }
        catch { brushError = error.localizedDescription }
    }

    func endCameraRawSliderInteraction() {
        guard let edit = filterEdit, edit.kind == .cameraRaw else { return }
        guard edit.cameraRawSliderInteracting else { return }
        edit.cameraRawSliderInteracting = false
        do { try edit.applyCameraRawPreviewResolution(viewportZoom: edit.cameraRawViewportZoom) }
        catch { brushError = error.localizedDescription }
        updateFilter(edit.settings, preview: edit.preview)
    }

    func updateFilter(_ settings: FilterSettings, preview: Bool) {
        guard let edit = filterEdit, !edit.committing else { return }
        // The panel's sliders write their values back as it opens; while the first preview waits for the depth model,
        // that isn't a change to draw (only one that changes something is).
        if edit.waitsForDepth, settings.normalized == edit.settings, preview == edit.preview { return }
        edit.settings = settings.normalized
        edit.settingsRevision &+= 1
        edit.preview = preview
        if edit.kind == .cameraRaw {
            edit.cameraRawControlChangedAt = CFAbsoluteTimeGetCurrent()
        }
        if edit.kind == .cameraRaw,
           !CameraRawGeometrySettings.supportsExpandToFit(on: edit.original, settings: edit.settings.cameraRaw) {
            if edit.settings.cameraRaw.geometry.framingMode == .expandToFit {
                edit.settings.cameraRaw.geometry.framingMode = .keepOriginalSize
                edit.previewError = CameraRawGeometrySettings.expandUnsupportedOnDeepLayersMessage
            }
            if !edit.settings.cameraRaw.geometry.anamorphic.isIdentity {
                edit.settings.cameraRaw.geometry.anamorphic = CameraRawAnamorphicSettings()
                edit.previewError = CameraRawGeometrySettings.anamorphicUnsupportedOnDeepLayersMessage
            }
            if !edit.settings.cameraRaw.crop.isNoCrop {
                edit.settings.cameraRaw.crop = CameraRawGeometryCropRequest()
                edit.previewError = CameraRawGeometrySettings.cropAfterTransformUnsupportedOnDeepLayersMessage
            }
        }
        // A bigger blur needs more room around the layer than it was given.
        if FilterEdit.blurMargin(edit.kind, edit.settings) > edit.grownMargin {
            do { try edit.growForBlur() }
            catch { brushError = error.localizedDescription }
        }
        if previewAdjustmentEditing(preview: preview) { return }
        if edit.kind.isAutomatic, edit.preparedPreview != nil, edit.preparedSettings == edit.settings { brushRevision += 1; return }
        guard preview else {
            edit.latestRequestID &+= 1
            edit.pending = nil
            edit.preparedPreview = nil
            edit.preparedIsDiagnostic = false
            brushRevision += 1
            return
        }
        let job = edit.stampedPreviewJob()
        if edit.kind == .cameraRaw {
            edit.cameraRawPreviewRequestedAt = CFAbsoluteTimeGetCurrent()
        }
        if !job.diagnosticOverlay && edit.preparedIsDiagnostic {
            edit.preparedPreview = nil
            edit.preparedIsDiagnostic = false
        }
        edit.pending = job
        edit.pendingTransform = edit.grownTransform
        renderFilterPreview(edit)
    }

    /// Renders the newest settings; changes that arrive mid-render wait for it rather than
    /// cancelling it, so dragging a slider keeps the canvas updating.
    private func renderFilterPreview(_ edit: FilterEdit) {
        guard filterEdit === edit, edit.previewTask == nil, var job = edit.pending else { return }
        if job.kind == .cameraRaw { job.cameraRawBrightness = edit.previewBrightness }
        if job.kind == .cameraRaw {
            let trace = CameraRawRenderTrace(id: job.requestID, purpose: .preview)
            trace.documentID = document?.id
            trace.layerID = job.layerID
            trace.sourceRevision = job.sourceRevision
            trace.settingsRevision = edit.settingsRevision
            trace.settings = job.settings.cameraRaw
            trace.diagnosticOverlay = job.diagnosticOverlay
            trace.wantsChecksums = ProcessInfo.processInfo.environment["CAMERA_RAW_TRACE_CHECKSUM"] == "1"
            job.trace = trace
        }
        edit.pending = nil
        let placement = edit.pendingTransform
        let sourceVersion = edit.previewSourceVersion
        let hdrSource = edit.kind.isAutomatic ? nil : edit.hdrPreviewSource
        let baseTransform = edit.transform
        let trace = job.trace
        edit.preparing = true
        edit.previewError = nil
        let previewRequested = CFAbsoluteTimeGetCurrent()
        edit.previewTask = Task { @MainActor [weak self, weak edit] in
            let result = await Task.detached(priority: .userInitiated) {
                () -> (CGImage?, CameraRawScope?, String?, CameraRawTables.Brightness?, LayerTransform?, Double) in
                let processingStarted = CFAbsoluteTimeGetCurrent()
                defer { FilterPreviewTesting.didSettle?(job.requestID) }
                if let hold = FilterPreviewTesting.hold {
                    await hold(job.requestID)
                }
                var run = job
                // Measure once on the worker, then reuse it for every slider update in this session.
                if run.kind == .cameraRaw, run.cameraRawBrightness == nil {
                    if let deep = run.deepGradeSource {
                        run.cameraRawBrightness = CameraRawTables.brightness(deep: deep)
                    } else {
                        run.cameraRawBrightness = CameraRawTables.brightness(of: run.image)
                    }
                }
                do {
                    // HDR Camera Raw previews from half-float pixels with the same native grade as OK; other filters keep the prior path.
                    if let hdrSource, run.kind == .cameraRaw {
                        var gradeJob = run
                        gradeJob.deepGradeSource = hdrSource
                        let made = try CameraRawScope.previewResult(gradeJob)
                        let placed = made.geometryExpansion?.layerTransform(from: baseTransform) ?? placement
                        return (made.image, made.scope, nil, run.cameraRawBrightness, placed, processingStarted)
                    }
                    if let hdrSource {
                        let made = try PixelFilter.previewHDR(run, from: hdrSource)
                        let scope = run.kind == .cameraRaw ? try CameraRawScope.preview(run).scope : nil
                        return (try DeepLayer.dithered(made), scope, nil, run.cameraRawBrightness, placement, processingStarted)
                    }
                    if run.kind == .cameraRaw {
                        let made = try CameraRawScope.previewResult(run)
                        let placed = made.geometryExpansion?.layerTransform(from: baseTransform) ?? placement
                        return (made.image, made.scope, nil, run.cameraRawBrightness, placed, processingStarted)
                    }
                    return (try PixelFilter.run(run), nil, nil, run.cameraRawBrightness, placement, processingStarted)
                } catch {
                    return (nil, nil, error.localizedDescription, run.cameraRawBrightness, placement, processingStarted)
                }
            }.value
            guard let self, let edit, self.filterEdit === edit else {
                trace?.disposition = .cancelled
                if job.cameraRawUsesGPU { Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() } }
                FilterPreviewTesting.didSettle?(job.requestID)
                return
            }
            edit.previewTask = nil
            edit.preparing = false
            let current = sourceVersion == edit.previewSourceVersion
            if current, let brightness = result.3 { edit.cachePreviewBrightness(brightness) }
            let decision = CameraRawPreviewDecision(
                requestID: job.requestID,
                latestRequestID: edit.latestRequestID,
                layerID: job.layerID ?? edit.layerID,
                activeLayerID: edit.layerID,
                sourceRevision: job.sourceRevision,
                activeSourceRevision: edit.previewSourceVersion,
                previewEnabled: edit.preview || edit.kind.isAutomatic,
                committing: edit.committing,
                cancelled: Task.isCancelled,
                editStillOpen: true,
                newerPending: edit.pending != nil,
                gradePixelWidth: job.gradePixelWidth,
                gradePixelHeight: job.gradePixelHeight,
                activeGradePixelWidth: edit.activeGradePixelWidth,
                activeGradePixelHeight: edit.activeGradePixelHeight)
            // Camera Raw refuses an obsolete result. Other filters keep the previous presentation rule.
            let present = job.kind == .cameraRaw
                ? decision.shouldPresent
                : (edit.preview || edit.kind.isAutomatic) && (current || !edit.kind.isAutomatic) && !edit.committing && !Task.isCancelled
            if present {
                edit.previewError = result.2
                if let scope = result.1 { edit.cameraRawScope = scope }
                edit.preparedPreview = result.0
                edit.preparedTransform = result.4
                edit.preparedSettings = job.kind == .cameraRaw || current ? job.settings : nil
                edit.preparedIsDiagnostic = job.diagnosticOverlay
                trace?.disposition = .presented
                if trace?.outputIdentity == nil {
                    trace?.outputIdentity = result.0.map { "\(ObjectIdentifier($0))" }
                }
                let benchPreview = ProcessInfo.processInfo.environment["CAMERA_RAW_BENCHMARK"] == "1"
                    || ProcessInfo.processInfo.environment["TEST_RUNNER_CAMERA_RAW_BENCHMARK"] == "1"
                if benchPreview, job.kind == .cameraRaw {
                    // Worker time only. This is not drawable presentation: renderFilterPreview runs after this line
                    // and no GPU present is waited on here.
                    let now = CFAbsoluteTimeGetCurrent()
                    let queue = (result.5 - previewRequested) * 1000
                    let process = (now - result.5) * 1000
                    let control = edit.cameraRawControlChangedAt > 0
                        ? (edit.cameraRawPreviewRequestedAt - edit.cameraRawControlChangedAt) * 1000 : -1
                    fputs(String(format: "[BENCH] preview_worker_ms %.2f queue_ms %.2f process_ms %.2f control_to_request_ms %.2f request %llu\n",
                                 queue + process, queue, process, control, job.requestID), stderr)
                    CameraRawBenchmarkCorrelation.notePreviewPresented(requestID: job.requestID)
                }
                self.brushRevision += 1
            } else if job.kind == .cameraRaw {
                trace?.disposition = Task.isCancelled || edit.committing ? .cancelled : .discarded
            }
            if let trace { edit.remember(trace) }
            self.renderFilterPreview(edit)
            FilterPreviewTesting.didSettle?(job.requestID)
        }
    }

    func cancelFilter() {
        // A filter color still being picked goes with the panel.
        if case .gradientMap = colorPicker?.target { closeColorPicker(commit: false) }
        if case .vignette = colorPicker?.target { closeColorPicker(commit: false) }
        if case .rimLight = colorPicker?.target { closeColorPicker(commit: false) }
        if case .volumetricLight = colorPicker?.target { closeColorPicker(commit: false) }
        if case .dither = colorPicker?.target { closeColorPicker(commit: false) }
        if finishAdjustmentEditing(commit: false) { return }
        guard let edit = filterEdit, !edit.committing else { return }
        // A Camera Raw correction-stack node edit is cancelled without touching
        // the node or the document.
        if edit.kind == .cameraRaw, edit.cameraRawTargetNodeID != nil {
            cancelCameraRawNodeEdit()
            return
        }
        edit.previewTask?.cancel()
        if edit.kind == .cameraRaw, edit.previewJob.cameraRawUsesGPU {
            Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() }
        }
        filterEdit = nil
        brushRevision += 1
    }

    func commitFilter() async {
        if case .gradientMap = colorPicker?.target { closeColorPicker(commit: true) }
        if case .vignette = colorPicker?.target { closeColorPicker(commit: true) }
        if case .rimLight = colorPicker?.target { closeColorPicker(commit: true) }
        if case .dither = colorPicker?.target { closeColorPicker(commit: true) }
        if finishAdjustmentEditing(commit: true) { return }
        guard let edit = filterEdit, !edit.committing else { return }
        // A number still sitting in a text field is part of the grade, even if Return was not pressed.
        edit.numericInputs.flush()
        if edit.kind == .cameraRaw, !edit.hasValidLensBlurDepthForCommit {
            brushError = "Depth Focus needs a depth estimate for this picture. Prepare the depth model or wait until it finishes."
            return
        }

        // A Camera Raw correction-stack node edit commits back to the node
        // (one undo entry) rather than painting the layer destructively.
        if edit.kind == .cameraRaw, edit.cameraRawTargetNodeID != nil {
            let committed = commitCameraRawNodeEdit()
            if !committed { brushError = "Could not commit the Camera Raw correction." }
            return
        }

        if edit.kind.isAutomatic {
            await edit.previewTask?.value
            guard filterEdit === edit, !edit.committing, edit.preparedPreview != nil, edit.previewError == nil else { return }
            // Remove Background masks from the full-size image, so a preview made at preview size is fine to discard.
        }
        // A hidden Camera Raw group is absent from the layer. Remember that rendered grade, including
        // when every remaining amount is zero, so the next open does not put the hidden sliders back.
        let rendered = edit.renderSettings()
        if edit.kind == .cameraRaw { filterSettings = rendered }
        // No distortion to remove: close as Cancel does, without an undo step.
        if (edit.kind == .lensCorrection && edit.settings.distortion == 0)
            || (edit.kind == .vignette && edit.settings.vignetteAmount == 0)
            || (edit.kind == .bloomGlow && edit.settings.bloomAmount == 0)
            || (edit.kind == .sharpen && edit.settings.sharpenAmount == 0)
            || (edit.kind == .reduceNoise && edit.settings.reduceNoiseLuminance == 0 && edit.settings.reduceNoiseColor == 0)
            || (edit.kind == .lensEffects && edit.settings.lens.isIdentity)
            || (edit.kind == .rimLight && edit.settings.rimLight.isIdentity)
            || (edit.kind == .volumetricLight && edit.settings.volumetric.isIdentity)
            || (edit.kind == .tonalContrast && (edit.settings.tonalAmount == 0 ||
                (edit.settings.tonalShadows == 0 && edit.settings.tonalMidtones == 0 && edit.settings.tonalHighlights == 0)))
            || (edit.kind == .exposure && edit.settings.exposure == ExposureSettings())
            || (edit.kind == .grain && edit.settings.grain.amount == 0)
            || (edit.kind == .cameraRaw && rendered.cameraRaw.isIdentity) { cancelFilter(); return }
        edit.committing = true
        edit.latestRequestID &+= 1
        edit.previewTask?.cancel()
        if edit.kind != .cameraRaw { filterSettings = edit.settings }
        if edit.kind.repeatsAsLastFilter { lastFilter = edit.kind }
        isProjectBusy = true
        // The preview stays up until the result is on the layer, so the canvas never flashes the original.
        defer {
            filterEdit = nil; isProjectBusy = false; brushRevision += 1
            if edit.kind == .cameraRaw, edit.previewJob.cameraRawUsesGPU {
                Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() }
            }
        }
        // Remove Background masks the background out rather than erasing it, so it can be brought back at any time
        // by painting the mask, disabling it, or deleting it.
        if edit.kind == .removeBackground { await commitBackgroundMask(edit); return }
        // A blur that keeps the layer's transparency has no use for room around it (opening the panel may have made
        // some for the blur it started with): it's applied to the layer as it was, which leaves its size alone.
        let keepsOutline = edit.kind == .gaussianBlur && edit.settings.preserveTransparency
        let mapping = keepsOutline
            ? BrushRaster.pixelToDocument(edit.transform, width: edit.original.image.width, height: edit.original.image.height)
            : edit.mapping
        var job = FilterJob(kind: edit.kind, image: keepsOutline ? edit.original.image : edit.grownImage ?? edit.original.image,
                            settings: edit.renderSettings(), scale: 1, selection: edit.selection, mapping: mapping, seed: edit.seed)
        if edit.kind == .cameraRaw, let deep = try? DeepLayer.flattened(edit.original) {
            job.deepGradeSource = deep
        }
        if edit.kind == .cameraRaw {
            let trace = CameraRawRenderTrace(id: edit.latestRequestID, purpose: .commit)
            trace.documentID = document?.id
            trace.layerID = edit.layerID
            trace.sourceRevision = edit.previewSourceVersion
            trace.settingsRevision = edit.settingsRevision
            trace.settings = job.settings.cameraRaw
            trace.wantsChecksums = ProcessInfo.processInfo.environment["CAMERA_RAW_TRACE_CHECKSUM"] == "1"
            job.trace = trace
        }
        job.canvas = edit.canvas
        job.canvasSides = edit.canvasSides
        if edit.kind == .cameraRaw {
            job.lensMetadata = edit.lensMetadata
            job.lensfunDatabase = edit.lensfunDatabase
            job.lensPolicySource = edit.lensCorrectionSource
            job.appleCorrectionActive = edit.appleLensCorrectionActive
            // Depth Focus uses the canonical estimate the cache holds, independent of canvas zoom.
            if edit.settings.cameraRaw.optics.lensBlur.needsDepth { job.lensBlurDepth = edit.lensBlurDepth }
        }
        let cached = edit.kind.isAutomatic && edit.preparedSettings == edit.settings ? edit.preparedPreview : nil
        let baseTransform = edit.transform
        do {
            let grown = keepsOutline ? nil : edit.grownTransform
            let spreads = edit.kind == .gaussianBlur || edit.kind == .motionBlur || edit.kind == .progressiveBlur || edit.kind == .bloomGlow
            // A 16-bit layer runs the filter on its 16-bit pixels, padded as the 8-bit ones were (`DeepLayer.run`).
            // These work on the 8-bit pixels instead, and the layer is made 16-bit again after (`keepLayerDepths`):
            // Content-Aware Fill makes new pixels from scratch; Dither's result is a few levels by design (three runs read
            // between would mix its patterns into colors); Remove Background would find the subject three times over.
            let rasterizes = edit.kind == .contentAwareFill || edit.kind == .dither || edit.kind == .removeBackground
            let deep = rasterizes ? nil : try DeepLayer.flattened(edit.original)
            let deepGrid = keepsOutline ? nil : edit.grownImage.flatMap { grownImage in
                edit.grownInside.map { (size: CGSize(width: grownImage.width, height: grownImage.height), inside: $0) }
            }
            let made = try await Task.detached(priority: .userInitiated) { () -> (asset: ImportedImage, transform: LayerTransform?) in
                // Exposure on an HDR layer, exactly: turned down, it brings highlights into view.
                if let deep, DeepLayer.isHDR(deep), job.kind == .exposure {
                    var result = try DeepLayer.exposure(deep, job.settings.exposure)
                    if let selection = job.selection {
                        result = try PixelAdjust.blend(result, over: deep, through: selection, pixelToDocument: job.mapping,
                                                       isMask: false, sixteenBit: true)
                    }
                    return (try DeepLayer.asset(result, name: job.kind.rawValue), grown)
                }
                if let deep, let lookup = job.kind.sixteenBitLookup(job.settings) {
                    // Channels that mix go through the adjustment's color lookup at 16 bits.
                    var result = try DeepLayer.lookup(deep, cube: lookup.cube, dimension: lookup.dimension)
                    if let selection = job.selection {
                        result = try PixelAdjust.blend(result, over: deep, through: selection, pixelToDocument: job.mapping,
                                                       isMask: false, sixteenBit: true)
                    }
                    return (try DeepLayer.asset(result, name: job.kind.rawValue), grown)
                }
                if let deep {
                    // Expand on 16-bit/HDR is refused (renderSettings already coerces Keep Original Size). Preserve
                    // precision through DeepLayer.run; never commit an 8-bit expanded substitute.
                    let input = try deepGrid.map { try DeepLayer.padded(deep, to: $0.size, inside: $0.inside) } ?? deep
                    var keepSettings = job.settings
                    if job.kind == .cameraRaw, keepSettings.cameraRaw.geometry.framingMode == .expandToFit {
                        let expandPlan = CameraRawGradePlan.make(
                            settings: keepSettings.cameraRaw, hasSelection: job.selection != nil,
                            lensfunSelected: job.lensfunDatabase != nil
                                && keepSettings.cameraRaw.optics.lensProfile.provider == .lensfun,
                            sourceIsHDR: DeepLayer.isHDR(input))
                        if expandPlan.route == .legacy8 {
                            keepSettings.cameraRaw.geometry.framingMode = .keepOriginalSize
                        }
                    }
                    var runJob = FilterJob(kind: job.kind, image: job.image, settings: keepSettings, scale: job.scale,
                                           selection: job.selection, mapping: job.mapping, seed: job.seed)
                    runJob.canvas = job.canvas
                    runJob.canvasSides = job.canvasSides
                    runJob.deepGradeSource = job.deepGradeSource
                    runJob.cameraRawBrightness = job.cameraRawBrightness
                    runJob.cameraRawUsesGPU = job.cameraRawUsesGPU
                    runJob.lensMetadata = job.lensMetadata
                    runJob.lensfunDatabase = job.lensfunDatabase
                    runJob.lensPolicySource = job.lensPolicySource
                    runJob.appleCorrectionActive = job.appleCorrectionActive
                    runJob.trace = job.trace
                    var result: CGImage
                    let gradePlan = CameraRawGradePlan.make(
                        settings: runJob.settings.cameraRaw, hasSelection: runJob.selection != nil,
                        lensfunSelected: runJob.lensfunDatabase != nil && runJob.settings.cameraRaw.optics.lensProfile.provider == .lensfun,
                        sourceIsHDR: DeepLayer.isHDR(input))
                    if runJob.kind == .cameraRaw {
                        let line: String
                        switch gradePlan.route {
                        case .native16: line = "[CameraRaw] route native16\n"
                        case .nativeHDR: line = gradePlan.legacyReason.map { "[CameraRaw] route nativeHDR unsupported \($0)\n" }
                            ?? "[CameraRaw] route nativeHDR\n"
                        case .legacy8: line = "[CameraRaw] route legacy8 \(gradePlan.legacyReason ?? "")\n"
                        }
                        fputs(line, stderr)
                        fflush(stderr)
                    }
                    runJob.trace?.route = gradePlan.route.rawValue
                    runJob.trace?.legacyReason = gradePlan.legacyReason
                    if runJob.kind == .cameraRaw,
                       let deepGrade = runJob.deepGradeSource ?? Optional(input),
                       gradePlan.route == .nativeHDR, gradePlan.legacyReason == nil {
                        let graded = try runJob.settings.cameraRaw.applyNativeHDRGradeReturningExpansion(
                            deepGrade, scale: runJob.scale, seed: runJob.seed,
                            brightness: runJob.cameraRawBrightness, lensBlurDepth: runJob.lensBlurDepth,
                            lensMetadata: runJob.lensMetadata, lensfunDatabase: runJob.lensfunDatabase,
                            policySource: runJob.lensPolicySource, appleCorrectionActive: runJob.appleCorrectionActive,
                            selection: runJob.selection, pixelToDocument: runJob.mapping,
                            trace: runJob.trace).image
                        result = graded
                    } else if runJob.kind == .cameraRaw, gradePlan.route == .nativeHDR, gradePlan.legacyReason != nil {
                        throw LayerCorrectionError.unsupported(
                            "HDR Camera Raw does not support \(gradePlan.legacyReason ?? "this configuration").")
                    } else if runJob.kind == .cameraRaw,
                       let deepGrade = runJob.deepGradeSource ?? Optional(input),
                       gradePlan.route == .native16 {
                        var graded = try runJob.settings.cameraRaw.applyNativeSixteenBitGrade(
                            deepGrade, scale: runJob.scale, seed: runJob.seed,
                            brightness: runJob.cameraRawBrightness, lensBlurDepth: runJob.lensBlurDepth,
                            lensMetadata: runJob.lensMetadata, lensfunDatabase: runJob.lensfunDatabase,
                            policySource: runJob.lensPolicySource, appleCorrectionActive: runJob.appleCorrectionActive,
                            trace: runJob.trace)
                        if let selection = runJob.selection {
                            graded = try PixelAdjust.blend(graded, over: deepGrade, through: selection,
                                                           pixelToDocument: runJob.mapping, isMask: false, sixteenBit: true)
                        }
                        result = graded
                    } else if runJob.kind.runsAtSixteenBits {
                        var run = runJob
                        run.image = input
                        run.sixteenBit = true
                        result = try PixelFilter.run(run)
                    } else {
                        result = try DeepLayer.run(input, mixesChannels: runJob.kind.mixesChannels) { half in
                            var run = runJob
                            run.image = half
                            return try PixelFilter.run(run)
                        }
                    }
                    var placed = grown
                    if spreads, let grown, let crop = try PixelFilter.trimCrop(try DeepLayer.dithered(result)),
                       let cropped = result.cropping(to: crop) {
                        placed = PixelFilter.trimmedTransform(grown, crop: crop, width: result.width, height: result.height)
                        result = cropped
                    }
                    let asset = DeepLayer.isHDR(result)
                        ? try DeepLayer.wideAsset(result, name: runJob.kind.rawValue)
                        : try DeepLayer.asset(result, name: runJob.kind.rawValue)
                    return (asset, placed)
                }
                let rendered = try cached.map { (image: $0, geometryExpansion: nil as CameraRawGeometryExpansion?) }
                    ?? PixelFilter.runResult(job)
                var image = rendered.image
                var placed = rendered.geometryExpansion?.layerTransform(from: baseTransform) ?? grown
                if spreads, let grown {
                    let trimmed = try PixelFilter.trimmed(image, placed: grown)
                    image = trimmed.image
                    placed = trimmed.transform
                }
                return (ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: job.kind.rawValue), placed)
            }.value
            let asset = made.asset
            guard let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }),
                  let current = document?.layers[index],
                  displayedAsset(for: current)?.image === edit.original.image || (edit.startedEmpty && current.asset == nil),
                  pixelEditTransformMatches(current, transform: edit.transform) else {
                job.trace?.disposition = .discarded
                lastCameraRawCommitTrace = job.trace
                return
            }
            job.trace?.disposition = .committed
            if job.trace?.outputIdentity == nil {
                job.trace?.outputIdentity = "\(ObjectIdentifier(asset.image))"
            }
            job.trace?.logAcceptedFields()
            lastCameraRawCommitTrace = job.trace
            // A grown / expanded layer's mask (covering the old grid) is carried onto the new one.
            var mask = current.mask
            let placedTransform = made.transform ?? current.transform
            if current.gifAnimation == nil, placedTransform != current.transform,
               let owned = current.mask, owned.placement == nil,
               owned.asset.image.width > 1 || owned.asset.image.height > 1 {
                var enabled = owned
                enabled.isEnabled = true
                guard let carried = enabled.clipImage(placement: current.transform, over: placedTransform,
                                                      width: asset.image.width, height: asset.image.height) else { throw ExportError.render }
                mask = owned.replacing(try LayerMask.asset(from: carried))
            }
            let edited = try layerByEditingPixels(current, asset: asset, transform: placedTransform, mask: mask)
            beginEdit(edit.kind.rawValue)
            document?.layers[index] = edited
            endEdit()
        } catch { brushError = error.localizedDescription }
    }

    /// Remove Background as a layer mask: the subject stays white, the background black. A mask already on the layer
    /// (in the layer's own grid) is kept, hiding whatever either one hides; with a selection, only the selected part
    /// of the mask changes.
    private func commitBackgroundMask(_ edit: FilterEdit) async {
        let source = edit.original.image
        let current = document?.layers.first(where: { $0.id == edit.layerID })
        let existing = current?.mask.flatMap { owned in
            owned.placement == nil && owned.asset.image.width == source.width && owned.asset.image.height == source.height
                ? owned.asset.image : nil
        }
        let selection = edit.selection, mapping = edit.mapping, settings = edit.settings.normalized
        do {
            let made = try await Task.detached(priority: .userInitiated) { () -> CGImage in
                var mask = try SubjectRemoval.subjectMask(source, under: existing, settings: settings)
                if let selection, let base = existing {
                    mask = try PixelAdjust.blend(mask, over: base, through: selection, pixelToDocument: mapping, isMask: true)
                } else if let selection {
                    let white = try BrushRaster.context(width: source.width, height: source.height, mask: true)
                    white.setFillColor(gray: 1, alpha: 1)
                    white.fill(CGRect(x: 0, y: 0, width: source.width, height: source.height))
                    guard let opaque = white.makeImage() else { throw ExportError.render }
                    mask = try PixelAdjust.blend(mask, over: opaque, through: selection, pixelToDocument: mapping, isMask: true)
                }
                return mask
            }.value
            guard let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }),
                  let layer = document?.layers[index], displayedAsset(for: layer)?.image === edit.original.image,
                  pixelEditTransformMatches(layer, transform: edit.transform) else { return }
            let asset = try LayerMask.asset(from: made)
            beginEdit(edit.kind.rawValue)
            document?.layers[index].mask = layer.mask.map { $0.replacing(asset) } ?? LayerMask(asset: asset)
            document?.layers[index].mask?.isEnabled = true
            isMaskSelected = true
            endEdit()
        } catch { brushError = error.localizedDescription }
    }
}

// MARK: - Lens correction policy

extension FilterEdit {
    /// What the layer's pixels are, as far as lens correction goes, so the panel can say whether a profile may be
    /// applied without correcting the same distortion twice.
    ///
    /// A RAW that Compositor still holds the bytes for can be developed again with the decoder's lens correction
    /// switched off. One that was developed and baked cannot: whatever the decoder did is in its pixels. Anything
    /// that is not a RAW may already carry the camera's own correction, which no metadata here can rule out.
    var lensCorrectionSource: CameraRawLensCorrectionPolicy.Source {
        guard let raw = rawDevelopment else { return .renderedImage }
        // Retained RAW bytes: the decoder can run again, so its correction is still a choice.
        return raw.source.rawData.isEmpty ? .previouslyDevelopedRaw : .redevelopableRaw
    }

    /// Whether Apple's correction is in these pixels right now. Read from the layer's RAW development settings, so a
    /// baked develop is reported as baked rather than as still being a choice.
    var appleLensCorrectionActive: Bool {
        rawDevelopment?.settings.lensCorrection ?? false
    }

    /// The policy the panel explains, for the provider in the current settings.
    var lensCorrectionPolicy: CameraRawLensCorrectionPolicy {
        CameraRawLensCorrectionPolicy(
            source: lensCorrectionSource,
            provider: settings.cameraRaw.optics.lensProfile.provider,
            appleCorrectionActive: appleLensCorrectionActive,
            manualAdjustmentsActive: settings.cameraRaw.optics.adjusts)
    }
}
