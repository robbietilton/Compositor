import CoreGraphics

/// One translucent stroke on any layer. The tip has a broad colored halo and a smaller, paler
/// center. Dark colors cast a soft shadow. Neither needs to read the artwork under the brush.
nonisolated struct LightBrush {
    private let table: [UInt16]

    /// Middle gray is neutral, including either nearest 8-bit gray. A saturated midtone still has a tint.
    static func strength(_ settings: BrushSettings) -> CGFloat {
        let high = max(settings.red, settings.green, settings.blue)
        let low = min(settings.red, settings.green, settings.blue)
        let strength = max(abs(2 * high - 1), high - low)
        return strength < 0.005 ? 0 : min(1, strength)
    }

    init(_ settings: BrushSettings) {
        let high = max(settings.red, settings.green, settings.blue)
        let low = min(settings.red, settings.green, settings.blue)
        let power = Self.strength(settings) * settings.opacity
        // Ease between shade and glow so a small change in the picker can't flip the effect abruptly.
        let t = min(1, max(0, (high - 0.35) / 0.3))
        let glow = t * t * (3 - 2 * t)
        // Keep eight fractional bits until the last step so low-opacity halos can fade smoothly.
        func fixed(_ value: CGFloat) -> UInt16 { UInt16((min(1, max(0, value)) * 255 * 256).rounded()) }
        var rgba = [UInt16]()
        rgba.reserveCapacity(256 * 4)
        for level in 0...255 {
            let c = CGFloat(level) / 255
            let halo = power * glow * 0.20 * c
            let core = power * glow * 0.30 * c * c * c * c * c * c
            let shade = power * (1 - glow) * 0.70 * c
            func channel(_ value: CGFloat) -> UInt16 {
                let tint = value + (1 - high)
                return fixed(halo * tint + core + shade * (value - low))
            }
            rgba.append(channel(settings.red))
            rgba.append(channel(settings.green))
            rgba.append(channel(settings.blue))
            rgba.append(fixed(halo + core + shade))
        }
        table = rgba
    }

    /// The preview and 16-bit commit both draw this paint through their existing selection clip.
    func draw(_ coverage: CGContext, in context: CGContext) throws {
        let width = coverage.width, height = coverage.height
        let paint = try BrushRaster.context(width: width, height: height, mask: false)
        guard let source = coverage.data, let dest = paint.data else { throw ExportError.render }
        withExtendedLifetime(coverage) {
            brush_light_paint(source.assumingMemoryBound(to: UInt8.self), coverage.bytesPerRow, table,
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
    var lightBrushAction: String {
        if LightBrush.strength(brushSettings) == 0 { return "Neutral" }
        let brightness = max(brushSettings.red, brushSettings.green, brushSettings.blue)
        return brightness > 0.5 ? "Glow" : "Shade"
    }
}
