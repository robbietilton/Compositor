import CoreImage

/// Filter › Retro Print. The screen and plate offsets are measured in layer pixels.
nonisolated struct RetroPrintSettings: Equatable, Sendable {
    static let dotRange: ClosedRange<Double> = 3...48
    static let separationRange: ClosedRange<Double> = 0...8
    var dotSize: Double = 8.5
    var ink: Double = 65
    var grain: Double = 55
    var separation: Double = 1.2
    var distress: Double = 30
    var glow: Double = 45

    var isIdentity: Bool { ink == 0 && grain == 0 && separation == 0 && distress == 0 && glow == 0 }

    var normalized: Self {
        let defaults = Self()
        return Self(dotSize: ImageAdjustmentPixels.clamp(dotSize, Self.dotRange, defaults.dotSize),
                    ink: ImageAdjustmentPixels.clamp(ink, 0...100, defaults.ink),
                    grain: ImageAdjustmentPixels.clamp(grain, 0...100, defaults.grain),
                    separation: ImageAdjustmentPixels.clamp(separation, Self.separationRange, defaults.separation),
                    distress: ImageAdjustmentPixels.clamp(distress, 0...100, defaults.distress),
                    glow: ImageAdjustmentPixels.clamp(glow, 0...100, defaults.glow))
    }

    func apply(_ image: CGImage, seed: UInt32) throws -> CGImage {
        let settings = normalized
        guard !settings.isIdentity else { return image }
        let context = try BrushRaster.copy(image)
        if settings.glow > 0 {
            // Diffuse just the highlights under the screen. Some of the light takes on the warm paper color.
            let lights = CIImage(cgImage: image).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 12])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.95, y: 0.15, z: 0.10, w: 0),
                    "inputGVector": CIVector(x: 0.48, y: 0.65, z: 0.08, w: 0),
                    "inputBVector": CIVector(x: 0.30, y: 0.17, z: 0.57, w: 0)
                ])
            let radius = max(1, Double(max(image.width, image.height)) * 0.0075)
            try PixelFilter.addGlow(to: context, from: lights, sigma: radius, amount: settings.glow / 100 * 2.5)
        }
        guard let pixels = context.data else { throw ExportError.render }
        retro_print_apply(pixels.assumingMemoryBound(to: UInt8.self), image.width, image.height, context.bytesPerRow,
                          Float(settings.dotSize), Float(settings.ink / 100), Float(settings.grain / 100),
                          Float(settings.separation), Float(settings.distress / 100), seed)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }
}
