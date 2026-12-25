import CoreGraphics
import Testing
@testable import Compositor

/// Filter › Pixelate: blocks that average what they cover, on the canvas's grid.
struct PixelateTests {
    /// Columns alternating black and white, opaque.
    private func stripes(width: Int, height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        for x in stride(from: 1, to: width, by: 2) { context.fill(CGRect(x: x, y: 0, width: 1, height: height)) }
        return try #require(context.makeImage())
    }
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).flatMap { row in (0..<image.width * 4).map { data[row * context.bytesPerRow + $0] } }
    }

    @Test func blocksAreTheAverageOfWhatTheyCover() throws {
        let result = try Pixelate.apply(try stripes(width: 8, height: 8), cell: 4, origin: .zero)
        let values = try pixels(result)
        // Each 4-pixel block is two black and two white: mid gray, opaque, the same all over.
        #expect(values.enumerated().allSatisfy { index, value in index % 4 == 3 ? value == 255 : value == 128 })
    }

    /// The grid starts at the canvas's corner, not the layer's: a layer 2 pixels in has a 2-pixel block first.
    @Test func blocksFollowTheCanvasGrid() throws {
        // White in pixels 0–1 only; the canvas's corner sits 2 pixels to the left of this image's.
        let solid = try BrushRaster.context(width: 6, height: 1, mask: false)
        solid.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        solid.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        let halves = try pixels(try Pixelate.apply(try #require(solid.makeImage()), cell: 4, origin: CGPoint(x: -2, y: 0)))
        #expect(halves[0] == 255 && halves[4] == 255, "the first block is only the two white pixels")
        #expect(halves[8] == 0 && halves[20] == 0, "the next block starts at pixel 2, all clear")
    }

    /// Through the filter, a layer's grid comes from where it sits on the canvas.
    @Test func theFilterUsesTheLayersPlace() throws {
        let solid = try BrushRaster.context(width: 6, height: 1, mask: false)
        solid.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        solid.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        var settings = FilterSettings()
        settings.pixelSize = 4
        let job = FilterJob(kind: .pixelate, image: try #require(solid.makeImage()), settings: settings, scale: 1, selection: nil,
                            mapping: CGAffineTransform(translationX: 2, y: 0))
        let values = try pixels(try PixelFilter.run(job))
        #expect(values[0] == 255 && values[8] == 0, "a block ends where the canvas's grid line at 4 falls")
    }
}
