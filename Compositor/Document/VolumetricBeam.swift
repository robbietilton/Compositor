import CoreImage
import Foundation
import simd

/// Filter › Volumetric Beam: a light placed in space behind the layer shines through it, as through a stained-glass
/// window, into hazy air in front of it. Every pixel that isn't clear lets the light through, colored by that pixel,
/// and the beams it makes travel on toward the viewer, seen in perspective. The light is placed on a hemisphere behind
/// the canvas, around its middle: turned by two angles, around the canvas's x axis and its y axis, and `distance` out
/// from the middle. Every length is in the document's pixels, not a share of the canvas, so the beams look the same
/// however big the canvas is.
nonisolated struct VolumetricBeamSettings: Equatable, Sendable {
    /// Where the light is on the hemisphere behind the canvas, in degrees, −85 to 85: turned up (positive) or down
    /// around the canvas's x axis, and right (positive) or left around its y axis. Each is the angle the light is at
    /// seen along that axis, from straight behind the canvas's middle: so 85 and 85 put it far up and to the right,
    /// low over the canvas's corner.
    var angleAroundX: Double = 15
    var angleAroundY: Double = 0
    /// How far from the canvas's middle the light is, 10–10,000 pixels, or infinitely far: near, the rays leave the
    /// layer at steep angles and fan out wide; far, they run nearly parallel, and infinitely far, exactly parallel, as
    /// sunlight does.
    var distance: Double = 400
    /// How thick the air is, 0–500%: how much of the beams' light it catches.
    var haze: Double = 50
    /// How bright the beams are, 0–300%. The layer itself glows as it's painted, with the light of the beams in front of
    /// it added.
    var intensity: Double = 100
    /// How far the rays carry past the layer before the haze takes them, along their own way, 5–5,000 pixels.
    var reach: Double = 300
    /// How much of the rays' light the haze diverts off their paths by the time they've gone Reach past the layer,
    /// 0–500%, in step with how far they've gone: at 100% a tenth of it a tenth of the way, and all of it by Reach; at
    /// 200%, all of it halfway. The light they lose bounces between the haze's particles onto the air around them, so the
    /// beams melt into the glow. At 0 they stay sharp all the way.
    var diffusion: Double = 30
    /// Diffusion Smoothness: Diffusion's light is traced along random paths, and this is how many, 1–128, each step
    /// follows. More look smoother and take longer. The preview follows one, unless it's at full quality.
    var paths: Double = 8
    /// Keep Color in Highlights. On, each color channel stops at full on its own, so the brightest beams keep their
    /// color. Off, light past what its brightest channel can show spills into the others, so it fades evenly toward
    /// white, as light too bright for film does.
    var keepsColor = false
    /// How big the light is, 0–1,000 pixels across: a disk facing the canvas, 0 a point. The nearer
    /// it is, the bigger it looks from the layer, and the softer and wider the beams' edges grow as they go.
    var lightSize: Double = 0
    /// Light Smoothness: how many points on a Light Size light each step's rays come from, 1–128. More make the beams'
    /// soft edges smoother and take longer. The preview takes one, unless it's at full quality.
    var lightSamples: Double = 4
    /// The tone curve, as film's: light up to `shoulder` (a share of full) is shown as it is; past it, brighter light is
    /// compressed more and more, so it's never quite full, and `whitePoint` (times full) is shown 95% of the way from the shoulder to full. Between
    /// them the highlights keep their gradation, rather than all clipping to the same. A shoulder of 1 is a hard clip.
    /// Beam Tint: the light's color. The layer is colored glass, so what comes through is the two multiplied, channel by
    /// channel, as with real light: red light through green glass leaves almost nothing. The lit layer, the beams and
    /// Bloom all follow. White light leaves the layer's colors as they're painted.
    var tint = AdjustmentColor(red: 1, green: 1, blue: 1)
    /// Bloom, 0–200%: the layer's own light glows out around it, the beams' doesn't. Where the light is seen behind the
    /// layer it spills out through it, so that part glows much more, over the disk the light is seen as (Light Size)
    /// and by as much brighter as Intensity makes it.
    var bloom: Double = 0
    var shoulder: Double = 0.5
    var whitePoint: Double = 6

    var isIdentity: Bool { (haze == 0 || intensity == 0) && bloom == 0 }

    /// What Volumetric Beam starts from: the settings it was last applied with (OK), kept from one use of the app to the
    /// next; the defaults until it's been applied once.
    static var remembered: VolumetricBeamSettings {
        guard let stored = UserDefaults.standard.dictionary(forKey: rememberedKey) as? [String: Double] else {
            return VolumetricBeamSettings()
        }
        return VolumetricBeamSettings(stored: stored)
    }

    /// The light is infinitely far behind the layer, Light Distance at the top of its slider: its rays all run parallel.
    var isInfinitelyFar: Bool { distance == .infinity }

    static let distanceRange: ClosedRange<Double> = 10...10_000
    static let angleRange: ClosedRange<Double> = -85...85
    static let reachRange: ClosedRange<Double> = 5...5_000
    static let lightSizeRange: ClosedRange<Double> = 0...1_000

    var normalized: Self {
        var result = self
        result.distance = isInfinitelyFar ? .infinity : ImageAdjustmentPixels.clamp(distance, Self.distanceRange, 400)
        result.angleAroundX = ImageAdjustmentPixels.clamp(angleAroundX, Self.angleRange, 15)
        result.angleAroundY = ImageAdjustmentPixels.clamp(angleAroundY, Self.angleRange, 0)
        result.haze = ImageAdjustmentPixels.clamp(haze, 0...500, 50)
        result.intensity = ImageAdjustmentPixels.clamp(intensity, 0...300, 100)
        result.reach = ImageAdjustmentPixels.clamp(reach, Self.reachRange, 300)
        result.diffusion = ImageAdjustmentPixels.clamp(diffusion, 0...500, 30)
        result.paths = ImageAdjustmentPixels.clamp(paths, Self.pathsRange, 8).rounded()
        result.lightSize = ImageAdjustmentPixels.clamp(lightSize, Self.lightSizeRange, 0)
        result.lightSamples = ImageAdjustmentPixels.clamp(lightSamples, Self.samplesRange, 4).rounded()
        result.bloom = ImageAdjustmentPixels.clamp(bloom, 0...200, 0)
        if !tint.isValid { result.tint = AdjustmentColor(red: 1, green: 1, blue: 1) }
        result.shoulder = ImageAdjustmentPixels.clamp(shoulder, Self.shoulderRange, 0.5)
        result.whitePoint = min(Self.whitePointRange.upperBound,
                                max(Self.lowestWhitePoint(shoulder: result.shoulder),
                                    ImageAdjustmentPixels.clamp(whitePoint, Self.whitePointRange, 6)))
        return result
    }

    /// The beams at full Haze and Intensity: the share of the light through the layer the air scatters toward the viewer.
    static let fullStrength: Double = 2
    /// The length of beam, in pixels, that scatters `fullStrength` of its light toward the viewer.
    static let strengthLength: Double = 300
    /// How far in front of the canvas the viewer is, in pixels: the lens, which sets how strongly the beams fan out in
    /// perspective. Fixed, rather than a share of the canvas, so a bigger canvas doesn't change the beams.
    static let viewerDistance: Double = 2_000
    /// How far diverted light goes between the haze's particles on average, in pixels, from no Diffusion to 100% (and on
    /// past it, up to 500%): bouncing more, it goes farther before it's seen.
    static let diffusionHop: ClosedRange<Double> = 18...90
    static let pathsRange: ClosedRange<Double> = 1...128
    /// Bloom's glow: the sizes it's spread at (Gaussian sigmas, in pixels) and how much of it each takes.
    static let bloomSpreads: [(Double, CGFloat)] = [(4, 0.5), (16, 0.3), (48, 0.2)]
    /// Where the light is seen behind the layer, at full Intensity, it's this many times as bright as the layer's own
    /// light; over the disk it's seen as, or at least this far around, in pixels.
    static let fullSpill: Double = 6
    static let smallestSpill: Double = 12
    static let samplesRange: ClosedRange<Double> = 1...128
    static let shoulderRange: ClosedRange<Double> = 0.05...1
    static let whitePointRange: ClosedRange<Double> = 1...32

    // MARK: Tone curve
    //
    // Past the shoulder the curve is 1 − (1 + s/n)^−n of the way from the shoulder to full, s how far past the shoulder
    // the light is (in the shoulder's remaining room to full): it leaves the shoulder at the same slope it arrives, so no
    // band shows there, and `n` sets how slowly it nears full, found so that the white point lands 95% of the way. It's sharpest
    // as n grows, where it's 1 − e^−s: so the white point is never nearer the shoulder than e^−s = 5% allows.

    /// The nearest the white point can be to `shoulder`.
    static func lowestWhitePoint(shoulder: Double) -> Double {
        max(1, shoulder + 3.05 * (1 - shoulder))
    }

    /// The curve's `n` for these settings.
    var tail: Double {
        guard shoulder < 1 else { return 1 }
        let s = (whitePoint - shoulder) / (1 - shoulder)
        var low = 0.01, high = 10_000.0
        // (1 + s/n)^−n falls as n grows; find where it's 5%.
        for _ in 0..<60 {
            let n = sqrt(low * high)
            if pow(1 + s / n, -n) > 0.05 { low = n } else { high = n }
        }
        return sqrt(low * high)
    }

    /// How brightly light `brightness` times full is shown, as a share of full.
    func toned(_ brightness: Double, tail: Double) -> Double {
        guard shoulder < 1 else { return min(brightness, 1) }
        guard brightness > shoulder else { return max(0, brightness) }
        let s = (brightness - shoulder) / (1 - shoulder)
        return shoulder + (1 - shoulder) * (1 - pow(1 + s / tail, -tail))
    }

    /// Linear light as it's shown, as the GPU does it (`shown`): its brightest channel through the curve, keeping its
    /// color; or, unless it keeps its color, turned toward white by as much as the curve took off it.
    func shown(_ light: SIMD3<Double>, tail: Double) -> SIMD3<Double> {
        let brightest = max(light.x, max(light.y, light.z))
        guard brightest > 0 else { return .zero }
        let shown = toned(brightest, tail: tail)
        var hue = light / brightest
        if !keepsColor { hue += (SIMD3(repeating: 1) - hue) * (1 - shown / brightest) }
        return hue * shown
    }

    /// `image` (the layer's pixels, rows top-down from Core Image's top) lit from behind, with the beams in front of it.
    /// The canvas's `center` is in the image's pixels, rows top-down; `scale` is how many of them there are to a
    /// document pixel, for a preview made smaller.
    func apply(to image: CIImage, center: CGPoint, scale: CGFloat) throws -> CIImage {
        let settings = normalized
        guard !settings.isIdentity else { return image }
        return try MetalVolumetricBeam.beams(image, center: center, scale: scale, settings: settings)
            .cropped(to: image.extent)
    }

    // MARK: Where the light is

    /// The way from the canvas's middle to the light: x right, y up, z behind the canvas, away from the viewer.
    var direction: SIMD3<Double> {
        let toward = SIMD3(tan(angleAroundY * .pi / 180), tan(angleAroundX * .pi / 180), 1)
        return toward / simd_length(toward)
    }

    /// Where the light is over the canvas (rows down), and how far behind it, around `center`, in pixels `scale` to each
    /// of the document's. Nil infinitely far.
    func position(center: CGPoint, scale: Double = 1) -> (over: CGPoint, depth: Double)? {
        guard !isInfinitelyFar else { return nil }
        let way = direction, out = distance * scale
        return (CGPoint(x: center.x + way.x * out, y: center.y - way.y * out), way.z * out)
    }

    /// Where the viewer sees the light over the canvas: where the line from the viewer to it crosses the canvas.
    func seen(center: CGPoint, scale: Double = 1) -> CGPoint {
        let way = direction
        let along = SIMD2(way.x, way.y) / way.z
        let reach = Self.seenReach(depth: isInfinitelyFar ? .infinity : way.z * distance) * scale
        return CGPoint(x: center.x + along.x * reach, y: center.y - along.y * reach)
    }

    /// How far from the canvas's middle the light is seen, for each unit it leans out per unit behind: the light is
    /// `depth` behind the canvas and the viewer `viewerDistance` in front, so it's seen nearer the middle than it is.
    private static func seenReach(depth: Double) -> Double {
        depth == .infinity ? viewerDistance : depth * viewerDistance / (viewerDistance + depth)
    }

    /// Infinitely far, the light's a sun: as big in the sky as it is from the farthest Light Distance, so going on to
    /// infinity doesn't change it. This is how far it reaches out from its middle, per unit away (the tangent of half its
    /// angle across).
    var sunRadius: Double { lightSize / 2 / Self.distanceRange.upperBound }

    /// How big the light looks from the viewer, as a radius over the canvas, in document pixels.
    var seenRadius: Double {
        guard !isInfinitelyFar else { return sunRadius * Self.viewerDistance }
        let depth = direction.z * distance
        return lightSize / 2 * Self.viewerDistance / (Self.viewerDistance + depth)
    }

    /// The angles that put the light where the viewer sees it at `point` over the canvas (document coordinates), at its
    /// distance. As far out as the angles go, where the point is past what they reach.
    func angles(seeing point: CGPoint, center: CGPoint) -> (x: Double, y: Double) {
        let offset = SIMD2(point.x - center.x, center.y - point.y)
        let off = simd_length(offset)
        guard off > 1e-6 else { return (0, 0) }
        // How far it leans out per unit behind: how far out it's seen grows with it, and is found by halving.
        func seenAt(_ lean: Double) -> Double {
            Self.seenReach(depth: isInfinitelyFar ? .infinity : distance / (1 + lean * lean).squareRoot()) * lean
        }
        let most = tan(Self.angleRange.upperBound * .pi / 180) * (2.0).squareRoot()
        var low = 0.0, high = most
        if seenAt(high) <= off { low = high } else {
            for _ in 0..<50 {
                let lean = (low + high) / 2
                if seenAt(lean) < off { low = lean } else { high = lean }
            }
        }
        let lean = offset / off * low
        let range = Self.angleRange
        return (min(range.upperBound, max(range.lowerBound, atan(lean.y) * 180 / .pi)),
                min(range.upperBound, max(range.lowerBound, atan(lean.x) * 180 / .pi)))
    }
}

