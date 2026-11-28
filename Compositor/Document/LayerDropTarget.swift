import CoreGraphics
import Foundation

/// Where a layer row dragged in the Layers panel lands, by how high it's let go, as the Mac's list places it: above a
/// row (or below the last), into a folder over its middle, and in the gaps that can be taken more than one way, the way
/// nearer the row it goes with. The iPad's list asks here; the Mac's list keeps its own copy of the rules.
nonisolated struct LayerDropTarget: Equatable {
    /// The row the drop goes above, or the folder it goes into; the number of rows for below the last.
    var row: Int
    var intoFolder = false
    /// In the gap under a folder's last layer: at the bottom of that folder.
    var bottomOf: UUID?
    /// In the gap over the top of a clipping group: clipped to the group's base, joining it, or `unclipped`, above it.
    var clippedTo: UUID?
    var unclipped = false

    /// Where a release at `y` lands among `rows`, the rows the panel shows, top down, each in `frame(index)`, y down;
    /// `ids` are the layers dragged.
    static func at(_ y: CGFloat, rows: [ImageLayer], frame: (Int) -> CGRect, dragging ids: [UUID]) -> LayerDropTarget {
        guard !rows.isEmpty else { return LayerDropTarget(row: 0) }
        if y < frame(0).minY { return LayerDropTarget(row: 0, unclipped: rows[0].maskSourceID != nil) }
        // The row it's over, or in the space between two rows the one under it.
        let index = rows.indices.first { y < frame($0).maxY }
        if let index {
            let box = frame(index)
            if rows[index].isGroup, abs(y - box.midY) < box.height / 4 { return LayerDropTarget(row: index, intoFolder: true) }
        }
        let gap = index.map { y < frame($0).midY ? $0 : $0 + 1 } ?? rows.count
        return choice(at: gap, y: y, rows: rows, frame: frame, dragging: ids)
    }

    /// One way a gap between rows can be taken, from the top of the gap down.
    private enum GapChoice { case bottomOf(UUID), beside, clippedTo(UUID) }

    /// Some gaps can be taken more than one way, and there the gap is split by height, as in Photoshop, each choice
    /// nearer the row it goes with:
    /// - under a folder's last layer, with the next row outside the folder: nearer the layer, the bottom of the folder
    ///   (the innermost first, when the layer closes several); nearer the next row, beside the folder.
    /// - over the top of a clipping group: nearer the row above, unclipped above the group; nearer the group, clipped
    ///   to its base along with the rest.
    private static func choice(at gap: Int, y: CGFloat, rows: [ImageLayer], frame: (Int) -> CGRect,
                               dragging ids: [UUID]) -> LayerDropTarget {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var choices: [GapChoice] = []
        let outer = rows.indices.contains(gap) ? rows[gap].parentID : nil
        if gap > 0, rows.indices.contains(gap - 1) {
            // The folders the gap closes, innermost first: none under a folder's own row, or where the row below
            // isn't outside them.
            var closing: [UUID] = []
            var parent = rows[gap - 1].parentID
            while let id = parent, id != outer, closing.count < 64 {
                closing.append(id)
                parent = byID[id]?.parentID
            }
            if parent == outer { choices += closing.map(GapChoice.bottomOf) }
        }
        choices.append(.beside)
        // Over the top of a clipping group (the row below clipped, the row above not clipped to the same base), when
        // what's dragged can be clipped: layers, not folders, and not the base itself.
        if rows.indices.contains(gap), let base = rows[gap].maskSourceID,
           gap == 0 || rows[gap - 1].maskSourceID != base,
           ids.allSatisfy({ $0 != base && byID[$0]?.isGroup == false }) {
            choices.append(.clippedTo(base))
        }
        guard choices.count > 1 else { return LayerDropTarget(row: gap) }
        let clips = { if case .clippedTo = choices.last { true } else { false } }()
        // The span a drop at this gap covers: from the middle of the row above (or the top of the first) to the middle
        // of the row below (a folder's quarter, its middle being "into"), or half a row past the last row.
        let top = gap > 0 ? frame(gap - 1).midY : frame(0).minY
        let bottom: CGFloat
        if rows.indices.contains(gap) {
            let below = frame(gap)
            bottom = rows[gap].isGroup ? below.minY + below.height / 4 : below.midY
        } else {
            let above = frame(gap - 1)
            bottom = above.maxY + above.height / 2
        }
        let band = min(choices.count - 1, max(0, Int((y - top) / max(1, bottom - top) * CGFloat(choices.count))))
        switch choices[band] {
        case .bottomOf(let folder): return LayerDropTarget(row: gap, bottomOf: folder)
        case .beside: return LayerDropTarget(row: gap, unclipped: clips)
        case .clippedTo(let base): return LayerDropTarget(row: gap, clippedTo: base)
        }
    }

    /// How many folders deep the dropped layers land, for indenting the drop line in line with the layers there: one
    /// deeper than a folder they go to the bottom of, and one deeper than the layer they go above when they land
    /// clipped.
    func depth(among rows: [ImageLayer]) -> Int {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func depth(of id: UUID?) -> Int {
            var depth = 0, parent = id.flatMap { byID[$0] }?.parentID
            while let current = parent, depth < 64 { depth += 1; parent = byID[current]?.parentID }
            return depth
        }
        if let bottomOf { return depth(of: bottomOf) + 1 }
        guard rows.indices.contains(row) else { return 0 }
        return depth(of: rows[row].id) + (clippedTo != nil || (!unclipped && joinsClipping(rows)) ? 1 : 0)
    }

    /// Whether a plain drop above `row` lands clipped: between two rows of the same clipping group, it joins the group,
    /// as `adoptClipping` has it.
    private func joinsClipping(_ rows: [ImageLayer]) -> Bool {
        guard row > 0, rows.indices.contains(row), let base = rows[row - 1].maskSourceID else { return false }
        return rows[row].id == base || rows[row].maskSourceID == base
    }
}
