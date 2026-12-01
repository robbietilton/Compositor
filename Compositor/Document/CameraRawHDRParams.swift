import CoreGraphics
import Foundation

extension CameraRawSettings {
    /// Parameters for `camera_raw_hdr_grade` on half-float extended sRGB.
    func hdrGradeParams(scale: CGFloat) -> CameraRawHDRGradeParams {
        let s = normalized
        var params = CameraRawHDRGradeParams()
        params.exposure_stops = Float(s.exposure)
        params.contrast = Float(s.contrast)
        params.highlights = Float(s.highlights)
        params.shadows = Float(s.shadows)
        params.whites = Float(s.whites)
        params.blacks = Float(s.blacks)
        params.saturation = Float(s.saturation)
        params.vibrance = Float(s.vibrance)
        params.shadow_tint = Float(s.calibration.shadowTint)
        params.grade_balance = Float(s.grading.balance)
        params.grade_blending = Float(s.grading.blending)
        params.render_scale = Float(scale > 0 ? scale : 1)

        if s.temperature != 0 || s.tint != 0 {
            params.has_white_balance = 1
            writeFloats(whiteBalanceMatrix(temperature: s.temperature, tint: s.tint), to: &params.white_balance)
        }
        if calibrationHasMatrix(s.calibration) {
            params.has_calibration = 1
            writeFloats(calibrationMatrix(s.calibration), to: &params.calibration)
        }
        if s.curve.adjusts || !CameraRawCurveSettings.isLinear(s.curve.rgb) {
            params.has_curve = 1
            writeFloats(s.curve.toneTable(), to: &params.curve_tone)
            writeFloats(s.curve.channelTable(s.curve.red), to: &params.curve_red)
            writeFloats(s.curve.channelTable(s.curve.green), to: &params.curve_green)
            writeFloats(s.curve.channelTable(s.curve.blue), to: &params.curve_blue)
            params.refine_saturation = Float(s.curve.refineSaturation / 100)
        }
        if s.grading.adjusts {
            params.has_grading = 1
            let wheels = s.grading.normalized.wheels
            params.grade_shadow_hue = Float(wheels[0].hue / 360)
            params.grade_shadow_sat = Float(wheels[0].saturation / 100)
            params.grade_shadow_lum = Float(wheels[0].luminance / 100)
            params.grade_mid_hue = Float(wheels[1].hue / 360)
            params.grade_mid_sat = Float(wheels[1].saturation / 100)
            params.grade_mid_lum = Float(wheels[1].luminance / 100)
            params.grade_high_hue = Float(wheels[2].hue / 360)
            params.grade_high_sat = Float(wheels[2].saturation / 100)
            params.grade_high_lum = Float(wheels[2].luminance / 100)
            params.grade_global_hue = Float(wheels[3].hue / 360)
            params.grade_global_sat = Float(wheels[3].saturation / 100)
            params.grade_global_lum = Float(wheels[3].luminance / 100)
        }
        if s.mixer.adjustsFamilies {
            params.has_mixer = 1
            writeFloats(s.mixer.hue.map { Float($0 / 100) }, to: &params.mixer_hue)
            writeFloats(s.mixer.saturation.map { Float($0 / 100) }, to: &params.mixer_sat)
            writeFloats(s.mixer.luminance.map { Float($0 / 100) }, to: &params.mixer_lum)
        }
        let points = Array(s.mixer.points.prefix(Int(CAMERA_RAW_HDR_POINT_COLORS)))
        if !points.isEmpty {
            params.point_color_count = Int32(points.count)
            var packed = [Float](repeating: 0, count: Int(CAMERA_RAW_HDR_POINT_COLORS) * 9)
            for (index, point) in points.enumerated() {
                let base = index * 9
                packed[base] = Float(point.hue / 360)
                packed[base + 1] = Float(point.saturation)
                packed[base + 2] = Float(point.luminance)
                packed[base + 3] = Float(point.hueShift / 100)
                packed[base + 4] = Float(point.saturationShift / 100)
                packed[base + 5] = Float(point.luminanceShift / 100)
                packed[base + 6] = Float(point.hueRange / 360)
                packed[base + 7] = Float(point.saturationRange)
                packed[base + 8] = Float(point.luminanceRange)
            }
            writeFloats(packed, to: &params.point_color)
        }
        if s.shadows != 0, let tables = CameraRawShadows.tables {
            params.shadows_x_count = Int32(tables.xCount)
            params.shadows_k_count = Int32(tables.kCount)
            params.shadows_x_low = tables.xLow
            params.shadows_x_step = tables.xStep
            params.shadows_k_low = tables.kLow
            params.shadows_k_step = tables.kStep
        }
        params.texture = Float(s.texture)
        params.clarity = Float(s.clarity)
        params.dehaze = Float(s.dehaze)
        params.glow = Float(s.glow)
        params.glow_style = s.glowStyle.kernelValue
        params.glow_direction = Float(s.glowDirection)
        params.glow_spread = Float(s.glowSpread)
        params.glow_range = Float(s.glowRange)
        params.glow_warmth = Float(s.glowWarmth)
        params.glow_softness = Float(s.glowSoftness)
        params.vignette_amount = Float(s.vignetteAmount)
        params.vignette_midpoint = Float(s.vignetteMidpoint)
        params.vignette_roundness = Float(s.vignetteRoundness)
        params.vignette_feather = Float(s.vignetteFeather)
        params.vignette_highlights = Float(s.vignetteHighlights)
        params.vignette_style = s.vignetteStyle.kernelValue
        params.grain_amount = Float(s.grainAmount)
        params.grain_size = Float(s.grainKernelSize)
        params.grain_roughness = Float(s.grainRoughness)
        params.grain_origin_x = 0
        params.grain_origin_y = 0
        let detail = s.detail.normalized
        params.sharpen_amount = Float(detail.sharpenAmount)
        params.sharpen_radius = Float(detail.sharpenRadius)
        params.noise_luminance = Float(detail.noiseLuminance)
        params.noise_color = Float(detail.noiseColor)
        return params
    }

