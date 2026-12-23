import AVFoundation
import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// Export As › MOV: a movie layer played through the document's other layers.
@MainActor @Suite(.serialized)
struct MovieExportTests {
    private func session(_ clips: [URL], width: Int, height: Int) async throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        for url in clips {
            let (link, frame) = try await MovieFramePicker.open(url, remainingPixels: DocumentLimits.documentPixelBudget)
            session.insert(frame, movie: link)
        }
        return session
    }
    private func invert(_ session: EditorSession) throws {
        session.addAdjustment(.invert)
        #expect(session.activeLayer?.adjustment?.kind == .invert)
    }
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return out
    }
    private func difference(_ a: CGImage, _ b: CGImage) throws -> Double {
        #expect(a.width == b.width && a.height == b.height)
        let (a, b) = (try pixels(a), try pixels(b))
        return Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count) * 4 / 3
    }
    private func output() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).mov") }
    private let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

    /// Every frame is what a still export of the document on that frame gives, adjusted, at the export's size, with
    /// the movie's length, frames and sound.
    @Test(arguments: [false, true]) func playsThroughAdjustments(hdr: Bool) async throws {
        let clip = try await MoviePlaybackTests.clip(seconds: 2, width: 640, height: 360, hdr: hdr), url = output()
        defer { for file in [clip, url] { try? FileManager.default.removeItem(at: file) } }
        let session = try await session([clip], width: 700, height: 400)
        try invert(session)
        let snapshot = try #require(session.projectSnapshot())
        // Something is already there: it's replaced, as the save panel asked.
        try Data([1]).write(to: url)
        try await MovieExporter.export(snapshot, width: 351, height: 201, over: black, to: url)

        let result = AVURLAsset(url: url), source = AVURLAsset(url: clip)
        let track = try #require(try await result.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 350, height: 200))
        #expect(abs(try await track.load(.timeRange).duration.seconds - 2) < 0.05)
        #expect(abs(try await track.load(.nominalFrameRate) - 30) < 0.5)
        #expect(try await result.loadTracks(withMediaType: .audio).count == 1)
        let read = MovieFramePicker.frameGenerator(for: result), original = MovieFramePicker.frameGenerator(for: source)
        let movie = try #require(snapshot.movieLayers.first)
        for frame in [0, 30, 59] {
            let time = CMTime(value: CMTimeValue(frame), timescale: 30)
            var images = snapshot.images
            let shown = try await original.image(at: time).image
            images[movie.id] = ImportedImage(image: shown, thumbnail: shown, name: "")
            let still = try await ImageExporter.shared.render(ProjectSnapshot(manifest: snapshot.manifest, images: images))
            let expected = try await ImageExporter.shared.flattened(try await ImageExporter.shared.resized(still, width: 350, height: 200), over: black)
            let off = try difference(try await read.image(at: time).image, expected)
            #expect(off < 4, "frame \(frame): \(off) levels off")
        }
    }

    /// A phone's movie recorded upright comes out upright.
    @Test func turnsAsTheLayerDoes() async throws {
        let clip = try #require(Bundle.allBundles.lazy.compactMap { $0.url(forResource: "frame-picker-portrait", withExtension: "mov") }.first
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/frame-picker-portrait.mov"))
        let url = output()
        defer { try? FileManager.default.removeItem(at: url) }
        let (_, frame) = try await MovieFramePicker.open(clip, remainingPixels: DocumentLimits.documentPixelBudget)
        let session = try await session([clip], width: frame.image.width & ~1, height: frame.image.height & ~1)
        let snapshot = try #require(session.projectSnapshot())
        try await MovieExporter.export(snapshot, width: snapshot.manifest.width, height: snapshot.manifest.height, over: black, to: url)
        let first = try await MovieFramePicker.frameGenerator(for: AVURLAsset(url: url)).image(at: .zero).image
        let off = try difference(first, try await ImageExporter.shared.render(snapshot).image)
        #expect(off < 6, "\(off) levels off")
    }

    /// The longest movie sets the length, and a shorter one over it holds its last frame.
    @Test func playsSeveral() async throws {
        let long = try await MoviePlaybackTests.clip(seconds: 2, width: 640, height: 360)
        let short = try await MoviePlaybackTests.clip(seconds: 1, width: 320, height: 180), url = output()
        defer { for file in [long, short, url] { try? FileManager.default.removeItem(at: file) } }
        let snapshot = try #require(try await session([long, short], width: 640, height: 360).projectSnapshot())
        try await MovieExporter.export(snapshot, width: 640, height: 360, over: black, to: url)
        let result = AVURLAsset(url: url), read = MovieFramePicker.frameGenerator(for: result)
        #expect(abs(try await result.load(.duration).seconds - 2) < 0.05)
        // The short one's bar, yellow, crosses from x 160 to 480 in its second, and stays there.
        for (frame, x) in [(0, 164), (15, 324), (45, 474)] {
            let shown = try pixels(try await read.image(at: CMTime(value: CMTimeValue(frame), timescale: 30)).image)
            #expect(shown[(180 * 640 + x) * 4] > 200, "frame \(frame)")
        }
    }

    /// Canceled, it leaves the file that was there; a movie that has gone says so.
    @Test func stopsCleanly() async throws {
        let clip = try await MoviePlaybackTests.clip(seconds: 4, width: 1920, height: 1080), url = output()
        defer { for file in [clip, url] { try? FileManager.default.removeItem(at: file) } }
        let snapshot = try #require(try await session([clip], width: 1920, height: 1080).projectSnapshot())
        try Data([1, 2, 3]).write(to: url)
        let started = AsyncStream<Void>.makeStream(), black = black
        let job = Task { try await MovieExporter.export(snapshot, width: 1920, height: 1080, over: black, to: url) { if $0 > 0 { started.continuation.yield() } } }
        for await _ in started.stream { break }
        job.cancel()
        await #expect(throws: (any Error).self) { try await job.value }
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        try FileManager.default.removeItem(at: clip)
        await #expect(throws: MovieExportError.self) { try await MovieExporter.export(snapshot, width: 1920, height: 1080, over: black, to: url) }
    }

    /// Medium and Low take less room, near what the dialog says, at the same size and length.
    @Test(arguments: [1.0, 0.5]) func qualities(_ scale: Double) async throws {
        let made = try await MoviePlaybackTests.clip(seconds: 3, width: 1280, height: 720, detailed: true)
        defer { try? FileManager.default.removeItem(at: made) }
        // MOVIE_FILE: a movie of three seconds to try instead.
        let clip = ProcessInfo.processInfo.environment["MOVIE_FILE"].map { URL(fileURLWithPath: $0) } ?? made
        let snapshot = try #require(try await session([clip], width: 1280, height: 720).projectSnapshot())
        let width = Int(1280 * scale), height = Int(720 * scale)
        let estimate = try await MovieExporter.estimatedSize(snapshot, width: width, height: height)
        var last = Int.max
        for quality in MovieQuality.allCases {
            let url = output()
            defer { try? FileManager.default.removeItem(at: url) }
            try await MovieExporter.export(snapshot, width: width, height: height, quality: quality, over: black, to: url)
            let bytes = try Data(contentsOf: url).count, ratio = Double(bytes) / (Double(estimate) * quality.share)
            #expect(bytes < last && (0.6...1.6).contains(ratio), "\(quality) at \(scale): \(bytes) bytes, \(ratio) of the estimate")
            if let log = ProcessInfo.processInfo.environment["MOVIE_EXPORT_LOG"] {
                let old = (try? String(contentsOfFile: log + ".q", encoding: .utf8)) ?? ""
                try (old + "\(width) \(quality): \(bytes / 1000) KB, \(ratio) of the estimate\n").write(toFile: log + ".q", atomically: true, encoding: .utf8)
            }
            last = bytes
            let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: width, height: height))
            #expect(abs(try await track.load(.timeRange).duration.seconds - 3) < 0.05)
        }
    }

    /// The size asked for, around where H.264 gives way to HEVC.
    @Test(arguments: [CGSize(width: 3840, height: 2160), CGSize(width: 4096, height: 2160), CGSize(width: 3200, height: 3200), CGSize(width: 8192, height: 4096)]) func largeSizes(_ size: CGSize) async throws {
        let clip = try await MoviePlaybackTests.clip(seconds: 1, width: 320, height: 180), url = output()
        defer { for file in [clip, url] { try? FileManager.default.removeItem(at: file) } }
        let snapshot = try #require(try await session([clip], width: 600, height: 300).projectSnapshot())
        try await MovieExporter.export(snapshot, width: Int(size.width), height: Int(size.height), over: black, to: url)
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == size)
        await #expect(throws: MovieExportError.self) { try await MovieExporter.export(snapshot, width: 8194, height: 4096, over: black, to: url) }
    }

    /// Export As's own button writes the movie, then closes the dialog.
    @Test func exportsFromTheDialog() async throws {
        let clip = try await MoviePlaybackTests.clip(seconds: 2, width: 640, height: 360), url = output()
        defer { for file in [clip, url] { try? FileManager.default.removeItem(at: file) } }
        let session = try await session([clip], width: 640, height: 360)
        let snapshot = try #require(session.projectSnapshot()), raster = try await ImageExporter.shared.render(snapshot)
        var closed = false, barWhileChoosing = true
        weak var shown: NSView?
        func hasBar(_ view: NSView) -> Bool { view is NSProgressIndicator || view.subviews.contains(where: hasBar) }
        let host = NSHostingView(rootView: ExportAsSheet(raster: raster, snapshot: snapshot, session: session, format: .mov,
                                                         movieFile: {
            // The save panel is up: no progress yet.
            try? await Task.sleep(for: .milliseconds(300))
            barWhileChoosing = shown.map(hasBar) ?? true
            return url
        }) { closed = $0 == nil })
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        shown = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        if let folder = ProcessInfo.processInfo.environment["MOVIE_SHOT"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder))
        }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(window.performKeyEquivalent(with: key))
        var barWhileExporting = false
        for _ in 0..<1000 where !closed {
            barWhileExporting = barWhileExporting || hasBar(host)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(closed)
        #expect(!barWhileChoosing)
        #expect(barWhileExporting)
        #expect(abs(try await AVURLAsset(url: url).load(.duration).seconds - 2) < 0.05)
    }

    nonisolated private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return info.phys_footprint
    }

    /// How fast, and how much memory, on a clip of its own: MOVIE_EXPORT_LOG names the file to write.
    @Test func speed() async throws {
        guard let log = ProcessInfo.processInfo.environment["MOVIE_EXPORT_LOG"] else { return }
        var lines = ""
        for (width, height, seconds) in [(1920, 1080, 4), (3840, 2160, 2), (3840, 2160, 10)] {
            let clip = try await MoviePlaybackTests.clip(seconds: seconds, width: width, height: height), url = output()
            defer { for file in [clip, url] { try? FileManager.default.removeItem(at: file) } }
            let session = try await session([clip], width: width, height: height)
            try invert(session)
            let snapshot = try #require(session.projectSnapshot()), start = CFAbsoluteTimeGetCurrent()
            let watch = Task.detached {
                var most: UInt64 = 0
                while !Task.isCancelled { most = max(most, Self.footprint()); try? await Task.sleep(for: .milliseconds(20)) }
                return most / 1_048_576
            }
            try await MovieExporter.export(snapshot, width: width, height: height, over: black, to: url)
            let took = CFAbsoluteTimeGetCurrent() - start
            watch.cancel()
            let codec = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0].mediaSubType
            lines += "\(width)x\(height): \(took) s for \(seconds) s, \(Double(seconds * 30) / took) fps, peak \(await watch.value) MB, \(codec), \(try Data(contentsOf: url).count / 1000) KB\n"
        }
        try lines.write(toFile: log, atomically: true, encoding: .utf8)
    }
}
