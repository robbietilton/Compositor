import AppKit
import Testing
@testable import Compositor

@MainActor
struct WarpMeshTests {
    let transform = LayerTransform(origin: .zero, size: CGSize(width: 90, height: 90))

    @Test func pinnedPointsHoldThroughCornerAndCurveEdits() {
        var mesh = WarpMesh()
        mesh.pins.insert(5)
        let original = mesh.controls(transform)
        mesh = mesh.moved(0, by: .init(10, 20)).moved(16, by: .init(0, -25))
        #expect(mesh.moved(5, by: .init(5, 3)) == mesh)
        let grid = mesh.grid(transform, divisions: 48)
        #expect(grid[16 * 49 + 16] == original[5])
        #expect(grid[16] != original[1])
        mesh.pins.remove(5)
        mesh = mesh.moved(5, by: .init(5, 3))
        #expect(mesh.grid(transform, divisions: 48)[16 * 49 + 16] == CGPoint(x: 35, y: 33))
    }

    @Test func tangentBendsEdgeAndPixelsFollowWithOneUndo() throws {
        let session = EditorSession()
        session.createDocument(width: 90, height: 90)
        let context = try BrushRaster.context(width: 90, height: 90, mask: false)
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 90, height: 90))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform = transform
        let mask = try BrushRaster.context(width: 90, height: 90, mask: true)
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: 90, height: 45))
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: #require(mask.makeImage())))
        let before = session.history.undoCount
        session.beginWarp()
        let mesh = WarpMesh().moved(16, by: .init(0, -20)).moved(17, by: .init(0, -20))
        session.transformEdit?.mesh = mesh
        let layer = try #require(session.activeLayer)
        let preview = try #require(session.meshPreview(for: layer))
        #expect(preview.transform.origin.y == -30)
        #expect(preview.mask?.height == 120)
        session.cancelTransform()
        #expect(session.activeLayer?.asset?.image === image)
        session.beginWarp()
        session.transformEdit?.mesh = mesh
        session.commitTransform()
        #expect(session.history.undoCount == before + 1)
        let result = try #require(session.activeLayer)
        #expect(result.transform == preview.transform)
        let output = try BrushRaster.copy(#require(result.asset?.image))
        let bytes = try #require(output.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[3] == 0)
        #expect(bytes[45 * 4 + 3] == 255)
        let coverage = try #require(result.mask?.asset.image)
        #expect(coverage.height == 120)
        let data = try #require(coverage.dataProvider?.data)
        let values = try #require(CFDataGetBytePtr(data))
        #expect(values[45] == 255)
        #expect(values[80 * coverage.bytesPerRow + 45] == 0)
        session.undo()
        #expect(session.activeLayer?.asset?.image === image)
        #expect(session.activeLayer?.transform == transform)
    }

    @Test func flippedDeepPixelsHaveNoTriangleSeams() throws {
        let input = try DeepLayer.context(width: 90, height: 90)
        let source = try #require(input.data).assumingMemoryBound(to: UInt16.self)
        for i in 0..<8100 {
            source[i * 4] = UInt16(i)
            source[i * 4 + 3] = 65535
        }
        var flipped = transform
        flipped.flipX = true
        flipped.flipY = true
        let result = try WarpMesh().warp(#require(input.makeImage()), transform: flipped, mask: false, limit: nil, deep: true)
        let data = try #require(result.image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        let pixels = UnsafeRawPointer(bytes).assumingMemoryBound(to: UInt16.self)
        #expect((0..<8100).allSatisfy { pixels[$0 * 4] == UInt16(8099 - $0) && pixels[$0 * 4 + 3] == 65535 })
    }
}
