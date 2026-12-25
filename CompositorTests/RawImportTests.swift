import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Importing a camera RAW: the layer made ahead is the one that would have been made, and only for the same settings.
@MainActor @Suite(.serialized)
struct RawImportTests {
    /// Camera files are too large to keep in the project: set `TEST_RUNNER_RAW_FILE` to one's path to run these on it.
    private var file: URL? { ProcessInfo.processInfo.environment["RAW_FILE"].map { URL(fileURLWithPath: $0) } }
    private func bytes(_ image: CGImage?) -> Data? { image?.dataProvider?.data as Data? }

    @Test func onlyWhatFitsEasilyInMemoryIsPrepared() {
        #expect(RawImporter.canPrepare(pixels: 20_000_000, memory: 8 << 30))
        #expect(!RawImporter.canPrepare(pixels: 100_000_000, memory: 8 << 30))
        #expect(RawImporter.canPrepare(pixels: 100_000_000, memory: 64 << 30))
    }

    @Test func aFileThatIsNotARAWFailsWithoutALayer() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dng")
        try? Data("not a RAW".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let queue = RawImporter.Queue()
        await queue.prepare(url, settings: RawDevelopSettings())
        await #expect(throws: (any Error).self) { try await queue.layer(url, settings: RawDevelopSettings()) }
    }

    @Test func thePreparedLayerIsTheSameAndOnlyForItsSettings() async throws {
        guard let file else { return }
        let queue = RawImporter.Queue()
        let shot = try #require(await queue.asShot(file))
        let plain = try RawImporter.layer(file, settings: shot)
        await queue.prepare(file, settings: shot)
        let prepared = try await queue.layer(file, settings: shot)
        #expect(bytes(prepared.deep) == bytes(plain.deep) && bytes(prepared.image) == bytes(plain.image))
        #expect(prepared.name == file.deletingPathExtension().lastPathComponent)
        var brighter = shot
        brighter.exposure = 1
        await queue.prepare(file, settings: shot)
        let changed = try await queue.layer(file, settings: brighter)
        #expect(bytes(changed.deep) == bytes(try RawImporter.layer(file, settings: brighter).deep))
        #expect(bytes(changed.deep) != bytes(plain.deep))
    }

    /// The whole import, with the main thread's longest silence.
    @Test func importingLeavesTheWindowResponsive() async throws {
        guard let file else { return }
        for prepares in [true, false] {
            let session = EditorSession()
            var pressed = 0.0
            session.confirmRawDevelop = { url, settings in
                _ = await RawImporter.Queue.shared.develop(url, settings: settings, limit: 800)
                if prepares {
                    await RawImporter.Queue.shared.prepare(url, settings: settings)
                    try? await Task.sleep(for: .seconds(1))
                }
                pressed = CFAbsoluteTimeGetCurrent()
                return settings
            }
            var longest = 0.0, last = CFAbsoluteTimeGetCurrent()
            let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let now = CFAbsoluteTimeGetCurrent()
                    longest = max(longest, now - last)
                    last = now
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            await session.importImages([file])
            let waited = CFAbsoluteTimeGetCurrent() - pressed
            try? await Task.sleep(for: .milliseconds(20))
            timer.invalidate()
            #expect(session.activeLayer?.asset?.deep != nil && session.importError == nil)
            let line = String(format: "RAW import, prepared %d: %.0f ms after Import, main thread held %.0f ms at most", prepares ? 1 : 0, waited * 1000, longest * 1000)
            print(line)
            if let log = ProcessInfo.processInfo.environment["RAW_LOG"], let handle = FileHandle(forWritingAtPath: log) {
                handle.seekToEndOfFile()
                handle.write(Data((line + "\n").utf8))
            }
            #expect(longest < 0.15)
        }
    }
}
