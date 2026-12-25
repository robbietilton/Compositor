import AppKit
import AVFoundation
import SwiftUI
import VideoToolbox
import Testing
@testable import Compositor

/// Movie layers in the timeline: how soon Play plays, driven through its own button on a 4K clip made here.
@MainActor @Suite(.serialized)
struct MoviePlaybackTests {
    /// A 4K HEVC movie, a bar crossing it, with a silent soundtrack and four seconds between key frames, as cameras and
    /// phones record: `seconds` long at 30 frames a second. `detailed`: a texture passing by instead, as
    /// busy footage does.
    static func clip(seconds: Int = 6, width: Int = 3840, height: Int = 2160, hdr: Bool = false, detailed: Bool = false) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(url: url, fileType: .mov)
        var compression: [String: Any] = [AVVideoMaxKeyFrameIntervalKey: 120, AVVideoAverageBitRateKey: 40_000_000]
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height]
        if hdr {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        }
        settings[AVVideoCompressionPropertiesKey] = compression
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000])
        writer.add(video)
        writer.add(sound)
        guard writer.startWriting() else { throw ImageImportError.unreadable }
        writer.startSession(atSourceTime: .zero)
        var layout = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let soundFormat = try #require(format)
        var grain: CGImage?
        if detailed {
            let small = try BrushRaster.context(width: width / 4, height: height / 4, mask: false), bytes = try #require(small.data)
            arc4random_buf(bytes, small.bytesPerRow * small.height)
            for y in 0..<small.height { for x in 0..<small.width { bytes.storeBytes(of: 255, toByteOffset: y * small.bytesPerRow + x * 4 + 3, as: UInt8.self) } }
            grain = small.makeImage()
        }
        // Fed apart: the writer holds one back until the other has caught up.
        async let heard: Void = Self.silence(in: sound, format: soundFormat, frames: seconds * 30)
        for frame in 0..<(seconds * 30) {
            while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(frames.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let left = frame * width / (seconds * 30), bar = width / 20
            if hdr {
                // Ten bits at the top of sixteen: gray, with the bar brighter.
                for plane in 0..<2 {
                    let row = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane)
                    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, plane))
                    var line = [UInt16](repeating: (plane == 0 ? 300 : 512) << 6, count: row / 2)
                    if plane == 0 { for x in left..<min(width, left + bar) { line[x] = 800 << 6 } }
                    for y in 0..<CVPixelBufferGetHeightOfPlane(pixels, plane) { memcpy(base + y * row, line, row) }
                }
            } else {
                let context = try #require(CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
                context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.4, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setFillColor(CGColor(srgbRed: 1, green: 0.8, blue: 0.2, alpha: 1))
                context.fill(CGRect(x: left, y: 0, width: bar, height: height))
                if let grain {
                    context.draw(grain, in: CGRect(x: -frame * 3 - 1, y: -frame * 2 - 1, width: width * 2, height: height * 2))
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            frames.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        video.markAsFinished()
        try await heard
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ImageImportError.unreadable }
        return url
    }

    private static func silence(in sound: AVAssetWriterInput, format: CMAudioFormatDescription, frames: Int) async throws {
        for frame in 0..<frames {
            while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var block: CMBlockBuffer?, sample: CMSampleBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 1600 * 4, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: 1600 * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: try #require(block), offsetIntoDestination: 0, dataLength: 1600 * 4)
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: try #require(block),
                formatDescription: format, sampleCount: 1600,
                presentationTimeStamp: CMTime(value: CMTimeValue(frame * 1600), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample)
            sound.append(try #require(sample))
        }
        sound.markAsFinished()
    }

    private struct Timeline: View {
        let session: EditorSession
        var body: some View {
            if let layer = session.activeLayer, let movie = layer.movie {
                MovieTimeline(session: session, layer: layer, link: movie).id(layer.id).frame(width: 600)
            }
        }
    }

    /// The Play button, the first in the bar.
    private func playArea(_ host: NSView) -> CGRect { CGRect(x: 10, y: host.bounds.midY - 14, width: 40, height: 28) }
    private func look(_ host: NSView) throws -> Data {
        let area = playArea(host), rep = try #require(host.bitmapImageRepForCachingDisplay(in: area))
        host.cacheDisplay(in: area, to: rep)
        return try #require(rep.tiffRepresentation)
    }
    private func pressPlay(_ host: NSView) throws {
        let window = try #require(host.window), area = playArea(host)
        let point = host.convert(CGPoint(x: area.midX, y: area.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
        }
    }

    /// Milliseconds from pressing Play to the button showing Pause, and to the picture moving on the canvas.
    private func play(_ session: EditorSession, _ host: NSView) async throws -> (button: Double, moving: Double) {
        let before = session.moviePreview?.frame.image, playIcon = try look(host)
        let start = CFAbsoluteTimeGetCurrent()
        try pressPlay(host)
        var shown: Double?, first: CGImage?
        while CFAbsoluteTimeGetCurrent() - start < 5 {
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
            if shown == nil, try look(host) != playIcon { shown = elapsed }
            if let image = session.moviePreview?.frame.image, image !== before {
                // The first may be the frame it was already on; the next one is movement.
                if first == nil { first = image }
                else if image !== first { return (shown ?? elapsed, elapsed) }
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("The movie never played")
        return (.infinity, .infinity)
    }

    @Test func playStarts() async throws {
        guard let log = ProcessInfo.processInfo.environment["MOVIE_LOG"] else { return }
        var lines: [String] = []
        let wasMuted = UserDefaults.standard.object(forKey: "moviePlaybackMuted")
        defer { UserDefaults.standard.set(wasMuted, forKey: "moviePlaybackMuted") }
        for (hdr, muted) in [(false, false), (false, true), (true, false), (true, true)] {
          UserDefaults.standard.set(muted, forKey: "moviePlaybackMuted")
          let url = try await Self.clip(hdr: hdr)
          defer { try? FileManager.default.removeItem(at: url) }
          for run in 1...3 {
            let session = EditorSession()
            await session.importImages([url])
            #expect(session.activeLayer?.movie != nil)
            let host = NSHostingView(rootView: Timeline(session: session))
            let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 600, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFront(nil)
            try await Task.sleep(for: .seconds(1))
            let first = try await play(session, host)
            try await Task.sleep(for: .seconds(1))
            try pressPlay(host)
            try await Task.sleep(for: .seconds(1))
            let paused = session.activeLayer?.movie?.seconds ?? 0
            #expect(paused > 0.5 && paused < 3)
            let again = try await play(session, host)
            lines.append(String(format: "%@ run %d: first play: button %.0f ms, moving %.0f ms | play after pause at %.2f s: button %.0f ms, moving %.0f ms",
                                (hdr ? "HDR" : "SDR") + (muted ? " muted" : " sound"), run, first.button, first.moving, paused, again.button, again.moving))
            window.orderOut(nil)
            window.contentView = nil
            session.moviePlayback?.player.pause()
          }
        }
        try lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
    }

    @Test func playedToTheEndItStartsOver() async throws {
        guard ProcessInfo.processInfo.environment["MOVIE_LOG"] != nil else { return }
        let url = try await Self.clip(seconds: 1, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        await session.importImages([url])
        let host = NSHostingView(rootView: Timeline(session: session))
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 600, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(500))
        _ = try await play(session, host)
        try await Task.sleep(for: .seconds(2))
        let link = try #require(session.activeLayer?.movie)
        #expect(session.moviePlayback == nil && abs(link.seconds - link.duration) < 0.05)
        _ = try await play(session, host)
        #expect(try #require(session.moviePlayback).player.currentTime().seconds < 0.7)
        session.moviePlayback?.player.pause()
    }

    @Test func aMissingMovieDoesNotPlay() async throws {
        let url = try await Self.clip(seconds: 1, width: 320, height: 180)
        let session = EditorSession()
        await session.importImages([url])
        try FileManager.default.removeItem(at: url)
        let host = NSHostingView(rootView: Timeline(session: session))
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 600, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        for _ in 0..<2 {
            try pressPlay(host)
            try await Task.sleep(for: .milliseconds(300))
            #expect(session.moviePlayback == nil && session.activeLayer?.asset != nil)
        }
    }

    /// Copied to another project, made into a new one or duplicated, a movie is still a movie, at the frame it was on.
    @Test func aMovieLayerStaysAMovieWhenItIsCopied() async throws {
        let url = try await Self.clip(seconds: 1, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let workspace = ProjectWorkspace(), source = workspace.current
        await source.session.importImages([url])
        let index = try #require(source.session.document?.layers.indices.last)
        source.session.document?.layers[index].movie?.seconds = 0.5
        let layer = try #require(source.session.activeLayer), link = try #require(layer.movie)

        source.session.duplicateLayers([layer.id])
        #expect(source.session.document?.layers.compactMap(\.movie) == [link, link])

        let provider = NSItemProvider(item: Data(layer.id.uuidString.utf8) as NSData, typeIdentifier: ProjectWorkspace.layerType)
        await workspace.receiveProviders([provider])
        #expect(workspace.current !== source)
        #expect(workspace.current.session.activeLayer?.movie == link)
        let made = workspace.current
        workspace.select(source.id)
        await workspace.copyLayer(layer.id, into: made.id)
        #expect(made.session.document?.layers.compactMap(\.movie) == [link, link])
    }

    /// Cropping, trimming and resizing the canvas move a movie layer; they don't touch its frames, so it's still a movie.
    @Test func aMovieLayerStaysAMovieWhenTheCanvasChanges() async throws {
        let url = try await Self.clip(seconds: 1, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createDocument(width: 1000, height: 800)
        await session.importImages([url])
        let layer = try #require(session.activeLayer), link = try #require(layer.movie), frame = try #require(layer.asset?.image)
        #expect(layer.transform.origin == CGPoint(x: 340, y: 310))

        session.selectTool(.crop)
        session.cropRect = CGRect(x: 400, y: 350, width: 200, height: 100)
        await session.commitCrop()
        let cropped = try #require(session.document?.layers.first { $0.id == layer.id })
        #expect(session.document?.size == CGSize(width: 200, height: 100) && session.cropError == nil)
        #expect(cropped.movie == link && cropped.asset?.image === frame, "cut off by the canvas, not in its pixels")
        #expect(cropped.transform.origin == CGPoint(x: -60, y: -40) && cropped.transform.size == CGSize(width: 320, height: 180))
        // Kept through a save, and by undo.
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".comp")
        defer { try? FileManager.default.removeItem(at: saved) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: saved)
        #expect(try await ProjectStore.shared.load(from: saved).documentLayers.first { $0.id == layer.id }?.movie == link)
        session.undo()
        #expect(session.document?.size == CGSize(width: 1000, height: 800))
        #expect(session.document?.layers.first { $0.id == layer.id }?.movie == link)

        let larger = try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()), to: CanvasSizeOptions(width: 1200, height: 900))
        #expect(larger.documentLayers.first { $0.id == layer.id }?.movie == link)
        #expect(try await session.trim())
        #expect(session.document?.size == CGSize(width: 320, height: 180))
        #expect(session.document?.layers.first { $0.id == layer.id }?.movie == link)
    }

    @Test func imageSizeScalesAMovieLayersBoxAndNotItsFrames() async throws {
        let url = try await Self.clip(seconds: 1, width: 320, height: 180)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createDocument(width: 1000, height: 800)
        await session.importImages([url])
        let index = try #require(session.document?.layers.indices.last), link = try #require(session.activeLayer?.movie)
        func resized(_ width: Int, _ height: Int) async throws -> ImageLayer {
            let result = try await ImageResizer.shared.resize(try #require(session.projectSnapshot()),
                to: ImageSizeOptions(width: width, height: height, resolution: 72))
            return try #require(result.documentLayers.last)
        }
        let half = try await resized(500, 400)
        #expect(half.movie == link && half.asset?.image.width == 320)
        #expect(half.transform.origin == CGPoint(x: 170, y: 155) && half.transform.size == CGSize(width: 160, height: 90))
        // Stretched, and turned but in proportion: a box still holds it.
        let wide = try await resized(2000, 800)
        #expect(wide.movie == link && wide.transform.size == CGSize(width: 640, height: 180))
        session.document?.layers[index].transform.rotation = 30
        let turned = try await resized(500, 400)
        #expect(turned.movie == link && turned.transform.rotation == 30)
        // Turned and stretched it shears, so it's drawn as it looks: a still.
        #expect(try await resized(2000, 800).movie == nil)
    }
}
