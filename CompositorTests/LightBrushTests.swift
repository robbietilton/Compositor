import AppKit
import Testing
@testable import Compositor

/// Light uses the visible tones through the target, whether it holds paint or starts out empty.
@MainActor struct LightBrushTests {
    private let width = 300, height = 200

    /// A layer over the whole document holding `draw`, with the Light brush, hard and 60 pixels across, at `level` gray.
    private func session(_ level: CGFloat, draw: (CGContext) -> Void) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        draw(context)
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.selectTool(.brush)
        session.brushKind = .light
        session.brushSettings.opacity = 1
        session.brushSettings.diameter = 60
        session.brushSettings.hardness = 1
        (session.brushSettings.red, session.brushSettings.green, session.brushSettings.blue) = (level, level, level)
        return session
    }
    private func gray(_ level: CGFloat) -> (CGContext) -> Void {
        { [width, height] in
            $0.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
    private func stroke(_ session: EditorSession) async {
        session.beginBrush(at: CGPoint(x: 60, y: 100))
        for x in stride(from: 80, through: 240, by: 20) { session.continueBrush(at: CGPoint(x: x, y: 100)) }
        await session.finishBrush()
    }
    /// An image's pixels, premultiplied, top row first. Copied out while the context is held: optimized, Swift may free
    /// one right after its last use, its `data` with it.
    private func bytes(_ context: CGContext) throws -> [UInt8] {
        let data = try #require(context.data)
        return withExtendedLifetime(context) { Array(UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * context.height)) }
    }
    /// The active layer's pixels.
    private func pixels(_ session: EditorSession) throws -> [UInt8] {
        let image = try #require(session.activeLayer?.asset?.image)
        #expect(image.width == width && image.height == height)
        return try bytes(BrushRaster.copy(image))
    }
    private func at(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(pixels[(y * width + x) * 4 + $0]) } }

    /// Which way it goes is the color's brightness, more the further from middle gray, which does nothing.
    @Test func theColorDecides() async throws {
        var results: [Int] = []
        for level in [0, 0.25, 127.5 / 255, 0.75, 1] as [CGFloat] {
            let session = try session(level, draw: gray(0.4))
            await stroke(session)
            #expect(session.brushError == nil)
            let after = try pixels(session)
            results.append(at(after, 150, 100)[0])
            #expect(at(after, 150, 20) == [102, 102, 102, 255], "only under the brush")
        }
        #expect(results[0] < results[1] - 10 && results[1] < 92)
        #expect(abs(results[2] - 102) <= 1)
        #expect(results[3] > 112 && results[4] > results[3] + 10)
    }

    /// Even at full opacity a single pass leaves detail visible. Orange warms the image.
    @Test func preservesTextureAndRespondsToOpacity() async throws {
        func lit(_ color: (CGFloat, CGFloat, CGFloat), opacity: CGFloat = 1) async throws -> (dark: [Int], light: [Int]) {
            let session = try session(0) { context in
                for (x, level) in [(0, 0.1), (150, 0.3)] as [(Int, CGFloat)] {
                    context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
                    context.fill(CGRect(x: x, y: 0, width: 150, height: 200))
                }
            }
            (session.brushSettings.red, session.brushSettings.green, session.brushSettings.blue) = color
            session.brushSettings.opacity = opacity
            await stroke(session)
            let after = try pixels(session)
            return (at(after, 100, 100), at(after, 200, 100))
        }
        let white = try await lit((1, 1, 1)), black = try await lit((0, 0, 0)), orange = try await lit((1, 0.55, 0.15))
        // A white pass favors midtones over deep shadows. A black pass still separates the two shades.
        #expect((118...125).contains(white.light[0]) && white.light[0] - white.dark[0] >= 65)
        #expect((30...36).contains(black.light[0]) && black.light[0] - black.dark[0] >= 20)
        #expect(orange.light[0] > orange.light[1] + 15 && orange.light[1] > orange.light[2] + 15)
        let half = try await lit((1, 1, 1), opacity: 0.5)
        #expect(abs(half.light[0] - (white.light[0] + 77) / 2) <= 2)
    }

    private func rendered(_ session: EditorSession) async throws -> [UInt8] {
        let image = try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image
        return try bytes(BrushRaster.copy(image))
    }

    @Test func repeatedWarmDabsBuildAWhiteCenterOnTransparencyAndKeepTheColoredHalo() async throws {
        for color in [PaletteColor(red: 1, green: 0.42, blue: 0.02), PaletteColor(red: 1, green: 0.84, blue: 0.21)] {
            let session = EditorSession()
            session.createDocument(width: width, height: height, emptyLayer: true)
            session.selectTool(.brush)
            session.brushKind = .light
            session.foregroundColor = color
            for pass in 1...4 {
                session.beginBrush(at: CGPoint(x: 150, y: 100))
                await session.finishBrush()
                if pass == 1 {
                    let center = try await at(rendered(session), 150, 100)
                    #expect((140...155).contains(center[0]) && center[0] > center[2])
                }
            }
            let after = try await rendered(session)
            let center = at(after, 150, 100), halo = at(after, 210, 100)
            #expect(center[0] > 240 && center[2] > 215)
            // Premultiplied channels: the halo retains at least a third of its red-to-blue contrast.
            #expect(halo[0] > halo[1] && halo[1] > halo[2] && halo[0] - halo[2] > halo[3] / 3)
        }
    }

    @Test func dodgeAndBurnFavorMidtonesAndProtectTheEnds() async throws {
        for color in [PaletteColor.white, .black] {
            let session = try session(1) { context in
                for (i, level) in ([0.02, 0.5, 0.98] as [CGFloat]).enumerated() {
                    context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
                    context.fill(CGRect(x: i * 100, y: 0, width: 100, height: 200))
                }
            }
            session.foregroundColor = color
            let before = try pixels(session)
            await stroke(session)
            let after = try pixels(session)
            let change = [70, 150, 230].map { x in
                (at(after, x, 100)[0] - at(before, x, 100)[0]) * (color == .white ? 1 : -1)
            }
            #expect((0...8).contains(change[0]) && (45...60).contains(change[1]) && (0...8).contains(change[2]))
        }
    }

    @Test func blankLayerSamplesVisibleLayersBelowAndNeverCopiesTheirColors() async throws {
        let session = try session(1) { context in
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 150, height: 200))
            context.setFillColor(CGColor(srgbRed: 0.2, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 150, y: 0, width: 150, height: 200))
        }
        let cover = try BrushRaster.context(width: width, height: height, mask: false)
        gray(1)(cover)
        let white = try #require(cover.makeImage())
        session.insert(ImportedImage(image: white, thumbnail: white, name: "Hidden"))
        let hidden = try #require(session.document?.layers.lastIndex { $0.id == session.activeLayerID })
        session.document?.layers[hidden].isVisible = false
        session.addBlankLayer()
        let target = try #require(session.activeLayerID)
        session.insert(ImportedImage(image: white, thumbnail: white, name: "Above"))
        session.selectLayers([target], primary: target)
        await stroke(session)
        let layer = try #require(session.activeLayer)
        let image = try #require(layer.asset?.image)
        let paint = try bytes(BrushRaster.copy(image))
        func sample(_ x: Int) -> [UInt8] {
            let p = ((100 - Int(layer.origin.y)) * image.width + x - Int(layer.origin.x)) * 4
            return Array(paint[p..<(p + 4)])
        }
        let dark = sample(80), bright = sample(220)
        #expect(dark[3] < 15 && bright[3] > 145)
        #expect(Set(dark).count == 1 && Set(bright).count == 1)
    }

    @Test func repeatedOffCenterStrokesMatchDirectPaintingAcrossTiles() async throws {
        func result(onBlankLayer: Bool) async throws -> [UInt8] {
            let session = try session(1, draw: gray(0.32))
            if onBlankLayer { session.addBlankLayer() }
            session.brushSettings.hardness = 0
            session.brushSettings.diameter = 95
            for color in [PaletteColor.white, .init(red: 0.04, green: 0.49, blue: 1), .black] {
                session.foregroundColor = color
                session.beginBrush(at: CGPoint(x: 212, y: 40))
                session.continueBrush(at: CGPoint(x: 275, y: 65))
                await session.finishBrush()
            }
            return try await rendered(session)
        }
        let direct = try await result(onBlankLayer: false)
        let separate = try await result(onBlankLayer: true)
        let difference = zip(direct, separate).map { abs(Int($0) - Int($1)) }
        #expect(difference.max() ?? 0 <= 5)
        #expect(at(direct, 256, 57) != at(direct, 256, 143))
    }

    @Test func paintsGlowAndShadeOnANewTransparentCanvas() async throws {
        let session = EditorSession()
        session.createDocument(width: width, height: height, emptyLayer: true)
        session.selectTool(.brush)
        session.brushKind = .light
        session.brushSettings.opacity = 1
        session.foregroundColor = PaletteColor(red: 1, green: 0.35, blue: 0)
        let point = CGPoint(x: 80, y: 100)
        session.beginBrush(at: point)
        await session.finishBrush()
        let pixels = try await rendered(session)
        let core = at(pixels, 80, 100), halo = at(pixels, 140, 100)
        #expect(core[3] > halo[3] && halo[3] > 12)
        #expect(core[2] * 2 > core[0] && halo[2] * 3 < halo[0])
        #expect(halo[0] > halo[1] && halo[1] > halo[2])
        #expect(at(pixels, 230, 100)[3] == 0)
        session.beginBrush(at: point)
        await session.finishBrush()
        #expect(try await at(rendered(session), 80, 100)[3] > core[3])
        session.foregroundColor = .black
        session.beginBrush(at: CGPoint(x: 245, y: 100))
        await session.finishBrush()
        let shade = try await at(rendered(session), 245, 100)
        #expect(shade[0] == 0 && shade[3] > 100)
        #expect(session.document?.layers.count == 1 && session.activeLayer?.blendMode == .normal)
    }

    /// A stroke crossing from transparent to opaque should match painting it on a blank Normal layer.
    @Test func matchesPaintingOnTopOfACutout() async throws {
        for color in [PaletteColor.white, .black, .init(red: 1, green: 0.35, blue: 0.08), .init(red: 0, green: 0.1, blue: 0.25)] {
            let session = try session(1) { context in
                for x in 0..<300 {
                    let alpha = min(1, max(0, CGFloat(x - 100) / 100))
                    context.setFillColor(CGColor(srgbRed: 0.42, green: 0.33, blue: 0.19, alpha: alpha))
                    context.fill(CGRect(x: x, y: 0, width: 1, height: 200))
                }
            }
            session.foregroundColor = color
            session.brushSettings.opacity = 0.5
            session.brushSettings.hardness = 0
            let original = session.activeLayer?.asset?.image
            await stroke(session)
            let direct = try await rendered(session)
            #expect(at(direct, 80, 100)[3] > 0 && at(direct, 230, 100)[3] == 255)
            session.undo()
            session.addBlankLayer()
            await stroke(session)
            let over = try await rendered(session)
            #expect(session.document?.layers.first?.asset?.image === original)
            #expect(session.activeLayer?.blendMode == .normal)
            let difference = zip(direct, over).map { abs(Int($0) - Int($1)) }.max() ?? 0
            #expect(difference <= 2, "Maximum channel difference was \(difference) for \(color)")
        }
    }

    @Test(arguments: [LayerBlendMode.normal, .multiply, .screen], [false, true])
    func paintsEmptyLayersWithoutChangingMode(mode: LayerBlendMode, sixteenBit: Bool) async throws {
        let session = try session(1, draw: gray(0.3))
        session.addBlankLayer()
        session.setLayerBlendMode(mode)
        if sixteenBit { session.convertLayers(toSixteenBit: true) }
        let layer = try #require(session.activeLayer)
        let layers = session.document?.layers, count = session.history.undoCount
        session.beginBrush(at: CGPoint(x: 100, y: 100))
        #expect(session.displayedBlendMode(for: layer) == mode)
        #expect(session.brushStroke != nil)
        session.cancelBrush()
        #expect(session.document?.layers == layers && session.history.undoCount == count)
        await stroke(session)
        #expect(session.brushError == nil && session.activeLayer?.blendMode == mode)
        let asset = try #require(session.activeLayer?.asset)
        #expect((asset.deep != nil) == sixteenBit)
        let paint = try bytes(BrushRaster.copy(asset.image))
        #expect(paint.contains { $0 > 0 })
        #expect(session.history.undoCount == count + 1)
        session.undo()
        #expect(session.document?.layers == layers)
        session.redo()
        #expect(session.activeLayer?.blendMode == mode)
    }

    @Test func paintingWithoutAnyLayersIsOneUndoStep() async throws {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        session.selectTool(.brush)
        session.brushKind = .light
        let count = session.history.undoCount
        session.beginBrush(at: CGPoint(x: 150, y: 100))
        session.cancelBrush()
        #expect(session.document?.layers.isEmpty == true && session.history.undoCount == count)
        await stroke(session)
        #expect(session.document?.layers.count == 1 && session.activeLayer?.asset != nil)
        #expect(session.history.undoCount == count + 1)
        session.undo()
        #expect(session.document?.layers.isEmpty == true && session.activeLayerID == nil)
        session.redo()
        #expect(session.activeLayer?.asset != nil && session.activeLayer?.blendMode == .normal)
    }

    @Test func missingTheSelectionLeavesTheLayerBlank() async throws {
        let session = try session(1, draw: gray(0.3))
        session.addBlankLayer()
        session.setSelection(DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 8, height: 8), transform: nil)), name: "Select")
        let count = session.history.undoCount
        await stroke(session)
        #expect(session.activeLayer?.asset == nil && session.history.undoCount == count)
    }

    @Test func softGlowIsStableWithinOneStrokeAndSurvivesCPUFallback() async throws {
        let session = try session(1, draw: gray(0.4))
        session.brushSettings.hardness = 0
        session.foregroundColor = PaletteColor(red: 0.05, green: 0.4, blue: 1)
        await stroke(session)
        let once = try pixels(session)
        session.undo()
        session.beginBrush(at: CGPoint(x: 60, y: 100))
        session.continueBrush(at: CGPoint(x: 240, y: 100))
        session.continueBrush(at: CGPoint(x: 60, y: 100))
        await session.finishBrush()
        let retraced = try pixels(session)
        #expect(at(once, 150, 115) == at(retraced, 150, 115))
        session.undo()
        let layer = try #require(session.activeLayer)
        var settings = session.brushSettings
        settings.kind = .light
        settings.usesAirbrushFalloff = true
        let fallback = try session.makeRasterEdit(for: layer, settings: settings, useGPU: false)
        try fallback.append(CGPoint(x: 60, y: 100))
        try fallback.append(CGPoint(x: 240, y: 100))
        try fallback.flush()
        try session.commitPaintSnapshot(fallback)
        let cpu = try pixels(session)
        for y in [100, 115, 125] {
            let diff = zip(at(cpu, 150, y), at(once, 150, y)).map { abs($0 - $1) }
            #expect(diff.max() ?? 0 <= 5)
        }
    }

    @Test(arguments: [false, true])
    func lightPressureStaysLightOverRepeatedDabs(onGPU: Bool) throws {
        let session = try session(1, draw: gray(0.4))
        let layer = try #require(session.activeLayer)
        var settings = session.brushSettings
        settings.kind = .light
        settings.hardness = 0
        settings.usesAirbrushFalloff = true
        settings.pressureOpacity = true
        let stroke = try session.makeRasterEdit(for: layer, settings: settings, useGPU: onGPU)
        for x in [60, 240, 60, 240] {
            try stroke.append(CGPoint(x: x, y: 100), pressure: 0.5)
        }
        try stroke.flush()
        try session.commitPaintSnapshot(stroke)
        let center = try at(pixels(session), 150, 100)
        #expect((125...130).contains(center[0]))
    }

    @Test func middleGrayDoesNothing() async throws {
        let session = try session(128.0 / 255, draw: gray(0.3))
        session.addBlankLayer()
        let count = session.history.undoCount
        await stroke(session)
        #expect(session.activeLayer?.asset == nil && session.brushError == nil)
        #expect(session.history.undoCount == count)
    }

    @Test func continuesAfterSavingAndReopening() async throws {
        let session = try session(1, draw: gray(0.3))
        session.addBlankLayer()
        session.brushSettings.opacity = 0.25
        await stroke(session)
        let once = try await rendered(session)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Light-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        session.installProject(try await ProjectStore.shared.load(from: url), from: url)
        #expect(try await rendered(session) == once)
        await stroke(session)
        let twice = try await rendered(session)
        #expect(at(twice, 150, 100)[0] > at(once, 150, 100)[0] + 10)
        #expect(session.activeLayer?.blendMode == .normal)
    }

    @Test func preservesTheChosenModeOnArtworkAndMasks() async throws {
        let session = try session(1, draw: gray(0.3))
        session.setLayerBlendMode(.multiply)
        let before = try pixels(session)
        await stroke(session)
        #expect(try pixels(session) != before)
        #expect(session.activeLayer?.blendMode == .multiply)
        session.undo()
        #expect(try pixels(session) == before)
        session.redo()
        #expect(session.activeLayer?.blendMode == .multiply)
        let paint = session.activeLayer?.asset?.image
        session.addMask(revealing: true)
        let mask = try #require(session.activeLayer?.mask?.asset.image)
        session.maskPaintWhite = false
        await stroke(session)
        #expect(session.brushError == nil)
        #expect(session.activeLayer?.mask?.asset.image !== mask)
        #expect(session.activeLayer?.asset?.image === paint)
        #expect(session.activeLayer?.blendMode == .multiply)
    }

    /// A photo larger than the canvas keeps its own pixels where it's lit, whatever is under it.
    @Test func keepsAScaledLayersDetail() async throws {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let background = try BrushRaster.context(width: width, height: height, mask: false)
        gray(1)(background)
        let white = try #require(background.makeImage())
        session.insert(ImportedImage(image: white, thumbnail: white, name: "White"))
        let context = try BrushRaster.context(width: 1200, height: 800, mask: false)
        for x in 0..<1200 {
            context.setFillColor(gray: x % 2 == 0 ? 0.3 : 0.6, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 800))
        }
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Stripes"))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform = LayerTransform(origin: .zero, size: CGSize(width: width, height: height))
        session.selectTool(.brush)
        session.brushKind = .light
        session.brushSettings.opacity = 1
        session.brushSettings.diameter = 60
        session.brushSettings.hardness = 1
        (session.brushSettings.red, session.brushSettings.green, session.brushSettings.blue) = (1, 1, 1)
        await stroke(session)
        let after = try #require(session.activeLayer?.asset?.image)
        #expect(after.width == 1200)
        let all = try bytes(BrushRaster.copy(after))
        let pair = [600, 601].map { Int(all[(400 * 1200 + $0) * 4]) }
        #expect(abs(pair[0] - pair[1]) > 35 && pair[0] > 120, "\(pair)")
    }

    /// Within the selection only, one undo step, and lit further by another stroke.
    @Test func behavesAsABrush() async throws {
        let session = try session(1, draw: gray(0.3))
        session.setSelection(DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 150, height: 200), transform: nil)), name: "Select")
        let before = try pixels(session)
        await stroke(session)
        let once = try pixels(session)
        #expect(at(once, 100, 100)[0] > 90)
        #expect(at(once, 200, 100) == at(before, 200, 100))
        await stroke(session)
        #expect(try at(pixels(session), 100, 100)[0] > at(once, 100, 100)[0] + 10)
        session.undo()
        #expect(try pixels(session) == once)
        session.undo()
        #expect(try pixels(session) == before)
    }

    /// A 16-bit layer keeps its precision where it's lit.
    @Test func keepsSixteenBits() async throws {
        let session = try session(1, draw: gray(0.3))
        let deep = try DeepLayer.context(width: width, height: height)
        let words = try #require(deep.data).assumingMemoryBound(to: UInt16.self), row = deep.bytesPerRow / 2
        for y in 0..<height { for x in 0..<width { for c in 0..<4 { words[y * row + x * 4 + c] = c == 3 ? 65535 : UInt16(20000 + x * 10) } } }
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].asset = try DeepLayer.asset(try #require(deep.makeImage()), name: "Deep")
        await stroke(session)
        let asset = try #require(session.activeLayer?.asset)
        let flat = try DeepLayer.flattened(asset)
        let lit = try DeepLayer.canonical(try #require(flat))
        let after = try bytes(lit).withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, stride = lit.bytesPerRow / 2
        let levels = (80..<220).map { after[100 * stride + $0 * 4] }
        #expect(levels.allSatisfy { $0 > 30000 })
        // Eight bits would hold about eight of them.
        #expect(Set(levels).count > 100, "\(Set(levels).count) levels")
        #expect(after[20 * stride + 150 * 4] == 21500)
    }

    /// Erasing is the Airbrush's.
    @Test func erases() async throws {
        let session = try session(1, draw: gray(0.3))
        session.brushMode = .erase
        await stroke(session)
        #expect(try at(pixels(session), 150, 100)[3] == 0)
    }

    @Test func hasAHardnessAndOpacityOfItsOwn() {
        let session = EditorSession()
        session.brushSettings.hardness = 0.8
        session.brushSettings.opacity = 0.7
        session.brushKind = .light
        #expect(session.brushSettings.hardness == 0)
        #expect(session.brushSettings.opacity == 1)
        session.brushSettings.opacity = 0.35
        session.brushSettings.hardness = 0.3
        session.selectTool(.spotHealing)
        #expect(session.brushSettings.opacity == 0.7 && session.brushSettings.hardness == 0.8)
        session.selectTool(.cloneStamp)
        #expect(session.brushSettings.opacity == 1)
        session.selectTool(.brush)
        #expect(session.brushSettings.opacity == 0.35 && session.brushSettings.diameter == 200)
        session.brushKind = .pen
        session.brushKind = .airbrush
        #expect(session.brushSettings.hardness == 0.8)
        #expect(session.brushSettings.opacity == 0.7)
        session.brushKind = .light
        #expect(session.brushSettings.hardness == 0.3)
        #expect(session.brushSettings.opacity == 0.35)
    }

    /// Painting across a 24-megapixel photo keeps up with the pointer: LIGHT_LOG names the file to write.
    @Test func speed() async throws {
        guard let log = ProcessInfo.processInfo.environment["LIGHT_LOG"] else { return }
        var lines = ""
        for kind in [BrushKind.airbrush, .light] {
            for size in [200, 800] as [CGFloat] {
                let session = EditorSession()
                session.createDocument(width: 6000, height: 4000)
                let context = try BrushRaster.context(width: 6000, height: 4000, mask: false)
                context.setFillColor(CGColor(srgbRed: 0.4, green: 0.5, blue: 0.3, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 6000, height: 4000))
                let image = try #require(context.makeImage())
                session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
                session.selectTool(.brush)
                session.brushKind = kind
                session.brushSettings.diameter = size
                session.brushSettings.hardness = 0
                (session.brushSettings.red, session.brushSettings.green, session.brushSettings.blue) = (1, 1, 1)
                let clock = ContinuousClock()
                let begin = clock.measure { session.beginBrush(at: CGPoint(x: 500, y: 2000)) }
                var moves: [Duration] = []
                for step in 1...150 {
                    let point = CGPoint(x: 500 + step * 30, y: 2000 + step % 20 * 15)
                    moves.append(clock.measure { session.continueBrush(at: point) })
                }
                moves.sort()
                let end = clock.measure { _ = session.finishBrushImmediately() }
                #expect(session.brushError == nil)
                lines += "\(kind.rawValue) \(Int(size)) px: begin \(begin), median \(moves[75]), slowest \(moves[149]), end \(end)\n"
            }
        }
        try lines.write(toFile: log, atomically: true, encoding: .utf8)
    }
}
