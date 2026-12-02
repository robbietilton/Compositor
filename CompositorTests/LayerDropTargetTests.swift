import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Where a layer row dragged in the Layers panel lands by how high it's let go, as the Mac's list places it since
/// 1.6.12: the gaps under a folder's last layer and over the top of a clipping group split by height.
struct LayerDropTargetTests {
    private func layer(_ name: String, in folder: ImageLayer? = nil, folder isGroup: Bool = false, clippedTo base: ImageLayer? = nil) -> ImageLayer {
        var layer = ImageLayer(name: name, blankSize: CGSize(width: 10, height: 10))
        layer.parentID = folder?.id
        layer.isGroup = isGroup
        layer.maskSourceID = base?.id
        return layer
    }

    /// Rows 40 points tall, one under the other from y = 0.
    private func frame(_ index: Int) -> CGRect { CGRect(x: 0, y: CGFloat(index) * 40, width: 300, height: 40) }

    private func target(_ y: CGFloat, _ rows: [ImageLayer], dragging ids: [UUID]) -> LayerDropTarget {
        LayerDropTarget.at(y, rows: rows, frame: frame, dragging: ids)
    }

    @Test func aRowsHalvesAndAFoldersMiddle() {
        let folder = layer("Folder", folder: true), inside = layer("Inside", in: folder)
        let top = layer("Top"), bottom = layer("Bottom")
        let rows = [top, folder, inside, bottom]
        #expect(target(-5, rows, dragging: [bottom.id]) == LayerDropTarget(row: 0))
        #expect(target(10, rows, dragging: [bottom.id]) == LayerDropTarget(row: 0))
        #expect(target(30, rows, dragging: [bottom.id]) == LayerDropTarget(row: 1))
        #expect(target(60, rows, dragging: [bottom.id]) == LayerDropTarget(row: 1, intoFolder: true))
        #expect(target(400, rows, dragging: [top.id]) == LayerDropTarget(row: 4))
    }

    /// Under a folder's last layer, with a layer outside it next: nearer the layer, the bottom of the folder; nearer the
    /// next row, beside it. Under two folders closing at once, the inner first, then the outer, then beside.
    @Test func theGapUnderAFoldersLastLayerSplitsByHeight() {
        let outer = layer("Outer", folder: true), inner = layer("Inner", in: outer, folder: true)
        let deep = layer("Deep", in: inner), after = layer("After"), moved = layer("Moved")
        let rows = [moved, outer, inner, deep, after]
        // The gap above After runs from Deep's middle (140) to After's middle (180), in three bands.
        #expect(target(145, rows, dragging: [moved.id]) == LayerDropTarget(row: 4, bottomOf: inner.id))
        #expect(target(162, rows, dragging: [moved.id]) == LayerDropTarget(row: 4, bottomOf: outer.id))
        #expect(target(175, rows, dragging: [moved.id]) == LayerDropTarget(row: 4))
        #expect(target(145, rows, dragging: [moved.id]).depth(among: rows) == 2, "as deep as Deep")
        #expect(target(162, rows, dragging: [moved.id]).depth(among: rows) == 1)
        #expect(target(175, rows, dragging: [moved.id]).depth(among: rows) == 0)
        // Under a folder's own row, its first layer below, the gap closes nothing.
        #expect(target(115, rows, dragging: [moved.id]) == LayerDropTarget(row: 3))
    }

    /// Over the top of a clipping group: nearer the row above, unclipped above the group; nearer the group, clipped to
    /// its base. A folder, or the base itself, can't be clipped, so takes the gap whole.
    @Test func theGapOverAClippingGroupSplitsByHeight() {
        let above = layer("Above"), base = layer("Base")
        let clipped = layer("Clipped", clippedTo: base)
        let rows = [above, clipped, base]
        // The gap above Clipped runs from Above's middle (20) to Clipped's middle (60).
        #expect(target(30, rows, dragging: [above.id]) == LayerDropTarget(row: 1, unclipped: true))
        #expect(target(55, rows, dragging: [above.id]) == LayerDropTarget(row: 1, clippedTo: base.id))
        #expect(target(30, rows, dragging: [above.id]).depth(among: rows) == 0)
        #expect(target(55, rows, dragging: [above.id]).depth(among: rows) == 1)
        let folder = layer("Folder", folder: true)
        #expect(target(55, [folder, clipped, base], dragging: [folder.id]) == LayerDropTarget(row: 1))
        #expect(target(55, rows, dragging: [base.id]) == LayerDropTarget(row: 1))
        // Over the very top of the list, with a clipped layer first: above it, unclipped.
        #expect(target(-5, [clipped, base], dragging: [above.id]) == LayerDropTarget(row: 0, unclipped: true))
        // Between two layers of the group, it joins the group, and the line says so.
        let second = layer("Second", clippedTo: base)
        #expect(target(75, [clipped, second, base], dragging: [above.id]).depth(among: [clipped, second, base]) == 1)
    }

    /// Rows with space between them: a drop in the space goes above the row under it.
    @Test func aDropBetweenSpacedRowsGoesAboveTheNextRow() {
        let a = layer("A"), b = layer("B"), c = layer("C")
        let spaced = { (index: Int) in CGRect(x: 0, y: CGFloat(index) * 50, width: 300, height: 40) }
        #expect(LayerDropTarget.at(45, rows: [a, b, c], frame: spaced, dragging: [c.id]) == LayerDropTarget(row: 1))
    }
}
