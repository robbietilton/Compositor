import AppKit
import Testing
@testable import Compositor

/// Undo on a large 16-bit layer, as a RAW imports.
@MainActor @Suite(.serialized)
struct LargeHistoryTests {
    private func footprint() -> Double {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        return Double(info.ri_phys_footprint) / 1_048_576
    }

    @Test func strokes() async throws {
        guard let log = ProcessInfo.processInfo.environment["HISTORY_LOG"] else { return }
        let deep = try DeepLayer.image(try PerformanceAuditTests.picture(5472, 3648))
        let session = EditorSession()
        session.insert(try DeepLayer.asset(deep, name: "RAW"))
        session.history.reset()
        var lines: [String] = [], start = footprint()
        func note(_ name: String) {
            lines.append(String(format: "%@: %d undo steps, counted %.0f MB, really +%.0f MB", name, session.history.undoCount, Double(session.history.retainedBytes(current: session.document)) / 1_048_576, footprint() - start))
        }
        func stroke(_ n: Int) async {
            session.beginBrush(at: CGPoint(x: 600, y: 300 + n * 200))
            for i in 1...20 { session.continueBrush(at: CGPoint(x: 600 + i * 60, y: 300 + n * 200)) }
            await session.finishBrush()
        }
        session.selectTool(.brush)
        session.brushSettings.diameter = 200
        for n in 0..<60 {
            await stroke(n % 14)
            if n == 0 || n == 11 || n == 59 { note("after \(n + 1) brush strokes") }
        }
        for (tool, mode) in [("blur", BlurToolMode.blur), ("smudge", .smudge)] {
            session.history.reset()
            start = footprint()
            session.selectTool(.blur)
            session.blurMode = mode
            for n in 0..<8 {
                await stroke(n)
                if n == 0 || n == 7 { note("after \(n + 1) \(tool) strokes") }
            }
        }
        #expect(session.brushError == nil)
        try lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8)
    }

    /// Painting keeps only the tiles it touched, and is charged for no more: a dozen strokes stay well under one copy of
    /// the picture, and every one of them can be undone, back to the pixels there were.
    @Test func strokesAreChargedForTheirTilesAndAllUndo() async throws {
        let deep = try DeepLayer.image(try PerformanceAuditTests.picture(2400, 1600))
        let session = EditorSession()
        session.insert(try DeepLayer.asset(deep, name: "RAW"))
        session.history.reset()
        let original = try #require(session.document?.layers.last?.asset)
        session.selectTool(.brush)
        session.brushSettings.diameter = 60
        for n in 0..<12 {
            session.beginBrush(at: CGPoint(x: 300, y: 100 + n * 110))
            session.continueBrush(at: CGPoint(x: 700, y: 100 + n * 110))
            await session.finishBrush()
        }
        #expect(session.history.undoCount == 12)
        #expect(session.history.retainedBytes(current: session.document) < 2400 * 1600 * 4)
        // Smudged at 16 bits, which does keep a copy: counted as one.
        session.selectTool(.blur)
        session.blurMode = .smudge
        session.beginBrush(at: CGPoint(x: 1200, y: 300))
        session.continueBrush(at: CGPoint(x: 1600, y: 700))
        await session.finishBrush()
        #expect(session.history.undoCount == 13 && session.brushError == nil)
        #expect(session.history.retainedBytes(current: session.document) >= 2400 * 1600 * 8)
        while session.history.canUndo { session.undo() }
        let restored = try #require(session.document?.layers.last?.asset)
        #expect(restored.image === original.image && restored.deep === original.deep)
        while session.history.canRedo { session.redo() }
        #expect(session.history.undoCount == 13)
    }

    /// The oldest steps still go once there's no more room for them.
    @Test func theOldestStepsGoPastTheLimit() throws {
        #expect(DocumentHistory.defaultByteLimit >= 512 * 1024 * 1024)
        let history = DocumentHistory(retainedByteLimit: 3 * 200 * 200 * 4)
        var document = CanvasDocument(width: 200, height: 200)
        func asset() throws -> ImportedImage {
            let image = try #require(try BrushRaster.context(width: 200, height: 200, mask: false).makeImage())
            return ImportedImage(image: image, thumbnail: image, name: "Pixels")
        }
        document.layers = [ImageLayer(asset: try asset(), origin: .zero)]
        for _ in 0..<8 {
            history.begin("Edit", document: document, selection: nil)
            document.layers[0].asset = try asset()
            history.end(document: document, selection: nil)
        }
        #expect(history.undoCount == 3)
    }
}
