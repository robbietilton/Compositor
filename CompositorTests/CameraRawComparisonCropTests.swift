import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import Compositor

/// Lossless crops for preview-versus-full haze, Texture/Clarity radius, and Detail.
/// Runs only when `COMPOSITOR_M1212_CROPS=1`. The sandbox writes under the temporary directory;
/// the path is printed as `[CROPS]`.
struct CameraRawComparisonCropTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COMPOSITOR_M1212_CROPS"] == "1",
                   "COMPOSITOR_M1212_CROPS is not set"))
    func writeComparisonCrops() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("M12_12_comparisons", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let full = try picture(width: 64, height: 32)
        var dehaze = CameraRawSettings()
        dehaze.dehaze = 40
        let fullGrade = try dehaze.applyNativeSixteenBitGrade(full)
        let preview = try DeepLayer.scaled(full, width: 32, height: 16)
        let previewGrade = try dehaze.applyNativeSixteenBitGrade(preview)
        try write(fullGrade, root.appendingPathComponent("dehaze-full-64x32.png"))
        try write(previewGrade, root.appendingPathComponent("dehaze-preview-32x16.png"))
        try writeDiff(fullGrade, previewGrade, root.appendingPathComponent("dehaze-preview-versus-full-diff.png"))
        let fullSum = CameraRawRenderTrace.checksum(fullGrade) ?? 0
        let previewSum = CameraRawRenderTrace.checksum(previewGrade) ?? 0
        fputs("[CROPS] dehaze full \(fullSum) preview \(previewSum)\n", stderr)

        let fine = try edges(width: 364, height: 120)
        let coarse = try edges(width: 728, height: 240)
        var texture = CameraRawSettings()
        texture.texture = 80
        var clarity = CameraRawSettings()
        clarity.clarity = 80
        let textureFine = try texture.applyNativeSixteenBitGrade(fine)
        let textureCoarse = try texture.applyNativeSixteenBitGrade(coarse)
        let clarityFine = try clarity.applyNativeSixteenBitGrade(fine)
        let clarityCoarse = try clarity.applyNativeSixteenBitGrade(coarse)
        try write(textureFine, root.appendingPathComponent("texture-radius-364.png"))
        try write(textureCoarse, root.appendingPathComponent("texture-radius-728.png"))
        try write(clarityFine, root.appendingPathComponent("clarity-radius-364.png"))
        try write(clarityCoarse, root.appendingPathComponent("clarity-radius-728.png"))
        try writeDiff(fine, textureFine, root.appendingPathComponent("texture-versus-source-364.png"))
        try writeDiff(fine, clarityFine, root.appendingPathComponent("clarity-versus-source-364.png"))

        let detailSource = try edges(width: 160, height: 96)
        var tone = CameraRawSettings()
        tone.exposure = 0.3
        tone.contrast = 12
        tone.temperature = 6
        var sharpen = tone
        sharpen.detail.sharpenAmount = 40
        let toneGrade = try tone.applyNativeSixteenBitGrade(detailSource, scale: 1)
        let fullDetail = try sharpen.applyNativeSixteenBitGrade(detailSource, scale: 1)
        let previewDetail = try sharpen.applyNativeSixteenBitGrade(detailSource, scale: 0.5)
        try write(toneGrade, root.appendingPathComponent("detail-tone-only.png"))
        try write(fullDetail, root.appendingPathComponent("detail-sharpen-scale-1.png"))
        try write(previewDetail, root.appendingPathComponent("detail-sharpen-scale-0.5.png"))
        try writeDiff(toneGrade, fullDetail, root.appendingPathComponent("detail-sharpen-versus-tone.png"))
        try writeDiff(fullDetail, previewDetail, root.appendingPathComponent("detail-scale-versus-full.png"))
        fputs("[CROPS] \(root.path)\n", stderr)
    }

    private func picture(width: Int, height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            let sky = UInt16(20000 + (45000 * y) / max(height - 1, 1))
            for x in 0..<width {
                let i = y * stride + x * 4
                let bright = x < width / 8 && y < height / 6
                pixels[i] = bright ? 64000 : sky
                pixels[i + 1] = bright ? 64000 : sky / 2
                pixels[i + 2] = bright ? 62000 : sky / 3
                pixels[i + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private func edges(width: Int, height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + x * 4
                let band = (x / 4) % 2 == (y / 4) % 2
                let value: UInt16 = band ? 42000 : 18000
                pixels[i] = value
                pixels[i + 1] = value
                pixels[i + 2] = value
                pixels[i + 3] = 65535
            }
        }
        return try #require(context.makeImage())
    }

    private func write(_ image: CGImage, _ url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ExportError.render
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.render }
    }

    /// Amplified absolute difference, nearest-neighbor up to the larger frame, so a radius or percentile change is visible.
    private func writeDiff(_ left: CGImage, _ right: CGImage, _ url: URL) throws {
        let width = max(left.width, right.width)
        let height = max(left.height, right.height)
        let a = try DeepLayer.scaled(left, width: width, height: height)
        let b = try DeepLayer.scaled(right, width: width, height: height)
        let leftContext = try DeepLayer.canonical(a)
        let rightContext = try DeepLayer.canonical(b)
        let out = try DeepLayer.context(width: width, height: height)
        let lp = try #require(leftContext.data).assumingMemoryBound(to: UInt16.self)
        let rp = try #require(rightContext.data).assumingMemoryBound(to: UInt16.self)
        let dp = try #require(out.data).assumingMemoryBound(to: UInt16.self)
        let stride = out.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + x * 4
                for channel in 0..<3 {
                    let delta = abs(Int(lp[i + channel]) - Int(rp[i + channel]))
                    dp[i + channel] = UInt16(min(65535, delta * 8))
                }
                dp[i + 3] = 65535
            }
        }
        try write(try #require(out.makeImage()), url)
    }
}
