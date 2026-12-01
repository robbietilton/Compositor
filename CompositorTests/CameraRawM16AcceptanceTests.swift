import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

struct CameraRawM16AcceptanceTests {
    @Test func benchmarkCorrelationPairsRequestWithDrawable() {
        let prior = ProcessInfo.processInfo.environment["CAMERA_RAW_BENCHMARK"]
        setenv("CAMERA_RAW_BENCHMARK", "1", 1)
        defer {
            if let prior { setenv("CAMERA_RAW_BENCHMARK", prior, 1) } else { unsetenv("CAMERA_RAW_BENCHMARK") }
        }
        CameraRawBenchmarkCorrelation.notePreviewPresented(requestID: 42)
        let started = CFAbsoluteTimeGetCurrent()
        let pair = CameraRawBenchmarkCorrelation.pendingForDrawable(presentStarted: started + 0.01)
        #expect(pair.0 == 42)
        #expect(pair.1 >= 9)
        let again = CameraRawBenchmarkCorrelation.pendingForDrawable(presentStarted: started)
        #expect(again.0 == 0)
    }

    @Test func hdrColorRangeMaskSelectsClampedWhiteNotUInt16Bits() throws {
        let image = try halfFixture()
        let include: [UInt8] = [255, 255, 255]
        var mask = [UInt8](repeating: 0, count: 4)
        let ctx = try DeepLayer.hdr(image)
        let hits = mask.withUnsafeMutableBufferPointer { out in
            include.withUnsafeBufferPointer { inc in
                color_range_mask_half(ctx.data!.assumingMemoryBound(to: UInt16.self), 2, 1, ctx.bytesPerRow,
                                        inc.baseAddress, 1, nil, 0, 15, 0, out.baseAddress)
            }
        }
        #expect(hits == 1)
        #expect(mask[0] == 0)
        #expect(mask[1] == 255)
    }

    @Test func hdrColorRangeMaskIgnoresTransparentPixels() throws {
        let image = try halfImage(width: 2, height: 1) { x, p in
            let a: Float = x == 0 ? 0 : 1
            p[0] = deep_float_half(a); p[1] = deep_float_half(a); p[2] = deep_float_half(a); p[3] = deep_float_half(a)
        }
        let include: [UInt8] = [255, 255, 255]
        var mask = [UInt8](repeating: 0, count: 4)
        let ctx = try DeepLayer.hdr(image)
        _ = mask.withUnsafeMutableBufferPointer { out in
            include.withUnsafeBufferPointer { inc in
                color_range_mask_half(ctx.data!.assumingMemoryBound(to: UInt16.self), 2, 1, ctx.bytesPerRow,
                                        inc.baseAddress, 1, nil, 0, 5, 0, out.baseAddress)
            }
        }
        #expect(mask[0] == 0)
        #expect(mask[1] == 255)
    }

    @Test(.enabled(if: RAWRawFixture.isAvailable, "COMPOSITOR_RAW_FIXTURE_PATH"))
    func rawHighlightHeadroomSurvey() throws {
        let url = try #require(RAWRawFixture.url)
        var sdr = RawDevelopSettings()
        sdr.extendedDynamicRange = false
        var edr = RawDevelopSettings()
        edr.extendedDynamicRange = true
        let sdrImage = try RawImporter.develop(url, settings: sdr, sixteenBit: true)
        let edrImage = try RawImporter.develop(url, settings: edr)
        #expect(!DeepLayer.isHDR(sdrImage))
        #expect(DeepLayer.isHDR(edrImage))
        let statsSDR = try luminanceStats(sdrImage, treatHDR: false)
        let statsEDR = try luminanceStats(edrImage, treatHDR: true)
        print("[M16A] RAW \(url.lastPathComponent) EDR maxLum=\(statsEDR.max) p99=\(statsEDR.p99) above1=\(statsEDR.fractionAbove1)")
        fputs(String(format: "[M16A] highlight_headroom max=%.4f p99=%.4f above1=%.6f samples=%d\n",
                     statsEDR.max, statsEDR.p99, statsEDR.fractionAbove1, statsEDR.count), stderr)
        // Survey only: photographic acceptance needs a scene with sustained highlight headroom.
        #expect(statsEDR.count > 0)
        _ = sdrImage
    }

