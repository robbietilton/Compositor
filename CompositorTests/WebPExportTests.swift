import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Export As › WebP: libwebp's encoder, read back by macOS's own WebP decoder.
@MainActor
struct WebPExportTests {
    private let width = 64, height = 48

    /// Noisy color on the left, a half-transparent band in the middle, nothing on the right.
    private func picture() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for y in 0..<height {
            for x in 0..<width where x < 48 {
                let red = CGFloat((x * 37 + y * 17) % 256) / 255
                let green = CGFloat((x * 11 + y * 53) % 256) / 255
                let blue = CGFloat((x * 79 + y * 7) % 256) / 255
                context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: x < 32 ? 1 : 0.5))
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return try #require(context.makeImage())
    }

    /// The pixels, premultiplied RGBA, top row first.
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    private func decoded(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "org.webmproject.webp")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width && image.height == height)
        return image
    }

    @Test func atFullQualityEveryPixelIsKept() async throws {
        let original = try picture()
        let result = try await ImageExporter.shared.webp(ExportRaster(image: original), quality: 1)
        let before = try pixels(original), after = try pixels(try decoded(result.data))
        // Straight color to the file and premultiplied back can move a half-transparent pixel by one level.
        let worst = zip(before, after).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 1)
    }

    @Test func lossyKeepsTransparencyAndQualityTradesSize() async throws {
        let raster = ExportRaster(image: try picture())
        let low = try await ImageExporter.shared.webp(raster, quality: 0.2)
        let high = try await ImageExporter.shared.webp(raster, quality: 0.9)
        #expect(low.data.count < high.data.count)
        let after = try pixels(try decoded(high.data))
        let row = 10 * width * 4
        #expect(after[row + 10 * 4 + 3] == 255, "opaque stays opaque")
        #expect(abs(Int(after[row + 40 * 4 + 3]) - 128) <= 3, "half-transparent stays half")
        #expect(after[row + 60 * 4 + 3] == 0, "transparent stays transparent")
        #expect(high.preview.width == width)
    }

    @Test func tooWideForWebPSaysSo() async throws {
        let context = try #require(CGContext(data: nil, width: 16_384, height: 1, bitsPerComponent: 8,
            bytesPerRow: 16_384 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let raster = ExportRaster(image: try #require(context.makeImage()))
        await #expect(throws: ExportError.self) { try await ImageExporter.shared.webp(raster, quality: 0.8) }
    }
}