extension EditorSession {
    /// Volumetric Beam's light, turned on its hemisphere so the viewer sees it at `point` over the canvas (document
    /// coordinates), at the same distance.
    func moveVolumetricBeamLight(to point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .volumetricBeam, !edit.committing, let document else { return }
        var settings = edit.settings
        let angles = settings.volumetricBeam.angles(seeing: point, center: CGPoint(x: document.size.width / 2, y: document.size.height / 2))
        settings.volumetricBeam.angleAroundX = angles.x
        settings.volumetricBeam.angleAroundY = angles.y
        updateFilter(settings, preview: edit.preview)
    }

    /// Volumetric Beam's light, turned on its hemisphere: either angle, in degrees.
    func turnVolumetricBeamLight(aroundX: Double? = nil, aroundY: Double? = nil) {
        guard let edit = filterEdit, edit.kind == .volumetricBeam, !edit.committing else { return }
        var settings = edit.settings
        if let aroundX { settings.volumetricBeam.angleAroundX = aroundX }
        if let aroundY { settings.volumetricBeam.angleAroundY = aroundY }
        updateFilter(settings, preview: edit.preview)
    }

    /// Volumetric Beam's Full Quality Preview: the preview at full size and smoothness, as OK makes it.
    /// The mouse is dragging, or has let go: a Full Quality Preview drops to rough quality while it drags.
    func setVolumetricBeamInteracting(_ on: Bool) {
        guard let edit = filterEdit, edit.kind == .volumetricBeam, !edit.committing, edit.interacting != on else { return }
        let changes = edit.fullQualityPreview
        do { try edit.setInteracting(on) } catch { brushError = error.localizedDescription; return }
        guard changes else { return }
        if on {
            // A full quality render still under way would hold up the drag's rough previews, which wait for it: it's
            // dropped, and what's left of it skipped.
            edit.previewTask?.cancel()
            edit.previewTask = nil
            MetalVolumetricBeam.abandonRenders()
        }
        updateFilter(edit.settings, preview: edit.preview)
    }

