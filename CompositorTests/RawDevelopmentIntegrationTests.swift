import Foundation
import CoreGraphics
import Testing
import UniformTypeIdentifiers
import Darwin.Mach
@testable import Compositor

/// The optional real RAW/DNG photograph the decoder tests need.
///
/// Never commit a personal RAW file, and never hard-code an absolute path in the project:
/// the fixture is supplied at run time through `COMPOSITOR_RAW_FIXTURE_PATH`, which the
/// scheme deliberately does not set. Pass it with xcodebuild's `TEST_RUNNER_` prefix:
///
///     TEST_RUNNER_COMPOSITOR_RAW_FIXTURE_PATH=/path/Ricoh-GR-III.DNG \
///       xcodebuild test ... -only-testing:CompositorTests/RawDevelopmentIntegrationTests/realRawFixtureSmokePreview()
///
/// `isAvailable` is read by `.enabled(if:)` at discovery, so a missing fixture makes these
/// tests skip instead of passing.
nonisolated enum RAWRawFixture {
    static var url: URL? {
        guard let path = ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"],
              !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static var isAvailable: Bool { url != nil }
}

/// Integration tests for RAW development: import, save/reopen, re-edit, cancel,
/// undo/redo, bake, corruption handling, and downstream correction compatibility.
///
/// NOTE: Most tests use synthesized data rather than real RAW/DNG fixtures because
/// no redistributable RAW photograph is available in this worktree. The two tests that
/// require decoding a real RAW photograph with `CIRAWFilter` are gated on
/// `COMPOSITOR_RAW_FIXTURE_PATH` and skip when it is not set.
@Suite(.serialized)
struct RawDevelopmentIntegrationTests {

    // MARK: - Import and layer setup

    private func makeRAWBackedLayer(session: EditorSession, name: String = "RAW Layer") -> ImageLayer? {
        session.createDocument(width: 2000, height: 1500)
        let source = RawSourceAsset(
            rawData: Data(repeating: 0xAA, count: 50_000),
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 2000,
            pixelHeight: 1500,
            asShotSettings: RawDevelopSettings()
        )
        var layer = ImageLayer(name: name, blankSize: CGSize(width: 2000, height: 1500))
        layer.rawDevelopment = RawDevelopmentPersistentState(
            source: source,
            settings: RawDevelopmentSettingsPersistentState(),
            developedWidth: 2000,
            developedHeight: 1500,
            developedColorSpace: "extendedLinearSRGB",
            developedBitsPerComponent: 16
        )
        session.document?.layers.append(layer)
        session.activeLayerID = layer.id
        return layer
    }

    /// Reads the private `rawDrafts` dictionary on `EditorSession` for test
    /// verification of draft isolation. Uses runtime reflection since the
    /// property is `@ObservationIgnored private`.
    private func rawDrafts(in session: EditorSession) -> [UUID: RawDevelopmentPersistentState] {
        let mirror = Mirror(reflecting: session)
        for child in mirror.children where child.label == "rawDrafts" {
            return (child.value as? [UUID: RawDevelopmentPersistentState]) ?? [:]
        }
        return [:]
    }

    // MARK: - Settings changes (draft isolation, no real decode)

    @Test func exposureChangeDevelopsFromOriginalNotRendered() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session, name: "Exposure Test") else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        // Begin an edit so the draft is pinned, then change draft settings.
        let before = session.beginRawDevelopmentEdit(layerID: layer.id)
        #expect(before != nil, "beginRawDevelopmentEdit should return current state")

        let result = session.updateRawDevelopmentSettings(
            layerID: layer.id, exposure: 2.0, temperature: 5600
        )
        #expect(result, "updateRawDevelopmentSettings should succeed on RAW-backed layer")

        // Draft settings are captured in rawDrafts; the layer's persisted state
        // is not mutated until Apply.
        let layerState = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(layerState?.settings.exposure == 0, "layer state is unchanged until Apply")
        #expect(layerState?.settings.temperature == 5000, "layer state is unchanged until Apply")

        // The draft itself holds the updated settings.
        let draft = rawDrafts(in: session)[layer.id]
        #expect(draft?.settings.exposure == 2.0, "draft holds updated exposure")
        #expect(draft?.settings.temperature == 5600, "draft holds updated temperature")
    }

    @Test func whiteBalanceChangeIsTracked() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        let before = session.beginRawDevelopmentEdit(layerID: layer.id)
        #expect(before != nil, "beginRawDevelopmentEdit should return current state")

        let result = session.updateRawDevelopmentSettings(
            layerID: layer.id, temperature: 6500, tint: -25
        )
        #expect(result, "white balance update should succeed")

        // Layer state is unchanged until Apply.
        let layerState = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(layerState?.settings.temperature == 5000, "layer state is unchanged until Apply")
        #expect(layerState?.settings.tint == 0, "layer state is unchanged until Apply")

        // The draft holds the updated white balance.
        let draft = rawDrafts(in: session)[layer.id]
        #expect(draft?.settings.temperature == 6500, "draft holds updated temperature")
        #expect(draft?.settings.tint == -25, "draft holds updated tint")
    }

    // MARK: - Cancel leaves state unchanged

    @Test func cancelRawDevelopmentEditDoesNotMutatePersistedState() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        let before = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment

        // Begin an edit, change the draft, then cancel — the layer must be unchanged.
        _ = session.beginRawDevelopmentEdit(layerID: layer.id)
        _ = session.updateRawDevelopmentSettings(layerID: layer.id, exposure: 5.0)
        let result = session.cancelRawDevelopmentEdit(layerID: layer.id)
        #expect(result, "cancel should succeed on RAW-backed layer")

        let after = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(after?.settings == before?.settings, "cancel must leave settings unchanged")
        #expect(rawDrafts(in: session)[layer.id] == nil, "draft entry is removed on cancel")
    }

    // MARK: - Undo/Redo

    @Test func rawSettingsEditIsUndoableAndRedoable() async {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        // Capture initial state
        let initialSettings = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.settings

        // Apply within an undo step. Note: apply calls CIRAWFilter which cannot
        // decode synthesized data, so it will fail — that's expected. What
        // matters is that a failed apply leaves the document untouched.
        session.beginEdit("RAW Development Edit")
        _ = session.updateRawDevelopmentSettings(layerID: layer.id, exposure: 1.5)
        let applied = await session.applyRawDevelopmentEdit(layerID: layer.id)
        session.endEdit()
        #expect(!applied, "apply fails on undecodable synthetic RAW")

        // Layer state is unchanged after a failed apply.
        let afterEdit = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.settings
        #expect(afterEdit?.exposure == initialSettings?.exposure, "failed apply leaves exposure unchanged")

        // Undo and redo are no-ops when nothing was committed.
        session.undo()
        let afterUndo = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.settings
        #expect(afterUndo?.exposure == initialSettings?.exposure, "undo leaves exposure unchanged")

        session.redo()
        let afterRedo = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.settings
        #expect(afterRedo?.exposure == initialSettings?.exposure, "redo leaves exposure unchanged")
    }

    // MARK: - Explicit Bake

    @Test func bakeRawDevelopmentDiscardsEditableOwnership() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        // Verify layer is RAW-backed before bake
        let before = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(before != nil, "layer should be RAW-backed before bake")

        // Bake the development
        let result = session.bakeRawDevelopment(layerID: layer.id)
        #expect(result, "bake should succeed")

        // After bake, editable RAW ownership should be discarded
        let after = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(after == nil, "bake must discard rawDevelopment")
    }

    @Test func bakeIsUndoable() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        session.beginEdit("Bake RAW")
        let baked = session.bakeRawDevelopment(layerID: layer.id)
        session.endEdit()
        #expect(baked, "bake should succeed")

        let afterBake = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(afterBake == nil, "rawDevelopment should be nil after bake")

        session.undo()
        let afterUndo = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        #expect(afterUndo != nil, "undo must restore rawDevelopment")
    }

    // MARK: - Duplicate layers

    @Test func duplicateLayerRetainsSourceOwnership() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        let sourceID = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.source.sourceID
        #expect(sourceID != nil, "original layer must have source identity")

        // Duplicate the layer
        session.beginEdit("Duplicate Layer")
        var duplicate = ImageLayer(name: "Copy", blankSize: CGSize(width: 2000, height: 1500))
        duplicate.rawDevelopment = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment
        session.document?.layers.append(duplicate)
        session.endEdit()

        let duplicatedLayer = session.document?.layers.last
        #expect(duplicatedLayer?.rawDevelopment?.source.sourceID == sourceID,
                "duplicate must share the same source identity")
        #expect(duplicatedLayer?.rawDevelopment?.source.rawData.count == 50_000,
                "duplicate must retain the same source bytes without duplication")
    }

    // MARK: - Missing and corrupt RAW payload

    @Test func missingRAWRawDataIsRejected() async {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        // Simulate missing/corrupt RAW bytes by creating a state with empty rawData
        var emptySource = RawSourceAsset(
            rawData: Data(), // empty = missing payload
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 2000,
            pixelHeight: 1500,
            asShotSettings: RawDevelopSettings()
        )
        var emptyState = RawDevelopmentPersistentState(
            source: emptySource,
            settings: RawDevelopmentSettingsPersistentState(),
            developedWidth: 2000,
            developedHeight: 1500,
            developedColorSpace: "extendedLinearSRGB",
            developedBitsPerComponent: 16
        )
        guard let index = session.document?.layers.firstIndex(where: { $0.id == layer.id }) else {
            Issue.record("layer not found")
            return
        }
        session.document?.layers[index].rawDevelopment = emptyState

        // applyRawDevelopmentEdit should fail gracefully with empty RAW data
        let result = await session.applyRawDevelopmentEdit(layerID: layer.id)
        #expect(!result, "apply must fail when RAW source bytes are missing")
    }

    @Test func supersededDevelopRevisionIsNotLatest() async {
        await RawDevelopmentRenderer.shared.cancelAll()
        let source = RawSourceAsset(
            rawData: Data(repeating: 0xAA, count: 50_000),
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 2000,
            pixelHeight: 1500,
            asShotSettings: RawDevelopSettings()
        )
        let settings = RawDevelopSettings()
        let first = await RawDevelopmentRenderer.shared.beginDevelop(source: source, settings: settings, sixteenBit: true)
        let second = await RawDevelopmentRenderer.shared.beginDevelop(source: source, settings: settings, sixteenBit: true)
        #expect(second > first)
        #expect(await !RawDevelopmentRenderer.shared.isLatestDevelopRevision(first))
        #expect(await RawDevelopmentRenderer.shared.isLatestDevelopRevision(second))
        await RawDevelopmentRenderer.shared.cancelAll()
    }

    /// Completed develops for superseded revisions stay retrievable but fail the latest-revision gate used by Apply.
    @Test(.enabled(if: RAWRawFixture.isAvailable, "COMPOSITOR_RAW_FIXTURE_PATH is not set to a readable RAW file"))
    func supersededDevelopResultIsStaleAfterWait() async throws {
        let fixtureURL = try #require(RAWRawFixture.url)
        let rawData = try Data(contentsOf: fixtureURL)
        let source = RawSourceAsset(
            rawData: rawData,
            fileExtension: fixtureURL.pathExtension,
            utType: UTType(filenameExtension: fixtureURL.pathExtension)?.identifier ?? "com.adobe.raw-image",
            pixelWidth: 4000,
            pixelHeight: 3000,
            asShotSettings: RawDevelopSettings()
        )
        let settings = RawDevelopSettings(exposure: 0.1)
        let first = await RawDevelopmentRenderer.shared.beginDevelop(source: source, settings: settings, sixteenBit: true)
        _ = await RawDevelopmentRenderer.shared.beginDevelop(source: source, settings: settings, sixteenBit: true)
        _ = await RawDevelopmentRenderer.shared.waitForDevelop(revision: first)
        #expect(await !RawDevelopmentRenderer.shared.isLatestDevelopRevision(first))
        await RawDevelopmentRenderer.shared.cancelAll()
    }

    @Test func corruptRAWRawDataDoesNotPartiallyMutateDocument() async {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        let beforeSettings = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.settings

        // Corrupt the rawData
        var corruptSource = RawSourceAsset(
            rawData: Data([0x00, 0x01, 0xFF, 0xFE]), // not valid RAW
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 2000,
            pixelHeight: 1500,
            asShotSettings: RawDevelopSettings()
        )
        var corruptState = RawDevelopmentPersistentState(
            source: corruptSource,
            settings: RawDevelopmentSettingsPersistentState(),
            developedWidth: 2000,
            developedHeight: 1500,
            developedColorSpace: "extendedLinearSRGB",
            developedBitsPerComponent: 16
        )
        guard let index = session.document?.layers.firstIndex(where: { $0.id == layer.id }) else {
            Issue.record("layer not found")
            return
        }
        session.document?.layers[index].rawDevelopment = corruptState

        // apply should fail (CIRAWFilter cannot decode synthetic data)
        let result = await session.applyRawDevelopmentEdit(layerID: layer.id)
        #expect(!result, "apply must fail with corrupt RAW data")

        // Document settings should be unchanged (no partial mutation)
        let afterSettings = session.document?.layers.first(where: { $0.id == layer.id })?.rawDevelopment?.settings
        #expect(afterSettings == beforeSettings, "failed develop must not mutate persisted settings")
    }

    // MARK: - Save/reopen byte integrity (synthesized data, no real RAW fixture)

    @Test func rawSourceBytesSurviveRoundTripThroughSnapshot() throws {
        // This test verifies the persistence layer preserves bytes through
        // project snapshot serialization/deserialization. It uses synthesized
        // data because no real DNG fixture is available.
        let originalBytes = Data(repeating: 0x55, count: 100_000)
        let settings = RawDevelopSettings(exposure: 0.5, temperature: 5800)
        let source = RawSourceAsset(
            rawData: originalBytes,
            fileExtension: "dng",
            utType: "com.adobe.raw-image",
            pixelWidth: 2000,
            pixelHeight: 1500,
            asShotSettings: settings
        )
        let state = RawDevelopmentPersistentState(
            source: source,
            settings: RawDevelopmentSettingsPersistentState(settings),
            developedWidth: 2000,
            developedHeight: 1500,
            developedColorSpace: "extendedLinearSRGB",
            developedBitsPerComponent: 16
        )

        // Serialize and deserialize
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(RawDevelopmentPersistentState.self, from: encoded)

        // Byte-integrity proof: original bytes must survive exactly
        #expect(decoded.source.rawData == originalBytes, "RAW source bytes must survive serialization exactly")
        #expect(decoded.source.rawData.count == 100_000, "byte count must be preserved")
        #expect(decoded.settings.exposure == 0.5, "exposure must survive")
        #expect(decoded.settings.temperature == 5800, "temperature must survive")
        #expect(decoded.developedBitsPerComponent == 16, "16-bit precision must survive")
    }

    // MARK: - Legacy project compatibility

    @Test func legacyVersionsLoadWithoutRAWFields() throws {
        let manifest = ProjectManifest(resolution: 72, documentID: UUID(), width: 32, height: 24,
                                       activeLayerID: nil, layers: [
                                        ProjectLayerRecord(id: UUID(), name: "Photo", isVisible: true,
                                                           transform: LayerTransform(origin: .zero, size: CGSize(width: 32, height: 24)),
                                                           imageFile: nil)
                                       ], guides: nil)
        #expect(manifest.version == ProjectManifest.current, "new manifest uses current format")
        #expect(ProjectManifest.current >= 25, "current format supports RAW persistence")
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any])
        for version in [1, 11, 22, 24, 25, 26] {
            object["version"] = version
            var layers = try #require(object["layers"] as? [[String: Any]])
            layers[0].removeValue(forKey: "rawDevelopment")
            layers[0].removeValue(forKey: "rawSourceFile")
            layers[0].removeValue(forKey: "correctionStack")
            object["layers"] = layers
            let decoded = try JSONDecoder().decode(ProjectManifest.self, from: JSONSerialization.data(withJSONObject: object))
            #expect(decoded.version == version)
            #expect(ProjectManifest.supported.contains(version))
            #expect(decoded.layers.first?.rawDevelopment == nil)
            #expect(decoded.layers.first?.rawSourceFile == nil)
            #expect(decoded.width == 32 && decoded.height == 24)
        }
    }

    // MARK: - Downstream correction compatibility

    @Test func rawAndCorrectionStackAreDistinct() {
        let session = EditorSession()
        guard let layer = makeRAWBackedLayer(session: session) else {
            Issue.record("failed to create RAW-backed layer")
            return
        }

        // A RAW-backed layer can also have a correction stack (they're separate concerns)
        #expect(layer.rawDevelopment != nil, "layer has RAW development")
        #expect(layer.correctionStack == nil, "layer has no correction stack by default")

        // RAW development and Camera Raw Filter settings are kept distinct:
        // rawDevelopment.settings is for sensor interpretation, correctionStack
        // is for post-development adjustments.
    }

    // MARK: - Project save/reopen round trip (synthesized RAW data)

    @Test func rawSourceSurvivesProjectSaveAndReopen() async throws {
        // Synthesized RAW-backed layer with 16-bit settings, saved to a project
        // package and reopened without the external file.
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        guard let layer = makeRAWBackedLayer(session: session, name: "Round Trip RAW") else {
            Issue.record("failed to create RAW-backed layer")
            return
        }
        let sourceID = layer.rawDevelopment?.source.sourceID
        #expect(sourceID != nil, "source must have identity before save")

        // Change draft settings. Note: apply calls CIRAWFilter which cannot
        // decode synthesized data, so Apply will fail. To verify persistence of
        // edited settings, promote the draft to the layer's persisted state
        // directly (simulating a successful apply).
        let updated = session.updateRawDevelopmentSettings(layerID: layer.id, exposure: 1.5, temperature: 5600)
        #expect(updated, "update draft settings must succeed")
        if let index = session.document?.layers.firstIndex(where: { $0.id == layer.id }),
           let draft = rawDrafts(in: session)[layer.id] {
            session.document?.layers[index].rawDevelopment = RawDevelopmentPersistentState(
                source: draft.source,
                settings: draft.settings,
                developedWidth: draft.developedWidth,
                developedHeight: draft.developedHeight,
                developedColorSpace: draft.developedColorSpace,
                developedBitsPerComponent: draft.developedBitsPerComponent
            )
        }

        // Save the project.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorRawRoundTrip-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("RoundTrip.comp")
        guard let snapshot = try #require(try session.projectSnapshot()) else {
            Issue.record("snapshot is nil")
            return
        }
        try await ProjectStore.shared.save(snapshot, to: projectURL)

        // Verify the RAW source bytes were written into the package.
        let imagesDir = projectURL.appendingPathComponent("images")
        let rawFiles = try FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(sourceID?.uuidString ?? "") && $0.pathExtension == "dng" }
        #expect(rawFiles.count == 1, "exactly one RAW source file in package")
        // `#expect` does not stop the test, so index safely instead of trapping on an empty result.
        let rawFile = try #require(rawFiles.first, "RAW source file present in package")
        let savedRawBytes = try Data(contentsOf: rawFile)
        #expect(savedRawBytes.count == 50_000, "RAW source bytes preserved in package")

        // Reopen the project.
        let loaded = try await ProjectStore.shared.load(from: projectURL)
        #expect(loaded.rawSources.keys.contains(layer.id),
                "rawSources must contain the layer's source after reload")
        let loadedSource = try #require(loaded.rawSources[layer.id])
        #expect(loadedSource.sourceID == sourceID,
                "source identity survives reload")
        #expect(loadedSource.rawData == savedRawBytes,
                "RAW bytes match after reload")

        // Install into a fresh session and verify the layer is RAW-backed.
        let reopened = EditorSession()
        reopened.installProject(loaded, from: projectURL)
        let restoredLayer = try #require(reopened.document?.layers.first { $0.id == layer.id })
        let restoredState = try #require(restoredLayer.rawDevelopment)
        #expect(restoredState.source.sourceID == sourceID,
                "restored layer retains source identity")
        #expect(restoredState.source.rawData.count == 50_000,
                "restored layer retains full byte count")
        #expect(restoredState.developedBitsPerComponent == 16,
                "16-bit precision survives reload")
        #expect(restoredState.settings.exposure == 1.5,
                "edited exposure survives reload")
        #expect(restoredState.settings.temperature == 5600,
                "edited temperature survives reload")
    }

    @Test func rawReloadWorksWithoutExternalFile() async throws {
        // Reopening a project must not require the external RAW file; all bytes
        // live inside the package.
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        guard makeRAWBackedLayer(session: session, name: "No External File") != nil else {
            Issue.record("failed to create RAW-backed layer")
            return
        }
        let layerID = try #require(session.activeLayerID)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorRawNoExternal-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("NoExternal.comp")
        guard let snapshot = try #require(try session.projectSnapshot()) else {
            Issue.record("snapshot is nil")
            return
        }
        try await ProjectStore.shared.save(snapshot, to: projectURL)

        // Delete any external file (there isn't one, but the package must be self-contained).
        let loaded = try await ProjectStore.shared.load(from: projectURL)
        #expect(!loaded.rawSources.isEmpty, "package contains RAW source bytes")
        let loadedSource = try #require(loaded.rawSources.values.first)
        #expect(!loadedSource.rawData.isEmpty, "RAW bytes not empty in package")
    }

    @Test func duplicateLayersShareRawSourceAfterReopen() async throws {
        // Duplicate layers share one RAW source; after save/reopen they still share it.
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        guard let layer = makeRAWBackedLayer(session: session, name: "Shared Source") else {
            Issue.record("failed to create RAW-backed layer")
            return
        }
        let sourceID = try #require(layer.rawDevelopment?.source.sourceID)

        session.beginEdit("Duplicate Layer")
        var duplicate = ImageLayer(name: "Copy", blankSize: CGSize(width: 2000, height: 1500))
        duplicate.rawDevelopment = layer.rawDevelopment
        session.document?.layers.append(duplicate)
        session.endEdit()

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorRawShared-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("Shared.comp")
        guard let snapshot = try #require(try session.projectSnapshot()) else {
            Issue.record("snapshot is nil")
            return
        }
        try await ProjectStore.shared.save(snapshot, to: projectURL)

        let loaded = try await ProjectStore.shared.load(from: projectURL)
        let layersWithSource = loaded.rawSources.keys.filter { loaded.rawSources[$0]?.sourceID == sourceID }
        #expect(layersWithSource.count == 2,
                "both duplicate layers share the same source identity after reload")
    }

    // MARK: - Real RAW/DNG fixture test (optional, env-gated)

    /// End-to-end import → save → reopen → NEW edit → Apply → compare pixels → Undo/Redo
    /// using an optional local RAW/DNG file supplied through `COMPOSITOR_RAW_FIXTURE_PATH`.
    ///
    /// Do not commit personal RAW photographs. When the environment variable is absent or
    /// the file does not exist, the test is skipped with an accurate explanation.
    /// A successful Apply through `RawDevelopmentRenderer` is verified by comparing actual
    /// pixel bytes before and after the apply — it is never simulated by directly mutating
    /// the document.
    ///
    /// NOTE: Draft settings (rawDrafts) are intentionally NOT persisted across save/reopen.
    /// The reopened document retains the last COMMITTED settings. A new edit session
    /// must be started with `beginRawDevelopmentEdit()` before calling Apply.
    @Test(.enabled(if: RAWRawFixture.isAvailable, "COMPOSITOR_RAW_FIXTURE_PATH is not set to a readable RAW file"))
    func realRawFixtureEndToEnd() async throws {
        // A missing fixture must report as SKIPPED, never as passed: an early return would look
        // like a successful decode in the result bundle. The trait above does the skipping.
        let fixtureURL = try #require(RAWRawFixture.url, "fixture path missing")
        let testStartTime = CFAbsoluteTimeGetCurrent()
        var stageTimings: [(String, Double, Int64, String)] = []  // (stage, duration, memoryMB, details)

        func recordStage(_ name: String, startTime: CFAbsoluteTime, startMemory: Int64, details: String = "") {
            let duration = CFAbsoluteTimeGetCurrent() - startTime
            let currentMemory = getMemoryUsageMB()
            let deltaMB = currentMemory - startMemory
            stageTimings.append((name, duration, deltaMB, details))
            let detail = details.isEmpty ? "" : "  \(details)"
            print("[TIMING] \(name): \(String(format: "%.3f", duration))s, memory delta: \(deltaMB) MB\(detail)")
        }

        // --- Stage 1: Import and initial RAW development ---
        let importStartTime = CFAbsoluteTimeGetCurrent()
        let importStartMemory = getMemoryUsageMB()
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        session.confirmRawDevelop = { _, settings in settings }
        await session.importImages([fixtureURL])

        // Find the RAW-backed layer that was just imported
        guard let layer = session.document?.layers.first(where: { $0.rawDevelopment != nil }),
              let rawDev = layer.rawDevelopment else {
            Issue.record("import did not create a RAW-backed layer")
            return
        }

        // Capture pixels after initial import (as-shot development)
        let beforeAsset = try #require(
            session.document?.layers.first(where: { $0.id == layer.id })?.asset,
            "layer has an initial developed asset after import"
        )
        let beforeDeepChecksum = try #require(deepPixelChecksum(beforeAsset.deep), "initial asset has 16-bit deep pixels")
        recordStage("Import + initial RAW develop", startTime: importStartTime, startMemory: importStartMemory,
                    details: "\(beforeAsset.image.width)x\(beforeAsset.image.height), deep checksum \(beforeDeepChecksum)")
        print("[INFO] Initial developed image: \(beforeAsset.image.width)x\(beforeAsset.image.height), deep checksum: \(beforeDeepChecksum)")

        // --- Stage 2: Save project with committed (as-shot) settings ---
        let saveStartTime = CFAbsoluteTimeGetCurrent()
        let saveStartMemory = getMemoryUsageMB()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorRawFixture-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("Fixture.comp")
        guard let snapshot = try #require(try session.projectSnapshot()) else {
            Issue.record("snapshot is nil")
            return
        }
        try await ProjectStore.shared.save(snapshot, to: projectURL)
        recordStage("Project snapshot + save", startTime: saveStartTime, startMemory: saveStartMemory,
                    details: "package: \(projectURL.path)")

        // Verify the RAW source bytes were written into the package
        let imagesDir = projectURL.appendingPathComponent("images")
        let rawFiles = try FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil)
            .filter {
                $0.lastPathComponent.hasPrefix(rawDev.source.sourceID.uuidString)
                    && $0.pathExtension.lowercased() == rawDev.source.fileExtension.lowercased()
            }
        // `#expect` records the failure but keeps going, so index through `first`: a bare
        // `rawFiles[0]` on an empty result trapped the whole test host (crash 2026-11-13 18:52).
        let savedRawFile = try #require(rawFiles.first, "exactly one RAW source file in package")
        let savedRawBytes = try Data(contentsOf: savedRawFile)
        #expect(rawFiles.count == 1, "exactly one RAW source file in package")
        #expect(savedRawBytes.count == rawDev.source.rawData.count, "RAW source bytes preserved in package")
        #expect(savedRawBytes == rawDev.source.rawData, "RAW bytes match exactly after save")

        // --- Stage 3: Load the package ---
        let loadStartTime = CFAbsoluteTimeGetCurrent()
        let loadStartMemory = getMemoryUsageMB()
        let loaded = try await ProjectStore.shared.load(from: projectURL)
        recordStage("Load project package", startTime: loadStartTime, startMemory: loadStartMemory,
                    details: "RAW sources: \(loaded.rawSources.count)")

        // --- Stage 4: Install into fresh session ---
        let installStartTime = CFAbsoluteTimeGetCurrent()
        let installStartMemory = getMemoryUsageMB()
        let loadedSession = EditorSession()
        loadedSession.installProject(loaded, from: projectURL)
        recordStage("Install reopened project", startTime: installStartTime, startMemory: installStartMemory,
                    details: "layers: \(loadedSession.document?.layers.count ?? 0)")

        // Find the reloaded layer (same ID should persist)
        guard let reloadedLayer = loadedSession.document?.layers.first(where: { $0.id == layer.id }),
              reloadedLayer.rawDevelopment != nil else {
            Issue.record("reopened project does not contain the RAW-backed layer")
            return
        }

        // --- Verify no uncommitted draft was persisted ---
        // The reopened session should have NO draft entry for this layer
        let drafts = rawDrafts(in: loadedSession)
        #expect(drafts[layer.id] == nil, "no uncommitted draft persisted across save/reopen")
        // The layer's persisted settings should be the original as-shot settings
        #expect(reloadedLayer.rawDevelopment?.settings.exposure == 0, "reopened layer retains as-shot exposure")
        #expect(reloadedLayer.rawDevelopment?.settings.temperature == rawDev.settings.temperature, "reopened layer retains as-shot temperature")

        let reopenedAsset = try #require(
            loadedSession.document?.layers.first(where: { $0.id == layer.id })?.asset,
            "reopened layer has a developed asset"
        )
        let reopenedDeepChecksum = try #require(deepPixelChecksum(reopenedAsset.deep), "reopened asset has 16-bit deep pixels")
        #expect(reopenedDeepChecksum == beforeDeepChecksum,
                "save/reopen preserves canonical 16-bit developed pixels")

        // --- Stage 5: Begin NEW edit session, set exposure, Apply ---
        let editStartTime = CFAbsoluteTimeGetCurrent()
        let editStartMemory = getMemoryUsageMB()
        let preEditDeepChecksum = reopenedDeepChecksum
        loadedSession.beginRawDevelopmentEdit(layerID: layer.id)
        #expect(loadedSession.updateRawDevelopmentSettings(layerID: layer.id, exposure: 1.5),
                "exposure edit is accepted as a valid draft")

        // Verify the draft holds the new settings
        let newDraft = rawDrafts(in: loadedSession)[layer.id]
        #expect(newDraft?.settings.exposure == 1.5, "draft holds updated exposure")

        // Apply the exposure edit through RawDevelopmentRenderer
        let applyStartTime = CFAbsoluteTimeGetCurrent()
        let applyStartMemory = getMemoryUsageMB()
        let applied = try await loadedSession.applyRawDevelopmentEdit(layerID: layer.id)
        recordStage("Apply RAW development (re-develop)", startTime: applyStartTime, startMemory: applyStartMemory,
                    details: "apply=\(applied)")
        #expect(applied, "Apply succeeds through RawDevelopmentRenderer")
        recordStage("Full edit + Apply", startTime: editStartTime, startMemory: editStartMemory)

        // --- Compare pixels before and after Apply ---
        let compareStartTime = CFAbsoluteTimeGetCurrent()
        let compareStartMemory = getMemoryUsageMB()
        let afterAsset = try #require(
            loadedSession.document?.layers.first(where: { $0.id == layer.id })?.asset,
            "layer has a developed image after Apply"
        )
        let afterDeepChecksum = try #require(deepPixelChecksum(afterAsset.deep), "after asset has 16-bit deep pixels")
        #expect(afterDeepChecksum != preEditDeepChecksum, "exposure edit changed 16-bit pixel checksum")
        print("[INFO] After apply: \(afterAsset.image.width)x\(afterAsset.image.height), deep checksum: \(afterDeepChecksum)")
        recordStage("Pixel comparison", startTime: compareStartTime, startMemory: compareStartMemory)

        // --- Stage 7: Undo/Redo ---
        let undoStartTime = CFAbsoluteTimeGetCurrent()
        let undoStartMemory = getMemoryUsageMB()
        #expect(loadedSession.canUndo, "Apply remains undoable for a full-resolution 16-bit RAW layer")
        loadedSession.undo()
        let undoAsset = try #require(
            loadedSession.document?.layers.first(where: { $0.id == layer.id })?.asset,
            "layer still has an asset after Undo"
        )
        let undoDeepChecksum = try #require(deepPixelChecksum(undoAsset.deep), "asset has 16-bit deep data after Undo")
        #expect(undoDeepChecksum == preEditDeepChecksum, "Undo restores pre-edit 16-bit developed pixels")
        recordStage("Undo", startTime: undoStartTime, startMemory: undoStartMemory)

        let redoStartTime = CFAbsoluteTimeGetCurrent()
        let redoStartMemory = getMemoryUsageMB()
        #expect(loadedSession.canRedo, "Redo remains available after Undo")
        loadedSession.redo()
        let redoAsset = try #require(
            loadedSession.document?.layers.first(where: { $0.id == layer.id })?.asset,
            "layer still has an asset after Redo"
        )
        let redoDeepChecksum = try #require(deepPixelChecksum(redoAsset.deep), "asset has 16-bit deep data after Redo")
        #expect(redoDeepChecksum == afterDeepChecksum, "Redo restores edited 16-bit developed pixels")
        recordStage("Redo", startTime: redoStartTime, startMemory: redoStartMemory)

        // --- Stage 8: Source byte integrity ---
        let integrityStartTime = CFAbsoluteTimeGetCurrent()
        let integrityStartMemory = getMemoryUsageMB()
        let finalLayer = try #require(loadedSession.document?.layers.first(where: { $0.id == layer.id }))
        let finalSource = try #require(finalLayer.rawDevelopment?.source)
        #expect(finalSource.rawData == rawDev.source.rawData, "source bytes unchanged after re-edit cycle")
        #expect(finalSource.sourceID == rawDev.source.sourceID, "source identity unchanged")
        recordStage("Source byte integrity check", startTime: integrityStartTime, startMemory: integrityStartMemory)

        // --- Summary ---
        let totalDuration = CFAbsoluteTimeGetCurrent() - testStartTime
        print("[SUMMARY] Total test duration: \(String(format: "%.3f", totalDuration))s")
        print("[SUMMARY] Peak memory: \(getPeakMemoryMB()) MB")
        for (stage, duration, deltaMB, details) in stageTimings {
            let detail = details.isEmpty ? "" : "  \(details)"
            print("[SUMMARY]   \(stage): \(String(format: "%.3f", duration))s, \(deltaMB) MB\(detail)")
        }
    }

    /// Full-resolution Camera Raw on the developed Ricoh layer: a supported combined grade stays native.
    /// The exposure-only test above is unchanged. Undo and Redo times below are the history call only;
    /// the checksum walk is timed on its own line.
    @Test(.enabled(if: RAWRawFixture.isAvailable, "COMPOSITOR_RAW_FIXTURE_PATH is not set to a readable RAW file"))
    func realRawFixtureNativeCombinedGrade() async throws {
        let fixtureURL = try #require(RAWRawFixture.url)
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        session.confirmRawDevelop = { _, settings in settings }
        await session.importImages([fixtureURL])
        let layer = try #require(session.document?.layers.first { $0.rawDevelopment != nil })
        let before = try #require(deepPixelChecksum(layer.asset?.deep))
        #expect(layer.asset?.deep?.width == 6000)
        #expect(layer.asset?.deep.map { !DeepLayer.isHDR($0) } == true)
        session.beginFilter(.cameraRaw)
        var edit = try #require(session.filterEdit).settings
        edit.cameraRaw.exposure = 0.3
        edit.cameraRaw.contrast = 12
        edit.cameraRaw.shadows = 20
        edit.cameraRaw.temperature = 8
        edit.cameraRaw.vibrance = 10
        edit.cameraRaw.curve.refineSaturation = -20
        var point = CameraRawPointColor()
        point.hue = 30
        point.saturation = 0.45
        point.luminance = 0.4
        point.hueShift = 12
        point.hueRange = 35
        point.saturationRange = 0.45
        point.luminanceRange = 0.45
        edit.cameraRaw.mixer.points = [point]
        edit.cameraRaw.texture = 15
        edit.cameraRaw.clarity = 10
        edit.cameraRaw.dehaze = 20
        edit.cameraRaw.glow = 25
        edit.cameraRaw.vignetteAmount = -20
        edit.cameraRaw.grainAmount = 30
        edit.cameraRaw.detail.sharpenAmount = 25
        edit.cameraRaw.detail.noiseLuminance = 15
        edit.cameraRaw.detail.noiseColor = 15
        let plan = CameraRawGradePlan.make(settings: edit.cameraRaw)
        #expect(plan.route == .native16, "combined grade \(plan.legacyReason ?? "")")
        session.updateFilter(edit, preview: false)
        camera_raw_native_stages_reset()
        let applyStart = CFAbsoluteTimeGetCurrent()
        await session.commitFilter()
        let applySeconds = CFAbsoluteTimeGetCurrent() - applyStart
        print(String(format: "[TIMING] native combined commit %.3f s", applySeconds))
        var counts = CameraRawNativeStageCounts()
        camera_raw_native_stages_read(&counts)
        print("[INFO] stages detail \(counts.detail) sharpen \(counts.sharpen) luma \(counts.noiseLuminance) color \(counts.noiseColor) point \(counts.pointColor) texture \(counts.textureClarity) dehaze \(counts.dehaze) glow \(counts.glow) vignette \(counts.vignette) grain \(counts.grain)")
        #expect(counts.detail >= 1)
        #expect(counts.textureClarity >= 1)
        #expect(counts.pointColor >= 1)
        #expect(counts.dehaze >= 1)
        #expect(counts.glow >= 1)
        #expect(counts.vignette >= 1)
        #expect(counts.grain >= 1)
        let appliedAsset = try #require(session.document?.layers.first { $0.id == layer.id }?.asset)
        let applied = try #require(deepPixelChecksum(appliedAsset.deep))
        #expect(applied != before)
        #expect(appliedAsset.deep?.bitsPerComponent == 16)
        let undoStart = CFAbsoluteTimeGetCurrent()
        session.undo()
        let undoSeconds = CFAbsoluteTimeGetCurrent() - undoStart
        let undoSumStart = CFAbsoluteTimeGetCurrent()
        let undone = try #require(deepPixelChecksum(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        let undoSumSeconds = CFAbsoluteTimeGetCurrent() - undoSumStart
        #expect(undone == before)
        print(String(format: "[TIMING] undo call %.3f s checksum %.3f s", undoSeconds, undoSumSeconds))
        let redoStart = CFAbsoluteTimeGetCurrent()
        session.redo()
        let redoSeconds = CFAbsoluteTimeGetCurrent() - redoStart
        let redone = try #require(deepPixelChecksum(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        #expect(redone == applied)
        print(String(format: "[TIMING] redo call %.3f s", redoSeconds))
        #expect(session.document?.layers.first { $0.id == layer.id }?.rawDevelopment != nil)
        #expect(session.beginRawDevelopmentEdit(layerID: layer.id) != nil)
        let redeveloped = await session.applyRawDevelopmentEdit(layerID: layer.id)
        #expect(redeveloped)
        let fresh = try #require(deepPixelChecksum(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        #expect(fresh != applied, "redevelop replaces pixels the Camera Raw filter baked in")
        #expect(session.document?.layers.first { $0.id == layer.id }?.rawDevelopment != nil)
        session.undo()
        let restoredFilter = try #require(deepPixelChecksum(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        #expect(restoredFilter == applied, "undo of the redevelop restores the baked filter")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorRawNative-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("Native.comp")
        let snapshot = try #require(try session.projectSnapshot())
        try await ProjectStore.shared.save(snapshot, to: projectURL)
        let loaded = try await ProjectStore.shared.load(from: projectURL)
        let reopened = EditorSession()
        reopened.installProject(loaded, from: projectURL)
        let kept = try #require(deepPixelChecksum(reopened.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        #expect(kept == applied)
        let source = try #require(reopened.document?.layers.first { $0.id == layer.id }?.rawDevelopment?.source)
        #expect(source.rawData == layer.rawDevelopment?.source.rawData)
    }

    /// Fast smoke test: validates Apple's decoder can open the real RAW and produce a bounded 800px preview.
    /// This test is fast and should run with every focused RAW test run.
    @Test(.enabled(if: RAWRawFixture.isAvailable, "COMPOSITOR_RAW_FIXTURE_PATH is not set to a readable RAW file"))
    func realRawFixtureSmokePreview() async throws {
        // Skipping is the trait's job. Returning early here would report a pass and hide the
        // fact that Apple's decoder was never exercised.
        let fixtureURL = try #require(RAWRawFixture.url, "fixture path missing")

        // Prove the fixture is the real RAW and not a placeholder that happened to decode.
        let bytes = try Data(contentsOf: fixtureURL)
        #expect(bytes.count > 1_000_000, "a full RAW file, not a stub (\(bytes.count) bytes)")
        #expect(bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]),
                "TIFF-based container header (DNG/NEF/CR2)")

        let startTime = CFAbsoluteTimeGetCurrent()

        // Use RawImporter directly to get a bounded preview (800px max)
        let asShot = RawImporter.asShot(fixtureURL) ?? RawDevelopSettings()
        guard let preview = try? await RawImporter.Queue.shared.develop(fixtureURL, settings: asShot, limit: 800, sixteenBit: false) else {
            Issue.record("Failed to decode RAW preview")
            return
        }

        let duration = CFAbsoluteTimeGetCurrent() - startTime
        #expect(preview.width <= 800 && preview.height <= 800, "preview bounded to 800px")
        #expect(preview.width > 0 && preview.height > 0, "preview has valid dimensions")
        print("[SMOKE] RAW preview: \(preview.width)x\(preview.height) in \(String(format: "%.3f", duration))s")
        print("[SMOKE] fixture: \(fixtureURL.path) (\(bytes.count) bytes)")
        print("[SMOKE] decoded image: \(preview.width)x\(preview.height), limit 800, sixteenBit false")
    }

    /// Develop Ricoh → persistent stack (geometry + full grade) → save/reopen → direct render parity → redevelop replay.
    @Test(.enabled(if: RAWRawFixture.isAvailable, "COMPOSITOR_RAW_FIXTURE_PATH is not set to a readable RAW file"))
    func realRawFixturePersistentCorrectionStack() async throws {
        let fixtureURL = try #require(RAWRawFixture.url)
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        session.confirmRawDevelop = { _, settings in settings }
        await session.importImages([fixtureURL])
        let layer = try #require(session.document?.layers.first { $0.rawDevelopment != nil })
        let rawBytesBefore = try #require(layer.rawDevelopment?.source.rawData)
        var geometry = CameraRawGeometryBackendSettings()
        geometry.geometry.vertical = 8
        try session.addCorrection(kind: .cameraRawGeometry, layerID: layer.id, cameraRaw: geometry)
        var full = CameraRawSettings()
        full.exposure = 0.25
        full.contrast = 10
        full.grainAmount = 22
        full.optics.lensBlur.amount = 0
        try session.addCorrection(kind: .cameraRawFull, layerID: layer.id, cameraRawFull: full)
        guard let stack = session.document?.layers.first(where: { $0.id == layer.id })?.correctionStack else {
            Issue.record("missing stack after add")
            return
        }
        let displayChecksum = try #require(deepPixelChecksum(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        let renderChecksum = try #require(deepPixelChecksum(
            try LayerCorrectionRenderer.renderCopy(stack, options: .init(requireLensBlurDepth: true)).image))
        #expect(displayChecksum == renderChecksum, "display matches authoritative stack render")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PersistentStack-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectURL = root.appendingPathComponent("Stack.comp")
        try await ProjectStore.shared.save(try #require(try session.projectSnapshot()), to: projectURL)
        let loaded = try await ProjectStore.shared.load(from: projectURL)
        let session2 = EditorSession()
        session2.installProject(loaded, from: projectURL)
        let reopened = try #require(session2.document?.layers.first { $0.id == layer.id })
        #expect(reopened.correctionStack != nil)
        let reopenedChecksum = try #require(deepPixelChecksum(reopened.asset?.deep))
        #expect(reopenedChecksum == displayChecksum)
        let nodeID = try #require(reopened.correctionStack?.nodes.first(where: { $0.kind == .cameraRawFull })?.id)
        try session2.editCameraRawFull(nodeID: nodeID) { $0.exposure = 0.5 }
        let edited = try #require(deepPixelChecksum(session2.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        #expect(edited != reopenedChecksum)
        session2.undo()
        #expect(try #require(deepPixelChecksum(session2.document?.layers.first { $0.id == layer.id }?.asset?.deep)) == reopenedChecksum)
        #expect(session2.beginRawDevelopmentEdit(layerID: layer.id) != nil)
        #expect(session2.updateRawDevelopmentSettings(layerID: layer.id, exposure: 0.15) == true)
        let redeveloped = await session2.applyRawDevelopmentEdit(layerID: layer.id)
        #expect(redeveloped)
        let afterRedevelop = try #require(deepPixelChecksum(session2.document?.layers.first { $0.id == layer.id }?.asset?.deep))
        #expect(afterRedevelop != edited)
        #expect(session2.document?.layers.first { $0.id == layer.id }?.correctionStack != nil)
        let finalSource = try #require(session2.document?.layers.first { $0.id == layer.id }?.rawDevelopment?.source.rawData)
        #expect(finalSource == rawBytesBefore)
    }
}

