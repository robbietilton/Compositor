import CoreGraphics

/// Each pass reads the light before the stroke. Only the brightness and alpha guide the paint:
/// the stroke can live on a separate Normal layer without copying the artwork's colors.
nonisolated struct LightBrush {
    private let tones: [UInt16]
    private let transparent: [UInt16]

    /// Middle gray is neutral, including either nearest 8-bit gray.
    static func strength(_ settings: BrushSettings) -> CGFloat {
        let high = max(settings.red, settings.green, settings.blue)
        let low = min(settings.red, settings.green, settings.blue)
        let strength = max(abs(2 * high - 1), (high - low) / max(0.5, high))
        return strength < 0.005 ? 0 : min(1, strength)
    }

    init(_ settings: BrushSettings) {
        let high = max(settings.red, settings.green, settings.blue)
        let low = min(settings.red, settings.green, settings.blue)
        let power = Self.strength(settings) * settings.opacity
        // Ease through the middle of the picker to avoid switching abruptly between dodge and burn.
        let t = min(1, max(0, (high - 0.4) / 0.2))
        let dodge = t * t * (3 - 2 * t)
        let bright = power * dodge, dark = power * (1 - dodge)
        // Premultiplied RGBA with eight fractional bits, dithered once when the stroke is drawn.
        func table(_ color: (CGFloat) -> SIMD4<Double>) -> [UInt16] {
            var rgba = [UInt16]()
            rgba.reserveCapacity(256 * 4)
            for level in 0...255 {
                let pixel = color(CGFloat(level) / 255)
                for channel in 0..<4 {
                    rgba.append(UInt16((min(1, max(0, pixel[channel])) * 255 * 256).rounded()))
                }
            }
            return rgba
        }
        let white = SIMD4<Double>(repeating: 1)
        let rgb = SIMD4<Double>(settings.red, settings.green, settings.blue, 0)
        let tint = SIMD4<Double>(high, high, high, 0) - rgb
        let shadeScale = max(0.55, high)
        let shadow = SIMD4<Double>((settings.red - low) / shadeScale, (settings.green - low) / shadeScale,
                                   (settings.blue - low) / shadeScale, 1)
        tones = table { y in
            // White and black push midtones in opposite directions, tapering at both ends.
            // A colored light can also reach into the shadows, then loses its tint as it blooms.
            let room = 1 - y
            let lift = bright * (0.01 + 0.80 * y + 0.18 * (high - low) * room * room)
            let burn = dark * (0.01 + 0.80 * room)
            let lightColor = white - tint * (room * (1 - 0.35 * y * y))
            let shadeColor = shadow * SIMD4<Double>(y, y, y, 1)
            return lightColor * lift + shadeColor * burn
        }
        transparent = table { c in
            // With no artwork to light, paint a soft colored glow or shadow. Coverage shapes the core.
            let halo = bright * 0.22 * c
            let core = bright * 0.34 * c * c * c * c * c * c
            return (white - tint) * halo + white * core + shadow * (dark * 0.70 * c)
        }
    }

    /// Two bytes per pixel for the lifetime of a touched tile. Reused for previews and the 16-bit commit.
    static func sample(_ context: CGContext) throws -> [UInt16] {
        guard let data = context.data else { throw ExportError.render }
        var map = [UInt16](repeating: 0, count: context.width * context.height)
        brush_light_tones(data.assumingMemoryBound(to: UInt8.self), context.bytesPerRow, &map, context.width, context.height)
        return map
    }

    func draw(_ coverage: CGContext, sample: [UInt16], in context: CGContext) throws {
        let width = coverage.width, height = coverage.height
        let paint = try BrushRaster.context(width: width, height: height, mask: false)
        guard sample.count == width * height, let source = coverage.data, let dest = paint.data else { throw ExportError.render }
        withExtendedLifetime(coverage) {
            brush_light_paint(source.assumingMemoryBound(to: UInt8.self), coverage.bytesPerRow, sample, tones, transparent,
                              dest.assumingMemoryBound(to: UInt8.self), paint.bytesPerRow, width, height)
        }
        guard let image = paint.makeImage() else { throw ExportError.render }
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.restoreGState()
    }
}

extension EditorSession {
    /// Draw just the layers visible through the target. A plain target's own tile is already available
    /// at its native resolution, including any earlier strokes that haven't been flattened.
    func lightSampler(_ document: CanvasDocument, through target: ImageLayer) -> ((CGContext, CGAffineTransform, CGImage?) -> Void)? {
        let order = document.hierarchy.drawn
        guard let index = order.firstIndex(of: target.id) else { return nil }
        let plain = target.parentID == nil && target.mask == nil && target.maskSourceID == nil
            && target.opacity == 1 && target.blendMode == .normal && target.effects == nil
        if plain && index == 0 { return nil }
        let included = Set(order.prefix(plain ? index : index + 1))
        var sample = document
        sample.layers.removeAll { !$0.isGroup && !included.contains($0.id) }
        return { [weak self] context, documentToTile, base in
            context.saveGState()
            context.concatenate(documentToTile)
            self?.drawLiveComposite(sample, in: context)
            context.restoreGState()
            if plain, let base {
                context.saveGState()
                context.translateBy(x: 0, y: CGFloat(base.height))
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .none
                context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
                context.restoreGState()
            }
        }
    }

    var lightBrushAction: String {
        if LightBrush.strength(brushSettings) == 0 { return "Neutral" }
        let brightness = max(brushSettings.red, brushSettings.green, brushSettings.blue)
        return brightness > 0.5 ? "Dodge" : "Burn"
    }
}
