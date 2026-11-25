import CoreGraphics
import CoreImage

/// The shape being dragged out with the Shape tool, as the canvases draw it: just above the active layer, where its layer
/// will go, in the color it will be made in.
extension EditorSession {
    /// Draws the shape into `context`, `scale` of its pixels to a document pixel, with `center` taking a document point
    /// to it.
    func drawShapeDraft(scale: CGFloat, center: (CGPoint) -> CGPoint, in context: CGContext) {
        // A flat or upright line has a box with no height or width, which is not "empty" for this purpose.
        guard let draft = shapeDraft,
              draft.kind == .line ? (draft.rect.width > 0 || draft.rect.height > 0) : !draft.rect.isEmpty else { return }
        let middle = center(CGPoint(x: draft.rect.midX, y: draft.rect.midY))
        let rect = CGRect(x: middle.x - draft.rect.width * scale / 2, y: middle.y - draft.rect.height * scale / 2,
                          width: draft.rect.width * scale, height: draft.rect.height * scale)
        func cgColor(_ color: PaletteColor) -> CGColor { CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1) }
        // In the color, width and stroke it will be made with, fixed when the drag started.
        let color = cgColor(draft.fill)
        context.saveGState()
        context.setFillColor(color)
        if draft.kind == .line {
            guard let ends = shapeLineEnds else { context.restoreGState(); return }
            let thickness = max(1, draft.lineWidth * scale)
            context.setStrokeColor(color)
            // Exactly the two points being dragged between, so the start never shifts.
            context.strokeShapeLine(from: center(ends.start), to: center(ends.end), width: thickness,
                                    style: draft.lineStyle, cap: draft.lineCap)
        } else {
            // The same inside stroke the finished shape gets, so it shows while the box is still being dragged rather
            // than only once the mouse is released.
            let path = draft.kind.path(in: rect, cornerRadius: draft.cornerRadius * scale, smoothing: draft.smoothing)
            EditorSession.fillShape(path, color: color, stroke: cgColor(draft.strokeColor),
                                    strokeWidth: min(draft.strokeWidth * scale, min(rect.width, rect.height) / 2), in: context)
        }
        context.restoreGState()
    }

    /// The shape drawn by `drawShapeDraft` into a bitmap just big enough for it, in the frame's pixels.
    func shapeDraftImage(placement: GPUPlacement) -> CIImage? {
        guard let draft = shapeDraft, let renderer = GPUCanvasRenderer.shared else { return nil }
        let reach = (draft.kind == .line ? draft.lineWidth * placement.scale : 0) + 4
        let box = draft.rect.applying(placement.mapping).insetBy(dx: -reach, dy: -reach).integral
        guard box.width >= 1, box.height >= 1, box.width * box.height <= DocumentLimits.maxSurfaceExtent,
              let context = try? BrushRaster.context(width: Int(box.width), height: Int(box.height), mask: false) else { return nil }
        context.translateBy(x: -box.minX, y: -box.minY)
        drawShapeDraft(scale: placement.scale, center: { $0.applying(placement.mapping) }, in: context)
        guard let image = context.makeImage(), let drawn = renderer.image(image, transient: true) else { return nil }
        return drawn.transformed(by: CGAffineTransform(translationX: box.minX, y: box.minY))
    }
}