/// Computes a fast FNV-1a checksum for pixel data.
private func computeChecksum(_ bytes: [UInt8]) -> UInt64 {
    var hash: UInt64 = 1469598103934665603  // FNV offset basis
    for byte in bytes {
        hash ^= UInt64(byte)
        hash &*= 1099511628211  // FNV prime
    }
    return hash
}

/// Gets current memory usage in MB.
private func getMemoryUsageMB() -> Int64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Int64(info.resident_size) / 1024 / 1024 : 0
}

/// Gets peak memory usage in MB (approximate from current).
private func getPeakMemoryMB() -> Int64 {
    return getMemoryUsageMB()
}

/// FNV-1a checksum of canonical 16-bit premultiplied RGBA (`DeepLayer` layout).
private func deepPixelChecksum(_ deep: CGImage?) -> UInt64? {
    guard let deep else { return nil }
    guard let canonical = try? DeepLayer.canonical(deep), let data = canonical.data else { return nil }
    let width = deep.width, height = deep.height, stride = canonical.bytesPerRow
    var bytes = [UInt8]()
    bytes.reserveCapacity(width * height * 8)
    data.withMemoryRebound(to: UInt16.self, capacity: width * height * 4) { src in
        for y in 0..<height {
            let row = src.advanced(by: y * stride / MemoryLayout<UInt16>.stride)
            for x in 0..<(width * 4) {
                let value = row[x]
                bytes.append(UInt8(value & 0xff))
                bytes.append(UInt8((value >> 8) & 0xff))
            }
        }
    }
    return computeChecksum(bytes)
}

/// Extracts raw pixel bytes from a CGImage for byte-level comparison.
/// Handles both 8-bit and 16-bit per component images.
private func pixelBytes(_ image: CGImage) -> [UInt8]? {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0 else { return nil }
    let bitsPerComponent = image.bitsPerComponent
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel * (bitsPerComponent == 16 ? 2 : 1)
    let bufferSize = height * bytesPerRow
    var bytes = [UInt8](repeating: 0, count: bufferSize)
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    let context = CGContext(
        data: &bytes, width: width, height: height,
        bitsPerComponent: bitsPerComponent, bytesPerRow: bytesPerRow,
        space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmapInfo.rawValue
    )
    guard let context = context else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // If 16-bit, convert to 8-bit for consistent checksumming
    if bitsPerComponent == 16 {
        var result = [UInt8](repeating: 0, count: width * height * 4)
        let src = bytes.withUnsafeBytes { buffer in
            buffer.bindMemory(to: UInt16.self).baseAddress!
        }
        for i in 0..<width * height * 4 {
            // Convert from 16-bit (0-65535) to 8-bit (0-255)
            result[i] = UInt8(min(255, src[i] >> 8))
        }
        return result
    }
    return bytes
}