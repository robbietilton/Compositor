import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// Where time goes across the app: what the main thread spends on each step of an edit in the real window, menus and
/// panels included, and how long filters, files and layer commands take on a 24-megapixel picture. Run on its own, in a
/// Release build, with `TEST_RUNNER_PERFORMANCE_AUDIT=1` (see docs/performance.md); lines start with `AUDIT`.
@MainActor @Suite(.serialized)
struct PerformanceAuditTests {
    private static var runs: Bool { ProcessInfo.processInfo.environment["PERFORMANCE_AUDIT"] == "1" }
    private func report(_ line: String) { print("AUDIT \(line)") }

    /// A picture with gradients, shapes and grain, so nothing compresses or thresholds away to nothing.
    static func picture(_ width: Int, _ height: Int, seed start: UInt64 = 1, clear: Bool = false) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        var seed = start
        func random() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 11) / CGFloat(1 << 53) }
        if !clear {
            let colors = [CGColor(srgbRed: random(), green: 0.08, blue: 0.16, alpha: 1), CGColor(srgbRed: 0.7, green: random(), blue: 0.3, alpha: 1)]
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: [0, 1])!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        }
        for _ in 0..<400 {
            context.setFillColor(CGColor(srgbRed: random(), green: random(), blue: random(), alpha: 0.7))
            let side = CGFloat(width) * (0.005 + random() * 0.06)
            context.fillEllipse(in: CGRect(x: random() * CGFloat(width), y: random() * CGFloat(height), width: side, height: side))
        }
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        noise_add_at(data, width, height, context.bytesPerRow, 4, 0, 0, UInt32(truncatingIfNeeded: start), 0, 0)
        return try #require(context.makeImage())
    }

    static func asset(_ image: CGImage, _ name: String) throws -> ImportedImage {
        ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: name)
    }

    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        try autoreleasepool { try body() }
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    // MARK: - The window

    /// The app's own window and session: the menus belong to them, and a session made here would leave those out.
    private func appSession() throws -> (NSWindow, EditorSession) {
        func find(_ value: Any, depth: Int) -> CompositorApplicationDelegate? {
            if let found = value as? CompositorApplicationDelegate { return found }
            guard depth > 0 else { return nil }
            for child in Mirror(reflecting: value).children {
                if let found = find(child.value, depth: depth - 1) { return found }
            }
            return nil
        }
        let owner = try #require(NSApp.delegate)
        let delegate = try #require(find(owner, depth: 4))
        let window = try #require(NSApp.windows.first { $0.isVisible && $0.frame.width > 400 })
        return (window, delegate.session)
    }

    /// What `steps` cost the main thread, in CPU milliseconds each: the change itself and everything the window and menu
    /// bar do about it before the thread is idle again.
    /// Instructions run along with it, the whole app's, which the chip changing speed between runs doesn't sway.
    private func cost(_ steps: Int, _ step: (Int) -> Void) -> (median: Double, p95: Double, instructions: Double) {
        var times: [Double] = []
        var before: UInt64 = 0
        for index in -5..<steps {
            if index == 0 { before = instructions() }
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            step(max(0, index))
            for _ in 0..<4 { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.003)) }
            if index >= 0 { times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6) }
        }
        let run = Double(instructions() - before) / Double(steps) / 1e6
        times.sort()
        return (times[times.count / 2], times[min(times.count - 1, times.count * 95 / 100)], run)
    }
    private func instructions() -> UInt64 {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return usage.ri_instructions
    }

    @Test func window() async throws {
        guard Self.runs else { return }
        let (window, session) = try appSession()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.setFrame(CGRect(x: 60, y: 60, width: 1500, height: 950), display: true)
        try await Task.sleep(for: .seconds(1))
        session.createDocument(width: 4000, height: 3000)
        session.insert(try Self.asset(try Self.picture(4000, 3000), "Background"))
        for index in 0..<30 {
            session.insert(try Self.asset(try Self.picture(600, 500, seed: UInt64(index + 2), clear: true), "Layer \(index)"))
        }
        session.showsTransformControls = true
        try await Task.sleep(for: .seconds(1))

        // One step alone, over and over, to look at in Instruments.
        let only = ProcessInfo.processInfo.environment["PERFORMANCE_AUDIT_STEP"]
        func line(_ name: String, _ steps: Int = 60, _ step: (Int) -> Void) {
            if let only, only != name { step(0); return }
            let result = cost(only == nil ? steps : 400) { step($0 % steps) }
            report(String(format: "window | %@ | %.2f ms median | %.2f ms p95 | %.1f M instructions", name, result.median,
                          result.p95, result.instructions))
        }
        line("idle") { _ in }
        session.selectTool(.hand)
        line("pan") { _ in session.viewport.translate(by: CGSize(width: 3, height: 2)) }
        line("zoom") { index in session.zoom(to: 0.3 + CGFloat(index) * 0.01) }
        session.fit()
        session.selectTool(.move)
        session.beginTransform(persistent: false)
        let origin = session.transformEdit?.draft
        line("move a layer") { index in
            guard var draft = origin else { return }
            draft.origin.x += CGFloat(index * 6); draft.origin.y += CGFloat(index * 4)
            session.previewTransform(draft)
        }
        session.commitTransform()
        let ids = session.document?.layers.map(\.id) ?? []
        line("select a layer") { index in session.selectLayer(ids[ids.count - 1 - index % 20]) }
        line("show or hide a layer", 40) { _ in session.toggleLayerVisibility(ids[ids.count - 3]) }
        line("undo and redo", 40) { index in if index.isMultiple(of: 2) { session.undo() } else { session.redo() } }
        line("nudge a layer", 40) { index in session.nudgeLayer(dx: index.isMultiple(of: 2) ? 1 : -1, dy: 0) }
        line("switch tools", 40) { index in session.selectTool([.move, .brush, .marquee, .type, .shape][index % 5]) }
        session.selectLayer(ids[0])
        session.selectTool(.brush)
        session.brushSettings.diameter = 120
        session.beginBrush(at: CGPoint(x: 400, y: 400))
        line("brush stroke") { index in session.continueBrush(at: CGPoint(x: 400 + index * 40, y: 400 + index * 25)) }
        session.finishBrushImmediately()
        line("brush size", 40) { index in session.brushSettings.diameter = CGFloat(100 + index) }
        session.selectTool(.marquee)
        session.beginLasso(at: CGPoint(x: 200, y: 200), mode: .replace)
        line("drag a marquee") { index in session.dragMarquee(to: CGPoint(x: 300 + index * 40, y: 300 + index * 30), square: false, fromCenter: false) }
        session.finishLasso()
        session.deselect()
        session.document = nil
        #expect(session.brushError == nil)
    }

    // MARK: - Pixels and files

    @Test(arguments: FilterKind.allCases) func filter(_ kind: FilterKind) throws {
        // Left out: what waits on a model (Remove Background, and Rim Light, which finds a subject) or needs a selection.
        guard Self.runs, kind != .removeBackground, kind != .contentAwareFill, kind != .rimLight else { return }
        let image = try Self.photo()
        var settings = FilterSettings()
        settings.radius = 20; settings.distance = 100; settings.progressiveTo = 40; settings.distortion = 30
        settings.curves.channels[0] = [CurvePoint(x: 0, y: 20), CurvePoint(x: 128, y: 150), CurvePoint(x: 255, y: 240)]
        settings.exposure.exposure = 0.5
        settings.cameraRaw.exposure = 0.5; settings.cameraRaw.contrast = 15; settings.cameraRaw.shadows = 25; settings.cameraRaw.clarity = 15
        let job = FilterJob(kind: kind, image: image, settings: settings, scale: 1, selection: nil, mapping: .identity)
        var times: [Double] = []
        for _ in 0..<4 { times.append(try milliseconds { _ = try PixelFilter.run(job) }) }
        report(String(format: "filter | %@ | %.0f ms", kind.rawValue, median(Array(times.dropFirst()))))
    }

    private static var kept: CGImage?
    private static func photo() throws -> CGImage {
        if let kept { return kept }
        let image = try picture(6000, 4000)
        kept = image
        return image
    }

    @Test func files() async throws {
        guard Self.runs else { return }
        let session = EditorSession()
        session.createDocument(width: 4000, height: 3000)
        for index in 0..<8 {
            session.insert(try Self.asset(try Self.picture(4000, 3000, seed: UInt64(index + 1), clear: index > 0), "Layer \(index)"))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Audit.comp")
        func time(_ name: String, runs: Int = 3, _ body: () async throws -> Void) async rethrows {
            var times: [Double] = []
            for _ in 0..<runs {
                let start = CFAbsoluteTimeGetCurrent()
                try await body()
                times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            }
            report(String(format: "files | %@ | %.0f ms", name, median(times)))
        }
        let snapshot = try #require(session.projectSnapshot())
        await time("flatten 8 layers, 12 MP") { _ = try? await ImageExporter.shared.render(snapshot) }
        await time("Quick Look preview") { _ = await ImageExporter.shared.quickLookImages(snapshot) }
        try await time("save project, first time", runs: 1) { try await ProjectStore.shared.save(snapshot, to: url) }
        // One layer changed since, as most saves are.
        let last = try #require(session.document?.layers.indices.last)
        session.document?.layers[last].asset = try Self.asset(try Self.picture(4000, 3000, seed: 90, clear: true), "Changed")
        let changed = try #require(session.projectSnapshot())
        try await time("save project, one layer changed", runs: 1) { try await ProjectStore.shared.save(changed, to: url) }
        try await time("open project") { _ = try await ProjectStore.shared.load(from: url) }
        let raster = try await ImageExporter.shared.render(snapshot)
        try await time("PNG") { _ = try await ImageExporter.shared.pngData(raster) }
        try await time("JPEG") { _ = try await ImageExporter.shared.jpeg(raster, options: JPEGOptions()) }
        try await time("WebP") { _ = try await ImageExporter.shared.webp(raster, quality: 0.85) }
        var psd = Data()
        try await time("PSD write") { psd = try await ImageExporter.shared.psdData(snapshot).data }
        try await time("PSD read") { _ = try await ImageImporter.shared.photoshopAssets(PSDReader.read(psd)) }
    }

    @Test func commands() async throws {
        guard Self.runs else { return }
        let image = try Self.photo()
        let session = EditorSession()
        session.createDocument(width: 6000, height: 4000)
        session.insert(try Self.asset(image, "Photo"))
        session.insert(try Self.asset(try Self.picture(6000, 4000, seed: 9, clear: true), "Over"))
        func time(_ name: String, runs: Int = 3, reset: Bool = true, _ body: () async throws -> Void) async rethrows {
            var times: [Double] = []
            for _ in 0..<runs {
                let start = CFAbsoluteTimeGetCurrent()
                try await body()
                times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
                if reset { session.undo() }
            }
            report(String(format: "commands | %@ | %.0f ms", name, median(times)))
        }
        await time("thumbnail", reset: false) { _ = try? PixelAdjust.thumbnail(of: image) }
        await time("invert") { await session.invertPixels() }
        await time("merge down") { session.mergeLayers() }
        session.wandSettings.tolerance = 40
        await time("magic wand") { await session.magicWand(at: CGPoint(x: 3000, y: 2000), mode: .replace) }
        await session.magicWand(at: CGPoint(x: 3000, y: 2000), mode: .replace)
        await time("expand selection 20") { session.expandSelection(by: 20) }
        await time("feather selection 20") { session.featherSelection(by: 20) }
        await time("fill selection") { await session.fillSelection(with: .foreground) }
        await time("clear selected pixels") { await session.clearSelectedPixels() }
        session.deselect()
        await time("select all, copy", reset: false) { session.selectAll(); session.copySelection() }
    }
}
