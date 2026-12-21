import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// What the quicker paths must still get right: files reused between saves, layers worked on several at once, controls
/// kept from one layer to the next, and state published apart from what it's taken from.
@MainActor @Suite(.serialized)
struct PerformanceBehaviorTests {
    private func image(_ red: CGFloat, width: Int = 40, height: Int = 30) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: red, green: 0.5, blue: 0.25, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }
    private func asset(_ red: CGFloat, _ name: String) throws -> ImportedImage {
        let image = try image(red)
        return ImportedImage(image: image, thumbnail: image, name: name)
    }
    private func red(_ image: CGImage) throws -> UInt8 {
        let context = try BrushRaster.copy(image)
        return try withExtendedLifetime(context) { try #require(context.data).assumingMemoryBound(to: UInt8.self)[0] }
    }
    private func session(layers count: Int) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        for index in 0..<count { session.insert(try asset(CGFloat(index) / 10, "Layer \(index)")) }
        return session
    }

    // MARK: Parallel work

    @Test func parallelWorkKeepsTheOrderAndTheFirstError() throws {
        #expect(try ParallelWork.map(Array(0..<200), pixels: 1) { $0 * 2 } == (0..<200).map { $0 * 2 })
        #expect(try ParallelWork.map([Int](), pixels: 1) { $0 } == [])
        struct Failure: Error, Equatable { let item: Int }
        #expect(throws: Failure(item: 3)) {
            try ParallelWork.map(Array(0..<50), pixels: 1) { item in
                if item == 3 || item == 40 { throw Failure(item: item) }
                return item
            }
        }
    }

    @Test func largerImagesAreWorkedOnFewerAtOnce() {
        let sixteen: UInt64 = 16 << 30
        #expect(ParallelWork.limit(pixels: 12_000_000, memory: sixteen, cores: 10) == 10)
        #expect(ParallelWork.limit(pixels: 100_000_000, memory: sixteen, cores: 10) == 2)
        #expect(ParallelWork.limit(pixels: 900_000_000, memory: sixteen, cores: 10) == 1)
        #expect(ParallelWork.limit(pixels: 0, memory: sixteen, cores: 10) == 10)
    }

    @Test func aCanceledTaskStopsOnlyWorkThatAsksForIt() async {
        let results = await Task { () -> (Int?, Int?) in
            withUnsafeCurrentTask { $0?.cancel() }
            return ((try? ParallelWork.map([1, 2, 3], pixels: 1) { $0 })?.count,
                    (try? ParallelWork.map([1, 2, 3], pixels: 1, cancels: true) { $0 })?.count)
        }.value
        #expect(results.0 == 3, "a save goes through")
        #expect(results.1 == nil)
    }

    // MARK: Projects

    @Test func savingAgainWritesWhatChangedAndKeepsWhatDidNot() async throws {
        let session = try session(layers: 4)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Test.comp"), store = ProjectStore()
        let ids = try #require(session.document?.layers.map(\.id))
        func bytes(_ id: UUID) throws -> Data { try Data(contentsOf: url.appendingPathComponent("images/\(id.uuidString).png")) }

        try await store.save(try #require(session.projectSnapshot()), to: url)
        let first = try ids.map(bytes)
        session.document?.layers[1].asset = try asset(0.9, "Changed")
        try await store.save(try #require(session.projectSnapshot()), to: url)
        #expect(try bytes(ids[0]) == first[0])
        #expect(try bytes(ids[1]) != first[1])
        // Back to the earlier pixels, as undo does, and to another file: never what was saved in between.
        session.document?.layers[1].asset = try asset(0.1, "Back")
        let other = folder.appendingPathComponent("Other.comp")
        try await store.save(try #require(session.projectSnapshot()), to: other)
        let loaded = try await store.load(from: other)
        for (index, id) in ids.enumerated() {
            #expect(try red(try #require(loaded.images[id]).image) == red(try #require(session.document?.layers[index].asset).image))
        }
    }

    @Test func aLayerTakenToEightBitsIsSavedAtEight() async throws {
        let session = try session(layers: 1)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Deep.comp"), store = ProjectStore()
        let id = try #require(session.document?.layers.last?.id)
        session.selectLayer(id)
        session.convertLayers(toSixteenBit: true)
        let deep = try #require(session.document?.layers.last?.asset)
        #expect(deep.deep != nil)
        try await store.save(try #require(session.projectSnapshot()), to: url)
        #expect(try await store.load(from: url).images[id]?.deep != nil)
        // The very same 8-bit image, without the 16-bit pixels it came from.
        let last = try #require(session.document?.layers.indices.last)
        session.document?.layers[last].asset = ImportedImage(image: deep.image, thumbnail: deep.thumbnail, name: deep.name)
        try await store.save(try #require(session.projectSnapshot()), to: url)
        let loaded = try #require(try await store.load(from: url).images[id])
        #expect(loaded.deep == nil)
    }

    // MARK: Color profiles

    @Test func profilesAreReadAgainOnlyWhenAFolderChanges() throws {
        let before = CMYK.installed()
        let generic = try #require(CMYK.generic)
        #expect(CMYK.installed() == before)
        let chosen = CMYK.chosen
        defer { CMYK.chosen = chosen }
        let name = "Audit \(UUID().uuidString)"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".icc")
        try generic.data.write(to: file)
        let stored = CMYK.loadedFolder.appendingPathComponent(file.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: stored) }
        _ = try CMYK.load(file)
        #expect(CMYK.installed().contains { $0.name == name })
        #expect(CMYK.chosen?.name == name)
        try FileManager.default.removeItem(at: stored)
        #expect(!CMYK.installed().contains { $0.name == name })
    }

    // MARK: Observed state

    @Test func whatTheMenusReadFollowsTheEdit() throws {
        let session = try session(layers: 2)
        #expect(session.hasDocument && session.canEditLayers)
        session.beginTransform(persistent: true)
        #expect(session.transformPhase == TransformPhase(session.transformEdit))
        #expect(session.transformPhase.isActive && session.transformPhase.isPersistent && !session.canEditLayers)
        // A step of a drag tells the menus nothing.
        var told = false
        withObservationTracking { _ = session.canEditLayers; _ = session.canUndo; _ = session.canTransformSelection } onChange: { told = true }
        var draft = try #require(session.transformEdit?.draft)
        draft.origin.x += 5
        session.previewTransform(draft)
        #expect(!told)
        session.cancelTransform()
        #expect(told && session.canEditLayers && session.transformPhase == TransformPhase(nil))
        session.document = nil
        #expect(!session.hasDocument && !session.canEditLayers)
    }

    // MARK: Controls kept between layers

    private func field(_ view: NSView, where matches: (NSTextField) -> Bool) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, matches(field) { return field }
        for child in view.subviews { if let found = field(child, where: matches) { return found } }
        return nil
    }
    private func settle() { for _ in 0..<8 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) } }

    @Test func aPercentageTypedForOneLayerNeverReachesAnother() throws {
        let session = try session(layers: 2)
        let ids = try #require(session.document?.layers.map(\.id))
        for (index, opacity) in [(0, 0.333), (1, 0.8)] { session.document?.layers[index].opacity = opacity }
        session.selectLayer(ids[1])
        struct Controls: View {
            let session: EditorSession
            var body: some View { LayerAppearanceControls(session: session, layerID: session.activeLayerID).frame(width: 261) }
        }
        let host = NSHostingView(rootView: Controls(session: session))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 261, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle()
        let percentage = try #require(field(host) { $0.stringValue == "80" })
        #expect(window.makeFirstResponder(percentage))
        settle()
        let editor = try #require(percentage.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("25", replacementRange: editor.selectedRange())
        settle()
        session.selectLayer(ids[0])
        settle()
        #expect(session.document?.layers[0].opacity == 0.333, "not the typed value, nor its own rounded")
        #expect(field(host) { $0.stringValue == "33" } != nil, "the field shows the layer selected")
        #expect(percentage.currentEditor() == nil, "and is no longer being typed in")
        window.makeFirstResponder(nil)
        settle()
        #expect(session.document?.layers[0].opacity == 0.333)
        // And one typed for the layer selected still applies.
        let again = try #require(field(host) { $0.stringValue == "33" })
        #expect(window.makeFirstResponder(again))
        settle()
        let second = try #require(again.currentEditor() as? NSTextView)
        second.selectAll(nil)
        second.insertText("50", replacementRange: second.selectedRange())
        settle()
        window.makeFirstResponder(nil)
        settle()
        #expect(session.document?.layers[0].opacity == 0.5)
    }

    @Test func theTransformBarShowsTheLayerSelected() throws {
        let session = try session(layers: 2)
        let ids = try #require(session.document?.layers.map(\.id))
        session.document?.layers[0].transform.origin.x = 111
        session.document?.layers[1].transform.origin.x = 222
        session.selectLayer(ids[1])
        let host = NSHostingView(rootView: TransformInspector(session: session))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 50), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        settle()
        let x = try #require(field(host) { $0.stringValue == "222" })
        #expect(window.makeFirstResponder(x))
        settle()
        let editor = try #require(x.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("240", replacementRange: editor.selectedRange())
        settle()
        session.selectLayer(ids[0])
        settle()
        #expect(session.document?.layers[1].transform.origin.x == 240, "what was typed was applied to its own layer")
        #expect(session.document?.layers[0].transform.origin.x == 111)
        #expect(field(host) { $0.stringValue == "111" } != nil)
    }

    // MARK: Copy

    @Test func copiedPixelsReachOtherAppsAsPNG() throws {
        let session = try session(layers: 1)
        session.selectAll()
        session.copySelection()
        let pasteboard = EditorSession.pasteboard, count = pasteboard.changeCount
        #expect(session.canPaste)
        let data = try #require(pasteboard.data(forType: .png), "asked for at once")
        #expect(NSBitmapImageRep(data: data)?.pixelsWide == 40)
        settle()
        #expect(pasteboard.changeCount == count && session.canPaste, "handing over the finished file isn't another copy")
        #expect(pasteboard.data(forType: .png) == data)
    }
}
