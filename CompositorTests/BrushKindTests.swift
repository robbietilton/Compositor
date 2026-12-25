import AppKit
import Testing
@testable import Compositor

/// The Brush's three tips: the Pen's ink tapers at both ends of a mouse stroke and follows a pen's pressure, the
/// Pencil's graphite shows the paper's grain and builds up, and each keeps its own size.
@MainActor struct BrushKindTests {
    private let width = 320, height = 120

    private func session(_ kind: BrushKind, size: CGFloat) -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        session.addBlankLayer()
        session.selectTool(.brush)
        session.brushKind = kind
        session.brushSettings.diameter = size
        return session
    }

    private func paint(_ session: EditorSession, _ points: [CGPoint], pressures: [CGFloat]? = nil) async {
        session.beginBrush(at: points[0], pressure: pressures?[0])
        for (index, point) in points.enumerated().dropFirst() { session.continueBrush(at: point, pressure: pressures?[index]) }
        await session.finishBrush()
        #expect(session.brushError == nil)
    }

    /// The layer's alpha over the whole document, top row first.
    private func alphas(_ session: EditorSession) throws -> [UInt8] {
        let layer = try #require(session.activeLayer)
        let image = try #require(layer.asset?.image)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let placed = CGRect(origin: layer.transform.origin, size: layer.transform.size)
        context.draw(image, in: CGRect(x: placed.minX, y: CGFloat(height) - placed.maxY, width: placed.width, height: placed.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<(width * height)).map { bytes[$0 * 4 + 3] }
    }

    /// How many pixels of column `x` are at least half painted: the line's thickness there.
    private func thickness(_ alpha: [UInt8], at x: Int) -> Int { (0..<height).filter { alpha[$0 * width + x] >= 128 }.count }

    private func line(from start: CGFloat, to end: CGFloat, y: CGFloat = 60, step: CGFloat = 4) -> [CGPoint] {
        stride(from: start, through: end, by: step).map { CGPoint(x: $0, y: y) }
    }

    @Test func aMousePenStrokeTapersAtBothEnds() async throws {
        let session = session(.pen, size: 12)
        await paint(session, line(from: 20, to: 300))
        let alpha = try alphas(session)
        let middle = thickness(alpha, at: 160)
        #expect((11...13).contains(middle), "full width in the middle: \(middle)")
        #expect(thickness(alpha, at: 24) < middle - 3, "narrower where it starts")
        #expect(thickness(alpha, at: 296) < middle / 2, "and narrower still where it lifts away")
        // Ink, not a soft brush: across the middle, only the two edge pixels are partly painted.
        let soft = (0..<height).filter { (1...254).contains(alpha[$0 * width + 160]) }.count
        #expect(soft <= 2)
    }

    /// While the mouse is still down the end is already drawn tapering to the pointer, so letting go doesn't change
    /// the line: the taper never snaps on.
    @Test func lettingGoOfAPenStrokeChangesNothing() throws {
        let session = session(.pen, size: 12)
        var settings = session.brushSettings
        settings.kind = .pen
        let stroke = try session.makeRasterEdit(for: try #require(session.activeLayer), settings: settings)
        #expect(stroke.usesGPU)
        for point in line(from: 20, to: 300) { try stroke.append(point) }
        func painted() throws -> [CGRect: [UInt8]] {
            try Dictionary(uniqueKeysWithValues: stroke.patches.map { patch in
                let image = patch.image
                let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
                return (patch.rect, (0..<(image.width * image.height)).map { bytes[$0 * 4 + 3] })
            })
        }
        let before = try painted()
        try stroke.flush()
        let after = try painted()
        #expect(before.keys.sorted { $0.minX < $1.minX } == after.keys.sorted { $0.minX < $1.minX })
        let changed = after.reduce(0) { total, tile in
            total + zip(tile.value, before[tile.key] ?? []).filter { abs(Int($0) - Int($1)) > 32 }.count
        }
        #expect(changed < 10, "\(changed) pixels changed on letting go")
    }

    @Test func aPenClickIsAFullDot() async throws {
        let session = session(.pen, size: 12)
        await paint(session, [CGPoint(x: 160, y: 60)])
        #expect((11...13).contains(thickness(try alphas(session), at: 160)))
    }

    @Test func aPensPressureSetsTheWidth() async throws {
        let session = session(.pen, size: 16)
        let points = line(from: 20, to: 300)
        await paint(session, points, pressures: points.map { 0.2 + 0.8 * ($0.x - 20) / 280 })
        let alpha = try alphas(session)
        #expect(thickness(alpha, at: 60) < thickness(alpha, at: 260) - 5, "a light touch draws a thinner line")
    }

    @Test func thePencilShowsThePapersGrainAndBuildsUp() async throws {
        let session = session(.pencil, size: 10)
        await paint(session, line(from: 20, to: 300))
        let once = try alphas(session)
        let core = (60...260).map { Int(once[60 * width + $0]) }
        #expect(core.allSatisfy { $0 > 0 }, "the line is unbroken")
        #expect(core.max()! < 230, "graphite never covers the paper outright")
        #expect(core.max()! - core.min()! > 60, "the grain shows: some pixels catch more than others")
        await paint(session, line(from: 20, to: 300))
        let twice = try alphas(session)
        let mean = { (alpha: [UInt8]) in (60...260).reduce(0) { $0 + Int(alpha[60 * self.width + $1]) } }
        #expect(mean(twice) > mean(once) + 2000, "going over it again darkens it")
    }

    /// A hand wiggling in place as it presses down doesn't pile graphite into a dark blot where the stroke starts.
    @Test func wigglingInPlaceDoesntDarkenThePencil() async throws {
        let steady = session(.pencil, size: 32)
        await paint(steady, line(from: 60, to: 300))
        let wiggly = session(.pencil, size: 32)
        let wiggles = (0..<80).map { CGPoint(x: 60 + CGFloat($0 % 2), y: 60 + CGFloat($0 % 3) * 0.5) }
        await paint(wiggly, wiggles + line(from: 60, to: 300))
        let start = { (alpha: [UInt8]) in (50...70).reduce(0) { $0 + Int(alpha[60 * self.width + $1]) } }
        let calm = start(try alphas(steady)), shaky = start(try alphas(wiggly))
        #expect(shaky < calm + calm / 10, "the start stays as dark as a steady stroke's: \(shaky) against \(calm)")
    }

    /// A Pencil stroke starts as dark as it goes on, with no blot where it touched down; a click still leaves a mark.
    @Test func thePencilDoesntStartOnABlot() async throws {
        let stroke = session(.pencil, size: 32)
        await paint(stroke, line(from: 60, to: 300, step: 2))
        let alpha = try alphas(stroke)
        let around = { (from: Int, to: Int) in (from...to).reduce(0) { $0 + Int(alpha[60 * self.width + $1]) } / (to - from + 1) }
        #expect(around(62, 80) < around(150, 168) + 10, "the start, \(around(62, 80)), no darker than the middle, \(around(150, 168))")
        let click = session(.pencil, size: 32)
        await paint(click, [CGPoint(x: 160, y: 60)])
        #expect(try alphas(click)[60 * width + 160] > 60)
    }

    @Test func eachBrushKeepsItsOwnSize() {
        let session = session(.airbrush, size: 40)
        session.brushKind = .pen
        #expect(session.brushSettings.diameter == 6, "the Pen starts fine")
        session.brushSettings.diameter = 9
        session.brushKind = .airbrush
        #expect(session.brushSettings.diameter == 40)
        session.brushKind = .pen
        #expect(session.brushSettings.diameter == 9)
    }
}
