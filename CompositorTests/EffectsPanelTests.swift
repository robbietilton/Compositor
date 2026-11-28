import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// The layer effect panel floats beside the canvas and holds the layers, but the Crop tool can still be chosen while it
/// is open, and the panel keeps working beside the crop.
@MainActor
struct EffectsPanelTests {
    /// A pixel layer given a Stroke from the Layers panel's Effects menu, its panel open.
    private func openStrokePanel() async throws -> (session: EditorSession, layerID: UUID) {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        await session.importImages([url])
        let id = try #require(session.activeLayerID)
        session.addEffect(.stroke)
        try #require(session.effectsEditing == LayerEffectSelection(layerID: id, kind: .stroke))
        return (session, id)
    }

    /// The panel's Size slider, then its Cancel, which takes the Stroke that was never OK'd off again.
    private func editAndCancel(_ session: EditorSession, layerID id: UUID) {
        session.changeEffects { $0.stroke?.size = 12 }
        #expect(session.document?.layers.first { $0.id == id }?.effects?.stroke?.size == 12, "the slider sizes the stroke")
        session.finishEffectsEditing(commit: false)
        #expect(session.effectsEditing == nil)
        #expect(session.document?.layers.first { $0.id == id }?.effects == nil, "Cancel takes the new Stroke off")
    }

    @Test func panelKeepsWorkingWhileCropping() async throws {
        let (session, id) = try await openStrokePanel()
        session.selectTool(.crop)
        try #require(session.cropRect != nil)
        editAndCancel(session, layerID: id)
    }
}
