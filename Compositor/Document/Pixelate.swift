import CoreGraphics

/// Filter › Pixelate: the picture in square blocks, each the average of the pixels it covers, as for hiding a face or a
/// number plate. The blocks sit on the canvas's grid, so the same size lines up across layers.
nonisolated enum Pixelate {
    /// A block's side, in canvas pixels.
    static let sizeRange: ClosedRange<Double> = 2...500

    /// `image` (premultiplied RGBA, rows top-down) in blocks `cell` of its pixels across, the grid starting at `origin`
    /// in its pixels. A pixel joins the block its center falls in; blocks cut by the image's edge average what's inside.
    static func apply(_ image: CGImage, cell: Double, origin: CGPoint) throws -> CGImage {
        let width = image.width, height = image.height
        guard cell > 1, cell.isFinite, width > 0, height > 0 else { return image }
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let data = context.data else { throw ExportError.render }
        let bytes = data.assumingMemoryBound(to: UInt8.self), bytesPerRow = context.bytesPerRow
        func block(_ pixel: Int, from start: CGFloat) -> Int { Int(((Double(pixel) + 0.5 - Double(start)) / cell).rounded(.down)) }
        let columns = (0..<width).map { block($0, from: origin.x) }
        let first = columns[0], count = columns[width - 1] - first + 1
        let blocks = columns.map { $0 - first }
        var sums = [UInt64](repeating: 0, count: count * 4)
        var pixels = [UInt64](repeating: 0, count: count)
        sums.withUnsafeMutableBufferPointer { sums in
            pixels.withUnsafeMutableBufferPointer { pixels in
                var top = 0
                while top < height {
                    // The rows of this band of blocks.
                    let band = block(top, from: origin.y)
                    var bottom = top + 1
                    while bottom < height, block(bottom, from: origin.y) == band { bottom += 1 }
                    for index in sums.indices { sums[index] = 0 }
                    for index in pixels.indices { pixels[index] = 0 }
                    for row in top..<bottom {
                        let line = bytes + row * bytesPerRow
                        for x in 0..<width {
                            let b = blocks[x] * 4, p = line + x * 4
                            sums[b] += UInt64(p[0]); sums[b + 1] += UInt64(p[1])
                            sums[b + 2] += UInt64(p[2]); sums[b + 3] += UInt64(p[3])
                            pixels[blocks[x]] += 1
                        }
                    }
                    for b in 0..<count where pixels[b] > 0 {
                        let n = pixels[b], half = n / 2
                        for channel in 0..<4 { sums[b * 4 + channel] = (sums[b * 4 + channel] + half) / n }
                    }
                    for row in top..<bottom {
                        let line = bytes + row * bytesPerRow
                        for x in 0..<width {
                            let b = blocks[x] * 4, p = line + x * 4
                            p[0] = UInt8(sums[b]); p[1] = UInt8(sums[b + 1]); p[2] = UInt8(sums[b + 2]); p[3] = UInt8(sums[b + 3])
                        }
                    }
                    top = bottom
                }
            }
        }
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }
}
