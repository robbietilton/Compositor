import AppKit

nonisolated enum CameraRawCurvePage: String, CaseIterable, Sendable { case parametric = "Parametric", point = "Point" }
nonisolated enum CameraRawPointChannel: String, CaseIterable, Sendable { case rgb = "RGB", red = "Red", green = "Green", blue = "Blue" }
nonisolated enum CameraRawMixerPage: String, CaseIterable, Sendable { case hsl = "HSL", color = "Color", point = "Point Color" }
nonisolated enum CameraRawMixerTab: String, CaseIterable, Sendable { case hue = "Hue", saturation = "Saturation", luminance = "Luminance" }
nonisolated enum CameraRawGradePage: String, CaseIterable, Sendable {
    case threeWay = "Three-Way", shadows = "Shadows", midtones = "Midtones", highlights = "Highlights", global = "Global"
}

struct CameraRawDrag {
    var startY: CGFloat
    var settings: CameraRawSettings
    var tone: Double
    var hue: Double
}

/// Parametric regions and point curves. Amounts are −100…100. Curve points use 0…1 on both axes.
nonisolated struct CameraRawCurveSettings: Equatable, Sendable {
    var shadows: Double = 0
    var darks: Double = 0
    var lights: Double = 0
    var highlights: Double = 0
    /// Dividers, 0…100, kept in order. They set where each parametric slider hands off to the next.
    var shadowSplit: Double = 25
    var darkSplit: Double = 50
    var lightSplit: Double = 75
    var rgb = Self.linear
    var red = Self.linear
    var green = Self.linear
    var blue = Self.linear
    /// How much the composite curve also changes saturation. 0 keeps it to brightness.
    var refineSaturation: Double = 0

    static let linear = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    static let mediumContrast = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.18), CurvePoint(x: 0.75, y: 0.82), CurvePoint(x: 1, y: 1)]
    static let strongContrast = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.10), CurvePoint(x: 0.75, y: 0.90), CurvePoint(x: 1, y: 1)]

    var adjusts: Bool {
        shadows != 0 || darks != 0 || lights != 0 || highlights != 0 || refineSaturation != 0
            || !Self.isLinear(rgb) || !Self.isLinear(red) || !Self.isLinear(green) || !Self.isLinear(blue)
    }

    static func isLinear(_ points: [CurvePoint]) -> Bool {
        points.count == 2 && points[0].x == 0 && points[0].y == 0 && points[1].x == 1 && points[1].y == 1
    }

    /// Camera Raw's parametric curve, matched to Photoshop's: Darks bends the whole range below the middle divider and
    /// Lights the whole range above it, Shadows and Highlights just the ranges past the outer dividers. Each bend is a
    /// gamma curve across its range, which keeps the curve rising however far the sliders go, and the result is run
    /// through the same smooth curve as Image › Curves so the halves meet without a corner. Dividers are percentages.
    func parametric(_ tone: Double) -> Double {
        guard shadows != 0 || darks != 0 || lights != 0 || highlights != 0 else { return tone }
        let anchors = (0...32).map { index -> CurvePoint in
            let x = Double(index) / 32
            return CurvePoint(x: x, y: Self.bend(Self.bend(x, lower: shadowSplit / 100, shadows, upper: lightSplit / 100, highlights),
                                                 lower: darkSplit / 100, darks, upper: darkSplit / 100, lights))
        }
        return point(tone, anchors)
    }

    /// Bends the tones below `lower` by `low` and above `upper` by `high` (−100…100), leaving black, white and the
    /// dividers in place. Fitted to Photoshop: Darks −51 dips the curve about 0.1 at a quarter of the way up.
    private static func bend(_ tone: Double, lower: Double, _ low: Double, upper: Double, _ high: Double) -> Double {
        let strength = 1.66
        if tone < lower, lower > 0 {
            return lower * pow(tone / lower, pow(2, -low / 100 * strength))
        }
        if tone > upper, upper < 1 {
            let rest = 1 - upper
            return 1 - rest * pow((1 - tone) / rest, pow(2, high / 100 * strength))
        }
        return tone
    }

    /// Whether Photoshop's measured tables draw the parametric curve, leaving the curve pass the point curve alone:
    /// while the dividers are where they were measured, 25, 50 and 75, and Refine Saturation (which the curve pass
    /// works into the whole curve) is at zero.
    var hasMeasuredDividers: Bool { shadowSplit == 25 && darkSplit == 50 && lightSplit == 75 && refineSaturation == 0 }

    func toneTable() -> [Float] {
        (0...255).map { Float(point(hasMeasuredDividers ? Double($0) / 255 : parametric(Double($0) / 255), rgb)) }
    }
    func channelTable(_ points: [CurvePoint]) -> [Float] { (0...255).map { Float(point(Double($0) / 255, points)) } }

    func nudged(_ channel: CameraRawPointChannel, near tone: Double, by delta: Double) -> Self {
        var result = self
        var points: [CurvePoint]
        switch channel {
        case .rgb: points = rgb
        case .red: points = red
        case .green: points = green
        case .blue: points = blue
        }
        guard let index = points.indices.min(by: { abs(points[$0].x - tone) < abs(points[$1].x - tone) }) else { return self }
        if index == 0 || index == points.count - 1 { points[index].y = min(1, max(0, points[index].y + delta)) }
        else {
            points[index].y = min(1, max(0, points[index].y + delta))
        }
        switch channel {
        case .rgb: result.rgb = points
        case .red: result.red = points
        case .green: result.green = points
        case .blue: result.blue = points
        }
        return result
    }

    /// The region name a tone belongs to, for the targeted adjustment tool.
    func region(for tone: Double) -> WritableKeyPath<Self, Double> {
        if tone < shadowSplit / 100 { return \.shadows }
        if tone < darkSplit / 100 { return \.darks }
        if tone < lightSplit / 100 { return \.lights }
        return \.highlights
    }

    var normalized: Self {
        var result = self
        result.shadows = ImageAdjustmentPixels.clamp(shadows, -100...100, 0)
        result.darks = ImageAdjustmentPixels.clamp(darks, -100...100, 0)
        result.lights = ImageAdjustmentPixels.clamp(lights, -100...100, 0)
        result.highlights = ImageAdjustmentPixels.clamp(highlights, -100...100, 0)
        result.refineSaturation = ImageAdjustmentPixels.clamp(refineSaturation, -100...100, 0)
        result.shadowSplit = ImageAdjustmentPixels.clamp(shadowSplit, 5...90, 25)
        result.darkSplit = ImageAdjustmentPixels.clamp(darkSplit, result.shadowSplit + 2...95, 50)
        result.lightSplit = ImageAdjustmentPixels.clamp(lightSplit, result.darkSplit + 2...98, 75)
        result.rgb = Self.repair(rgb)
        result.red = Self.repair(red)
        result.green = Self.repair(green)
        result.blue = Self.repair(blue)
        return result
    }

    private func point(_ x: Double, _ points: [CurvePoint]) -> Double {
        var curve = CurvesSettings()
        curve.channels[0] = points.map { CurvePoint(x: $0.x * 255, y: $0.y * 255) }
        guard curve.channels[0].count >= 2 else { return x }
        return curve.value(x * 255, channel: 0) / 255
    }

    private static func repair(_ points: [CurvePoint]) -> [CurvePoint] {
        var sorted = points.filter { $0.x.isFinite && $0.y.isFinite }.sorted { $0.x < $1.x }
        if sorted.count < 2 { return linear }
        sorted[0] = CurvePoint(x: 0, y: min(1, max(0, sorted[0].y)))
        sorted[sorted.count - 1] = CurvePoint(x: 1, y: min(1, max(0, sorted[sorted.count - 1].y)))
        var kept: [CurvePoint] = [sorted[0]]
        for point in sorted.dropFirst().dropLast() {
            let x = min(0.99, max(0.01, point.x))
            guard x > kept[kept.count - 1].x + 0.01 else { continue }
            kept.append(CurvePoint(x: x, y: min(1, max(0, point.y))))
        }
        kept.append(sorted[sorted.count - 1])
        return kept
    }
}

