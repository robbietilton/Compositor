import AppKit

/// The direct brush tabulates this once per stroke. A Light layer can have a different tint at every pixel.
nonisolated func litChannel(_ value: Double, tint: Double, brightest: Double, darkest: Double) -> Double {
    let amount = abs(2 * brightest - 1)
    if brightest < 0.5 {
        return value * min(1, 1 - 0.8 * amount + 0.8 * (tint - darkest))
    }
    if value >= 1 { return value }
    let strength = amount * tint / brightest
    // The last factor is the glow of the light itself, so a beam shows even over black.
    return 1 - pow(1 - value, 1 + 2 * strength) * (1 - 0.1 * strength)
}

/// What light, or shadow, of a color does to each level a pixel can have: more or less exposure, not a coat of the color,
/// so black stays near black, texture keeps its contrast, and bright spots ease into white instead of clipping.
nonisolated struct LightResponse<Level: FixedWidthInteger & UnsignedInteger> {
    private let tables: [[Level]]

    /// The color's brightness, its strongest channel, decides: light above the middle, shadow below, more the further
    /// from it. Its hue tints either.
    init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        let channels = [red, green, blue].map(Double.init), brightest = channels.max() ?? 0, darkest = channels.min() ?? 0
        let top = Double(Level.max)
        tables = channels.map { channel in
            (0...Int(Level.max)).map { level in
                let result = litChannel(Double(level) / top, tint: channel, brightest: brightest, darkest: darkest)
                return Level((min(1, max(0, result)) * top).rounded())
            }
        }
    }

    /// Lights opaque RGBA pixels.
    func apply(to data: UnsafeMutableRawPointer, stride: Int, width: Int, height: Int) {
        for channel in 0..<3 {
            tables[channel].withUnsafeBufferPointer { table in
                for y in 0..<height {
                    let row = (data + y * stride).assumingMemoryBound(to: Level.self)
                    for x in 0..<width { row[x * 4 + channel] = table[Int(row[x * 4 + channel])] }
                }
            }
        }
    }
}

extension ImageLayer {
    /// A new layer has no asset. Erasing everything or converting a blank to 16 bits leaves a clear one.
    /// Check the thumbnail first so lighting a photo doesn't read the whole bitmap. A tiny mark can disappear
    /// in a thumbnail, so only a completely clear full-size image can switch modes.
    var canStartLightLayer: Bool {
        guard blendMode == .normal, !isGroup, adjustment == nil, gifAnimation == nil, movie == nil,
              shape == nil, text == nil else { return false }
        guard let asset else { return true }
        func clear(_ image: CGImage) -> Bool {
            guard image.alphaInfo == .premultipliedLast || image.alphaInfo == .premultipliedFirst,
                  let data = image.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else { return false }
            let count = image.width * image.bitsPerPixel / 8
            guard count > 0, CFDataGetLength(data) >= image.bytesPerRow * (image.height - 1) + count else { return false }
            return withExtendedLifetime(data) {
                let zero = [UInt8](repeating: 0, count: count)
                for y in 0..<image.height where memcmp(pixels + y * image.bytesPerRow, zero, count) != 0 { return false }
                return true
            }
        }
        guard clear(asset.thumbnail) else { return false }
        if asset.deep != nil { return (try? DeepLayer.flattened(asset)).map(clear) ?? false }
        return clear(asset.image)
    }
}

extension EditorSession {
    var lightBrushAction: String {
        let brightness = max(brushSettings.red, brushSettings.green, brushSettings.blue)
        return brightness > 0.5 ? "Dodge" : brightness < 0.5 ? "Burn" : "Neutral"
    }

    /// A Light layer holds only the paint. The compositor applies its color and coverage to whatever is below it.
    /// On artwork the same response lights the layer's own starting pixels, keeping their transparency.
    func light(_ stroke: BrushStroke) {
        stroke.editName = "Light"
        guard stroke.layer.blendMode != .light else { return }
        if stroke.layer.canStartLightLayer {
            stroke.startsLightLayer = true
            return
        }
        guard let asset = stroke.layer.asset else { return }
        let own = stroke.sourceRect, settings = stroke.settings
        let response = LightResponse<UInt8>(red: settings.red, green: settings.green, blue: settings.blue)
        lazy var deepResponse = LightResponse<UInt16>(red: settings.red, green: settings.green, blue: settings.blue)
        var deepImage: CGImage?
        stroke.lit = { part, deep in
            if deep, deepImage == nil { deepImage = try? DeepLayer.flattened(asset) }
            let width = Int(part.width), height = Int(part.height), shown = part.intersection(own)
            guard let context = try? deep ? DeepLayer.context(width: width, height: height) : BrushRaster.context(width: width, height: height, mask: false),
                  let data = context.data else { return nil }
            if !shown.isEmpty, let piece = (deep ? deepImage : asset.image)?.cropping(to: shown.offsetBy(dx: -own.minX, dy: -own.minY)) {
                BrushRaster.draw(piece, in: shown.offsetBy(dx: -part.minX, dy: -part.minY), mask: false, context: context)
            }
            // Opaque, so a soft edge is lit as the middle is; the stroke keeps the layer's alpha.
            if deep {
                var alpha = [UInt16](repeating: 0, count: width * height)
                deep_extract_alpha(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow, &alpha, width, height)
                deepResponse.apply(to: data, stride: context.bytesPerRow, width: width, height: height)
            } else {
                layer_unpremultiply_opaque(data.assumingMemoryBound(to: UInt8.self), context.bytesPerRow, width, height)
                response.apply(to: data, stride: context.bytesPerRow, width: width, height: height)
            }
            return context.makeImage()
        }
    }
}