    func hdrGradeParams(scale: CGFloat, imageWidth: Int, imageHeight: Int, seed: UInt32 = 0) -> (params: CameraRawHDRGradeParams, shadowCoefficients: [Float]?) {
        var built = hdrGradeParams(scale: scale)
        built.grain_seed = seed
        let units = scale > 0 ? 1 / scale : 1
        built.grain_units_per_pixel = Float(units)
        var coeffs: [Float]?
        if shadows != 0, let tables = CameraRawShadows.tables {
            let longSide = Double(max(imageWidth, imageHeight)) / Double(scale > 0 ? scale : 1)
            let set = longSide >= tables.normalFrom ? 1 : 0
            let coefficients = CameraRawShadows.coefficients(for: shadows, set: set, in: tables)
            coeffs = coefficients
            built.shadows_coefficients = nil
            built.shadows_coeff_terms = Int32(coefficients.count)
        }
        return (built, coeffs)
    }

    private func writeFloats<T>(_ values: [Float], to field: inout T) {
        withUnsafeMutableBytes(of: &field) { raw in
            let buffer = raw.bindMemory(to: Float.self)
            for index in 0..<min(values.count, buffer.count) { buffer[index] = values[index] }
        }
    }

    private func calibrationHasMatrix(_ calibration: CameraRawCalibrationSettings) -> Bool {
        calibration.redHue != 0 || calibration.redSaturation != 0 || calibration.greenHue != 0
            || calibration.greenSaturation != 0 || calibration.blueHue != 0 || calibration.blueSaturation != 0
    }

    private func whiteBalanceMatrix(temperature: Double, tint: Double) -> [Float] {
        let probes: [(Float, Float, Float)] = [
            (0.18, 0.18, 0.18), (1, 0, 0), (0, 1, 0), (0, 0, 1),
            (0.5, 0.5, 0.5), (0.9, 0.8, 0.7), (0.1, 0.2, 0.4),
        ]
        let stage = CameraRawTables.whiteBalance(temperature: temperature, tint: tint)
        var outputs: [(Float, Float, Float)] = []
        for probe in probes {
            outputs.append(applyStage(stage, r: probe.0, g: probe.1, b: probe.2))
        }
        return fitMatrix3(probes: probes, outputs: outputs)
    }

    private func calibrationMatrix(_ calibration: CameraRawCalibrationSettings) -> [Float] {
        var temp = CameraRawSettings()
        temp.calibration = calibration
        let stages = CameraRawTables.stages(for: temp, brightness: CameraRawTables.Brightness())
        guard !stages.isEmpty, let table = CameraRawTables.compose(stages) else { return identityMatrix3() }
        let probes: [(Float, Float, Float)] = [
            (0.18, 0.18, 0.18), (1, 0, 0), (0, 1, 0), (0, 0, 1), (0.5, 0.25, 0.1),
        ]
        var outputs: [(Float, Float, Float)] = []
        for probe in probes {
            outputs.append(sampleComposedTable(table, r: probe.0, g: probe.1, b: probe.2))
        }
        return fitMatrix3(probes: probes, outputs: outputs)
    }

