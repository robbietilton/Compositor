import AppKit
import Testing
@testable import Compositor

/// The Brush's Light tip dodges and burns the selected layer's own pixels.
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

    /// It's exposure, not a coat of the color: a dark and a lighter gray keep their contrast, lit or shaded, and an orange
    /// light warms them. Opacity fades it.
    @Test func lightsRatherThanCoats() async throws {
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
        #expect(white.light[0] > 150 && Double(white.light[0]) / Double(white.dark[0]) > 1.9)
        #expect(black.light[0] < 20 && abs(Double(black.light[0]) / Double(black.dark[0]) - 3) < 0.6)
        #expect(orange.light[0] > orange.light[1] + 20 && orange.light[1] > orange.light[2] + 20 && orange.light[2] >= 76)
        let half = try await lit((1, 1, 1), opacity: 0.5)
        #expect(abs(half.light[0] - (white.light[0] + 77) / 2) <= 2)
    }

    /// White takes a shadow and black takes light, the light only faintly.
    @Test func changesBlackAndWhite() async throws {
        let shaded = try session(0, draw: gray(1))
        await stroke(shaded)
        #expect((45...58).contains(try at(pixels(shaded), 150, 100)[0]))
        let lit = try session(1, draw: gray(0))
        await stroke(lit)
        #expect((20...32).contains(try at(pixels(lit), 150, 100)[0]))
    }

    /// A cutout's transparency stays exactly as it was, and its soft edge is lit as its middle is, with no fringe.
    @Test func keepsTransparency() async throws {
        let session = try session(1) { context in
            for x in 0..<300 {
                context.setFillColor(CGColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: min(1, max(0, CGFloat(x - 100) / 100))))
                context.fill(CGRect(x: x, y: 0, width: 1, height: 200))
            }
        }
        let before = try pixels(session)
        await stroke(session)
        let after = try pixels(session)
        #expect(stride(from: 3, to: before.count, by: 4).allSatisfy { before[$0] == after[$0] })
        #expect(at(after, 80, 100) == [0, 0, 0, 0])
        let middle = at(after, 230, 100)[0]
        #expect(middle > 130)
        for x in 150..<200 {
            let pixel = at(after, x, 100)
            #expect(abs(pixel[0] * 255 / pixel[3] - middle) <= 5, "at \(x)")
        }
    }

    @Test(arguments: [LayerBlendMode.normal, .multiply, .screen], [false, true])
    func leavesAnEmptyLayerAlone(mode: LayerBlendMode, sixteenBit: Bool) async throws {
        let session = try session(1, draw: gray(0.3))
        session.addBlankLayer()
        session.setLayerBlendMode(mode)
        if sixteenBit { session.convertLayers(toSixteenBit: true) }
        let layer = try #require(session.activeLayer)
        #expect(layer.blendMode == mode)
        #expect((layer.asset?.deep != nil) == sixteenBit)
        let layers = session.document?.layers, count = session.history.undoCount
        session.beginBrush(at: CGPoint(x: 100, y: 100))
        #expect(session.displayedBlendMode(for: layer) == mode)
        #expect(session.brushStroke == nil)
        await session.finishBrush()
        #expect(session.brushError?.contains("empty") == true)
        #expect(session.document?.layers == layers)
        #expect(session.history.undoCount == count)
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
        #expect(session.brushSettings.opacity == 0.2)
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
