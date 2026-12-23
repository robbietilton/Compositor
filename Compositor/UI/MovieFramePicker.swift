import AppKit
import SwiftUI
import CoreImage
import AVFoundation

nonisolated struct MovieLink: Codable, Equatable, Sendable {
    let bookmark: Data
    let duration: Double
    var seconds: Double
}

@MainActor
enum MovieFramePicker {
    static func open(_ url: URL, remainingPixels: Int) async throws -> (MovieLink, ImportedImage) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard try await asset.load(.isPlayable),
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ImageImportError.unsupported
        }
        let size = try await track.load(.naturalSize)
        let range = try await track.load(.timeRange)
        guard size.width > 0, size.height > 0, max(size.width, size.height) <= CGFloat(DocumentLimits.maxSide),
              size.width * size.height <= CGFloat(remainingPixels) else { throw ImageImportError.tooLarge }
        guard range.duration.isNumeric, range.duration > .zero else { throw ImageImportError.unreadable }
        let bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        let link = MovieLink(bookmark: bookmark, duration: range.duration.seconds, seconds: 0)
        let first = try await frame(in: asset, at: range.start, range: range, name: url.deletingPathExtension().lastPathComponent, remainingPixels: remainingPixels)
        return (link, first)
    }

    static func frame(in asset: AVAsset, at time: CMTime, range: CMTimeRange, name: String,
                      remainingPixels: Int) async throws -> ImportedImage {
        let generator = frameGenerator(for: asset)
        let image = try await generator.image(at: frameTime(time, in: range)).image
        guard max(image.width, image.height) <= DocumentLimits.maxSide,
              image.width * image.height <= remainingPixels else { throw ImageImportError.tooLarge }
        return ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: name)
    }

    nonisolated static func frameGenerator(for asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }

    nonisolated static func frameTime(_ time: CMTime, in range: CMTimeRange) -> CMTime {
        // The end of the track is exclusive. Scrubbing all the way right selects its last frame.
        let last = range.end - CMTime(value: 1, timescale: max(range.end.timescale, 60000))
        return max(range.start, min(time.isNumeric ? time : range.start, last))
    }
}

struct MovieTimeline: View {
    let session: EditorSession
    let layer: ImageLayer
    let link: MovieLink
    @State private var job: Task<Void, Never>?
    @State private var requested: Double?
    @AppStorage("moviePlaybackMuted") private var muted = false
    @State private var dragging = false
    @State private var failure: String?
    @State private var reader: AVURLAsset?
    @State private var scopedURL: URL?