    @Test(.enabled(if: RAWRawFixture.isAvailable && ProcessInfo.processInfo.environment["COMPOSITOR_M16A_CROPS"] == "1",
                   "Set COMPOSITOR_M16A_CROPS=1 and COMPOSITOR_RAW_FIXTURE_PATH for the Ricoh lossless crop suite"))
    func ricohPhotographicCropSuite() throws {
        let fixtureURL = try #require(RAWRawFixture.url)
        let preferred: URL
        if let override = ProcessInfo.processInfo.environment["COMPOSITOR_M16_CROP_OUTPUT"], !override.isEmpty {
            preferred = URL(fileURLWithPath: override).appendingPathComponent("crops", isDirectory: true)
        } else {
            preferred = FileManager.default.temporaryDirectory.appendingPathComponent("M16A_crops", isDirectory: true)
        }
        // A fresh directory avoids EPERM when a re-signed test host cannot replace files
        // an earlier signature wrote under work/.
        let run = preferred.appendingPathComponent("run-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        let root = try writableDirectory(run, fallbackName: "M16A_crops", log: "crop_output")
        print("[M16A] crop_output=\(root.path)")
        var develop = RawDevelopSettings()
        develop.extendedDynamicRange = false
        let developed = try RawImporter.develop(fixtureURL, settings: develop, limit: 3000, sixteenBit: true)
        let deep = try capped(developed, longEdge: 3000)
        print("[M16A] developed \(developed.width)x\(developed.height) capped \(deep.width)x\(deep.height) bpc=\(deep.bitsPerComponent) alpha=\(deep.alphaInfo.rawValue) bitmap=\(deep.bitmapInfo.rawValue)")
        let cases: [(String, (inout CameraRawSettings) -> Void)] = [
            ("shadows", { $0.shadows = 40 }),
            ("highlights", { $0.highlights = -35 }),
            ("texture", { $0.texture = 35 }),
            ("clarity", { $0.clarity = 30 }),
            ("dehaze", { $0.dehaze = 25 }),
            ("vibrance", { $0.vibrance = 30 }),
            ("sharpen", { $0.detail.sharpenAmount = 40 }),
            ("luminance_nr", { $0.detail.noiseLuminance = 25 }),
        ]
        let w = CGFloat(deep.width), h = CGFloat(deep.height)
        let rects: [(String, CGRect)] = [
            ("center", CGRect(x: w * 0.4, y: h * 0.4, width: 512, height: 512)),
            ("upper_third", CGRect(x: w * 0.25, y: h * 0.05, width: min(800, w * 0.5), height: h * 0.25)),
            ("lower_left", CGRect(x: w * 0.05, y: h * 0.65, width: w * 0.35, height: h * 0.3)),
        ]
        for (name, mutate) in cases {
            var settings = CameraRawSettings()
            mutate(&settings)
            let full = try settings.applyResult(deep).image
            let previewW = max(1, deep.width / 2), previewH = max(1, deep.height / 2)
            let previewSource = try DeepLayer.scaled(deep, width: previewW, height: previewH)
            let preview = try settings.applyResult(previewSource).image
            let fullDown = try #require(try DeepLayer.scaled(full, width: preview.width, height: preview.height))
            let scaleX = CGFloat(preview.width) / w
            let scaleY = CGFloat(preview.height) / h
            for (region, rect) in rects {
                // Regions are defined on the full develop. Both crops are the preview-sized frame.
                let scaled = CGRect(x: rect.origin.x * scaleX, y: rect.origin.y * scaleY,
                                    width: rect.width * scaleX, height: rect.height * scaleY)
                let cropFull = try crop(fullDown, rect: scaled)
                let cropPrev = try crop(preview, rect: scaled)
                try writePNG(cropFull, to: root.appendingPathComponent("\(name)_\(region)_fullDown.tiff"))
                try writePNG(cropPrev, to: root.appendingPathComponent("\(name)_\(region)_previewHalf.tiff"))
            }
        }
        var html = "<html><body><h1>M16A Ricoh crops</h1><p>Source: \(fixtureURL.path)</p>\n"
        for name in cases.map(\.0) {
            for region in rects.map(\.0) {
                html += "<p>\(name) \(region)<br>"
                html += "<img src=\"\(name)_\(region)_fullDown.tiff\" width=\"256\"> "
                html += "<img src=\"\(name)_\(region)_previewHalf.tiff\" width=\"256\"></p>\n"
            }
        }
        html += "</body></html>"
        let index = root.appendingPathComponent("index.html")
        try html.write(to: index, atomically: true, encoding: .utf8)
        print("[M16A] crop_index=\(index.path)")
    }

    private func halfFixture() throws -> CGImage {
        try halfImage(width: 2, height: 1) { x, p in
            if x == 0 {
                p[0] = deep_float_half(0.5); p[1] = deep_float_half(0.5); p[2] = deep_float_half(0.5); p[3] = deep_float_half(1)
            } else {
                p[0] = deep_float_half(2); p[1] = deep_float_half(2); p[2] = deep_float_half(2); p[3] = deep_float_half(1)
            }
        }
    }

    private func halfImage(width: Int, height: Int, paint: (Int, UnsafeMutablePointer<UInt16>) -> Void) throws -> CGImage {
        let ctx = try DeepLayer.context(width: width, height: height, hdr: true)
        guard let data = ctx.data?.assumingMemoryBound(to: UInt16.self) else { throw ExportError.render }
        for y in 0..<height {
            for x in 0..<width {
                paint(x, data.advanced(by: (y * width + x) * 4))
            }
        }
        guard let image = ctx.makeImage() else { throw ExportError.render }
        return image
    }

    private struct LumStats { var max: Float; var p99: Float; var fractionAbove1: Double; var count: Int }

    private func luminanceStats(_ image: CGImage, treatHDR: Bool) throws -> LumStats {
        let ctx = treatHDR ? try DeepLayer.hdr(image) : try DeepLayer.canonical(image)
        let data = try #require(ctx.data?.assumingMemoryBound(to: UInt16.self))
        let w = image.width, h = image.height, stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
        var lums: [Float] = []
        lums.reserveCapacity(w * h)
        var above = 0
        var maxL: Float = 0
        for y in 0..<h {
            for x in 0..<w {
                let o = y * stride + x * 4
                let a = deep_half_float(data[o + 3])
                guard a > 1e-5 else { continue }
                let r = deep_half_float(data[o]) / a, g = deep_half_float(data[o + 1]) / a, b = deep_half_float(data[o + 2]) / a
                let y = max(0, 0.2126 * r + 0.7152 * g + 0.0722 * b)
                lums.append(y)
                if y > 1 { above += 1 }
                maxL = max(maxL, y)
            }
        }
        let sorted = lums.sorted()
        let p99 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
        return LumStats(max: maxL, p99: p99, fractionAbove1: Double(above) / Double(max(1, lums.count)), count: lums.count)
    }

    private func crop(_ image: CGImage, rect: CGRect) throws -> CGImage {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: r) else { throw ExportError.render }
        return cropped
    }

