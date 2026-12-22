import AppKit
import Testing
@testable import Compositor

/// Camera Raw on a 16-bit layer, as a RAW imports: worked on at 16 bits, once, where its 8-bit code was run ten times.
@MainActor @Suite(.serialized)
struct CameraRawApplyTests {
    static let edits: [(name: String, edit: (inout CameraRawSettings) -> Void)] = [
        ("light and color", { $0.exposure = 0.4; $0.contrast = 15; $0.highlights = -30; $0.temperature = 10; $0.vibrance = 20 }),
        ("with shadows", { $0.exposure = 0.4; $0.contrast = 15; $0.highlights = -30; $0.shadows = 30 }),
        ("with clarity", { $0.exposure = 0.4; $0.contrast = 15; $0.clarity = 20 }),
        ("with texture, clarity, dehaze", { $0.exposure = 0.4; $0.contrast = 15; $0.texture = 15; $0.clarity = 20; $0.dehaze = 10 }),
        ("with shadows and clarity", { $0.exposure = 0.4; $0.contrast = 15; $0.highlights = -30; $0.shadows = 30; $0.vibrance = 20; $0.clarity = 20 }),
        ("with vignette and grain", { $0.exposure = 0.4; $0.contrast = 15; $0.vignetteAmount = -20; $0.grainAmount = 20 }),
    ]

    @Test func applying() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["RAW_FILE"], let log = environment["RAW_LOG"] else { return }
        let url = URL(fileURLWithPath: path)
        let asset = try RawImporter.layer(url, settings: try #require(RawImporter.asShot(url)))
        var lines: [String] = []
        for (name, edit) in Self.edits {
            var times: [Double] = [], eight = 0.0
            for _ in 0..<2 {
                let session = EditorSession()
                session.insert(asset)
                session.beginFilter(.cameraRaw)
                let panel = try #require(session.filterEdit)
                var settings = panel.settings
                settings.cameraRaw = CameraRawSettings()
                edit(&settings.cameraRaw)
                session.updateFilter(settings, preview: true)
                try await Task.sleep(for: .milliseconds(500))
                let start = CFAbsoluteTimeGetCurrent()
                await session.commitFilter()
                times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
                #expect(session.activeLayer?.asset?.deep != nil && session.activeLayer?.asset?.image !== asset.image && session.brushError == nil)
                let job = FilterJob(kind: .cameraRaw, image: asset.image, settings: settings, scale: 1, selection: nil, mapping: .identity)
                let once = CFAbsoluteTimeGetCurrent()
                _ = try PixelFilter.run(job)
                eight = (CFAbsoluteTimeGetCurrent() - once) * 1000
            }
            lines.append(String(format: "%@: %.0f ms (%.0f); one 8-bit run %.0f ms", name, times.min()!, times.max()!, eight))
        }
        try lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
    }