/// Eight color families, each with hue, saturation, and luminance shifts of −100…100.
nonisolated struct CameraRawMixerSettings: Equatable, Sendable {
    static let names = ["Reds", "Oranges", "Yellows", "Greens", "Aquas", "Blues", "Purples", "Magentas"]
    static let centers = [0.0, 30.0, 60.0, 120.0, 180.0, 240.0, 270.0, 300.0]
    var hue = Array(repeating: 0.0, count: 8)
    var saturation = Array(repeating: 0.0, count: 8)
    var luminance = Array(repeating: 0.0, count: 8)
    var points: [CameraRawPointColor] = []

    var adjusts: Bool {
        adjustsFamilies || points.contains { $0.hueShift != 0 || $0.saturationShift != 0 || $0.luminanceShift != 0 }
    }

    /// The eight family sliders, not Point Color. Those fold into the measured tables.
    var adjustsFamilies: Bool {
        hue.contains { $0 != 0 } || saturation.contains { $0 != 0 } || luminance.contains { $0 != 0 }
    }

    /// How much each family shares a hue, in degrees. Neighbors overlap.
    static func weights(forHue degrees: Double) -> [Double] {
        centers.map { center in
            var distance = abs(degrees - center)
            if distance > 180 { distance = 360 - distance }
            return max(0, 1 - distance / 40)
        }
    }

    var mixerFloats: [Float] {
        (hue + saturation + luminance).map { Float($0 / 100) }
    }

    var pointFloats: [Float] {
        points.flatMap { point in
            [point.hue / 360, point.saturation, point.luminance,
             point.hueShift / 100, point.saturationShift / 100, point.luminanceShift / 100,
             point.hueRange / 360, point.saturationRange, point.luminanceRange].map { Float($0) }
        }
    }

    var normalized: Self {
        var result = self
        result.hue = hue.map { ImageAdjustmentPixels.clamp($0, -100...100, 0) }
        result.saturation = saturation.map { ImageAdjustmentPixels.clamp($0, -100...100, 0) }
        result.luminance = luminance.map { ImageAdjustmentPixels.clamp($0, -100...100, 0) }
        result.points = Array(points.prefix(8)).map(\.normalized)
        return result
    }
}