    func setVolumetricBeamFullQualityPreview(_ on: Bool) {
        guard let edit = filterEdit, edit.kind == .volumetricBeam, !edit.committing else { return }
        do { try edit.setFullQualityPreview(on) } catch { brushError = error.localizedDescription; return }
        updateFilter(edit.settings, preview: edit.preview)
    }
}

extension VolumetricBeamSettings {
    fileprivate static let rememberedKey = "VolumetricBeamSettings"
    /// Keeps these settings for Volumetric Beam to start from next time, in this use of the app or a later one.
    func remember() {
        UserDefaults.standard.set(stored, forKey: Self.rememberedKey)
    }
    private static let storedKeys: [(String, WritableKeyPath<VolumetricBeamSettings, Double>)] = [
        ("angleAroundX", \.angleAroundX), ("angleAroundY", \.angleAroundY), ("haze", \.haze), ("intensity", \.intensity),
        ("reach", \.reach), ("diffusion", \.diffusion), ("paths", \.paths), ("lightSize", \.lightSize),
        ("lightSamples", \.lightSamples), ("bloom", \.bloom), ("shoulder", \.shoulder), ("whitePoint", \.whitePoint),
        ("tintRed", \.tint.red), ("tintGreen", \.tint.green), ("tintBlue", \.tint.blue),
    ]
    /// As a property list can hold them: an infinite distance as −1.
    private var stored: [String: Double] {
        var values = Dictionary(uniqueKeysWithValues: Self.storedKeys.map { ($0.0, self[keyPath: $0.1]) })
        values["distance"] = isInfinitelyFar ? -1 : distance
        values["keepsColor"] = keepsColor ? 1 : 0
        return values
    }
    fileprivate init(stored: [String: Double]) {
        self.init()
        for (key, path) in Self.storedKeys { if let value = stored[key] { self[keyPath: path] = value } }
        if let value = stored["distance"] { distance = value < 0 ? .infinity : value }
        if let value = stored["keepsColor"] { keepsColor = value != 0 }
        self = normalized
    }
}
