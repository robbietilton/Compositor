import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// MCP requests reach the app as file-opens: a request folder in the per-user mailbox, then any file it brings, which
/// macOS may deliver as an open of its own, before or after the request is read.
@MainActor
struct EditorAutomationTests {
    private var mailbox: URL { URL(fileURLWithPath: "/private/tmp/compositor-mcp-\(getuid())", isDirectory: true) }

    @Test func onlyAUUIDFolderInTheMailboxIsARequest() {
        let id = UUID().uuidString.lowercased()
        #expect(EditorAutomation.isRequest(mailbox.appendingPathComponent(id + ".comp")))
        #expect(!EditorAutomation.isRequest(mailbox.appendingPathComponent("Holiday.comp")), "a project, not a request")
        #expect(!EditorAutomation.isRequest(URL(fileURLWithPath: "/private/tmp").appendingPathComponent(id + ".comp")),
                "outside the mailbox")
        #expect(!EditorAutomation.isRequest(mailbox.appendingPathComponent(id + ".png")))
    }

    /// The sandboxed test host can't make folders in the real one.
    private var ownMailbox: URL { FileManager.default.temporaryDirectory.standardizedFileURL }
    private func take(_ folder: URL) -> EditorAutomation.Delivery { EditorAutomation.take(folder, mailbox: ownMailbox.path) }

    private func requestFolder(_ body: String? = nil, permissions: mode_t = 0o700) throws -> URL {
        let id = UUID().uuidString.lowercased()
        let folder = ownMailbox.appendingPathComponent(id + ".comp", isDirectory: true)
        try #require(mkdir(folder.path, 0o700) == 0)
        let file = folder.appendingPathComponent("request.json")
        try Data((body ?? "{\"id\": \"\(id)\", \"action\": \"list_projects\"}").utf8).write(to: file)
        try #require(chmod(file.path, 0o600) == 0)
        try #require(chmod(folder.path, permissions) == 0)
        return folder
    }

    /// A request is carried out once; one that can't be is answered with why, not left to time out.
    @Test func aRequestIsTakenOnceAndABadOneSaysWhy() throws {
        let good = try requestFolder()
        let open = try requestFolder(permissions: 0o755)
        let garbled = try requestFolder("not a request")
        defer { for folder in [good, open, garbled] { try? FileManager.default.removeItem(at: folder) } }
        guard case .request(let request) = take(good) else { Issue.record("not taken"); return }
        #expect(request["action"] as? String == "list_projects")
        guard case .alreadyTaken = take(good) else { Issue.record("taken twice"); return }
        guard case .refused(let reason) = take(open) else { Issue.record("a folder others can open"); return }
        #expect(reason.contains("other users"))
        guard case .refused = take(garbled) else { Issue.record("a garbled request"); return }
    }

    /// The reply arrives whole, with nothing left beside it.
    @Test func theReplyIsWrittenBesideTheRequest() throws {
        let folder = try requestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        EditorAutomation.answer(["error": "No"], in: folder)
        let data = try Data(contentsOf: folder.appendingPathComponent("response.json"))
        #expect(try JSONSerialization.jsonObject(with: data) as? [String: String] == ["error": "No"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["request.json", "response.json"])
    }

    /// A file opened with no request about is the person's own, and opens as usual; one that comes while a request is
    /// in flight is kept for it, and if no request takes it, it's opened as usual after all.
    @Test func aFileIsKeptOnlyWhileARequestIsInFlight() async {
        let automation = EditorAutomation()
        let image = URL(fileURLWithPath: "/private/tmp/compositor-test-\(UUID().uuidString).png")
        var opened: [URL] = []
        #expect(!automation.claim(image) { opened += $0 }, "no request: the app opens it")
        automation.expect(1)
        #expect(automation.claim(image) { opened += $0 }, "a request in flight: kept for it")
        #expect(opened.isEmpty)
    }

    @Test func populatedAdjustmentExposesKindSpecificSettings() throws {
        let exposure = try #require(EditorAutomation.encoded(EditorAutomation.populated(LayerAdjustment(kind: .exposure))) as? [String: Any])
        #expect(exposure["exposureSettings"] is [String: Any])

        for (kind, nestedKey) in [(AdjustmentKind.sharpen, "sharpen"), (.vignette, "vignette"), (.reduceNoise, "reduceNoise")] {
            let encoded = try #require(EditorAutomation.encoded(EditorAutomation.populated(LayerAdjustment(kind: kind))) as? [String: Any])
            let filterLayer = try #require(encoded["filterLayerSettings"] as? [String: Any])
            #expect(filterLayer[nestedKey] is [String: Any], "\(kind.rawValue) exposes \(nestedKey)")
        }
    }

    @Test func mergedAdjustmentSupportsPartialNestedUpdates() throws {
        let exposure = try EditorAutomation.mergedAdjustment(LayerAdjustment(kind: .exposure),
                                                             with: ["exposureSettings": ["exposure": 1.25]])
        #expect(exposure.exposure.exposure == 1.25)

        let sharpen = try EditorAutomation.mergedAdjustment(LayerAdjustment(kind: .sharpen),
                                                            with: ["filterLayerSettings": ["sharpen": ["amount": 200, "radius": 2.5]]])
        #expect(sharpen.filterLayer.resolvedSharpen.amount == 200)
        #expect(sharpen.filterLayer.resolvedSharpen.radius == 2.5)
    }

    @Test func mergedAdjustmentNamesInvalidField() {
        do {
            _ = try EditorAutomation.mergedAdjustment(LayerAdjustment(kind: .exposure),
                                                      with: ["exposureSettings": ["exposure": 999]])
            Issue.record("Expected out-of-range exposure to throw")
        } catch {
            #expect(error.localizedDescription.contains("exposureSettings"))
        }

        do {
            _ = try EditorAutomation.mergedAdjustment(LayerAdjustment(kind: .sharpen),
                                                      with: ["filterLayerSettings": ["sharpen": ["amount": "loud"]]])
            Issue.record("Expected wrong type to throw")
        } catch {
            #expect(error.localizedDescription.contains("filterLayerSettings.sharpen.amount"))
        }
    }

    @Test func rawOverridesPreserveUnspecifiedCameraSettings() throws {
        let original = RawDevelopSettings(temperature: 4700, tint: -8, noiseReduction: 0.4, asShotTemperature: 4700,
                                          asShotTint: -8, asShotNoiseReduction: 0.4, supportsNoiseReduction: true,
                                          supportsLensCorrection: true, supportsHighlightRecovery: true)
        #expect(try EditorAutomation.rawSettings(original, with: [:]) == original)
        var expected = original
        expected.exposure = 0.3
        expected.boost = 0.95
        let partial = try EditorAutomation.rawSettings(original, with: ["exposure": 0.3, "boost": 0.95])
        #expect(partial == expected)
        var changed = try EditorAutomation.rawSettings(partial, with: ["temperature": 6000, "tint": 2, "noise_reduction": 0,
                                                                        "lens_correction": true, "highlight_recovery": true])
        #expect(changed.temperature == 6000 && changed.tint == 2 && changed.noiseReduction == 0)
        #expect(changed.lensCorrection && changed.highlightRecovery)
        changed.reset()
        #expect(changed == original)
    }

    @Test func rawErrorsIdentifyTheField() {
        let invalid: [(String, Any)] = [("unknown", 1), ("exposure", true), ("temperature", 1999), ("boost", 1.1),
                                       ("tint", "5"), ("lens_correction", 1), ("noise_reduction", 0.2),
                                       ("highlight_recovery", false)]
        for (key, value) in invalid {
            do {
                _ = try EditorAutomation.rawSettings(RawDevelopSettings(supportsLensCorrection: true), with: [key: value])
                Issue.record("Accepted invalid raw.\(key)")
            } catch {
                #expect(error.localizedDescription.contains("raw.\(key)"))
            }
        }
    }

    @Test func unattendedRawImportOnlySkipsTheSheetForItsOwnRequest() async throws {
        let url = try rawFixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createDocument(width: 256, height: 256)
        var prompts = 0
        session.confirmRawDevelop = { _, _ in prompts += 1; return nil }
        let before = session.history.undoCount
        try await EditorAutomation.importMedia(url, raw: [String: Any](), into: session)
        let original = try #require(session.activeLayer?.asset?.deep)
        #expect(original.bitsPerComponent == 16 && original.width == 256 && original.height == 256)
        try await EditorAutomation.importMedia(url, raw: ["exposure": 1], into: session)
        let brighter = try #require(session.activeLayer?.asset?.deep)
        let first = try #require(original.dataProvider?.data)
        let second = try #require(brighter.dataProvider?.data)
        #expect(!CFEqual(first, second))
        #expect(session.history.undoCount == before + 2)
        #expect(prompts == 0 && !session.showsRawDevelop)
        await #expect(throws: (any Error).self) { try await EditorAutomation.importMedia(url, raw: ["tint": 999], into: session) }
        await #expect(throws: (any Error).self) { try await EditorAutomation.importMedia(url, raw: NSNull(), into: session) }
        let png = url.deletingPathExtension().appendingPathExtension("png")
        await #expect(throws: (any Error).self) { try await EditorAutomation.importMedia(png, raw: [:], into: session) }
        #expect(session.importError == nil && session.history.undoCount == before + 2)
        try await EditorAutomation.importMedia(url, raw: nil, into: session)
        #expect(prompts == 1)
    }

    /// A 256 × 256 uncompressed Bayer DNG with constant sensor values, in little-endian TIFF order.
    private func rawFixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dng")
        var data = Data()
        func short(_ x: Int) { data.append(UInt8(truncatingIfNeeded: x)); data.append(UInt8(truncatingIfNeeded: x >> 8)) }
        func long(_ x: Int) { short(x); short(x >> 16) }
        func tag(_ id: Int, _ type: Int, _ count: Int, _ value: Int) {
            short(id); short(type); long(count); long(value)
        }
        let n = 21, extra = 8 + 2 + 12 * n + 4
        short(0x4949); short(42); long(8); short(n)
        tag(254, 4, 1, 0)
        tag(256, 4, 1, 256)
        tag(257, 4, 1, 256)
        tag(258, 3, 1, 16)
        tag(259, 3, 1, 1)
        tag(262, 3, 1, 32803)
        tag(273, 4, 1, extra + 96)
        tag(277, 3, 1, 1)
        tag(278, 4, 1, 256)
        tag(279, 4, 1, 131072)
        tag(284, 3, 1, 1)
        // RGGB mosaic, DNG version and camera model, black and white levels.
        tag(33421, 3, 2, 0x00020002)
        tag(33422, 1, 4, 0x02010100)
        tag(50706, 1, 4, 0x0401)
        tag(50707, 1, 4, 0x0101)
        tag(50708, 2, 4, 0x4d4143)
        tag(50714, 3, 1, 0)
        tag(50717, 4, 1, 65535)
        // Identity color matrix, neutral white balance and daylight illuminant.
        tag(50721, 10, 9, extra)
        tag(50728, 5, 3, extra + 72)
        tag(50778, 3, 1, 21)
        long(0)
        for v in [1,0,0,0,1,0,0,0,1,1,1,1] { long(v); long(1) }
        data.append(Data(repeating: 32, count: 131072))
        try data.write(to: url)
        return url
    }
}