/// One picked color and how far its adjustment reaches.
nonisolated struct CameraRawPointColor: Equatable, Sendable {
    var hue: Double = 0
    var saturation: Double = 0
    var luminance: Double = 0
    var hueShift: Double = 0
    var saturationShift: Double = 0
    var luminanceShift: Double = 0
    var hueRange: Double = 30
    var saturationRange: Double = 0.4
    var luminanceRange: Double = 0.4
    var visualize = false

    var normalized: Self {
        var result = self
        result.hue = ImageAdjustmentPixels.clamp(hue, 0...360, 0)
        result.saturation = ImageAdjustmentPixels.clamp(saturation, 0...1, 0)
        result.luminance = ImageAdjustmentPixels.clamp(luminance, 0...1, 0)
        result.hueShift = ImageAdjustmentPixels.clamp(hueShift, -100...100, 0)
        result.saturationShift = ImageAdjustmentPixels.clamp(saturationShift, -100...100, 0)
        result.luminanceShift = ImageAdjustmentPixels.clamp(luminanceShift, -100...100, 0)
        result.hueRange = ImageAdjustmentPixels.clamp(hueRange, 5...180, 30)
        result.saturationRange = ImageAdjustmentPixels.clamp(saturationRange, 0.05...1, 0.4)
        result.luminanceRange = ImageAdjustmentPixels.clamp(luminanceRange, 0.05...1, 0.4)
        return result
    }
}

/// Four color wheels plus how the three tonal wheels overlap and which end they favor.
nonisolated struct CameraRawGradingSettings: Equatable, Sendable {
    var shadows = CameraRawGradeWheel()
    var midtones = CameraRawGradeWheel()
    var highlights = CameraRawGradeWheel()
    var global = CameraRawGradeWheel()
    /// 0…100. Higher values let the three tonal wheels overlap more.
    var blending: Double = 50
    /// −100…100. Negative favors shadows, positive favors highlights.
    var balance: Double = 0

    var wheels: [CameraRawGradeWheel] { [shadows, midtones, highlights, global] }
    var adjusts: Bool { wheels.contains { $0.saturation != 0 || $0.luminance != 0 } }

    var gradeFloats: [Float] {
        wheels.flatMap { [Float($0.hue / 360), Float($0.saturation / 100), Float($0.luminance / 100)] }
    }

    var normalized: Self {
        var result = self
        result.shadows = shadows.normalized
        result.midtones = midtones.normalized
        result.highlights = highlights.normalized
        result.global = global.normalized
        result.blending = ImageAdjustmentPixels.clamp(blending, 0...100, 50)
        result.balance = ImageAdjustmentPixels.clamp(balance, -100...100, 0)
        return result
    }
}

nonisolated struct CameraRawGradeWheel: Equatable, Sendable {
    var hue: Double = 0
    var saturation: Double = 0
    var luminance: Double = 0
    var normalized: Self {
        Self(hue: ImageAdjustmentPixels.clamp(hue, 0...360, 0),
             saturation: ImageAdjustmentPixels.clamp(saturation, 0...100, 0),
             luminance: ImageAdjustmentPixels.clamp(luminance, -100...100, 0))
    }
}

