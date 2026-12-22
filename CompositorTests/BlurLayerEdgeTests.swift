import AppKit
import Testing
@testable import Compositor

/// Gaussian, Motion and Progressive Blur as adjustment layers treat the canvas's edges as the filters do: a picture
/// filling the canvas keeps solid edges, and one that ends inside it softens into the clear pixels around it.
@MainActor
struct BlurLayerEdgeTests {
    nonisolated static let kinds: [AdjustmentKind] = [.gaussianBlur, .motionBlur, .progressiveBlur]

    private func adjustment(_ kind: AdjustmentKind) -> LayerAdjustment {
        var adjustment = LayerAdjustment(kind: kind)
        switch kind {
        case .gaussianBlur: adjustment.gaussianRadius = 20
        case .motionBlur: adjustment.resolvedMotionDistance = 80; adjustment.resolvedMotionAngle = 30
        default:
            adjustment.filterLayer.progressiveFrom = 25
            adjustment.filterLayer.progressiveTo = 10
            adjustment.filterLayer.progressiveStart = CGPoint(x: 150, y: 40)
            adjustment.filterLayer.progressiveEnd = CGPoint(x: 150, y: 180)
        }
        return adjustment
    }

    /// 300 × 200, with a picture `inset` from its edges (negative: reaching past them).
    private func session(inset: CGFloat = 0) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        let width = 300 - Int(inset * 2), height = 200 - Int(inset * 2)
        let image = try PerformanceAuditTests.picture(width, height, seed: 12)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    private func addBlur(_ kind: AdjustmentKind, to session: EditorSession) {
        var layer = ImageLayer(name: "Blur", blankSize: CGSize(width: 300, height: 200))
        layer.adjustment = adjustment(kind)
        session.document?.layers.append(layer)
        session.selectLayer(nil)
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return try withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
        }
    }

    /// Exported at 8 and 16 bits, and merged, against the filter itself on the same picture.
    @Test(arguments: kinds) func matchesTheFilter(_ kind: AdjustmentKind) async throws {
        let session = try session()
        let photo = try #require(session.activeLayer?.asset?.image)
        let blur = adjustment(kind)
        var settings = blur.filterLayer.applied(to: FilterSettings())
        settings.radius = blur.gaussianRadius
        settings.distance = blur.resolvedMotionDistance
        settings.angle = blur.resolvedMotionAngle
        var job = FilterJob(kind: try #require(kind.filterKind), image: photo, settings: settings, scale: 1, selection: nil, mapping: .identity)
        job.canvasSides = [.left, .right, .top, .bottom]
        let filtered = try pixels(try PixelFilter.run(job))
        addBlur(kind, to: session)
        let snapshot = try #require(session.projectSnapshot())
        for sixteenBit in [false, true] {
            let exported = try pixels(try await ImageExporter.shared.render(snapshot, sixteenBit: sixteenBit).image)
            #expect(zip(filtered, exported).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "\(sixteenBit ? 16 : 8) bits")
        }
        session.selectLayers(Set(session.document?.layers.map(\.id) ?? []), primary: session.document?.layers.last?.id)
        session.mergeLayers()
        #expect(session.document?.layers.count == 1)
        let merged = try pixels(try #require(session.document?.layers.first?.asset?.image))
        #expect(merged.count == filtered.count && zip(filtered, merged).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    /// The canvas on screen, drawn by the GPU: one color filling the document is still that color once blurred, out to its
    /// edges, at any zoom or place and with a layer that reaches past the canvas. The checkerboard showed through there.
    @Test(arguments: kinds) func theScreenKeepsSolidEdges(_ kind: AdjustmentKind) throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        for (zoom, pan, past) in [(1.0, CGSize.zero, 0), (0.77, CGSize(width: 3.3, height: 1.7), 0), (1.6, CGSize(width: -41.5, height: 20.2), 30)] {
            let session = EditorSession()
            session.createDocument(width: 300, height: 200)
            let context = try BrushRaster.context(width: 300 + past * 2, height: 200 + past * 2, mask: false)
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 300 + past * 2, height: 200 + past * 2))
            let image = try #require(context.makeImage())
            session.insert(ImportedImage(image: image, thumbnail: image, name: "Color"))
            addBlur(kind, to: session)
            session.viewport.resize(to: CGSize(width: 500, height: 400), backingScale: 1, documentSize: session.document?.size)
            session.zoom(to: zoom)
            session.viewport.pan = pan
            let view = CanvasView(session: session)
            view.frame = CGRect(x: 0, y: 0, width: 500, height: 400)
            let frame = try #require(view.gpuFrame(size: CGSize(width: 500, height: 400)))
            var out = [UInt8](repeating: 0, count: 500 * 400 * 4)
            renderer.context.render(frame, toBitmap: &out, rowBytes: 2000, bounds: CGRect(x: 0, y: 0, width: 500, height: 400),
                                    format: .RGBA8, colorSpace: renderer.space)
            // Inside the one-pixel line around the document. The frame's rows run the other way up from the bitmap's.
            let page = session.viewport.documentRect(CGSize(width: 300, height: 200)).insetBy(dx: 1.5, dy: 1.5)
            var worst = 0
            for y in max(0, Int(page.minY.rounded(.up)))..<min(400, Int(page.maxY)) {
                for x in max(0, Int(page.minX.rounded(.up)))..<min(500, Int(page.maxX)) {
                    let i = ((399 - y) * 500 + x) * 4
                    for (c, level) in [204, 51, 102].enumerated() { worst = max(worst, abs(Int(out[i + c]) - level)) }
                }
            }
            #expect(worst <= 3, "zoom \(zoom), \(past) pixels past: \(worst) levels off")
        }
    }

    /// A picture that ends inside the canvas still fades out around itself.
    @Test(arguments: kinds) func aSmallerPictureStillSoftens(_ kind: AdjustmentKind) async throws {
        let session = try session(inset: 60)
        addBlur(kind, to: session)
        let exported = try pixels(try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { exported[(y * 300 + x) * 4 + 3] }
        #expect(alpha(150, 100) > 220)
        #expect(alpha(54, 100) > 5 && alpha(54, 100) < 200, "past its side, partly there")
        #expect(alpha(2, 2) < 3)
    }
}
