import Foundation
import CoreGraphics

nonisolated enum CropGeometry {
    static func ratio(_ text: String) -> CGFloat? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let width = Double(parts[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              let height = Double(parts[1].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let ratio = CGFloat(width / height)
        guard ratio.isFinite, (1 / DocumentLimits.maxSideExtent...DocumentLimits.maxSideExtent).contains(ratio) else { return nil }
        return ratio
    }

    static func snapped(_ rect: CGRect) -> CGRect {
        let rect = rect.standardized
        let x = rect.minX.rounded(), y = rect.minY.rounded()
        return CGRect(x: x, y: y, width: max(1, rect.maxX.rounded() - x), height: max(1, rect.maxY.rounded() - y))
    }
    static func valid(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
            && (1...DocumentLimits.maxSideExtent).contains(rect.width) && (1...DocumentLimits.maxSideExtent).contains(rect.height)
            && abs(rect.minX) <= 1_000_000 && abs(rect.minY) <= 1_000_000
    }
    /// A frame dragged from `start` to `end` — or, `symmetric` (Option), grown out from `start` as its center.
    static func create(from start: CGPoint, to end: CGPoint, ratio: CGFloat?, symmetric: Bool = false) -> CGRect {
        var dx = end.x - start.x, dy = end.y - start.y
        if let ratio {
            if abs(dx) > abs(dy) * ratio { dy = (dy < 0 ? -1 : 1) * abs(dx) / ratio }
            else { dx = (dx < 0 ? -1 : 1) * abs(dy) * ratio }
        }
        if symmetric {
            return snapped(CGRect(x: start.x - abs(dx), y: start.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2))
        }
        return snapped(CGRect(x: min(start.x, start.x + dx), y: min(start.y, start.y + dy), width: abs(dx), height: abs(dy)))
    }
}

struct CropDrag {
    enum Mode { case create, move, resize(Int), corner(Int) }
    let start: CGPoint
    let original: CGRect
    let mode: Mode
    /// With Perspective on, the corners the drag started from.
    var corners: [CGPoint]? = nil
    /// `symmetric` (Option held) keeps the frame's center fixed: the opposite edges move with the dragged ones.
    func updated(to point: CGPoint, ratio: CGFloat?, symmetric: Bool = false) -> CGRect {
        switch mode {
        case .create: return CropGeometry.create(from: start, to: point, ratio: ratio, symmetric: symmetric)
        case .move: return CropGeometry.snapped(original.offsetBy(dx: point.x - start.x, dy: point.y - start.y))
        case .resize(let index):
            let transform = LayerTransform(origin: original.origin, size: original.size)
            let drag = TransformDrag(original: transform, start: start, mode: .resize(index))
            let next = drag.updated(to: point, lockRatio: ratio != nil, shift: false, option: symmetric)
            return CropGeometry.snapped(CGRect(origin: next.origin, size: next.size))
        case .corner: return original
        }
    }

    /// With Perspective on: where dragging one corner, or inside the shape, takes the corners. Nil for a new frame.
    func updatedCorners(to point: CGPoint) -> [CGPoint]? {
        guard var corners else { return nil }
        let dx = point.x - start.x, dy = point.y - start.y
        switch mode {
        case .corner(let index): corners[index] = CGPoint(x: corners[index].x + dx, y: corners[index].y + dy)
        case .move: corners = corners.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        case .create, .resize: return nil
        }
        return corners
    }
}

/// Crop edges snap to nearby layer and canvas edges while dragging.
nonisolated struct CropSnap {
    /// Document x and y positions to snap to.
    let xs: [CGFloat]
    let ys: [CGFloat]
    /// How close, in document pixels, an edge must come to snap.
    let tolerance: CGFloat

    private func nearest(_ value: CGFloat, in targets: [CGFloat]) -> CGFloat? {
        var best: CGFloat?
        for target in targets where abs(target - value) <= tolerance {
            if let current = best, abs(current - value) <= abs(target - value) { continue }
            best = target
        }
        return best
    }

    /// Moving the frame snaps its closest edges and keeps its size; creating or resizing snaps only the
    /// edges on the side being dragged — mirrored about the center when `symmetric`. With a fixed ratio only
    /// moves snap, so the ratio stays exact.
    func apply(_ rect: CGRect, drag: CropDrag, point: CGPoint, ratio: CGFloat?, symmetric: Bool = false) -> CGRect {
        guard tolerance > 0 else { return rect }
        let horizontal: Bool, vertical: Bool
        switch drag.mode {
        case .corner: return rect
        case .move:
            func shift(_ edges: [CGFloat], _ targets: [CGFloat]) -> CGFloat {
                edges.compactMap { edge in nearest(edge, in: targets).map { $0 - edge } }.min { abs($0) < abs($1) } ?? 0
            }
            return rect.offsetBy(dx: shift([rect.minX, rect.maxX], xs), dy: shift([rect.minY, rect.maxY], ys))
        case .create:
            guard ratio == nil else { return rect }
            horizontal = true; vertical = true
        case .resize(let index):
            guard ratio == nil else { return rect }
            let handle = LayerTransform.handles[index]
            horizontal = handle.x != 0.5; vertical = handle.y != 0.5
        }
        var result = rect
        // The dragged edge is the one on the pointer's side.
        if horizontal {
            if abs(point.x - result.minX) <= abs(point.x - result.maxX) {
                if let x = nearest(result.minX, in: xs), x < result.maxX { result = CGRect(x: x, y: result.minY, width: result.maxX - x, height: result.height) }
            } else if let x = nearest(result.maxX, in: xs), x > result.minX { result.size.width = x - result.minX }
        }
        if vertical {
            if abs(point.y - result.minY) <= abs(point.y - result.maxY) {
                if let y = nearest(result.minY, in: ys), y < result.maxY { result = CGRect(x: result.minX, y: y, width: result.width, height: result.maxY - y) }
            } else if let y = nearest(result.maxY, in: ys), y > result.minY { result.size.height = y - result.minY }
        }
        if symmetric {
            // The snapped (dragged) edge sets the half size; the opposite edge mirrors it about the center.
            var center = CGPoint(x: drag.original.midX, y: drag.original.midY)
            if case .create = drag.mode { center = drag.start }
            if horizontal {
                let half = point.x >= center.x ? result.maxX - center.x : center.x - result.minX
                if half >= 0.5 { result.origin.x = center.x - half; result.size.width = half * 2 }
            }
            if vertical {
                let half = point.y >= center.y ? result.maxY - center.y : center.y - result.minY
                if half >= 0.5 { result.origin.y = center.y - half; result.size.height = half * 2 }
            }
        }
        return result
    }
}

extension EditorSession {
    /// What a moving layer snaps to: View > Snap To targets, including the canvas and other layers by default.
    func transformSnapTargets(excluding moving: Set<UUID>) -> (xs: [CGFloat], ys: [CGFloat]) {
        alignmentSnapTargets(excluding: moving, includeCenters: true)
    }

    /// `draft` nudged so the layer it places lines up with a nearby edge or center; `moving` is what is being
    /// dragged, and `tolerance` is in document pixels.
    func snappedMove(_ draft: LayerTransform, moving: Set<UUID>, tolerance: CGFloat) -> LayerTransform {
        guard snappingEnabled else { snapGuides = ([], []); return draft }
        let corners = DistortWarp.corners(of: draft)
        let cornerXs = corners.map(\.x), cornerYs = corners.map(\.y)
        guard let minX = cornerXs.min(), let maxX = cornerXs.max(),
              let minY = cornerYs.min(), let maxY = cornerYs.max() else { return draft }
        let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let targets = transformSnapTargets(excluding: moving)
        let snap = TransformSnap.offset(for: box, xs: targets.xs, ys: targets.ys, tolerance: tolerance)
        snapGuides = (snap.x.map { [$0] } ?? [], snap.y.map { [$0] } ?? [])
        guard snap.offset != .zero else { return draft }
        var snapped = draft
        snapped.origin.x += snap.offset.width
        snapped.origin.y += snap.offset.height
        return snapped
    }

    /// A resize handle dragged to `point`: the pointer nudged so the edges the handle moves land on a nearby target,
    /// within `tolerance` document pixels, as a moved layer's do. `update` is the drag's own result for a pointer.
    /// Each edge snaps on its own; kept `proportional`, only the nearer one does and the other follows the ratio. An
    /// upright layer only: a turned one's edges don't run along the targets.
    func snappedResizePoint(_ point: CGPoint, drag: TransformDrag, proportional: Bool, moving: Set<UUID>, tolerance: CGFloat,
                            update: (CGPoint) -> LayerTransform) -> CGPoint {
        guard snappingEnabled, case .resize(let index) = drag.mode, drag.original.radians == 0 else {
            snapGuides = ([], [])
            return point
        }
        let handle = LayerTransform.handles[index]
        let targets = transformSnapTargets(excluding: moving)
        let grab = drag.original.point(handle)
        // Where the dragged handle is, to tell its edge from the one across from it.
        let at = CGPoint(x: grab.x + point.x - drag.start.x, y: grab.y + point.y - drag.start.y)
        func edge(_ transform: LayerTransform, horizontal: Bool) -> CGFloat {
            let box = CGRect(origin: transform.origin, size: transform.size)
            return horizontal ? (abs(box.minX - at.x) <= abs(box.maxX - at.x) ? box.minX : box.maxX)
                : (abs(box.minY - at.y) <= abs(box.maxY - at.y) ? box.minY : box.maxY)
        }
        func nearest(_ value: CGFloat, in lines: [CGFloat]) -> CGFloat? {
            lines.filter { abs($0 - value) <= tolerance }.min { abs($0 - value) < abs($1 - value) }
        }
        let draft = update(point)
        var snaps: [(horizontal: Bool, target: CGFloat)] = []
        if handle.x != 0.5, let x = nearest(edge(draft, horizontal: true), in: targets.xs) { snaps.append((true, x)) }
        if handle.y != 0.5, let y = nearest(edge(draft, horizontal: false), in: targets.ys) { snaps.append((false, y)) }
        if proportional, snaps.count == 2 {
            snaps = [snaps.min { abs($0.target - edge(draft, horizontal: $0.horizontal)) < abs($1.target - edge(draft, horizontal: $1.horizontal)) }!]
        }
        // An edge follows the pointer in a straight line along each axis, so one step measured across a pixel lands it.
        var result = point
        for snap in snaps {
            let before = edge(update(result), horizontal: snap.horizontal)
            var nudged = result
            if snap.horizontal { nudged.x += 1 } else { nudged.y += 1 }
            let perPixel = edge(update(nudged), horizontal: snap.horizontal) - before
            guard abs(perPixel) > 0.01 else { continue }
            let shift = (snap.target - before) / perPixel
            if snap.horizontal { result.x += shift } else { result.y += shift }
        }
        snapGuides = (snaps.filter(\.horizontal).map(\.target), snaps.filter { !$0.horizontal }.map(\.target))
        return result
    }

    /// `point` moved onto the nearest crop target within `tolerance` document pixels, each axis on its own: where a
    /// Marquee or a shape starts and where its corner is dragged to.
    func snappedPoint(_ point: CGPoint, tolerance: CGFloat) -> CGPoint {
        guard snappingEnabled else { snapGuides = ([], []); return point }
        let targets = cropSnapTargets()
        func nearest(_ value: CGFloat, in lines: [CGFloat]) -> CGFloat? {
            lines.filter { abs($0 - value) <= tolerance }.min { abs($0 - value) < abs($1 - value) }
        }
        let x = nearest(point.x, in: targets.xs), y = nearest(point.y, in: targets.ys)
        snapGuides = (x.map { [$0] } ?? [], y.map { [$0] } ?? [])
        return CGPoint(x: x ?? point.x, y: y ?? point.y)
    }

    /// A selection being moved by `offset` from where it started, nudged so its edges or middle meet a nearby target
    /// within `tolerance` document pixels, each axis on its own. An axis Shift has locked doesn't snap.
    func snappedSelectionOffset(_ offset: CGSize, tolerance: CGFloat, horizontal: Bool = true, vertical: Bool = true) -> CGSize {
        guard snappingEnabled, let origin = selectionMoveOrigin else { snapGuides = ([], []); return offset }
        let box = origin.path.boundingBoxOfPath.offsetBy(dx: offset.width.rounded(), dy: offset.height.rounded())
        let targets = cropSnapTargets()
        let snap = TransformSnap.offset(for: box, xs: horizontal ? targets.xs : [], ys: vertical ? targets.ys : [], tolerance: tolerance)
        snapGuides = (snap.x.map { [$0] } ?? [], snap.y.map { [$0] } ?? [])
        return CGSize(width: offset.width.rounded() + snap.offset.width, height: offset.height.rounded() + snap.offset.height)
    }

    /// What crop edges snap to: View > Snap To targets, without layer/canvas centers.
    func cropSnapTargets() -> (xs: [CGFloat], ys: [CGFloat]) {
        alignmentSnapTargets(includeCenters: false)
    }

    /// Keep the tool frame visible without creating an uncommitted edit.
    var visibleCropRect: CGRect? {
        guard tool == .crop, let document else { return nil }
        return cropRect ?? CGRect(origin: .zero, size: document.size)
    }
    var cropRatio: CGFloat? {
        switch cropRatioChoice {
        case "Canvas": return document.map { CGFloat($0.width) / CGFloat($0.height) }
        default: return CropGeometry.ratio(cropRatioChoice)
        }
    }
    func cancelCrop() { cropRect = nil; cropCorners = nil }
    /// Escape cancels a pending crop. With nothing to cancel, it leaves the tool like A.
    func escapeCrop(dragging: Bool = false) {
        if dragging || cropRect != nil { cancelCrop() }
        else { selectTool(.idle) }
    }
    func changeCropRatio() {
        guard !cropPerspective else { return }
        // Leaving Perspective starts the new crop from the four corners' bounds.
        if cropCorners != nil, let rect = cropRect {
            let snapped = CropGeometry.snapped(rect)
            cropRect = CropGeometry.valid(snapped) ? snapped : nil
        }
        cropCorners = nil
        guard let rect = visibleCropRect, let ratio = cropRatio else { return }
        let height = min(DocumentLimits.maxSideExtent, max(1, rect.width / ratio))
        let width = height * ratio
        // Round the origin and size independently so a half-pixel origin can't add a pixel to the height.
        let next = CGRect(x: rect.minX.rounded(), y: (rect.midY - height / 2).rounded(),
                          width: width.rounded(), height: height.rounded())
        if CropGeometry.valid(next) { cropRect = next }
    }
    func commitCrop() async {
        if let corners = cropCorners { return await commitPerspectiveCrop(corners) }
        guard canStartProjectOperation, let rect = cropRect, CropGeometry.valid(rect),
              let snapshot = projectSnapshot() else { return }
        isProjectBusy = true
        defer { isProjectBusy = false }
        do {
            let result = try await CanvasResizer.shared.resize(snapshot,
                to: CanvasSizeOptions(width: Int(rect.width), height: Int(rect.height),
                    contentOffset: CGPoint(x: -rect.minX, y: -rect.minY)))
            cropRect = nil
            applyDocumentSize(result, actionName: "Crop")
        } catch { cropError = error.localizedDescription }
    }
}