    /// Every stage there is.
    static let cases: [(String, (inout CameraRawSettings) -> Void)] = [
        ("light", { $0.exposure = 0.4; $0.contrast = 15; $0.highlights = -30; $0.whites = 10; $0.blacks = -10; $0.vibrance = 20; $0.temperature = 12 }),
        ("shadows", { $0.shadows = 40 }), ("shadowsdown", { $0.shadows = -40; $0.contrast = 10 }),
        ("texture", { $0.texture = 40 }), ("clarity", { $0.clarity = 40 }), ("claritydown", { $0.clarity = -40; $0.texture = -20 }),
        ("dehaze", { $0.dehaze = 40 }), ("dehazedown", { $0.dehaze = -40 }),
        ("glow", { $0.glow = 40; $0.glowSpread = 30 }), ("halation", { $0.glow = 40; $0.glowStyle = .halation; $0.glowWarmth = 20 }),
        ("vignette", { $0.vignetteAmount = -40; $0.vignetteHighlights = 30 }), ("vignetteup", { $0.vignetteAmount = 40 }),
        ("grain", { $0.grainAmount = 40 }),
        ("curve", { $0.curve.refineSaturation = 30; $0.curve.highlights = 20; $0.curve.shadows = -20 }),
        ("sharpen", { $0.detail.sharpenAmount = 80; $0.detail.sharpenMasking = 30 }),
        ("noise", { $0.detail.noiseLuminance = 50; $0.detail.noiseLuminanceContrast = 30; $0.detail.noiseColor = 50 }),
        ("optics", { $0.optics.removeChromaticAberration = true; $0.optics.distortion = 20; $0.optics.vignetteAmount = 30; $0.optics.purpleAmount = 50 }),
        ("calibration", { $0.calibration.shadowTint = 40; $0.calibration.redHue = 20 }),
        ("all", { $0.exposure = 0.3; $0.shadows = 30; $0.clarity = 20; $0.texture = 10; $0.dehaze = 10; $0.vignetteAmount = -20; $0.grainAmount = 15; $0.detail.sharpenAmount = 40 }),
    ]
    static func picture() throws -> CGImage {
        let context = try BrushRaster.context(width: 900, height: 600, mask: false)
        BrushRaster.draw(try PerformanceAuditTests.picture(900, 600, seed: 5), in: CGRect(x: 0, y: 0, width: 900, height: 600), mask: false, context: context)
        context.setBlendMode(.destinationOut)
        context.setFillColor(gray: 0, alpha: 0.5); context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 780, y: 480, width: 120, height: 120))
        return try #require(context.makeImage())
    }
    /// The 16-bit pixels of `image`, and the picture they make once `edit` has been over them.
    private func difference(_ sixteen: CGImage, _ eight: CGImage) throws -> (mean: Double, most: Double, alpha: Int) {
        let deep = try DeepLayer.canonical(sixteen), plain = try BrushRaster.copy(eight)
        return try withExtendedLifetime((deep, plain)) {
            let d = try #require(deep.data).assumingMemoryBound(to: UInt16.self), p = try #require(plain.data).assumingMemoryBound(to: UInt8.self)
            var sum = 0.0, most = 0.0, alpha = 0
            let count = eight.width * eight.height * 4
            for i in 0..<count {
                let off = abs(Double(d[i]) / 257 - Double(p[i]))
                if i % 4 == 3 { alpha = max(alpha, Int(off.rounded())) } else { sum += off; most = max(most, off) }
            }
            return (sum / Double(count) * 4 / 3, most, alpha)
        }
    }

    /// Both depths run the same stages: the same picture comes out of each, to within 8 bits' own rounding, grain and all.
    @Test func eachStageMatchesItsEightBitSelf() throws {
        let image = try Self.picture(), deep = try DeepLayer.image(image)
        for (name, edit) in Self.cases {
            var settings = CameraRawSettings()
            edit(&settings)
            let off = try difference(settings.apply(deep, seed: 7, sixteenBit: true), settings.apply(image, seed: 7))
            #expect(off.mean < 0.8 && off.alpha == 0, "\(name): \(off)")
        }
    }

    /// What OK puts on a 16-bit layer has the tone and color of the preview, made from its 8-bit copy and tuned against
    /// Photoshop's. Smooth walls are where they came apart: Shadows weighs the picture by which of its areas are textured.
    @Test func theLayerMatchesItsPreview() throws {
        let width = 1600, height = 1100
        let context = try DeepLayer.context(width: width, height: height)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<height {
            for x in 0..<width {
                // A dim room falling off slowly, and a flat bright wall not quite at a whole 8-bit level.
                let level = x < 700 ? 9000 + Double(x * 9 + y * 4) : x < 1200 ? 55_050 : 24_000 + 9_000 * sin(Double(x) / 9) * cos(Double(y) / 7)
                let i = (y * width + x) * 4
                bytes[i] = UInt16(level)
                bytes[i + 1] = UInt16(level * 0.95)
                bytes[i + 2] = UInt16(level * 0.85)
                bytes[i + 3] = 65535
            }
        }
        let deep = try #require(context.makeImage()), copy = try DeepLayer.dithered(deep)
        let edits: [(String, (inout CameraRawSettings) -> Void)] = [
            ("shadows up", { $0.shadows = 80 }), ("shadows down", { $0.shadows = -60 }),
            ("shadows after light", { $0.shadows = 80; $0.exposure = 0.5; $0.contrast = 20; $0.highlights = -40 }),
            ("light", { $0.exposure = 0.5; $0.contrast = 30; $0.highlights = -40 }),
            ("shadows, clarity, dehaze", { $0.shadows = 40; $0.clarity = 30; $0.dehaze = 20 }),
        ]
        for (name, edit) in edits {
            var settings = CameraRawSettings()
            edit(&settings)
            let layer = try DeepLayer.canonical(try settings.apply(deep, sixteenBit: true)), preview = try BrushRaster.copy(try settings.apply(copy))
            try withExtendedLifetime((layer, preview)) {
                let a = try #require(layer.data).assumingMemoryBound(to: UInt16.self), b = try #require(preview.data).assumingMemoryBound(to: UInt8.self)
                // Over squares of 20, so the copy's noise and rounding even out and only tone and color are left.
                var worst = 0.0
                for top in stride(from: 0, to: height, by: 20) {
                    for left in stride(from: 0, to: width, by: 20) {
                        for c in 0..<3 {
                            var sum = 0.0
                            for y in top..<(top + 20) { for x in left..<(left + 20) { let i = (y * width + x) * 4 + c; sum += Double(a[i]) / 257 - Double(b[i]) } }
                            worst = max(worst, abs(sum / 400))
                        }
                    }
                }
                // The preview's own rounding, twice over with Shadows after the rest, is a level or so.
                #expect(worst < 1.5, "\(name): \(worst) of 255 apart")
            }
        }
    }

    /// A smooth ramp stays smooth: no step back, and none out of line with its neighbors.
    @Test func aGradientStaysSmooth() async throws {
        let ramp = try DeepLayer.context(width: 2000, height: 40)
        let bytes = try #require(ramp.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<40 {
            for x in 0..<2000 {
                let i = (y * 2000 + x) * 4
                for c in 0..<3 { bytes[i + c] = UInt16(6000 + x * 16) }
                bytes[i + 3] = 65535
            }
        }
        let session = EditorSession()
        session.insert(try DeepLayer.asset(try #require(ramp.makeImage()), name: "Ramp"))
        session.beginFilter(.cameraRaw)
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw = CameraRawSettings()
        settings.cameraRaw.exposure = 0.4
        settings.cameraRaw.contrast = 15
        settings.cameraRaw.shadows = 30
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        let made = try DeepLayer.canonical(try #require(session.activeLayer?.asset?.deep))
        try withExtendedLifetime(made) {
            let row = try #require(made.data).assumingMemoryBound(to: UInt16.self) + 20 * 2000 * 4
            var back = 0, jump = 0
            for x in 100..<1900 {
                let before = Int(row[(x - 1) * 4 + 1]), here = Int(row[x * 4 + 1]), after = Int(row[(x + 1) * 4 + 1])
                if after < here { back += 1 }
                jump = max(jump, abs(before - 2 * here + after))
            }
            #expect(back == 0 && jump < 26, "\(back) steps back, \(jump) of 65535 out of line at most")
        }
    }

    /// Geometry is drawn at 8 bits, so it still goes the longer way; HDR light stays brighter than white.
    @Test func geometryAndHDRStillApply() throws {
        var turned = CameraRawSettings()
        turned.geometry.rotate = 5
        #expect(!turned.runsAtSixteenBits && CameraRawSettings().runsAtSixteenBits)
        let context = try DeepLayer.context(width: 64, height: 64, hdr: true)
        context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [2, 2, 2, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let bright = try #require(context.makeImage())
        #expect(DeepLayer.isHDR(bright))
        var settings = CameraRawSettings()
        settings.vignetteAmount = -10
        #expect(DeepLayer.isHDR(try settings.apply(bright, sixteenBit: true)))
    }
}
