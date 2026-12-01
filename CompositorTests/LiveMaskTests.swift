import AppKit
import Testing
@testable import Compositor

@MainActor struct LiveMaskTests {
    @Test func clippingColorPreservesSoftBaseAlphaWithoutBlackFringe() async throws {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        s.insert(try asset([255,128,32,0], color: 0))
        s.insert(try asset([255,255,255,255]))
        let id = try #require(s.activeLayerID)
        s.toggleClippingMask(id)
        for i in 0..<2 { s.document?.layers[i].transform.sampling = .nearest }
        let result = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(result.image) == [255,128,32,0])
        let ctx = try BrushRaster.context(width: 2, height: 2, mask: false)
        BrushRaster.draw(result.image, in: CGRect(x: 0, y: 0, width: 2, height: 2), mask: false, context: ctx)
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<4 {
            #expect(bytes[i*4] == bytes[i*4+3])
            #expect(bytes[i*4+1] == 0 && bytes[i*4+2] == 0)
        }
        s.document?.layers[1].opacity = 0.5
        let translucent = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(translucent.image) == [255,128,32,0])
        s.document?.layers[1].opacity = 1
        let white = try BrushRaster.context(width: 2, height: 2, mask: false)
        white.setFillColor(CGColor(gray: 1, alpha: 1))
        white.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        s.insert(ImportedImage(image: try #require(white.makeImage()), thumbnail: try #require(white.makeImage()), name: "White"))
        let background = try #require(s.activeLayerID)
        _ = s.placeLayer(background, in: nil, atBottom: true)
        let flattened = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(flattened.image) == [255,255,255,255])
        BrushRaster.draw(flattened.image, in: CGRect(x: 0, y: 0, width: 2, height: 2), mask: false, context: ctx)
        for i in 0..<4 { #expect(bytes[i*4] == 255) }
    }

    /// A layer added in the middle of a clipping group joins it, as one dropped there does; added above the group's
    /// top, it stays unclipped.
    @Test func newLayerInsideAClippingGroupJoinsIt() throws {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        s.insert(try asset([255,255,255,255])); let base = try #require(s.activeLayerID)
        s.insert(try asset([255,255,255,255])); let lower = try #require(s.activeLayerID)
        s.toggleClippingMask(lower)
        s.insert(try asset([255,255,255,255])); let upper = try #require(s.activeLayerID)
        s.toggleClippingMask(upper)
        #expect(s.document?.layers.first { $0.id == upper }?.maskSourceID == base)

        s.selectLayer(lower)
        s.addBlankLayer()
        #expect(s.activeLayer?.maskSourceID == base)
        s.selectLayer(base)
        s.addBlankLayer()
        #expect(s.activeLayer?.maskSourceID == base)
        s.selectLayer(upper)
        s.addBlankLayer()
        #expect(s.activeLayer?.maskSourceID == nil)
    }

    func asset(_ alpha: [UInt8], color: UInt8 = 255) throws -> ImportedImage {
        let bytes = alpha.flatMap { a in [UInt8(Int(color)*Int(a)/255), UInt8(0), UInt8(0), a] }
        let image = try #require(CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return ImportedImage(image: image, thumbnail: image, name: "Fixture")
    }
    func alpha(_ image: CGImage) throws -> [UInt8] {
        let ctx = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: ctx)
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<image.width*image.height).map { bytes[$0*4+3] }
    }
    func fixture() throws -> EditorSession {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        s.insert(try asset([255,255,255,255])); s.insert(try asset([255,0,128,255], color: 0))
        for i in 0..<2 { s.document?.layers[i].transform.sampling = .nearest }
        s.document?.layers[1].isVisible = false
        #expect(s.linkMask(source: s.document!.layers[1].id, target: s.document!.layers[0].id))
        return s
    }
    @Test func menuClipsAndReleasesEverySelectedLayer() throws {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        for _ in 0..<4 { s.insert(try asset([255,255,255,255])) }
        let ids = s.document!.layers.map(\.id)
        // With the bottom layer among them, there's nothing under it to clip to.
        s.selectLayers(Set(ids), primary: ids[3])
        #expect(!s.canToggleSelectedClipping && s.selectedClippingTitle == "Create Clipping Mask")
        s.selectLayers([ids[1], ids[2], ids[3]], primary: ids[3])
        #expect(s.canToggleSelectedClipping)
        s.toggleSelectedClipping()
        #expect(s.document?.layers.map(\.maskSourceID) == [nil, ids[0], ids[0], ids[0]], "all clip to the layer under the lowest")
        #expect(s.selectedClippingTitle == "Release Clipping Mask")
        s.undo()
        #expect(s.document?.layers.allSatisfy { $0.maskSourceID == nil } == true, "one undo step")
        s.redo()
        s.selectLayers([ids[2], ids[3]], primary: ids[3])
        s.toggleSelectedClipping()
        #expect(s.document?.layers.map(\.maskSourceID) == [nil, ids[0], nil, nil])
        // Some clipped and some not: it clips the rest.
        s.selectLayers([ids[1], ids[3]], primary: ids[3])
        #expect(s.selectedClippingTitle == "Create Clipping Mask")
        s.toggleSelectedClipping()
        #expect(s.document?.layers.map(\.maskSourceID) == [nil, ids[0], nil, ids[2]])
    }
    @Test func optionClickCreatesSharedStackAndDragOutReleases() throws {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        for _ in 0..<3 { s.insert(try asset([255,255,255,255])) }
        let ids = s.document!.layers.map(\.id)
        #expect(!s.canToggleClippingMask(ids[0]) && s.canToggleClippingMask(ids[1]))
        s.toggleClippingMask(ids[0])
        #expect(s.document?.layers[0].maskSourceID == nil)
        s.toggleClippingMask(ids[1]); s.toggleClippingMask(ids[2])
        #expect(s.document?.layers[1].maskSourceID == ids[0])
        #expect(s.document?.layers[2].maskSourceID == ids[0])
        #expect(s.canToggleClippingMask(ids[2]))
        s.toggleClippingMask(ids[2])
        #expect(s.document?.layers[2].maskSourceID == nil)
        #expect(s.document?.layers[1].maskSourceID == ids[0])
        s.toggleClippingMask(ids[2]); s.toggleClippingMask(ids[1])
        #expect(s.document?.layers[1].maskSourceID == nil && s.document?.layers[2].maskSourceID == nil)
        s.undo(); #expect(s.document?.layers[2].maskSourceID == ids[0])
        #expect(s.placeLayer(ids[2], in: nil, atBottom: true))
        #expect(s.document?.layers.first?.id == ids[2] && s.document?.layers.first?.maskSourceID == nil)
        #expect(s.document?.layers.last?.maskSourceID == ids[0])
        s.undo()
        #expect(s.document?.layers.last?.id == ids[2] && s.document?.layers.last?.maskSourceID == ids[0])
    }
    /// Hiding a clipping stack's base hides the layers clipped to it, rather than leaving them showing on their own, and
    /// showing it brings them back; hiding a clipped layer leaves the base and the rest of the stack showing.
    @Test func hidingTheBaseHidesItsClippingStack() async throws {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        s.insert(try asset([255, 255, 0, 0])); s.insert(try asset([255, 255, 255, 255], color: 0)); s.insert(try asset([255, 255, 255, 255]))
        let ids = try #require(s.document?.layers.map(\.id))
        #expect(s.linkMask(source: ids[0], target: ids[1]) && s.linkMask(source: ids[0], target: ids[2]))
        func shown() async throws -> [UInt8] { try alpha(await ImageExporter.shared.render(#require(try s.projectSnapshot())).image) }
        #expect(try await shown() == [255, 255, 0, 0])
        s.toggleLayerVisibility(ids[0])
        #expect(s.document?.effectiveVisibleIDs.isDisjoint(with: ids) == true, "the base and its clipped layers are hidden")
        #expect(try await shown() == [0, 0, 0, 0])
        s.toggleLayerVisibility(ids[0])
        #expect(s.document?.effectiveVisibleIDs.isSuperset(of: ids) == true)
        #expect(try await shown() == [255, 255, 0, 0])
        s.toggleLayerVisibility(ids[1])
        #expect(s.document?.effectiveVisibleIDs == [ids[0], ids[2]])

        // With the base hidden, a clipped layer's eye shows the whole stack again, its own hidden layers too.
        s.toggleLayerVisibility(ids[0])
        #expect(s.document?.effectiveVisibleIDs.isEmpty == true)
        #expect(s.beginVisibilitySwipe(ids[2]) == true)
        s.endVisibilitySwipe()
        #expect(s.document?.effectiveVisibleIDs.isSuperset(of: ids) == true)
        #expect(s.document?.layers.allSatisfy(\.isVisible) == true)
        s.undo()
        #expect(s.document?.effectiveVisibleIDs.isEmpty == true, "one undo step")
    }
    /// Duplicating a base with the layer clipped to it makes a second stack: the base's copy a base, the clipped
    /// layer's copy clipped to it, rather than both clipped to the original base.
    @Test func duplicatingABaseWithItsClippedLayerMakesASecondStack() throws {
        let s = EditorSession(); s.createDocument(width: 2, height: 2)
        s.insert(try asset([255, 255, 0, 0])); s.insert(try asset([255, 255, 255, 255], color: 0))
        let base = try #require(s.document?.layers[0].id), clipped = try #require(s.document?.layers[1].id)
        #expect(s.linkMask(source: base, target: clipped))
        s.selectLayers([base, clipped], primary: clipped)
        s.duplicateActiveLayer()
        let layers = try #require(s.document?.layers)
        #expect(layers.count == 4)
        #expect(Array(layers.prefix(2).map(\.id)) == [base, clipped], "the originals stay as they were")
        #expect(layers[1].maskSourceID == base)
        #expect(layers[2].maskSourceID == nil, "the base's copy is a base")
        #expect(layers[3].maskSourceID == layers[2].id, "the clipped copy is clipped to it")
        s.undo()
        #expect(s.document?.layers.count == 2, "one undo step")
    }
    @Test func hiddenBlackSourceSuppliesAlphaAndRasterMasksMultiply() async throws {
        let s = try fixture()
        var raster = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(raster.image) == [255,0,128,255])
        s.document?.layers[1].opacity = 0.5
        raster = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        let a = try alpha(raster.image)
        #expect(abs(Int(a[0])-128) <= 1 && a[1] == 0 && abs(Int(a[2])-64) <= 1)
        let gray = try BrushRaster.context(width: 2, height: 2, mask: true)
        gray.setFillColor(gray: 0.5, alpha: 1); gray.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        s.document?.layers[0].mask = LayerMask(asset: try LayerMask.asset(from: #require(gray.makeImage())))
        raster = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(raster.image)[0] < a[0])
    }
    @Test func cyclesUndoPersistenceBakeAndDelete() async throws {
        let s = try fixture(), target = s.document!.layers[0].id, source = s.document!.layers[1].id
        #expect(!s.linkMask(source: target, target: source))
        #expect(!s.linkMask(source: target, target: target))
        s.undo(); #expect(s.document?.layers[0].maskSourceID == nil)
        s.redo(); #expect(s.document?.layers[0].maskSourceID == source)
        let snapshot = try #require(try s.projectSnapshot())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LiveMask-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(snapshot, to: url)
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.layers[0].maskSourceID == source)
        let before = try await ImageExporter.shared.render(loaded)
        let baked = try #require(try LiveMaskBaker.bake(loaded, target: target))
        s.finishDeletingLayer(source, baked: [target:baked])
        let after = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(before.image) == alpha(after.image))
        #expect(s.document?.layers[0].maskSourceID == nil)
        s.undo(); #expect(s.document?.layers.count == 2 && s.document?.layers[0].maskSourceID == source)
        var bad = snapshot.manifest.layers; bad[1].maskSourceID = target
        #expect(throws: (any Error).self) { try LiveMaskGraph.validate(bad) }
    }
    @Test func movingSourceChangesCoverageAndChainsMultiply() async throws {
        let s = try fixture()
        s.document?.layers[1].transform.origin.x += 1
        var raster = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(raster.image) == [0,255,0,128])
        s.document?.layers[1].transform.origin.x -= 1
        s.insert(try asset([0,255,255,255]))
        s.document?.layers[2].isVisible = false
        #expect(s.linkMask(source: s.document!.layers[2].id, target: s.document!.layers[1].id))
        raster = try await ImageExporter.shared.render(#require(try s.projectSnapshot()))
        #expect(try alpha(raster.image) == [0,0,128,255])
    }
}
