import AppKit
import Testing
@testable import Compositor

/// A layer effect's panel (Stroke, Drop Shadow, …) holds the layers as Hue/Saturation, Levels, a filter's dialog and
/// an adjustment layer's editor do: while it is open the Layers panel is grayed and every layer command waits, while
/// the panel itself still edits, undoes and closes.
@MainActor
struct EffectsPanelLockTests {
    /// Two pixel layers, "Bottom" with a Drop Shadow and "Top", the active layer, with nothing.
    private func makeSession() throws -> (session: EditorSession, bottom: UUID, top: UUID) {
        let session = EditorSession()
        session.createDocument(width: 40, height: 20)
        let context = try BrushRaster.context(width: 20, height: 20, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Bottom"))
        let bottom = try #require(session.activeLayerID)
        var shadow = LayerEffects()
        shadow.shadow = ShadowEffect()
        session.setEffects(shadow, on: bottom)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Top"))
        let top = try #require(session.activeLayerID)
        #expect(top != bottom && session.document?.layers.count == 2)
        return (session, bottom, top)
    }

    private func stroke(_ session: EditorSession, _ id: UUID) -> StrokeEffect? {
        session.document?.layers.first { $0.id == id }?.effects?.stroke
    }

    @Test func openPanelHoldsTheLayers() throws {
        let (session, bottom, top) = try makeSession()
        #expect(session.layersLookEditable && session.canEditLayers && session.canEditLayersOnceTransformCommitted)
        // The Layers panel's effects menu: Stroke… adds a stroke and opens its panel.
        session.addEffect(.stroke)
        #expect(session.effectsEditing == LayerEffectSelection(layerID: top, kind: .stroke))

        // The Layers panel grays out and the Layer menu's commands disable, as for an adjustment editor.
        #expect(!session.layersLookEditable, "the Layers panel looks locked")
        #expect(!session.canEditLayers, "layer edits wait")
        #expect(!session.canEditLayersOnceTransformCommitted, "commands that commit a transform first wait too")
        #expect(!session.canMergeLayers && !session.canMoveActiveLayer(by: -1) && !session.canTransform && !session.canPaint)
        #expect(!session.canAlignLayers)

        let layers = session.document?.layers
        let undoCount = session.history.undoCount
        // Double-click Bottom's Drop Shadow row: another effect's panel, on another layer.
        session.selectEffect(.shadow, on: bottom, editing: true)
        #expect(session.effectsEditing == LayerEffectSelection(layerID: top, kind: .stroke), "the open panel stays")
        #expect(session.activeLayerID == top, "Bottom isn't selected")
        // ⌘⇧-click Bottom on the canvas.
        session.extendSelection(with: bottom)
        #expect(session.selectedLayerIDs == [top], "Bottom isn't added to the selection")
        // Layer › Merge Down (⌘E), Move Layer Down (⌘[), Delete Layer, New Blank Layer (⌘⇧N), Group (⌘G).
        session.mergeLayers()
        session.moveActiveLayer(by: -1)
        session.deleteSelectedLayers()
        session.addBlankLayer()
        session.groupSelectedLayers()
        #expect(session.document?.layers == layers, "no layer is merged, moved, deleted, added or grouped")
        #expect(session.history.undoCount == undoCount)
        #expect(session.effectsEditing == LayerEffectSelection(layerID: top, kind: .stroke))

        // OK: the layers are free again.
        session.finishEffectsEditing(commit: true)
        #expect(session.layersLookEditable && session.canEditLayers && session.canEditLayersOnceTransformCommitted)
        #expect(stroke(session, top) != nil)
    }

    @Test func openPanelStillEditsUndoesAndCancels() throws {
        let (session, _, top) = try makeSession()
        session.addEffect(.stroke)
        let added = try #require(stroke(session, top))

        // The Size slider, and the panel's color picker, which previews and commits through the same path.
        session.changeEffects { $0.stroke?.size = 12 }
        #expect(stroke(session, top)?.size == 12, "the slider sizes the stroke")
        session.openEffectColorPicker(.stroke)
        session.colorPicker?.hsb = PickerHSB(PaletteColor(red: 0, green: 0, blue: 1))
        session.previewEffectColor()
        session.closeColorPicker(commit: true)
        #expect(added.red == 1 && stroke(session, top)?.red == 0 && stroke(session, top)?.blue == 1, "the picker colors the stroke")

        // ⌘Z steps back through the panel's edits with it still open, and ⌘⇧Z forward.
        session.undo()
        #expect(stroke(session, top)?.size == 12 && stroke(session, top)?.red == added.red, "the color goes back first")
        session.undo()
        #expect(stroke(session, top) == added)
        session.redo()
        #expect(stroke(session, top)?.size == 12)
        #expect(session.effectsEditing == LayerEffectSelection(layerID: top, kind: .stroke))

        // Cancel takes off the stroke that was never OK'd, and frees the layers.
        session.finishEffectsEditing(commit: false)
        #expect(session.effectsEditing == nil)
        #expect(session.document?.layers.first { $0.id == top }?.effects == nil, "Cancel takes the new Stroke off")
        #expect(session.layersLookEditable && session.canEditLayers)

        // OK keeps what the panel shows.
        session.addEffect(.stroke)
        session.changeEffects { $0.stroke?.size = 7 }
        session.finishEffectsEditing(commit: true)
        #expect(stroke(session, top)?.size == 7 && session.effectsEditing == nil)
    }
}
