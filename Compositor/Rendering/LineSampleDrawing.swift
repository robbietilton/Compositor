import CoreGraphics

/// Small drawings for the Line shape's Style and Cap menus, the same on the Mac and iPad: drawn in a context whose origin
/// is at the top left, in its stroke and fill color, which each app sets for a template image its menus tint.
enum LineSampleDrawing {
    static let styleSize = CGSize(width: 84, height: 10)
    static let capSize = CGSize(width: 18, height: 14)

    /// A stretch of line in `style`, as it looks drawn.
    static func drawStyle(_ style: ShapeLineStyle, in context: CGContext) {
        context.strokeShapeLine(from: CGPoint(x: 2, y: 5), to: CGPoint(x: 82, y: 5), width: 2, style: style, cap: .round)
    }

    /// The end of a thick line in outline, with its center line running into the cap.
    static func drawCap(_ cap: ShapeLineCap, in context: CGContext) {
        let center = CGMutablePath()
        center.move(to: CGPoint(x: 0, y: 7))
        center.addLine(to: CGPoint(x: 10, y: 7))
        context.addPath(center.copy(strokingWithWidth: 11, lineCap: cap.cgLineCap, lineJoin: .miter, miterLimit: 10))
        context.setLineWidth(1.5)
        context.strokePath()
        context.addPath(center)
        context.setLineWidth(1.5)
        context.strokePath()
        context.fillEllipse(in: CGRect(x: 8, y: 5, width: 4, height: 4))
    }
}