    private static let frameContext = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])

    /// The layer's movie, open and ready to play: opening it when Play was pressed kept the picture still for a third of a
    /// second or more. One player for playing and scrubbing, kept while the layer is selected.
    private struct Source {
        let player: AVPlayer
        let item: AVPlayerItem
        let range: CMTimeRange
        /// Where the frames come from: the player as it decodes, or for HDR a generator, which converts them as a still's.
        let frames: Frames
        enum Frames { case output(AVPlayerItemVideoOutput, CGAffineTransform), hdr(AVAssetImageGenerator) }
    }
    @State private var opening: Task<Source, Error>?
    @State private var scrubJob: Task<Void, Never>?
    /// What Play would play next: another frame, with or without sound, or another movie has to be readied again.
    private struct Cue: Equatable { let bookmark: Data, seconds: Double, muted: Bool }

    var body: some View {
        HStack {
            Button { togglePlayback() } label: {
                controlIcon(observer == nil ? "play.fill" : "pause.fill")
            }
            .accessibilityLabel(observer == nil ? "Play" : "Pause")
            Button { muted.toggle() } label: {
                controlIcon(muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
                .accessibilityLabel(muted ? "Unmute movie" : "Mute movie")
                .help(muted ? "Unmute movie" : "Mute movie")
            AppSlider(value: Binding(get: { requested ?? link.seconds }, set: { if dragging { scrub($0) } else { seek($0) } }),
                      in: 0...link.duration, onEditingChanged: { editing in
                if editing { job?.cancel(); job = nil; stopPlayback() }
                dragging = editing
                if !editing { seek(requested ?? link.seconds) }
            })
            .accessibilityLabel("Movie playhead")
            Text(Duration.seconds(requested ?? link.seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 2))))
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .frame(height: LayersFooter.height)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Grab Frame") { grab() }.disabled(job != nil || observer != nil || !session.canEditLayers)
            Button("Relink…") { relink() }
        }
        .onChange(of: muted) { _, value in
            if let playback = session.moviePlayback, playback.id == layer.id {
                playback.player.isMuted = value
                // Off since it was started muted (see `useSound`). Muted while it plays, it's only silenced: no hitch.
                if !value, let item = playback.player.currentItem { Self.useSound(true, in: item) }
            }
        }
        .overlay(alignment: .topLeading) { if let failure { Text(failure).font(.caption).offset(y: -15) } }
        .task(id: session.moviePlayback.map { ObjectIdentifier($0.player) }) {
            guard let playback = session.moviePlayback, playback.id == layer.id else { return }
            await showFrames(from: playback.player)
        }
        .task(id: Cue(bookmark: link.bookmark, seconds: link.seconds, muted: muted)) { await cue() }
        .onDisappear { stopPlayback(); job?.cancel(); session.moviePreview = nil; releaseSource() }
    }

    /// Opens the movie the first time it's needed; whatever needs it meanwhile waits for the same one.
    private func opened() async throws -> Source {
        if let opening { return try await opening.value }
        let asset = try source()
        let task = Task { try await Self.open(asset) }
        opening = task
        return try await task.value
    }

    private static func open(_ asset: AVURLAsset) async throws -> Source {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ImageImportError.unreadable }
        let (range, transform) = try await track.load(.timeRange, .preferredTransform)
        let hdr = try? await asset.loadTracks(withMediaCharacteristic: .containsHDRVideo)
        let item = AVPlayerItem(asset: asset)
        item.forwardPlaybackEndTime = range.end
        let frames: Source.Frames
        if hdr?.contains(where: { $0.trackID == track.trackID }) == true {
            // Use the same native HDR conversion as a paused frame. A single reusable generator
            // decodes at preview size, and each request follows the player's current clock.
            let generator = MovieFramePicker.frameGenerator(for: asset)
            generator.maximumSize = CGSize(width: 960, height: 960)
            frames = .hdr(generator)
        } else {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(output)
            // Track transforms use a top-left origin. Core Image uses a bottom-left origin.
            frames = .output(output, CGAffineTransform(a: transform.a, b: -transform.b, c: -transform.c, d: transform.d, tx: 0, ty: 0))
        }
        return Source(player: AVPlayer(playerItem: item), item: item, range: range, frames: frames)
    }

    /// Where Play starts: the playhead, or from the top when it's at the end.
    private var startSeconds: Double {
        let seconds = requested ?? link.seconds
        return seconds >= link.duration ? 0 : seconds
    }

    /// Puts the player on the frame Play would start from, its first frames decoded, so pressing it only has to go. A
    /// movie that can't be opened says so when it's played.
    private func cue() async {
        guard observer == nil, !dragging, let source = try? await opened() else { return }
        while source.item.status == .unknown {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
        guard source.item.status == .readyToPlay, observer == nil, !dragging, scrubJob == nil else { return }
        Self.useSound(!muted, in: source.item)
        await move(source, to: startSeconds)
        guard !Task.isCancelled, observer == nil, !dragging, scrubJob == nil, source.player.rate == 0 else { return }
        if case .hdr(let generator) = source.frames {
            _ = try? await generator.image(at: MovieFramePicker.frameTime(source.player.currentTime(), in: source.range))
        }
        guard !Task.isCancelled, observer == nil, !dragging, scrubJob == nil, source.player.rate == 0 else { return }
        _ = await source.player.preroll(atRate: 1)
    }

    /// The soundtrack on, or off altogether. Playing one, silenced or not, the picture waits for the sound to get going, a
    /// fifth of a second or more on wireless headphones; without it, it starts at once.
    private static func useSound(_ on: Bool, in item: AVPlayerItem) {
        for track in item.tracks where track.assetTrack?.mediaType == .audio && track.isEnabled != on { track.isEnabled = on }
    }

    /// The player at exactly `seconds`, unless it's there already.
    private func move(_ source: Source, to seconds: Double) async {
        let time = source.range.start + CMTime(seconds: seconds, preferredTimescale: 600000)
        guard abs((source.player.currentTime() - time).seconds) > 0.002 else { return }
        await source.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func showFrames(from player: AVPlayer) async {
        guard let poster = layer.asset, let source = try? await opened(), source.player === player, !Task.isCancelled else { return }
        let output: AVPlayerItemVideoOutput, orientation: CGAffineTransform
        switch source.frames {
        case .hdr(let generator): await showHDRFrames(from: player, generator: generator, range: source.range, poster: poster); return
        case .output(let made, let transform): (output, orientation) = (made, transform)
        }
        while !Task.isCancelled, session.moviePlayback?.player === player {
            let time = player.rate == 0 ? player.currentTime() : output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time),
               let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                let image = CIImage(cvPixelBuffer: pixels).transformed(by: orientation)
                // Keep the decoder's RGB values and profile together, as the still generator does.
                if let rendered = Self.frameContext.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: nil) {
                    let frame = CVImageBufferGetColorSpace(pixels).flatMap { rendered.copy(colorSpace: $0.takeUnretainedValue()) } ?? rendered
                    session.moviePreview = (layer.id, ImportedImage(image: frame, thumbnail: poster.thumbnail, name: poster.name))
                }
            }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        }
    }

    private func showHDRFrames(from player: AVPlayer, generator: AVAssetImageGenerator, range: CMTimeRange, poster: ImportedImage) async {
        let clock = ContinuousClock()
        var previous = CMTime.invalid
        while !Task.isCancelled, session.moviePlayback?.player === player {
            let nextRefresh = clock.now + .milliseconds(33)
            let current = MovieFramePicker.frameTime(player.currentTime(), in: range)
            let time = player.rate == 0 ? current
                : range.start + CMTimeConvertScale(current - range.start, timescale: 30, method: .roundTowardZero)
            if !previous.isValid || time != previous {
                previous = time
                if let result = try? await generator.image(at: time),
                   !Task.isCancelled, session.moviePlayback?.player === player {
                    session.moviePreview = (layer.id, ImportedImage(image: result.image, thumbnail: poster.thumbnail, name: poster.name))
                }
            }
            do { try await clock.sleep(until: nextRefresh) } catch { return }
        }
    }

    private func controlIcon(_ name: String) -> some View {
        Image(systemName: name)
            .frame(width: 20, height: 18)
    }

    private func releaseSource() {
        cancelScrub()
        opening?.cancel()
        opening = nil
        reader = nil
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
    }

    @State private var observer: Any?
    @State private var playbackStart = CMTime.zero
    private func source() throws -> AVURLAsset {
        if reader == nil {
            var stale = false
            let url = try URL(resolvingBookmarkData: link.bookmark, options: [.withSecurityScope, .withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            if url.startAccessingSecurityScopedResource() { scopedURL = url }
            reader = AVURLAsset(url: url)
        }
        guard let reader else { throw ImageImportError.unreadable }
        return reader
    }

    private func stopPlayback(keepFrame: Bool = false) {
        guard let playback = session.moviePlayback, playback.id == layer.id else { return }
        playback.player.pause()
        if let observer { playback.player.removeTimeObserver(observer) }
        observer = nil
        if !keepFrame { session.moviePlayback = nil }
    }

    private func togglePlayback() {
        if observer != nil, let playback = session.moviePlayback, playback.id == layer.id {
            playback.player.pause()
            seek(max(0, (playback.player.currentTime() - playbackStart).seconds), keepFrame: true)
            return
        }
        job?.cancel()
        job = Task {
            do {
                let source = try await opened()
                let player = source.player, item = source.item, range = source.range
                // There already, as a rule (see `cue`).
                await move(source, to: startSeconds)
                try Task.checkCancellation()
                Self.useSound(!muted, in: item)
                player.isMuted = muted
                playbackStart = range.start
                session.moviePlayback = (layer.id, player)
                observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 24), queue: .main) { time in
                    MainActor.assumeIsolated {
                        guard observer != nil, session.moviePlayback?.player === player else { return }
                        requested = min(link.duration, max(0, (time - range.start).seconds))
                        if time >= range.end { seek(link.duration, keepFrame: true) }
                        else if item.status == .failed { stopPlayback(); failure = item.error?.localizedDescription }
                    }
                }
                failure = nil
                player.playImmediately(atRate: 1)
            } catch {
                guard !Task.isCancelled else { return }
                // Tried afresh next time: the disk it's on may be back.
                releaseSource()
                failure = "Movie unavailable. Right-click the timeline to relink and play."
            }
            job = nil
        }
    }

    private func cancelScrub() {
        scrubJob?.cancel()
        scrubJob = nil
    }

    // Keep one decoder warm while dragging. If the pointer moves during a seek, jump
    // straight to its newest position once that seek finishes.
    private func scrub(_ seconds: Double) {
        requested = seconds
        guard scrubJob == nil else { return }
        scrubJob = Task {
            do {
                let source = try await opened()
                try Task.checkCancellation()
                let player = source.player, range = source.range
                if session.moviePlayback?.player !== player { session.moviePlayback = (layer.id, player) }
                while let target = requested {
                    try Task.checkCancellation()
                    let time = range.start + CMTime(seconds: target, preferredTimescale: 600000)
                    let tolerance = CMTime(value: 1, timescale: 12)
                    await player.seek(to: min(time, range.end - CMTime(value: 1, timescale: 600000)),
                                      toleranceBefore: tolerance, toleranceAfter: tolerance)
                    if requested == target { break }
                }
            } catch {
                if !Task.isCancelled {
                    opening = nil
                    failure = "Movie unavailable. Right-click the timeline to relink and scrub."
                }
            }
            if !Task.isCancelled { scrubJob = nil }
        }
    }

    private func seek(_ seconds: Double, keepFrame: Bool = false) {
        cancelScrub()
        stopPlayback(keepFrame: keepFrame)
        job?.cancel()
        requested = seconds
        job = Task {
            do {
                let reader = try source()
                let tracks = try await reader.loadTracks(withMediaType: .video)
                guard let track = tracks.first else { throw ImageImportError.unreadable }
                let range = try await track.load(.timeRange)
                let time = range.start + CMTime(seconds: seconds, preferredTimescale: 600000)
                try Task.checkCancellation()
                let frame = try await MovieFramePicker.frame(in: reader, at: time, range: range, name: layer.name,
                                                             remainingPixels: DocumentLimits.documentPixelBudget)
                try Task.checkCancellation()
                guard session.activeLayerID == layer.id, let index = session.document?.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                failure = nil
                session.beginEdit("Select Movie Frame")
                session.document?.layers[index].asset = frame
                session.document?.layers[index].movie?.seconds = min(link.duration, max(0, (time - range.start).seconds))
                session.endEdit()
                session.moviePreview = nil
                if keepFrame { stopPlayback() }
                requested = nil
            } catch {
                guard !Task.isCancelled else { return }
                if keepFrame { stopPlayback() }
                failure = "Movie unavailable. Right-click the timeline to relink and scrub."
                requested = nil
                session.moviePreview = nil
            }
            if !Task.isCancelled { job = nil }
        }
    }

    private func grab() {
        guard let index = session.document?.layers.firstIndex(where: { $0.id == layer.id }), let asset = layer.asset else { return }
        let layers = session.document?.layers ?? []
        let usedPixels = layers.reduce(0) { sum, layer in
            sum + (layer.asset.map { $0.image.width * $0.image.height } ?? 0)
                + (layer.gifAnimation?.framePixels.values.reduce(0) { $0 + $1.image.width * $1.image.height } ?? 0)
        }
        guard layers.count < 10000, asset.image.width * asset.image.height <= DocumentLimits.documentPixelBudget - usedPixels else {
            session.importError = ImageImportError.tooLarge.localizedDescription
            return
        }
        session.moviePreview = nil
        var still = ImageLayer(asset: asset, origin: layer.origin)
        still.name = "\(layer.name) · \(Duration.seconds(link.seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 2))))"
        still.transform = layer.transform
        still.parentID = layer.parentID
        session.beginEdit("Grab Movie Frame")
        session.document?.layers.insert(still, at: index + 1)
        session.endEdit()
    }

    private func relink() {
        stopPlayback()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        job?.cancel()
        job = Task {
            defer { if !Task.isCancelled { job = nil } }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let (replacement, frame) = try await MovieFramePicker.open(url, remainingPixels: DocumentLimits.documentPixelBudget)
                guard !Task.isCancelled, let index = session.document?.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                releaseSource()
                session.beginEdit("Relink Movie")
                session.document?.layers[index].movie = replacement
                session.document?.layers[index].asset = frame
                session.endEdit()
                requested = nil
                failure = nil
            } catch { failure = error.localizedDescription }
        }
    }
}
