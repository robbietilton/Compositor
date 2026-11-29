import AppKit

/// How strongly each pixel is selected, 0–255, for a selection a Brush stroke made soft: its edge fades with the brush's
/// hardness, and its strength is capped by the brush's opacity. Stored cropped to the pixels it touches, at `origin` in
/// document pixels, so an undo step holds only that much.
nonisolated struct SelectionStrength: Equatable, @unchecked Sendable {
    /// Identifies the mask, so undo tells two of them apart without comparing pixels.
    let id: UUID
    let origin: CGPoint
    /// 8-bit grayscale, top row first, white where selected.
    let image: CGImage

    static func == (lhs: SelectionStrength, rhs: SelectionStrength) -> Bool {
        lhs.id == rhs.id && lhs.origin == rhs.origin
    }

    /// The same strength, moved by `offset` document pixels.
    func shifted(by offset: CGSize) -> SelectionStrength {
        SelectionStrength(id: id, origin: CGPoint(x: origin.x + offset.width, y: origin.y + offset.height), image: image)
    }

    /// Copies the strength into a coverage context at its origin; everything else stays as the context has it.
    func write(into context: CGContext) {
        guard let target = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let values = Self.values(of: image)
        let (columns, rows) = (image.width, image.height)
        let (left, top) = (Int(origin.x.rounded()), Int(origin.y.rounded()))
        for row in 0..<rows where (0..<context.height).contains(top + row) {
            for column in 0..<columns where (0..<context.width).contains(left + column) {
                target[(top + row) * context.bytesPerRow + left + column] = values[row * columns + column]
            }
        }
    }

    /// The grayscale values of an image, row by row, top row first.
    static func values(of image: CGImage) -> [UInt8] {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
            return [UInt8](repeating: 0, count: image.width * image.height)
        }
        var values = [UInt8]()
        values.reserveCapacity(image.width * image.height)
        for row in 0..<image.height {
            values.append(contentsOf: UnsafeBufferPointer(start: bytes + row * image.bytesPerRow, count: image.width))
        }
        return values
    }

    /// A grayscale image of `values`, `width` pixels across, row by row from the top.
    static func makeImage(_ values: [UInt8], width: Int) -> CGImage? {
        guard width > 0, !values.isEmpty, values.count % width == 0,
              let provider = CGDataProvider(data: Data(values) as CFData) else { return nil }
        return CGImage(width: width, height: values.count / width, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The strength of `values` (a canvas-sized grayscale), cropped to what it selects. Nil when nothing is selected, or
    /// when every selected pixel is fully in: a hard selection, which the outline already describes.
    static func make(_ values: [UInt8], width: Int) -> SelectionStrength? {
        guard width > 0, values.count % width == 0 else { return nil }
        guard values.contains(where: { $0 > 0 && $0 < 255 }) else { return nil }
        let height = values.count / width
        var (left, top, right, bottom) = (width, height, -1, -1)
        for y in 0..<height {
            for x in 0..<width where values[y * width + x] > 0 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return nil }
        let cropped = (top...bottom).flatMap { y in values[(y * width + left)...(y * width + right)] }
        guard let image = makeImage(Array(cropped), width: right - left + 1) else { return nil }
        return SelectionStrength(id: UUID(), origin: CGPoint(x: left, y: top), image: image)
    }

    /// Combines the strength of a selection with a new stroke's, per the mode: New replaces it, Add keeps the stronger
    /// of the two, and Subtract takes the new stroke's strength away from the selection.
    static func combine(_ existing: [UInt8], _ stroke: [UInt8], mode: SelectionMode) -> [UInt8] {
        switch mode {
        case .replace: return stroke
        case .add: return zip(existing, stroke).map { max($0, $1) }
        case .subtract: return zip(existing, stroke).map { UInt8((Int($0) * (255 - Int($1)) + 127) / 255) }
        }
    }

    /// The Brush stroke's strength over a canvas of `width` × `height`: a dab every so often along `points`, each
    /// `diameter` wide. Hardness sets where the falloff starts, in from the rim, and opacity caps it. Overlapping dabs
    /// take the stronger value rather than adding up, so a stroke never gets stronger than its opacity.
    static func stroke(_ points: [CGPoint], diameter: CGFloat, hardness: CGFloat, opacity: CGFloat,
                       width: Int, height: Int) throws -> [UInt8] {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        guard let first = points.first, diameter > 0 else { return [UInt8](repeating: 0, count: width * height) }
        let radius = diameter / 2
        let inner = radius * min(1, max(0, hardness))
        let samples = 16
        let colors = (0..<samples).map { index -> CGColor in
            let distance = radius * CGFloat(index) / CGFloat(samples - 1)
            let value: CGFloat
            if distance <= inner { value = 1 } else if radius - inner < 0.5 { value = 0 }
            else { value = BrushRaster.falloff((distance - inner) / (radius - inner)) }
            // Device gray, so the value is the strength as stored: CGColor(gray:) assumes a gamma-encoded gray instead.
            return CGColor(colorSpace: CGColorSpaceCreateDeviceGray(), components: [opacity * value, 1])!
        }
        let locations = (0..<samples).map { CGFloat($0) / CGFloat(samples - 1) }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors as CFArray,
                                        locations: locations) else { throw ExportError.render }
        // Centers along the stroke: its first point, then every step of a segment, so the dabs run unbroken.
        let step = max(0.5, diameter * 0.08)
        var centers = [first]
        for (from, to) in zip(points, points.dropFirst()) {
            let length = hypot(to.x - from.x, to.y - from.y)
            let count = max(1, Int(ceil(length / step)))
            for index in 1...count {
                let t = CGFloat(index) / CGFloat(count)
                centers.append(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            }
        }
        context.setBlendMode(.lighten)
        for center in centers {
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
        guard let data = context.data else { throw ExportError.render }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var values = [UInt8]()
        values.reserveCapacity(width * height)
        for row in 0..<height {
            values.append(contentsOf: UnsafeBufferPointer(start: bytes + row * context.bytesPerRow, count: width))
        }
        return values
    }
}

extension EditorSession {
    /// Ends a Brush stroke. At full hardness and opacity it is a plain outline, combined like any other selection.
    /// Otherwise its strength is combined with the selection's, and the outline shows the ants.
    func applyBrushStroke(_ draft: LassoDraft, outline: CGPath) {
        guard let document, canEditSelection else { return }
        guard draft.brushHardness < 1 || draft.brushOpacity < 1 else {
            applySelection(outline, mode: draft.mode, name: "Selection Brush")
            return
        }
        let existing = selection
        // Subtracting from no selection selects nothing new, so nothing changes.
        if draft.mode == .subtract, existing == nil { return }
        let width = Int(document.size.width.rounded()), height = Int(document.size.height.rounded())
        guard let diameter = draft.brushDiameter,
              let stroke = try? SelectionStrength.stroke(draft.points, diameter: diameter, hardness: draft.brushHardness,
                                                          opacity: draft.brushOpacity, width: width, height: height) else { return }
        let current = existing.flatMap { try? SelectionStrength.values(of: $0.coverage(width: width, height: height)) }
            ?? [UInt8](repeating: 0, count: width * height)
        let combined = SelectionStrength.combine(current, stroke, mode: draft.mode)

        let canvas = CGPath(rect: CGRect(origin: .zero, size: document.size), transform: nil)
        let clipped = outline.intersection(canvas, using: .winding)
        let path: CGPath
        switch draft.mode {
        case .replace: path = clipped
        case .add: path = existing.map { $0.path.union(clipped, using: .winding) } ?? clipped
        case .subtract: path = existing?.path.subtracting(clipped, using: .winding) ?? clipped
        }
        setSelection(DocumentSelection(path: path.withoutSlivers, antialiased: selectionAntialiased,
                                       strength: SelectionStrength.make(combined, width: width)), name: "Selection Brush")
    }
}