    /// The sandboxed test host can create a folder under `work/` and still be refused when it
    /// writes a file there, especially after the app is re-signed. Crops then go to the temp directory.
    private func writableDirectory(_ preferred: URL, fallbackName: String, log: String) throws -> URL {
        func probe(_ url: URL) throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let probe = url.appendingPathComponent(".write-probe")
            try Data([0x6D]).write(to: probe, options: .atomic)
            try FileManager.default.removeItem(at: probe)
        }
        do {
            try probe(preferred)
            return preferred
        } catch {
            let fallback = FileManager.default.temporaryDirectory.appendingPathComponent(fallbackName, isDirectory: true)
            try probe(fallback)
            print("[M16A] \(log)_fallback=\(fallback.path) reason=\(error)")
            return fallback
        }
    }

    /// Long-edge cap applied in pixels. `CIRAWFilter.scaleFactor` is also requested, and this
    /// keeps the suite on a crop-sized frame when a decoder ignores that scale.
    private func capped(_ image: CGImage, longEdge: Int) throws -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > longEdge else { return image }
        let scale = Double(longEdge) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        return try DeepLayer.scaled(image, width: width, height: height)
    }

    /// Lossless LZW TIFF through an in-memory destination, the same encoding `ImageExporter.tiffData` uses.
    /// File-URL destinations inside the sandboxed test host have failed with `MDB_MAP_FULL` on full frames.
    private func writePNG(_ image: CGImage, to url: URL) throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil) else {
            throw ExportError.encode
        }
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyTIFFCompression: 5] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            print("[M16A] TIFF finalize failed \(image.width)x\(image.height) bpc=\(image.bitsPerComponent) bitmap=\(image.bitmapInfo.rawValue)")
            throw ExportError.encode
        }
        try (data as Data).write(to: url, options: .atomic)
    }

    @Test func sixteenBitLZWTIFFRoundTrips() async throws {
        let context = try DeepLayer.context(width: 32, height: 24)
        context.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let image = try #require(context.makeImage())
        let encoded = try await ImageExporter.shared.tiffData(ExportRaster(image: image))
        let source = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.tiff.identifier)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 32 && decoded.height == 24)
        #expect(decoded.bitsPerComponent == 16)
    }
}