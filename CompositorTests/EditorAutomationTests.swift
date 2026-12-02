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
}