    private func applyStage(_ stage: CameraRawStage, r: Float, g: Float, b: Float) -> (Float, Float, Float) {
        var color = [Double(r), Double(g), Double(b)]
        var stage = stage
        let size = Int32(CameraRawTables.size)
        camera_raw_stage_color(&stage, size, &color)
        return (Float(color[0]), Float(color[1]), Float(color[2]))
    }

    private func sampleComposedTable(_ table: [Float], r: Float, g: Float, b: Float) -> (Float, Float, Float) {
        let grid = Int(CameraRawTables.grid)
        let maxIndex = grid - 1
        let rf = min(1, max(0, r)) * Float(maxIndex)
        let gf = min(1, max(0, g)) * Float(maxIndex)
        let bf = min(1, max(0, b)) * Float(maxIndex)
        let r0 = Int(rf), g0 = Int(gf), b0 = Int(bf)
        let r1 = min(maxIndex, r0 + 1), g1 = min(maxIndex, g0 + 1), b1 = min(maxIndex, b0 + 1)
        let tr = rf - Float(r0), tg = gf - Float(g0), tb = bf - Float(b0)
        func cell(_ ri: Int, _ gi: Int, _ bi: Int, _ channel: Int) -> Float {
            let index = (bi * grid * grid + gi * grid + ri) * 3 + channel
            guard index + 2 < table.count else { return 0 }
            return table[index]
        }
        var out = [Float](repeating: 0, count: 3)
        for channel in 0..<3 {
            let c000 = cell(r0, g0, b0, channel)
            let c100 = cell(r1, g0, b0, channel)
            let c010 = cell(r0, g1, b0, channel)
            let c110 = cell(r1, g1, b0, channel)
            let c001 = cell(r0, g0, b1, channel)
            let c101 = cell(r1, g0, b1, channel)
            let c011 = cell(r0, g1, b1, channel)
            let c111 = cell(r1, g1, b1, channel)
            let c00 = c000 * (1 - tr) + c100 * tr
            let c10 = c010 * (1 - tr) + c110 * tr
            let c01 = c001 * (1 - tr) + c101 * tr
            let c11 = c011 * (1 - tr) + c111 * tr
            let c0 = c00 * (1 - tg) + c10 * tg
            let c1 = c01 * (1 - tg) + c11 * tg
            out[channel] = c0 * (1 - tb) + c1 * tb
        }
        return (out[0], out[1], out[2])
    }

    private func identityMatrix3() -> [Float] {
        [1, 0, 0, 0, 1, 0, 0, 0, 1]
    }

    private func fitMatrix3(probes: [(Float, Float, Float)], outputs: [(Float, Float, Float)]) -> [Float] {
        guard probes.count == outputs.count, probes.count >= 3 else { return identityMatrix3() }
        var ata = [Float](repeating: 0, count: 9)
        var atb = [Float](repeating: 0, count: 3)
        for index in 0..<probes.count {
            let (r, g, b) = probes[index]
            let (or, og, ob) = outputs[index]
            let rows = [[r, g, b, or], [r, g, b, og], [r, g, b, ob]]
            for row in rows {
                let inputs = [row[0], row[1], row[2]]
                let target = row[3]
                for i in 0..<3 {
                    for j in 0..<3 { ata[i * 3 + j] += inputs[i] * inputs[j] }
                    atb[i] += inputs[i] * target
                }
            }
        }
        return solve3x3(ata, atb) ?? identityMatrix3()
    }

    private func solve3x3(_ m: [Float], _ b: [Float]) -> [Float]? {
        var a = m
        var rhs = b
        for col in 0..<3 {
            var pivot = col
            for row in (col + 1)..<3 where abs(a[row * 3 + col]) > abs(a[pivot * 3 + col]) { pivot = row }
            if abs(a[pivot * 3 + col]) < 1e-8 { return nil }
            if pivot != col {
                for k in 0..<3 { a.swapAt(pivot * 3 + k, col * 3 + k) }
                rhs.swapAt(pivot, col)
            }
            let div = a[col * 3 + col]
            for k in col..<3 { a[col * 3 + k] /= div }
            rhs[col] /= div
            for row in 0..<3 where row != col {
                let factor = a[row * 3 + col]
                for k in col..<3 { a[row * 3 + k] -= factor * a[col * 3 + k] }
                rhs[row] -= factor * rhs[col]
            }
        }
        return rhs
    }
}