import AppKit
import CoreImage

/// Filter › Scanlines: the picture as a CRT draws it, in lines of light on a dark screen. The lines can bead into dots,
/// waver, rise with the picture's brightness into its shapes, stop below a threshold, and split their red and blue.
nonisolated struct ScanlinesSettings: Equatable, Sendable {
    static let lineSpacingRange: ClosedRange<Double> = 2...32
    static let wobbleRange: ClosedRange<Double> = 0...64
    static let displaceRange: ClosedRange<Double> = -100...100
    static let splitRange: ClosedRange<Double> = 0...16
    /// How far apart the lines are, in layer pixels.
    var lineSpacing: Double = 4
    /// How much of the gap a full-bright line fills, 5–100%; dimmer parts draw it thinner.
    var thickness: Double = 70
    /// 0–100%: light blooming around the lines.
    var glow: Double = 0
    /// 0–100%: tones darker than this break the lines into round dots, through dashes into the solid line above it.
    var dots: Double = 0
    /// Pixels the lines waver sideways, in a wave down the screen.
    var wobble: Double = 0
    /// Pixels a line rises where the picture under it is bright (or, negative, falls), so the lines swell into the
    /// picture's shapes, each hiding the lines behind it.
    var displace: Double = 0
    /// 0–100%: how far the brightness is smoothed before it displaces the lines, from sharp ridges to rounded hills.
    var smoothness: Double = 50
    /// 0–100%: tones darker than this draw no line, leaving the screen dark.
    var threshold: Double = 0
    /// Pixels the red and blue are moved apart, for colored fringes.
    var split: Double = 0
    /// −100…100: darker or lighter, and flatter or punchier, before the lines are drawn.
    var density: Double = 0
    var contrast: Double = 0
    /// 0–100%: how bright the lines are where the picture is black, as a CRT's brightness knob lifts its black.
    var blackLevel: Double = 0
    var colors: DitherColors = .blackWhite
    var dark = AdjustmentColor(red: 0, green: 0, blue: 0)
    var light = AdjustmentColor(red: 1, green: 1, blue: 1)

    var normalized: Self {
        var result = self
        result.lineSpacing = ImageAdjustmentPixels.clamp(lineSpacing, Self.lineSpacingRange, 4).rounded()
        result.thickness = ImageAdjustmentPixels.clamp(thickness, 5...100, 70)
        result.glow = ImageAdjustmentPixels.clamp(glow, 0...100, 0)
        result.dots = ImageAdjustmentPixels.clamp(dots, 0...100, 0)
        result.wobble = ImageAdjustmentPixels.clamp(wobble, Self.wobbleRange, 0)
        result.displace = ImageAdjustmentPixels.clamp(displace, Self.displaceRange, 0)
        result.smoothness = ImageAdjustmentPixels.clamp(smoothness, 0...100, 50)
        result.threshold = ImageAdjustmentPixels.clamp(threshold, 0...100, 0)
        result.split = ImageAdjustmentPixels.clamp(split, Self.splitRange, 0).rounded()
        result.density = ImageAdjustmentPixels.clamp(density, -100...100, 0)
        result.contrast = ImageAdjustmentPixels.clamp(contrast, -100...100, 0)
        result.blackLevel = ImageAdjustmentPixels.clamp(blackLevel, 0...100, 0)
        result.dark = dark.clamped
        result.light = light.clamped
        return result
    }

    func apply(_ image: CGImage) throws -> CGImage {
        let settings = normalized
        func bytes(_ color: AdjustmentColor) -> (UInt8, UInt8, UInt8) {
            (UInt8((color.red * 255).rounded()), UInt8((color.green * 255).rounded()), UInt8((color.blue * 255).rounded()))
        }
        let (dark, light) = settings.colors == .twoColors ? (bytes(settings.dark), bytes(settings.light)) : ((0, 0, 0), (255, 255, 255))
        var failed = false
        let drawn = try ImageAdjustmentPixels.run(image) { pixels, width, height, stride in
            var params = ScanlinesParams(spacing: Int32(settings.lineSpacing), thickness: Float(settings.thickness / 100),
                                         dots: Float(settings.dots / 100), wobble: Float(settings.wobble),
                                         displace: Float(settings.displace), threshold: Float(settings.threshold / 100),
                                         split: Float(settings.split), density: Float(settings.density / 100),
                                         contrast: Float(settings.contrast / 100), blackLevel: Float(settings.blackLevel / 100),
                                         smoothness: Float(settings.smoothness / 100), originalColors: settings.colors == .original ? 1 : 0,
                                         dark: dark, light: light)
            failed = scanlines_apply(pixels, width, height, stride, &params) == 0
        }
        if failed { throw ExportError.render }
        guard settings.glow > 0 else { return drawn }
        let result = try BrushRaster.copy(drawn)
        try PixelFilter.addGlow(to: result, from: CIImage(cgImage: drawn), sigma: settings.lineSpacing * 3 + 3,
                                amount: settings.glow / 100 * 2.5)
        guard let glowing = result.makeImage() else { throw ExportError.render }
        return glowing
    }
}