nonisolated extension CameraRawSettings {
    /// Curve, Color Mixer and, unless Point Color needs to run between them, Color Grading. They run over a composed
    /// table (or no change, when there's none yet), so they cost a pixel nothing more than the lookup it makes already.
    /// Refine Saturation is baked into that curve with the same formula as the 8-bit pass. The 8-bit pass still
    /// evaluates it per pixel, and only calls here when Refine Saturation is zero.
    func foldingColor(into composed: [Float]?, includeGrading: Bool = true) -> [Float]? {
        guard var table = composed ?? CameraRawTables.identity() else { return composed }
        let curve = curve.normalized
        if curve.adjusts {
            let tone = curve.toneTable(), red = curve.channelTable(curve.red), green = curve.channelTable(curve.green)
            let blue = curve.channelTable(curve.blue)
            camera_raw_table_curves(&table, Int32(CameraRawTables.grid), tone, red, green, blue, curve.refineSaturation / 100)
        }
        var stages = CameraRawTables.mixerStages(for: mixer.normalized)
        if includeGrading { stages += CameraRawTables.gradingStages(for: grading.normalized) }
        stages.withUnsafeBufferPointer {
            camera_raw_compose_onto(&table, Int32(CameraRawTables.grid), $0.baseAddress, Int32($0.count), Int32(CameraRawTables.size))
        }
        return table
    }

    /// Point Color on premultiplied 16-bit pixels. The eight family sliders stay in the composed mixer table.
    func applyPointColor16(pixels: UnsafeMutablePointer<UInt16>, width: Int, height: Int, stride: Int) {
        let mixer = mixer.normalized
        let floats = mixer.pointFloats
        guard !mixer.points.isEmpty else { return }
        floats.withUnsafeBufferPointer { points in
            adjust_camera_raw_point_color16(pixels, width, height, stride, points.baseAddress, Int32(mixer.points.count))
        }
    }

    /// Texture and Clarity on premultiplied 16-bit pixels. Radii follow the picture's long side.
    func applyTextureClarity16(pixels: UnsafeMutablePointer<UInt16>, width: Int, height: Int, stride: Int) {
        adjust_camera_raw_texture_clarity16(pixels, width, height, stride, texture, clarity)
    }

    /// Dehaze on premultiplied 16-bit pixels. The haze estimate is taken from these pixels.
    func applyDehaze16(pixels: UnsafeMutablePointer<UInt16>, width: Int, height: Int, stride: Int) {
        adjust_camera_raw_dehaze16(pixels, width, height, stride, dehaze)
    }

    func applyGlow16(pixels: UnsafeMutablePointer<UInt16>, width: Int, height: Int, stride: Int, scale: Double) {
        adjust_camera_raw_glow16(pixels, width, height, stride, glow, glowStyle.kernelValue, glowRange, glowSpread,
                                 glowWarmth, glowDirection, glowSoftness, scale)
    }

    func applyVignette16(pixels: UnsafeMutablePointer<UInt16>, width: Int, height: Int, stride: Int) {
        adjust_camera_raw_vignette16(pixels, width, height, stride, vignetteAmount, vignetteMidpoint, vignetteRoundness,
                                     vignetteFeather, vignetteHighlights, vignetteStyle.kernelValue)
    }

    func applyGrain16(pixels: UnsafeMutablePointer<UInt16>, width: Int, height: Int, stride: Int,
                      seed: UInt32, scale: Double) {
        let units = scale > 0 ? 1 / scale : 1
        adjust_camera_raw_grain16(pixels, width, height, stride, grainAmount, grainKernelSize, grainRoughness, seed,
                                  0, 0, units)
    }

    /// Runs Curve, then Color Mixer, then Color Grading. `visualize` dims pixels outside that point color.
    func applyCurveColor(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int, visualize: Int) {
        let curve = curve.normalized
        let mixer = mixer.normalized
        let grading = grading.normalized
        let tone = curve.toneTable()
        let red = curve.channelTable(curve.red)
        let green = curve.channelTable(curve.green)
        let blue = curve.channelTable(curve.blue)
        // The eight colors' sliders come from Photoshop's measured tables; the formula's are left at zero, for the
        // point colors alone.
        let mixerFloats = [Float](repeating: 0, count: 24)
        let mixerTable = CameraRawTables.compose(CameraRawTables.mixerStages(for: mixer))
        let pointFloats = mixer.pointFloats
        // Color Grading comes whole from Photoshop's measured tables; the formula's wheels are left at zero.
        let gradeTable = CameraRawTables.compose(CameraRawTables.gradingStages(for: grading))
        let grade = [Float](repeating: 0, count: 12)
        tone.withUnsafeBufferPointer { toneP in
            red.withUnsafeBufferPointer { redP in
                green.withUnsafeBufferPointer { greenP in
                    blue.withUnsafeBufferPointer { blueP in
                        mixerFloats.withUnsafeBufferPointer { mixerP in
                            pointFloats.withUnsafeBufferPointer { pointP in
                                grade.withUnsafeBufferPointer { gradeP in
                                    adjust_camera_raw_curve_color(pixels, width, height, stride,
                                                                  toneP.baseAddress, redP.baseAddress, greenP.baseAddress, blueP.baseAddress,
                                                                  curve.refineSaturation / 100, mixerP.baseAddress,
                                                                  Int32(mixer.points.count), pointP.baseAddress,
                                                                  gradeP.baseAddress, grading.blending / 100, grading.balance / 100, Int32(visualize),
                                                                  mixerTable, gradeTable, Int32(CameraRawTables.grid))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
