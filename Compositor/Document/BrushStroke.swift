import AppKit

nonisolated enum SpotHealingMode: String, CaseIterable, Sendable, Hashable {
    case contentAware = "Content-Aware"
    case createTexture = "Create Texture"
    case proximityMatch = "Proximity Match"
}

/// The Brush's tips. Each works as it is, with nothing to set: the Airbrush is the soft round brush, with Hardness to
/// firm it up; the Pen lays smooth ink that tapers at its ends and with a pen's pressure; the Pencil lays graphite that
/// catches on the paper's grain and builds up as it goes over itself. Light paints a glow or shadow in the foreground hue.
nonisolated enum BrushKind: String, CaseIterable, Sendable {
    case airbrush = "Airbrush"
    case pen = "Pen"
    case pencil = "Pencil"
    case light = "Light"
    var symbol: String {
        switch self {
        case .airbrush: "aqi.medium"
        case .pen: "scribble.variable"
        case .pencil: "pencil"
        case .light: "sun.max"
        }
    }
    /// The round brush, with its hardness, anti-aliasing and pen pressure buttons.
    var isRound: Bool { self == .airbrush || self == .light }
}

nonisolated struct BrushSettings: Sendable {
    var diameter: CGFloat = 40
    var hardness: CGFloat = 1
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    /// Caps the whole stroke, as in Photoshop: overlapping dabs never exceed it.
    var opacity: CGFloat = 1
    /// 0–100. The brush trails the pointer on a string of this length, so a shaky hand
    /// draws a smooth line; 0 follows the pointer exactly.
    var smoothing: CGFloat = 0
    /// Blur: how far it softens, in canvas pixels, whatever the brush's size. Strength sets how much.
    var blurRadius: CGFloat = 5
    /// Spot-healing uses nearby source pixels instead of the foreground color.
    /// Erase: the stroke clears the layer's pixels instead of painting color on them.
    var erasing = false
    var healing = false
    var healingMode: SpotHealingMode = .contentAware
    /// A pen's pressure sets the size of each part of the stroke, and how strongly it lays down, as Photoshop's two
    /// pressure buttons do. A mouse or trackpad always presses fully.
    var pressureSize = false
    var pressureOpacity = false
    /// Off for hard, pixel-sharp edges, like a pencil: each pixel is painted fully or not at all.
    var antialiased = true

    var kind = BrushKind.airbrush
    /// The stroke is drawn with a pen, whose pressure the Pen and Pencil follow; a mouse's they shape themselves.
    var fromPen = false

    var usesAirbrushFalloff = false
    private var feather: CGFloat {
        usesAirbrushFalloff && antialiased ? (1 - hardness) * (1 - hardness) : 0
    }
    // Extend the faint fringe past the nominal diameter so a softer stroke keeps its visible width.
    var tipDiameter: CGFloat { diameter * (1 + 0.35 * feather) }
    // Shared by software dabs and Metal's continuous deposition integral.
    var dabSpacing: CGFloat {
        if kind == .light { return max(0.25, tipDiameter * 0.025) }
        return kind == .pencil ? max(0.25, tipDiameter * 0.1)
            : max(0.25, tipDiameter * (hardness >= 1 ? 0.015 : 0.025 + 0.135 * feather))
    }

    /// What a press of `pressure` (0–1) does to the tip: its size as a share of the full diameter, and its strength.
    /// For the Pen, `pressure` is the width the stroke has already worked out (see `BrushStroke.penWidth`); for the
    /// Pencil, a pen's press sets how much graphite goes down, and a little of its width.
    func dynamics(_ pressure: CGFloat) -> (scale: CGFloat, strength: CGFloat) {
        let pressure = pressure.isFinite ? min(1, max(0, pressure)) : 1
        switch kind {
        case .pen: return (max(pressure, min(1, 0.5 / diameter)), 1)
        case .pencil: return fromPen ? (0.7 + 0.3 * pressure, 0.15 + 1.6 * pow(pressure, 1.5)) : (1, 1)
        case .airbrush, .light:
            // Never smaller than a pixel across, so the lightest touch still leaves a line.
            return (pressureSize ? max(pressure, min(1, 1 / diameter)) : 1, pressureOpacity ? pressure : 1)
        }
    }
}

/// One piece of a continuous stroke for the GPU: the line, and the tip's radius and strength at each end.
struct BrushSegment {
    var line: SIMD4<Float>
    var dynamics: SIMD4<Float>
}

nonisolated struct BrushPatch: @unchecked Sendable {
    let rect: CGRect
    let image: CGImage
}

/// Shared top-left raster drawing, including coverage without color conversion.
nonisolated enum BrushRaster {
    static func context(width: Int, height: Int, mask: Bool) throws -> CGContext {
        guard let result = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * (mask ? 1 : 4),
            space: mask ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: mask ? CGImageAlphaInfo.none.rawValue : (CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)) else { throw ExportError.render }
        result.translateBy(x: 0, y: CGFloat(height))
        result.scaleBy(x: 1, y: -1)
        return result
    }
    /// A color context holding `image`'s pixels. An image already in this layout (one made from such a context)
    /// is copied byte for byte, several times quicker than drawing it.
    static func copy(_ image: CGImage) throws -> CGContext {
        let context = try Self.context(width: image.width, height: image.height, mask: false)
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.bitmapInfo == context.bitmapInfo,
              image.colorSpace == context.colorSpace, let source = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(source), let target = context.data,
              CFDataGetLength(source) >= image.bytesPerRow * (image.height - 1) + image.width * 4 else {
            draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
            return context
        }
        let row = image.width * 4
        for y in 0..<image.height {
            memcpy(target + y * context.bytesPerRow, bytes + y * image.bytesPerRow, row)
        }
        return context
    }

    /// Runs `body` over `count` pixels in a few bands at once, each a (start, length) of whole pixels.
    static func inBands(count: Int, _ body: (Int, Int) -> Void) {
        let bands = count < 250_000 ? 1 : ProcessInfo.processInfo.activeProcessorCount * 2
        let size = (count + bands - 1) / bands
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            let start = band * size
            if start < count { body(start, min(size, count - start)) }
        }
    }

    static func draw(_ image: CGImage, in rect: CGRect, mask: Bool, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let bounds = CGRect(origin: .zero, size: rect.size)
        if mask {
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(bounds)
            context.clip(to: bounds, mask: image)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
        } else {
            context.setBlendMode(.copy)
            context.draw(image, in: bounds)
        }
        context.restoreGState()
    }
    /// Paints a solid color through grayscale coverage at a uniform alpha.
    static func fill(_ color: CGColor, coverage: CGImage, in rect: CGRect, alpha: CGFloat, context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let bounds = CGRect(origin: .zero, size: rect.size)
        context.clip(to: bounds, mask: coverage)
        context.setAlpha(alpha)
        context.setFillColor(color)
        context.fill(bounds)
        context.restoreGState()
    }
    /// Soft-brush falloff across the region between the hardness radius and the rim:
    /// a normalized Gaussian that fades across the whole radius and reaches zero at the rim.
    static func falloff(_ u: CGFloat) -> CGFloat {
        let k: CGFloat = 2.5
        return max(0, (exp(-k * u * u) - exp(-k)) / (1 - exp(-k)))
    }
    static func pixelToDocument(_ transform: LayerTransform, width: Int, height: Int) -> CGAffineTransform {
        CGAffineTransform(translationX: transform.center.x, y: transform.center.y)
            .rotated(by: transform.radians)
            .scaledBy(x: transform.size.width / CGFloat(width) * (transform.flipX ? -1 : 1),
                      y: transform.size.height / CGFloat(height) * (transform.flipY ? -1 : 1))
            .translatedBy(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2)
    }
}

/// Only touched 256px tiles allocate writable pixels. Snapshots copy at most
/// those tiles, never the entire layer on a mouse-move event.
final class BrushStroke {
    let layer: ImageLayer
    let isMask: Bool
    let width: Int
    let height: Int
    let settings: BrushSettings
    let canvas: CGRect
    let pixelToDocument: CGAffineTransform
    let sourceRect: CGRect
    let paintTransform: LayerTransform
    private let source: CGImage?
    private let paintColor: CGColor
    private let falloff: CGGradient?
    /// The brush tip, rendered once and stamped for every dab. Only worth it up to
    /// `stampLimit`: past that, blitting the big tip costs more than drawing the falloff.
    private let stamp: CGImage?
    static let stampLimit: CGFloat = 160
    /// The tip again, sized in layer pixels so dabs land 1:1 on the grid with nothing for
    /// Core Graphics to resample — which is most of what a wide dab used to cost. Only for
    /// layers square on the grid and evenly scaled; a rotated or squashed one falls back to
    /// drawing `stamp` through the tile transform.
    private let gridTip: CGImage?
    /// Past this width the tip is left to the fallback rather than held in memory.
    private static let gridTipLimit: CGFloat = 3000
    /// The options bar stops Size at 2000; strokes the app lays itself, such as committing a Smudge or Liquify at that
    /// size, run a little wider.
    static let maxDiameter: CGFloat = 2100
    var pixelLimit = DocumentLimits.documentPixelBudget
    /// For a layer scaled down: how many pixels it may grow to, at its own resolution, as paint goes past its edges.
    /// Past this the stroke throws `OutgrewItsResolution`, and the session paints it again on the layer at its displayed
    /// size. Nil to grow freely.
    var growthLimit: Int?
    /// A scaled-down layer grown past `growthLimit`: at its own resolution it would take far more pixels than it shows.
    struct OutgrewItsResolution: Error {}
    /// The layer as it was in the document when the stroke began, which `layer` stands in for once the stroke has been
    /// started again on it at its displayed size.
    var originalLayer: ImageLayer
    var usesGPU: Bool { gpu != nil }
    /// Limits every edit to the document selection; nil when nothing is selected.
    var selectionClip: SelectionClip?
    /// Clone Stamp, Blur, Smudge and Liquify: an image painted through the tip, and where it sits, already shifted
    /// by any source offset. Either in document pixels (a composite of the canvas, at document size) or, `inGrid`,
    /// in the stroke's own pixel grid: the layer's own pixels at their own resolution, so a layer scaled down and
    /// painted keeps its detail when it's scaled back up.
    var clone: (image: CGImage, placed: CGRect, inGrid: Bool)? { didSet { clonePieces = [:] } }
    /// Makes part of `clone`'s image, given a rect of its pixels (top-left rows), in place of cropping it: Blur softens
    /// the layer a piece at a time as the brush first reaches it, rather than all of it before the first dab.
    var cloneRender: ((CGRect) -> CGImage?)? { didSet { clonePieces = [:] } }
    /// The part of `clone` each tile draws, cut once: drawing the whole sample into every tile the brush touched,
    /// a 25-megapixel image drawn dozens of times per mouse move, is what made big strokes crawl.
    private var clonePieces: [Int: (image: CGImage, placed: CGRect)] = [:]
    /// The same sample at 16 bits, for a 16-bit layer (`DeepLayer`): the stroke's commit paints it into the layer's
    /// 16-bit pixels through the same coverage, so Blur, Smudge and Liquify keep the layer's precision where they go.
    var deepClone: (image: CGImage, placed: CGRect, inGrid: Bool)?
    /// Makes part of `deepClone`'s image, as `cloneRender` does for `clone`'s.
    var deepCloneRender: ((CGRect) -> CGImage?)?
    /// A Blur stroke: `clone` holds the layer blurred, painted in place through the tip.
    var isBlur = false
    /// The clone sample replaces what's under the tip rather than drawing over it, so it can also clear pixels.
    var replacesWithClone = false
    private let light: LightBrush?
    var lightSample: ((CGContext, CGAffineTransform, CGImage?) -> Void)?
    /// The undo name, when the stroke's kind doesn't say it.
    var editName: String?
    /// The last drawing laid over the whole canvas (a gradient, a fill, a clear), in document coordinates, to draw again
    /// into a 16-bit layer's 16-bit pixels when the edit is committed (`BrushCommit`), rather than taking its 8-bit tiles.
    private var canvasPaint: (draw: (CGContext) throws -> Void, withinSource: Bool, region: CGRect)?
    private var allocatedBounds: CGRect?
    private var previous: CGPoint?
    private var samples: [CGPoint] = []
    /// The pen pressure at each of `samples`, 1 for a mouse.
    private var pressures: [CGFloat] = []
    private var previousPressure: CGFloat = 1
    /// The Pen: how far along the stroke each of `samples` is, in document pixels; how far it has come in all, and
    /// where its last sample was; and its width with a mouse, eased as the mouse speeds up and slows down.
    private var arcs: [CGFloat] = []
    private var penTravel: CGFloat = 0
    private var penLast: CGPoint?
    private var penEase: CGFloat = 1
    /// A piece of the Pen's line, with its width (a share of the size) and its place along the stroke at each end.
    private struct PenPiece { var a: CGPoint, b: CGPoint, width: (CGFloat, CGFloat), arc: (CGFloat, CGFloat) }
    /// The Pen with a mouse: the pieces laid but not yet settled. The last stretch stays provisional, to taper if the
    /// stroke ends there, and so does the start, until the stroke is long enough for its own taper to be known.
    private var penPending: [PenPiece] = []
    /// Coverage under the provisional tail; nil where the tile had no coverage yet.
    private var tailBackup: [Int: CGImage?] = [:]
    private var distanceToNext: CGFloat = 0
    private(set) var dirtyDocumentRect: CGRect?
    private struct Tile {
        let rect: CGRect
        let context: CGContext
        var image: CGImage?
        let base: CGImage?
        var tones: [UInt16] = []
    }
    private var tiles: [Int: Tile] = [:]
    private let gpu: MetalBrushCoverage?
    private var gpuTiles: [Int: MetalBrushCoverage.Tile] = [:]
    private var gpuTailKeys = Set<Int>()
    /// Per-tile grayscale coverage. Soft tips accumulate paint within the stroke;
    /// hard tips keep their antialiased silhouette. Each tile is recomposed as original
    /// + color × coverage × opacity, preserving the stroke-wide opacity cap.
    private var coverage: [Int: CGContext] = [:]
    /// Tile edge in layer pixels. Wider tiles were measured to be no faster for wide
    /// brushes and slower for narrow ones.
    static let tileSize = 256
    /// The part of each tile the stroke touched since the last publish, in tile-local pixels.
    private var dirtyTiles: [Int: CGRect] = [:]
    var patches: [BrushPatch] { tiles.values.compactMap { tile in tile.image.map { BrushPatch(rect: tile.rect, image: $0) } } }

    /// `growsMask`: a brush on a mask can paint anywhere on the canvas, as Photoshop's does, growing the mask past its
    /// layer. Other edits of a mask stay within it.
    init(layer: ImageLayer, mask: Bool, settings: BrushSettings, canvas: CGSize, useGPU: Bool = true, growsMask: Bool = false) throws {
        gpu = useGPU ? MetalBrushCoverage.shared : nil
        self.layer = layer
        originalLayer = layer
        isMask = mask
        self.settings = settings
        light = settings.kind == .light && !mask && !settings.erasing ? LightBrush(settings) : nil
        self.canvas = CGRect(origin: .zero, size: canvas)
        // A mask on its own placement is painted in its own pixel grid; otherwise the grid is the layer's.
        let placedMask = mask ? layer.mask.flatMap { mask in mask.placement.map { (mask.asset.image, $0) } } : nil
        let base = placedMask?.1 ?? layer.transform
        // A solid mask is a single pixel stretched over its place; painted, it gets one pixel per document pixel.
        let solidPlaced = placedMask.map { $0.0.width <= 2 && $0.0.height <= 2 } == true
        let originalWidth = solidPlaced ? max(1, Int(base.size.width.rounded()))
            : placedMask?.0.width ?? layer.asset?.image.width ?? Int(layer.size.width.rounded())
        let originalHeight = solidPlaced ? max(1, Int(base.size.height.rounded()))
            : placedMask?.0.height ?? layer.asset?.image.height ?? Int(layer.size.height.rounded())
        let originalMapping = BrushRaster.pixelToDocument(base, width: originalWidth, height: originalHeight)
        let originalBounds = CGRect(x: 0, y: 0, width: originalWidth, height: originalHeight)
        let extent = mask && !growsMask ? originalBounds : originalBounds.union(self.canvas.applying(originalMapping.inverted()).integral)
        // What a mask is past its pixels, and so what new mask area starts as: white reveals, black hides.
        maskBackground = mask ? layer.mask.map { LayerMask.background(of: $0.asset.thumbnail) } ?? 1 : 1
        width = Int(extent.width)
        height = Int(extent.height)
        sourceRect = originalBounds.offsetBy(dx: -extent.minX, dy: -extent.minY)
        pixelToDocument = originalMapping.translatedBy(x: extent.minX, y: extent.minY)
        var expanded = base
        expanded.size = CGSize(width: CGFloat(width) * base.size.width / CGFloat(originalWidth),
                               height: CGFloat(height) * base.size.height / CGFloat(originalHeight))
        let center = CGPoint(x: extent.midX, y: extent.midY).applying(originalMapping)
        expanded.origin = CGPoint(x: center.x - expanded.size.width / 2, y: center.y - expanded.size.height / 2)
        paintTransform = expanded
        guard (1...1_000_000_000).contains(width), (1...1_000_000_000).contains(height),
              (1...DocumentLimits.maxSide).contains(originalWidth), (1...DocumentLimits.maxSide).contains(originalHeight),
              settings.diameter.isFinite, (1...Self.maxDiameter).contains(settings.diameter),
              settings.hardness.isFinite, (0...1).contains(settings.hardness),
              settings.opacity.isFinite, (0.01...1).contains(settings.opacity) else { throw ProjectError.tooLarge }
        let space = mask ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let components: [CGFloat] = mask ? [settings.red, 1] : [settings.red, settings.green, settings.blue, 1]
        paintColor = CGColor(colorSpace: space, components: components)!
        falloff = Self.tipGradient(strength: 1)
        source = mask ? layer.mask?.asset.image : layer.asset?.image
        let scaleX = hypot(pixelToDocument.a, pixelToDocument.b)
        let scaleY = hypot(pixelToDocument.c, pixelToDocument.d)
        let square = abs(pixelToDocument.b) < 1e-9 && abs(pixelToDocument.c) < 1e-9
            && scaleX > 1e-9 && abs(scaleX - scaleY) < 1e-9
        let gridDiameter = settings.tipDiameter / scaleX
        gridTip = gpu == nil && settings.kind != .pencil && settings.antialiased && square && gridDiameter >= 1 && gridDiameter <= Self.gridTipLimit
            ? try Self.tip(diameter: gridDiameter, hardness: settings.hardness, falloff: falloff) : nil
        // Drawn through the tile transform, the stamp is rendered as finely as the layer's pixels: magnified onto
        // the finer grid of a scaled-down layer, it left blocky dabs that showed once the layer was scaled back up.
        let stampDiameter = settings.tipDiameter / min(1, scaleX, scaleY)
        stamp = gpu == nil && settings.kind != .pencil && settings.antialiased && gridTip == nil && stampDiameter <= Self.stampLimit
            ? try Self.tip(diameter: stampDiameter, hardness: settings.hardness, falloff: falloff) : nil
    }

    private static func tipGradient(strength: CGFloat) -> CGGradient? {
        let steps = 24
        let locations = (0...steps).map { CGFloat($0) / CGFloat(steps) }
        let levels: [CGFloat] = locations.flatMap { [strength * BrushRaster.falloff($0), CGFloat(1)] }
        return CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: levels, locations: locations, count: locations.count)
    }

    /// The tip as grayscale coverage: white at full strength, fading to black at the rim.
    private static func tip(diameter: CGFloat, hardness: CGFloat, falloff: CGGradient?) throws -> CGImage {
        let size = max(1, Int(diameter.rounded(.up)))
        let context = try BrushRaster.context(width: size, height: size, mask: true)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)
        context.setFillColor(gray: 1, alpha: 1)
        if hardness >= 1 {
            context.fillEllipse(in: bounds)
        } else if let falloff {
            let radius = CGFloat(size) / 2
            let center = CGPoint(x: radius, y: radius)
            context.drawRadialGradient(falloff, startCenter: center, startRadius: radius * hardness,
                                       endCenter: center, endRadius: radius, options: [.drawsBeforeStartLocation])
        }
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// Mouse samples arrive sparsely, so dabs follow a smooth curve through them rather
    /// than straight chords. A curve piece needs the sample after it, so the newest piece
    /// is first drawn as a provisional straight tail (the stroke never trails the cursor),
    /// then erased and replaced by the curve when the next sample arrives or on `flush()`.
    func append(_ point: CGPoint, pressure: CGFloat = 1) throws {
        guard point.x.isFinite, point.y.isFinite, abs(point.x) <= 10_000_000, abs(point.y) <= 10_000_000 else { return }
        guard samples.last != point, !isPencilWiggle(point) else { return }
        var pressure = pressure.isFinite ? min(1, max(0, pressure)) : 1
        if gpu != nil { try appendContinuous(point, pressure: pressure); return }
        // Without the GPU, dabs can't be taken back once they're down, so the Pen keeps its width to its ends: only the
        // GPU stroke tapers them (see `advancePen`).
        if settings.kind == .pen { pressure = penWidth(point, pressure: pressure) }
        var changed = removeTail()
        samples.append(point)
        pressures.append(pressure)
        if samples.count > 4 { samples.removeFirst(); pressures.removeFirst() }
        let count = samples.count
        if count == 1 {
            try walk(to: point, pressure: pressure, changed: &changed)
        } else if count >= 3 {
            try curve(from: samples[count - 3], to: samples[count - 2],
                      before: samples[max(0, count - 4)], after: samples[count - 1],
                      pressures: (pressures[count - 3], pressures[count - 2]), changed: &changed)
        }
        if count >= 2 { try drawTail(from: samples[count - 2], to: point, pressure: pressure, changed: &changed) }
        try publish(changed)
    }

    /// Replaces the provisional tail with the stroke's final curve piece. Safe to repeat.
    func flush() throws {
        if gpu != nil { try flushContinuous(); return }
        var changed = removeTail()
        let count = samples.count
        if count >= 2 {
            try curve(from: samples[count - 2], to: samples[count - 1],
                      before: samples[max(0, count - 3)], after: samples[count - 1],
                      pressures: (pressures[count - 2], pressures[count - 1]), changed: &changed)
            samples = [samples[count - 1]]
            pressures = [pressures[count - 1]]
        }
        try publish(changed)
    }

    private func appendContinuous(_ point: CGPoint, pressure: CGFloat) throws {
        let (settled, tail) = advanceContinuous(point, pressure: pressure)
        try renderContinuous(settled: settled, tail: tail)
    }

    /// Takes in a sample: the curve pieces it settles, and the provisional straight tail to it.
    private func advanceContinuous(_ point: CGPoint, pressure: CGFloat) -> (settled: [BrushSegment], tail: [BrushSegment]) {
        if settings.kind == .pen { return advancePen(point, width: penWidth(point, pressure: pressure)) }
        samples.append(point)
        pressures.append(pressure)
        if samples.count > 4 { samples.removeFirst(); pressures.removeFirst() }
        let n = samples.count
        var settled: [BrushSegment] = []
        if n == 1 {
            let dot = segment(point, point, pressure, pressure)
            // The Pencil's touch-down stays provisional: laid under a line that goes on from it, it would add to the
            // line's own graphite into a dark blot at the start, so it's laid only if the stroke is a click.
            if settings.kind == .pencil { pencilTouchDown = dot; return ([], [dot]) }
            settled = [dot]
        } else if n >= 3 {
            settled = continuousCurve(from: samples[n - 3], to: samples[n - 2],
                before: samples[max(0, n - 4)], after: point, pressures: (pressures[n - 3], pressures[n - 2]))
        }
        if n >= 2 { pencilTouchDown = nil }
        let tail = n >= 2 ? [segment(samples[n - 2], point, pressures[n - 2], pressure)] : []
        return (settled, tail)
    }

    /// Paints `inputs` as `append` would one at a time, but on the GPU in a few batches rather than a render and a
    /// publish for each point, so painting a stroke again from its start doesn't stall the one in progress. Batches
    /// stay small enough that no single render keeps the GPU busy for long.
    func replay(_ inputs: [(point: CGPoint, pressure: CGFloat)]) throws {
        guard gpu != nil else {
            for input in inputs { try append(input.point, pressure: input.pressure) }
            return
        }
        var pending: [BrushSegment] = [], tail: [BrushSegment] = []
        for input in inputs {
            let point = input.point
            guard point.x.isFinite, point.y.isFinite, abs(point.x) <= 10_000_000, abs(point.y) <= 10_000_000,
                  samples.last != point, !isPencilWiggle(point) else { continue }
            let pressure = input.pressure.isFinite ? min(1, max(0, input.pressure)) : 1
            let advanced = advanceContinuous(point, pressure: pressure)
            pending += advanced.settled
            tail = advanced.tail
            if pending.count >= 32 {
                try renderContinuous(settled: pending, tail: [])
                pending = []
            }
        }
        try renderContinuous(settled: pending, tail: tail)
    }

    /// Whether a dab at `point` (document pixels) reaches past the layer's own pixels.
    func reachesPastSource(at point: CGPoint) -> Bool {
        let scale = max(1e-9, min(hypot(pixelToDocument.a, pixelToDocument.b), hypot(pixelToDocument.c, pixelToDocument.d)))
        let radius = settings.tipDiameter / 2 / scale
        return !sourceRect.insetBy(dx: radius, dy: radius).contains(point.applying(pixelToDocument.inverted()))
    }

    private func flushContinuous() throws {
        if tapersPen { try flushPen(); return }
        if let dot = pencilTouchDown {
            pencilTouchDown = nil
            try renderContinuous(settled: [dot], tail: [])
            return
        }
        let n = samples.count
        guard n >= 2 else { return }
        let settled = continuousCurve(from: samples[n - 2], to: samples[n - 1],
            before: samples[max(0, n - 3)], after: samples[n - 1], pressures: (pressures[n - 2], pressures[n - 1]))
        try renderContinuous(settled: settled, tail: [])
        samples = [samples[n - 1]]
        pressures = [pressures[n - 1]]
    }

    private func segment(_ a: CGPoint, _ b: CGPoint, _ pressureA: CGFloat, _ pressureB: CGFloat) -> BrushSegment {
        let radius = settings.tipDiameter / 2
        let start = settings.dynamics(pressureA), end = settings.dynamics(pressureB)
        return BrushSegment(line: SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y)),
                            dynamics: SIMD4(Float(radius * start.scale), Float(radius * end.scale),
                                            Float(start.strength), Float(end.strength)))
    }

    /// Adaptive chord subdivision keeps the centerline within 0.2 document pixels
    /// of the spline. Straight movement requires just one segment even at 4K.
    private func continuousCurve(from start: CGPoint, to end: CGPoint, before: CGPoint, after: CGPoint,
                                 pressures: (CGFloat, CGFloat)) -> [BrushSegment] {
        func pressure(_ u: CGFloat) -> CGFloat { pressures.0 + (pressures.1 - pressures.0) * u }
        var result: [BrushSegment] = []
        curvePieces(from: start, to: end, before: before, after: after) { a, b, lo, hi in
            result.append(segment(a, b, pressure(lo), pressure(hi)))
        }
        return result
    }

    /// The chords of the curve from `start` to `end`, each with where it begins and ends along the piece, 0 to 1.
    private func curvePieces(from start: CGPoint, to end: CGPoint, before: CGPoint, after: CGPoint,
                             _ emit: (CGPoint, CGPoint, CGFloat, CGFloat) -> Void) {
        func knot(_ t: CGFloat, _ a: CGPoint, _ b: CGPoint) -> CGFloat { t + max(0.0001, sqrt(hypot(b.x - a.x, b.y - a.y))) }
        func mix(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat, _ t: CGFloat) -> CGPoint {
            let wa = (tb - t) / (tb - ta), wb = (t - ta) / (tb - ta)
            return CGPoint(x: a.x * wa + b.x * wb, y: a.y * wa + b.y * wb)
        }
        let t0: CGFloat = 0, t1 = knot(t0, before, start), t2 = knot(t1, start, end), t3 = knot(t2, end, after)
        func point(_ u: CGFloat) -> CGPoint {
            if u == 0 { return start }; if u == 1 { return end }
            let t = t1 + (t2 - t1) * u
            let a = mix(before, start, t0, t1, t), b = mix(start, end, t1, t2, t), c = mix(end, after, t2, t3, t)
            return mix(mix(a, b, t0, t2, t), mix(b, c, t1, t3, t), t1, t2, t)
        }
        func subdivide(_ a: CGPoint, _ b: CGPoint, _ lo: CGFloat, _ hi: CGFloat, _ depth: Int) {
            let dx = b.x - a.x, dy = b.y - a.y, lengthSquared = dx * dx + dy * dy
            func error(_ p: CGPoint) -> CGFloat {
                let t = lengthSquared > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared)) : 0
                return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
            }
            let mid = (lo + hi) / 2, m = point(mid)
            let deviation = max(error(m), error(point((lo + mid) / 2)), error(point((mid + hi) / 2)))
            if deviation <= 0.2 || depth >= 10 { emit(a, b, lo, hi); return }
            subdivide(a, m, lo, mid, depth + 1)
            subdivide(m, b, mid, hi, depth + 1)
        }
        subdivide(start, end, 0, 1, 0)
    }

    // MARK: The Pen

    /// A mouse gives the Pen no pressure, so it shapes the line itself: thinner the faster it moves, and tapered at
    /// both ends. A pen's own pressure does all that by hand.
    private var tapersPen: Bool { settings.kind == .pen && !settings.fromPen && gpu != nil }
    /// How long the tapers run, in document pixels: the end's, and the start's, which is shorter, as a pen touches
    /// down more firmly than it lifts away.
    private var penEndTaper: CGFloat { min(160, max(14, settings.diameter * 6)) }
    private var penStartTaper: CGFloat { penEndTaper * 0.4 }

    /// The Pen's width at a new sample, as a share of its size: a pen's pressure, or with a mouse, thinner as it moves
    /// faster, the way ink thins on a quick stroke, eased so the width never jumps. Also moves `penTravel` on.
    private func penWidth(_ point: CGPoint, pressure: CGFloat) -> CGFloat {
        let step = penLast.map { hypot(point.x - $0.x, point.y - $0.y) } ?? 0
        let first = penLast == nil
        penLast = point
        penTravel += step
        if settings.fromPen { return 0.12 + 0.88 * pow(pressure, 1.3) }
        func smoothstep(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
            let t = min(1, max(0, (x - a) / (b - a)))
            return t * t * (3 - 2 * t)
        }
        let target = 1 - 0.45 * smoothstep(0.6, 5, step / max(settings.diameter, 2))
        penEase += (target - penEase) * (first ? 1 : 0.3)
        return penEase
    }

    /// How much of its width the Pen has at `arc` along the stroke: narrowing into its start and, once the stroke's
    /// length is known (`total`), into its end. A short stroke has short tapers, and a click none.
    private func penTaper(at arc: CGFloat, total: CGFloat?) -> CGFloat {
        func smoothstep(_ x: CGFloat) -> CGFloat { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
        let start = min(penStartTaper, (total ?? penTravel) * 0.3)
        var scale: CGFloat = 1
        if start > 0 { scale *= 0.25 + 0.75 * smoothstep(arc / start) }
        if let total {
            let end = min(penEndTaper, total * 0.45)
            if end > 0 { scale *= 0.06 + 0.94 * pow(smoothstep((total - arc) / end), 0.8) }
        }
        return scale
    }

    private func penSegment(_ piece: PenPiece, total: CGFloat?) -> BrushSegment {
        var start = piece.width.0, end = piece.width.1
        if tapersPen { start *= penTaper(at: piece.arc.0, total: total); end *= penTaper(at: piece.arc.1, total: total) }
        let radius = settings.tipDiameter / 2
        return BrushSegment(line: SIMD4(Float(piece.a.x), Float(piece.a.y), Float(piece.b.x), Float(piece.b.y)),
                            dynamics: SIMD4(Float(radius * settings.dynamics(start).scale),
                                            Float(radius * settings.dynamics(end).scale), 1, 1))
    }

    /// The pieces of the Pen's curve from `samples[from]` to `samples[to]`, with their widths and places along the stroke.
    private func penCurve(from: Int, to: Int, before: Int, after: Int) -> [PenPiece] {
        var result: [PenPiece] = []
        let widths = (pressures[from], pressures[to]), places = (arcs[from], arcs[to])
        curvePieces(from: samples[from], to: samples[to], before: samples[before], after: samples[after]) { a, b, lo, hi in
            func mix(_ pair: (CGFloat, CGFloat), _ u: CGFloat) -> CGFloat { pair.0 + (pair.1 - pair.0) * u }
            result.append(PenPiece(a: a, b: b, width: (mix(widths, lo), mix(widths, hi)), arc: (mix(places, lo), mix(places, hi))))
        }
        return result
    }

    /// The Pen's `advanceContinuous`. With a pen, its pressure shapes the line and every piece settles as it's laid. With a
    /// mouse, the last stretch, and the start of a short stroke, stay provisional, drawn each time as the tail is,
    /// tapering to the pointer, until they're far enough behind to keep their width.
    private func advancePen(_ point: CGPoint, width: CGFloat) -> (settled: [BrushSegment], tail: [BrushSegment]) {
        samples.append(point)
        pressures.append(width)
        arcs.append(penTravel)
        if samples.count > 4 { samples.removeFirst(); pressures.removeFirst(); arcs.removeFirst() }
        let n = samples.count
        var fresh: [PenPiece] = []
        if n == 1 { fresh = [PenPiece(a: point, b: point, width: (width, width), arc: (penTravel, penTravel))] }
        else if n >= 3 { fresh = penCurve(from: n - 3, to: n - 2, before: max(0, n - 4), after: n - 1) }
        let newest = n >= 2 ? [PenPiece(a: samples[n - 2], b: point, width: (pressures[n - 2], width), arc: (arcs[n - 2], penTravel))] : []
        guard tapersPen else { return (fresh.map { penSegment($0, total: nil) }, newest.map { penSegment($0, total: nil) }) }
        penPending += fresh
        var settled: [BrushSegment] = []
        if penTravel >= penStartTaper + penEndTaper {
            while let piece = penPending.first, piece.arc.1 < penTravel - penEndTaper {
                settled.append(penSegment(piece, total: nil))
                penPending.removeFirst()
            }
        }
        // The provisional end is drawn tapering to the pointer, as the stroke would end if let go here, so letting go
        // changes nothing: the taper never snaps on at the end.
        return (settled, (penPending + newest).map { penSegment($0, total: penTravel) })
    }

    /// The end of a Pen stroke with a mouse: the last piece of its curve, and everything still provisional, settled with
    /// the stroke's tapers now that its length is known.
    private func flushPen() throws {
        let n = samples.count
        if n >= 2 { penPending += penCurve(from: n - 2, to: n - 1, before: max(0, n - 3), after: n - 1) }
        let settled = penPending.map { penSegment($0, total: penTravel) }
        penPending = []
        try renderContinuous(settled: settled, tail: [])
        if let last = samples.last { samples = [last]; pressures = [pressures[n - 1]]; arcs = [arcs[n - 1]] }
    }

    private func continuousKeys(_ segments: [BrushSegment]) -> Set<Int> {
        var keys = Set<Int>()
        let reach = settings.tipDiameter / 2 + 2
        let inverse = pixelToDocument.inverted()
        let columns = (width + Self.tileSize - 1) / Self.tileSize
        for s in segments.map(\.line) {
            let box = CGRect(x: CGFloat(min(s.x, s.z)), y: CGFloat(min(s.y, s.w)),
                width: CGFloat(abs(s.z - s.x)), height: CGFloat(abs(s.w - s.y)))
                .insetBy(dx: -reach, dy: -reach).intersection(canvas)
            guard !box.isNull, !box.isEmpty else { continue }
            let affected = box.applying(inverse).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !affected.isNull, !affected.isEmpty else { continue }
            for y in Int(affected.minY) / Self.tileSize...Int(ceil(affected.maxY) - 1) / Self.tileSize {
                for x in Int(affected.minX) / Self.tileSize...Int(ceil(affected.maxX) - 1) / Self.tileSize {
                    keys.insert(y * columns + x)
                }
            }
        }
        return keys
    }

    private func renderContinuous(settled: [BrushSegment], tail: [BrushSegment]) throws {
        guard let gpu else { return }
        let tailKeys = continuousKeys(tail)
        let changed = continuousKeys(settled).union(tailKeys).union(gpuTailKeys)
        let columns = (width + Self.tileSize - 1) / Self.tileSize
        var work: [(MetalBrushCoverage.Tile, CGRect, CGContext)] = []
        for key in changed {
            try allocateTile(key, x: key % columns, y: key / columns)
            guard let tile = tiles[key] else { continue }
            if coverage[key] == nil {
                coverage[key] = try BrushRaster.context(width: Int(tile.rect.width), height: Int(tile.rect.height), mask: true)
                gpuTiles[key] = try gpu.tile(width: Int(tile.rect.width), height: Int(tile.rect.height),
                                             capped: settings.pressureOpacity && settings.hardness < 1 && light == nil)
            }
            work.append((gpuTiles[key]!, tile.rect, coverage[key]!))
        }
        try gpu.render(work, settled: settled, tail: tail, mapping: pixelToDocument, settings: settings, canvas: canvas.size)
        gpuTailKeys = tailKeys
        try publish(changed)
    }

    /// Draws a straight tail to the cursor, first saving the coverage it can touch and the
    /// dab spacing state, so `removeTail()` can put both back exactly.
    private func drawTail(from start: CGPoint, to end: CGPoint, pressure: CGFloat, changed: inout Set<Int>) throws {
        let reach = settings.tipDiameter / 2 + 2
        let box = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            .insetBy(dx: -reach, dy: -reach).intersection(canvas)
        if !box.isNull, !box.isEmpty {
            let affected = box.applying(pixelToDocument.inverted()).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            if !affected.isNull, !affected.isEmpty {
                let columns = (width + Self.tileSize - 1) / Self.tileSize
                for y in Int(affected.minY) / Self.tileSize...Int(ceil(affected.maxY) - 1) / Self.tileSize {
                    for x in Int(affected.minX) / Self.tileSize...Int(ceil(affected.maxX) - 1) / Self.tileSize {
                        let key = y * columns + x
                        tailBackup[key] = .some(coverage[key]?.makeImage())
                    }
                }
            }
        }
        let saved = (previous, distanceToNext, previousPressure)
        try walk(to: end, pressure: pressure, changed: &changed)
        (previous, distanceToNext, previousPressure) = saved
    }

    private func removeTail() -> Set<Int> {
        var restored = Set<Int>()
        for (key, image) in tailBackup {
            guard let context = coverage[key], let tile = tiles[key] else { continue }
            let local = CGRect(origin: .zero, size: tile.rect.size)
            if let image { BrushRaster.draw(image, in: local, mask: true, context: context) }
            else { context.setFillColor(gray: 0, alpha: 1); context.fill(local) }
            dirtyTiles[key] = local
            restored.insert(key)
        }
        tailBackup = [:]
        return restored
    }

    /// Centripetal Catmull–Rom between `start` and `end`: it passes through every sample
    /// without the loops or overshoot uniform splines make at uneven mouse speeds.
    private func curve(from start: CGPoint, to end: CGPoint, before: CGPoint, after: CGPoint,
                       pressures: (CGFloat, CGFloat), changed: inout Set<Int>) throws {
        func knot(_ t: CGFloat, _ a: CGPoint, _ b: CGPoint) -> CGFloat { t + max(0.0001, sqrt(hypot(b.x - a.x, b.y - a.y))) }
        func mix(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat, _ t: CGFloat) -> CGPoint {
            let wa = (tb - t) / (tb - ta), wb = (t - ta) / (tb - ta)
            return CGPoint(x: a.x * wa + b.x * wb, y: a.y * wa + b.y * wb)
        }
        let t0: CGFloat = 0, t1 = knot(t0, before, start), t2 = knot(t1, start, end), t3 = knot(t2, end, after)
        let pieces = max(1, Int(ceil(hypot(end.x - start.x, end.y - start.y) / 2)))
        for index in 1...pieces {
            let t = t1 + (t2 - t1) * CGFloat(index) / CGFloat(pieces)
            let a1 = mix(before, start, t0, t1, t), a2 = mix(start, end, t1, t2, t), a3 = mix(end, after, t2, t3, t)
            let b1 = mix(a1, a2, t0, t2, t), b2 = mix(a2, a3, t1, t3, t)
            let pressure = pressures.0 + (pressures.1 - pressures.0) * CGFloat(index) / CGFloat(pieces)
            try walk(to: index == pieces ? end : mix(b1, b2, t1, t2, t), pressure: pressure, changed: &changed)
        }
    }

    /// Lays evenly spaced dabs along a straight run from the previous dab position.
    private func walk(to point: CGPoint, pressure: CGFloat = 1, changed: inout Set<Int>) throws {
        let spacing = settings.dabSpacing
        if let previous {
            let dx = point.x - previous.x, dy = point.y - previous.y
            let length = hypot(dx, dy)
            if length > 0 {
                var distance = distanceToNext
                while distance <= length {
                    let along = distance / length
                    try dab(CGPoint(x: previous.x + dx * along, y: previous.y + dy * along),
                            pressure: previousPressure + (pressure - previousPressure) * along, changed: &changed)
                    distance += spacing
                }
                distanceToNext = distance - length
            }
        } else {
            try dab(point, pressure: pressure, changed: &changed)
            distanceToNext = spacing
        }
        previous = point
        previousPressure = pressure
    }

    private func publish(_ changed: Set<Int>) throws {
        dirtyDocumentRect = nil
        for key in changed {
            if let tile = tiles[key], let coverage = coverage[key] {
                let local = CGRect(origin: .zero, size: tile.rect.size)
                // Rebuild only the touched part of the tile; the rest is already correct.
                let dirty = (dirtyTiles[key] ?? local).integral.intersection(local)
                dirtyTiles[key] = nil
                guard !dirty.isNull, !dirty.isEmpty else { continue }
                tile.context.saveGState()
                tile.context.clip(to: dirty)
                tile.context.clear(dirty)
                if let base = tile.base { BrushRaster.draw(base, in: local, mask: isMask, context: tile.context) }
                if let selectionClip {
                    tile.context.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
                    tile.context.concatenate(pixelToDocument.inverted())
                    selectionClip.apply(to: tile.context)
                    tile.context.concatenate(pixelToDocument)
                    tile.context.translateBy(x: tile.rect.minX, y: tile.rect.minY)
                }
                if let light {
                    try light.draw(coverage, sample: tile.tones, in: tile.context)
                } else {
                    guard let mask = settings.kind == .pencil ? try grained(coverage, key: key, tile: tile.rect) : coverage.makeImage()
                    else { throw ExportError.render }
                    if let clone, !isMask || isBlur {
                        // Clone Stamp: the sample, shifted by the source offset, painted through the coverage.
                        // Where the sample doesn't reach, there's nothing to paint.
                        if let piece = clonePiece(key, tile: tile.rect, clone: clone) {
                            drawClone(piece, inGrid: clone.inGrid, coverage: mask, tile: tile.rect, in: tile.context)
                        }
                    } else if settings.healing, !isMask {
                        // While painting, the area to heal shows as a dark wash, as in Photoshop;
                        // `heal()` rebuilds it from its surroundings when the stroke ends.
                        BrushRaster.fill(Self.healingWash, coverage: mask, in: local, alpha: 0.45, context: tile.context)
                    } else if settings.erasing, !isMask {
                        // Erasing takes the coverage out of the layer's alpha, leaving the pixels under it transparent.
                        tile.context.saveGState()
                        tile.context.setBlendMode(.destinationOut)
                        BrushRaster.fill(Self.eraseColor, coverage: mask, in: local, alpha: settings.opacity, context: tile.context)
                        tile.context.restoreGState()
                    } else {
                        BrushRaster.fill(paintColor, coverage: mask, in: local, alpha: settings.opacity, context: tile.context)
                    }
                }
                tile.context.restoreGState()
            }
            guard let image = tiles[key]?.context.makeImage() else { throw ExportError.render }
            tiles[key]?.image = image
            if let rect = tiles[key]?.rect.applying(pixelToDocument).intersection(canvas) {
                dirtyDocumentRect = dirtyDocumentRect.map { $0.union(rect) } ?? rect
            }
        }
    }

    /// Paints a piece of a clone sample through a tile's coverage, into `context` set up in that tile's own pixels.
    private func drawClone(_ piece: (image: CGImage, placed: CGRect), inGrid: Bool, coverage mask: CGImage, tile: CGRect,
                           in context: CGContext) {
        let local = CGRect(origin: .zero, size: tile.size)
        context.saveGState()
        // Image masks draw bottom-up; flip so the coverage lines up with the tile.
        context.translateBy(x: 0, y: local.height)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: local, mask: mask)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: 0, y: -local.height)
        context.setAlpha(settings.opacity)
        if replacesWithClone { context.setBlendMode(.copy) }
        context.interpolationQuality = .medium
        // Into the space the sample lives in: the stroke's grid, or document coordinates.
        context.translateBy(x: -tile.minX, y: -tile.minY)
        if !inGrid { context.concatenate(pixelToDocument.inverted()) }
        let placed = piece.placed
        context.translateBy(x: placed.minX, y: placed.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(piece.image, in: CGRect(origin: .zero, size: placed.size))
        context.restoreGState()
    }

    /// The part of the clone sample under a tile, with a couple of pixels' margin so it's resampled at its edges just as
    /// the whole sample was, and where that part sits. Nil when the sample doesn't reach the tile.
    private func clonePiece(_ key: Int, tile: CGRect, clone: (image: CGImage, placed: CGRect, inGrid: Bool)) -> (image: CGImage, placed: CGRect)? {
        if let piece = clonePieces[key] { return piece }
        let piece = Self.piece(of: clone, render: cloneRender, tile: tile, pixelToDocument: pixelToDocument)
        clonePieces[key] = piece
        return piece
    }

    static func piece(of clone: (image: CGImage, placed: CGRect, inGrid: Bool), render cloneRender: ((CGRect) -> CGImage?)?,
                              tile: CGRect, pixelToDocument: CGAffineTransform) -> (image: CGImage, placed: CGRect)? {
        let placed = clone.placed
        guard placed.width > 0, placed.height > 0 else { return nil }
        let area = clone.inGrid ? tile : tile.applying(pixelToDocument)
        let scaleX = CGFloat(clone.image.width) / placed.width, scaleY = CGFloat(clone.image.height) / placed.height
        let pixels = CGRect(x: (area.minX - placed.minX) * scaleX, y: (area.minY - placed.minY) * scaleY,
                            width: area.width * scaleX, height: area.height * scaleY)
            .insetBy(dx: -2, dy: -2).integral
            .intersection(CGRect(x: 0, y: 0, width: clone.image.width, height: clone.image.height))
        guard !pixels.isNull, !pixels.isEmpty,
              let image = cloneRender.map({ $0(pixels) }) ?? clone.image.cropping(to: pixels) else { return nil }
        return (image, CGRect(x: placed.minX + pixels.minX / scaleX, y: placed.minY + pixels.minY / scaleY,
                              width: pixels.width / scaleX, height: pixels.height / scaleY))
    }

    // MARK: The Pencil

    /// Where the Pencil touched down, until the stroke moves on from it (see `advanceContinuous`).
    private var pencilTouchDown: BrushSegment?

    /// A move too small for the Pencil to follow: graphite goes down for every bit of travel, so the little wiggles of
    /// a hand pressing down or about to let go, back and forth in one place, would lay pass after pass there, a dark
    /// blot at the stroke's ends. A fraction of the tip, and never less than a pixel.
    private func isPencilWiggle(_ point: CGPoint) -> Bool {
        guard settings.kind == .pencil, let last = samples.last else { return false }
        return hypot(point.x - last.x, point.y - last.y) < max(1, settings.diameter * 0.06)
    }

    /// How much graphite one pass of the Pencil lays at a mouse's press, as optical density: about half its darkest.
    /// The GPU's (`MetalBrushCoverage`) is the same.
    static let pencilDeposit: CGFloat = 1.25
    /// The paper's grain under each tile, made once, as the Pencil first reaches it.
    private var tooth: [Int: [UInt8]] = [:]

    /// The graphite a tile holds, shown through the paper's grain: light strokes catch only its peaks, and going over
    /// them again fills it in.
    private func grained(_ coverage: CGContext, key: Int, tile: CGRect) throws -> CGImage? {
        let width = Int(tile.width), height = Int(tile.height)
        if tooth[key] == nil {
            var grain = [UInt8](repeating: 0, count: width * height)
            pencil_tooth(&grain, Int32(width), Int32(height), Int32(tile.minX), Int32(tile.minY))
            tooth[key] = grain
        }
        let shown = try BrushRaster.context(width: width, height: height, mask: true)
        guard let source = coverage.data, let target = shown.data, let grain = tooth[key] else { throw ExportError.render }
        pencil_through_tooth(source.assumingMemoryBound(to: UInt8.self), coverage.bytesPerRow, grain,
                             target.assumingMemoryBound(to: UInt8.self), shown.bytesPerRow, Int32(width), Int32(height))
        return shown.makeImage()
    }

    private static let eraseColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    private static let healingWash = CGColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1)

    private func dab(_ point: CGPoint, pressure: CGFloat = 1, changed: inout Set<Int>) throws {
        let dynamics = settings.dynamics(pressure)
        guard dynamics.strength > 0 else { return }
        // A dab smaller or fainter than the full tip is drawn rather than blitted from the full-size one.
        let full = dynamics.scale == 1 && dynamics.strength == 1
        let radius = settings.tipDiameter / 2 * dynamics.scale
        let circle = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        let clipped = circle.intersection(canvas)
        guard !clipped.isNull, !clipped.isEmpty else { return }
        let inverse = pixelToDocument.inverted()
        let pixelCanvas = canvas.applying(inverse)
        // Snapped to whole pixels so the tip lands 1:1 with nothing to resample. The tip is
        // radially symmetric, so the layer's flip is harmless, and half a pixel of placement
        // sits far below what a dab's soft rim resolves.
        let blit: CGRect? = (full ? gridTip : nil).map { tip in
            let center = point.applying(inverse)
            return CGRect(x: (center.x - CGFloat(tip.width) / 2).rounded(),
                          y: (center.y - CGFloat(tip.height) / 2).rounded(),
                          width: CGFloat(tip.width), height: CGFloat(tip.height))
        }
        let affected = (blit ?? clipped.applying(inverse)).intersection(pixelCanvas)
            .integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !affected.isNull, !affected.isEmpty else { return }
        // With .lighten, pressure must scale the gray itself. Repeated translucent white dabs would build to white.
        let pressedTip = light != nil && dynamics.strength < 1 && settings.hardness < 1
            ? Self.tipGradient(strength: dynamics.strength) : nil
        let columns = (width + Self.tileSize - 1) / Self.tileSize
        for y in Int(affected.minY) / Self.tileSize...Int(ceil(affected.maxY) - 1) / Self.tileSize {
            for x in Int(affected.minX) / Self.tileSize...Int(ceil(affected.maxX) - 1) / Self.tileSize {
                let key = y * columns + x
                try allocateTile(key, x: x, y: y)
                guard let tile = tiles[key] else { continue }
                let touched = affected.intersection(tile.rect).offsetBy(dx: -tile.rect.minX, dy: -tile.rect.minY)
                if !touched.isNull, !touched.isEmpty {
                    dirtyTiles[key] = dirtyTiles[key].map { $0.union(touched) } ?? touched
                }
                if coverage[key] == nil {
                    let layer = try BrushRaster.context(width: Int(tile.rect.width), height: Int(tile.rect.height), mask: true)
                    layer.clear(CGRect(origin: .zero, size: tile.rect.size))
                    coverage[key] = layer
                }
                guard let context = coverage[key] else { continue }
                context.saveGState()
                if full, let gridTip, let blit {
                    context.clip(to: pixelCanvas.offsetBy(dx: -tile.rect.minX, dy: -tile.rect.minY))
                    context.setBlendMode(settings.hardness >= 1 || light != nil ? .lighten : .screen)
                    context.interpolationQuality = .none
                    context.draw(gridTip, in: blit.offsetBy(dx: -tile.rect.minX, dy: -tile.rect.minY))
                    context.restoreGState()
                    changed.insert(key)
                    continue
                }
                context.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
                context.concatenate(inverse)
                context.clip(to: canvas)
                context.setShouldAntialias(settings.antialiased)
                context.setBlendMode(light != nil || (settings.hardness >= 1 && settings.kind != .pencil) ? .lighten : .screen)
                if settings.kind == .pencil {
                    // Graphite builds up: each dab lays a little, so one pass lays as much as the GPU's does.
                    let alpha = 1 - exp(-Self.pencilDeposit * dynamics.strength * settings.dabSpacing / max(1, 2 * radius))
                    context.setFillColor(gray: 1, alpha: alpha)
                    context.fillEllipse(in: circle)
                } else if settings.hardness >= 1, dynamics.strength < 1 {
                    // Lighten with a gray as strong as the press: the stroke builds to the firmest press, never past it.
                    context.setFillColor(gray: dynamics.strength, alpha: 1)
                    context.fillEllipse(in: circle)
                } else if let stamp, pressedTip == nil {
                    context.setAlpha(dynamics.strength)
                    // Stamp the pre-rendered tip: drawing the falloff procedurally for every
                    // dab (a 60 px brush lays ~14 per mouse move) is what made strokes stutter.
                    context.interpolationQuality = .low
                    context.draw(stamp, in: circle)
                } else if settings.hardness >= 1 {
                    context.setFillColor(gray: 1, alpha: 1)
                    context.fillEllipse(in: circle)
                } else if let gradient = pressedTip ?? falloff {
                    if pressedTip == nil { context.setAlpha(dynamics.strength) }
                    context.drawRadialGradient(gradient, startCenter: point, startRadius: radius * settings.hardness,
                        endCenter: point, endRadius: radius, options: [.drawsBeforeStartLocation])
                }
                context.restoreGState()
                changed.insert(key)
            }
        }
    }

    private func allocateTile(_ key: Int, x: Int, y: Int) throws {
        guard tiles[key] == nil else { return }
        let size = Self.tileSize
        let rect = CGRect(x: x * size, y: y * size, width: min(size, width - x * size), height: min(size, height - y * size))
        let nextBounds = allocatedBounds.map { $0.union(rect) } ?? (source == nil ? rect : sourceRect.union(rect))
        if let growthLimit, nextBounds.width * nextBounds.height > CGFloat(growthLimit) { throw OutgrewItsResolution() }
        guard nextBounds.width <= DocumentLimits.maxSideExtent, nextBounds.height <= DocumentLimits.maxSideExtent,
              nextBounds.width * nextBounds.height <= CGFloat(pixelLimit) else { throw ProjectError.tooLarge }
        allocatedBounds = nextBounds
        let context = try BrushRaster.context(width: Int(rect.width), height: Int(rect.height), mask: isMask)
        if isMask {
            // A tile past the mask's pixels starts as the mask's background.
            context.setFillColor(gray: maskBackground, alpha: 1)
            context.fill(CGRect(origin: .zero, size: rect.size))
        }
        if let raster = (isMask ? layer.mask?.asset.raster : layer.asset?.raster) {
            raster.draw(in: sourceRect.offsetBy(dx: -rect.minX, dy: -rect.minY), context: context)
        } else if let source {
            // Draw just this tile's share of the source. Handing Core Graphics the whole
            // image (up to 30k px) for every new tile is what made long strokes stutter;
            // cropping first is free and leaves a 256 px blit. Uniform 1×1 masks are
            // stretched over the layer, so they are drawn whole.
            let initialRect = sourceRect.offsetBy(dx: -rect.minX, dy: -rect.minY)
            let overlap = rect.intersection(sourceRect)
            if source.width > 2, source.height > 2, !overlap.isNull, !overlap.isEmpty {
                let scaleX = CGFloat(source.width) / sourceRect.width
                let scaleY = CGFloat(source.height) / sourceRect.height
                let crop = CGRect(x: (overlap.minX - sourceRect.minX) * scaleX,
                                  y: (overlap.minY - sourceRect.minY) * scaleY,
                                  width: overlap.width * scaleX, height: overlap.height * scaleY).integral
                if let cropped = source.cropping(to: crop) {
                    BrushRaster.draw(cropped, in: overlap.offsetBy(dx: -rect.minX, dy: -rect.minY),
                                     mask: isMask, context: context)
                } else {
                    BrushRaster.draw(source, in: initialRect, mask: isMask, context: context)
                }
            } else {
                BrushRaster.draw(source, in: initialRect, mask: isMask, context: context)
            }
        }
        var tile = Tile(rect: rect, context: context, base: context.makeImage())
        if light != nil {
            // Capture each tile once, before it has any paint from this stroke.
            if let lightSample {
                let reference = try BrushRaster.context(width: context.width, height: context.height, mask: false)
                let documentToTile = pixelToDocument.translatedBy(x: rect.minX, y: rect.minY).inverted()
                lightSample(reference, documentToTile, tile.base)
                tile.tones = try LightBrush.sample(reference)
            } else {
                tile.tones = try LightBrush.sample(context)
            }
        }
        tiles[key] = tile
    }

    /// Replaces this edit with a gradient over the whole canvas (or the selection),
    /// composited onto the original pixels. Redrawing restarts from each tile's original
    /// content, so moving the line never accumulates earlier previews.
    func fillGradient(_ shape: GradientShape, from start: CGPoint, to end: CGPoint, colors: [CGColor], opacity: CGFloat) throws {
        let space = isMask ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) else { throw ExportError.render }
        try paintCanvas { context in
            context.setAlpha(min(1, max(0, opacity)))
            switch shape {
            case .linear:
                context.drawLinearGradient(gradient, start: start, end: end,
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            case .radial:
                context.drawRadialGradient(gradient, startCenter: start, startRadius: 0, endCenter: start,
                                           endRadius: hypot(end.x - start.x, end.y - start.y),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
    }

    /// Fills the selection (or the whole canvas) with a solid color.
    func fill(_ color: CGColor) throws {
        try paintCanvas { context in
            context.setFillColor(color)
            context.fill(self.canvas)
        }
    }

    /// Erases image pixels to transparency inside the selection, only where pixels exist.
    func clearPixels() throws {
        try paintCanvas(withinSource: true) { context in
            context.setBlendMode(.destinationOut)
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(self.canvas)
        }
    }

    /// Puts `image`'s pixels (the canvas's size, top row first, in document coordinates) in place of the layer's over
    /// `region`, transparent ones included, within the selection: what a Smudge or Liquify stroke did, all at once.
    func replace(with image: CGImage, in region: CGRect) throws {
        let size = CGSize(width: image.width, height: image.height)
        try paintCanvas(region: region) { context in
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: size))
        }
    }

    /// Runs `draw` in document coordinates over every tile the canvas and selection
    /// cover (only the layer's existing pixels with `withinSource`, and only `region` when given), clipped to them,
    /// starting from each tile's original content.
    private func paintCanvas(withinSource: Bool = false, region: CGRect? = nil, _ draw: @escaping (CGContext) throws -> Void) throws {
        let limit = region.map { $0.intersection(canvas) } ?? canvas
        guard !limit.isNull else { return }
        canvasPaint = (draw, withinSource, limit)
        var area = limit
        if let selectionClip { area = area.intersection(selectionClip.rect) }
        guard !area.isNull, !area.isEmpty else { return }
        let inverse = pixelToDocument.inverted()
        var affected = area.applying(inverse).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        if withinSource { affected = affected.intersection(sourceRect) }
        guard !affected.isNull, !affected.isEmpty else { return }
        let columns = (width + Self.tileSize - 1) / Self.tileSize
        for y in Int(affected.minY) / Self.tileSize...Int(ceil(affected.maxY) - 1) / Self.tileSize {
            for x in Int(affected.minX) / Self.tileSize...Int(ceil(affected.maxX) - 1) / Self.tileSize {
                let key = y * columns + x
                try allocateTile(key, x: x, y: y)
                guard let tile = tiles[key] else { continue }
                let context = tile.context
                let local = CGRect(origin: .zero, size: tile.rect.size)
                context.clear(local)
                if source != nil, let base = tile.base { BrushRaster.draw(base, in: local, mask: isMask, context: context) }
                context.saveGState()
                context.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
                context.concatenate(inverse)
                context.clip(to: limit)
                selectionClip?.apply(to: context)
                try draw(context)
                context.restoreGState()
                guard let image = context.makeImage() else { throw ExportError.render }
                tiles[key]?.image = image
            }
        }
        dirtyDocumentRect = limit
    }

    // MARK: Moving selected pixels

    /// Selected image pixels cut out of the layer, in layer pixel coordinates.
    private(set) var lifted: (image: CGImage, rect: CGRect)?
    /// The layer's own pixels (at `sourceRect`) with the selection cut out, made once as the pixels are lifted: the GPU
    /// canvas draws a move as this with the lifted pixels over it, rather than rebuilding tiles as the pointer moves.
    private(set) var holed: CGImage?
    /// The layer's own pixels, for a duplicating move, which leaves them all in place.
    var original: CGImage? { source }
    private var moveTiles = Set<Int>()

    /// Cuts the selected pixels out of the original image. False when nothing is lifted.
    func liftSelection() throws -> Bool {
        guard !isMask, let source, let selectionClip, selectionClip.coverage != nil else { return false }
        let inverse = pixelToDocument.inverted()
        let region = selectionClip.rect.applying(inverse).integral.intersection(sourceRect)
        guard !region.isNull, region.width >= 1, region.height >= 1 else { return false }
        let context = try BrushRaster.context(width: Int(region.width), height: Int(region.height), mask: false)
        context.translateBy(x: -region.minX, y: -region.minY)
        context.concatenate(inverse)
        selectionClip.apply(to: context)
        context.concatenate(pixelToDocument)
        context.translateBy(x: region.minX, y: region.minY)
        BrushRaster.draw(source, in: sourceRect.offsetBy(dx: -region.minX, dy: -region.minY), mask: false, context: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        lifted = (image, region)
        let rest = try BrushRaster.context(width: Int(sourceRect.width), height: Int(sourceRect.height), mask: false)
        BrushRaster.draw(source, in: CGRect(origin: .zero, size: sourceRect.size), mask: false, context: rest)
        rest.translateBy(x: -sourceRect.minX, y: -sourceRect.minY)
        rest.concatenate(inverse)
        selectionClip.apply(to: rest)
        rest.setBlendMode(.destinationOut)
        rest.setFillColor(gray: 0, alpha: 1)
        rest.fill(selectionClip.rect)
        holed = rest.makeImage()
        return true
    }

    /// Where the lifted pixels land, in layer pixel coordinates, moved `offset` document pixels.
    func liftedTarget(offset: CGSize) -> CGRect? {
        guard let lifted else { return nil }
        let inverse = pixelToDocument.inverted()
        let zero = CGPoint.zero.applying(inverse)
        let moved = CGPoint(x: offset.width, y: offset.height).applying(inverse)
        return lifted.rect.offsetBy(dx: moved.x - zero.x, dy: moved.y - zero.y)
    }

    /// Rebuilds the affected tiles from the original: the selection becomes a transparent
    /// hole and the lifted pixels are placed `offset` document pixels away.
    func moveLifted(by offset: CGSize, duplicate: Bool = false) throws {
        guard let lifted, let selectionClip, let target = liftedTarget(offset: offset) else { return }
        let inverse = pixelToDocument.inverted()
        let whole = target.minX == target.minX.rounded() && target.minY == target.minY.rounded()
        let needed = lifted.rect.union(target).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        var keys = moveTiles
        if !needed.isNull, !needed.isEmpty {
            let columns = (width + Self.tileSize - 1) / Self.tileSize
            for y in Int(needed.minY) / Self.tileSize...Int(ceil(needed.maxY) - 1) / Self.tileSize {
                for x in Int(needed.minX) / Self.tileSize...Int(ceil(needed.maxX) - 1) / Self.tileSize {
                    let key = y * columns + x
                    try allocateTile(key, x: x, y: y)
                    keys.insert(key)
                }
            }
        }
        for key in keys {
            guard let tile = tiles[key] else { continue }
            let context = tile.context
            let local = CGRect(origin: .zero, size: tile.rect.size)
            context.clear(local)
            if let base = tile.base { BrushRaster.draw(base, in: local, mask: false, context: context) }
            context.saveGState()
            context.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
            context.concatenate(inverse)
            selectionClip.apply(to: context)
            context.setBlendMode(.destinationOut)
            context.setFillColor(gray: 0, alpha: 1)
            if !duplicate { context.fill(selectionClip.rect) }
            context.restoreGState()
            context.saveGState()
            context.interpolationQuality = whole ? .none : .high
            context.translateBy(x: target.minX - tile.rect.minX, y: target.maxY - tile.rect.minY)
            context.scaleBy(x: 1, y: -1)
            context.draw(lifted.image, in: CGRect(origin: .zero, size: target.size))
            context.restoreGState()
            guard let image = context.makeImage() else { throw ExportError.render }
            tiles[key]?.image = image
        }
        moveTiles = keys
        dirtyDocumentRect = canvas
    }

    /// A mask's background (see LayerMask.background): what its area past the old pixels starts as.
    let maskBackground: CGFloat
    var committedBounds: CGRect { (allocatedBounds ?? sourceRect).integral }
    var committedTransform: LayerTransform { transform(for: committedBounds) }
    /// Where `rect` of the stroke's grid sits to be copied from `offset` document pixels away: the offset carried
    /// into the grid, turned, scaled and flipped as the layer is.
    func gridRect(_ rect: CGRect, copyingFrom offset: CGSize) -> CGRect {
        let shift = offset.applying(pixelToDocument.inverted())
        return rect.offsetBy(dx: -shift.width, dy: -shift.height)
    }
    func transform(for bounds: CGRect) -> LayerTransform {
        let center = CGPoint(x: bounds.midX, y: bounds.midY).applying(pixelToDocument)
        var result = paintTransform
        result.size = CGSize(width: bounds.width * paintTransform.size.width / CGFloat(width),
                             height: bounds.height * paintTransform.size.height / CGFloat(height))
        result.origin = CGPoint(x: center.x - result.size.width / 2, y: center.y - result.size.height / 2)
        return result
    }
    /// Spot Healing, once the stroke ends: rebuilds the painted area from nearby texture
    /// (`HealPixels.c`) and writes it into the stroke's tiles, so the usual commit applies it as
    /// one undo step. Reads the layer's original pixels, never the dark wash shown while painting.
    func heal() throws {
        guard settings.healing, !isMask else { return }
        var painted: CGRect?
        for (key, context) in coverage {
            guard let tile = tiles[key], let data = context.data else { continue }
            var edges = [Int](repeating: 0, count: 4)
            heal_coverage_bounds(data.assumingMemoryBound(to: UInt8.self), Int(tile.rect.width), Int(tile.rect.height),
                                 context.bytesPerRow, &edges)
            guard edges[2] > edges[0], edges[3] > edges[1] else { continue }
            let rect = CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
                .offsetBy(dx: tile.rect.minX, dy: tile.rect.minY)
            painted = painted.map { $0.union(rect) } ?? rect
        }
        guard let painted else { return }
        // Room for the kernel's patch search, which looks up to about three spot-widths away.
        let reach = (max(painted.width, painted.height) + 32) * 3.2
        let region = painted.insetBy(dx: -reach, dy: -reach)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        let w = Int(region.width), h = Int(region.height)
        let pixels = try BrushRaster.context(width: w, height: h, mask: false)
        let placed = sourceRect.offsetBy(dx: -region.minX, dy: -region.minY)
        if let raster = layer.asset?.raster { raster.draw(in: placed, context: pixels) }
        else if let source { BrushRaster.draw(source, in: placed, mask: false, context: pixels) }
        let painting = try BrushRaster.context(width: w, height: h, mask: true)
        for (key, context) in coverage {
            guard let tile = tiles[key], let image = context.makeImage() else { continue }
            BrushRaster.draw(image, in: tile.rect.offsetBy(dx: -region.minX, dy: -region.minY), mask: true, context: painting)
        }
        guard let rgba = pixels.data, let gray = painting.data else { throw ExportError.render }
        let mode = Int32(SpotHealingMode.allCases.firstIndex(of: settings.healingMode) ?? 0)
        guard spot_heal(rgba.assumingMemoryBound(to: UInt8.self), gray.assumingMemoryBound(to: UInt8.self), w, h,
                        pixels.bytesPerRow, Float(settings.opacity), mode, UInt32.random(in: .min ... .max)) == 0 else {
            throw ProjectError.tooLarge
        }
        guard let healed = pixels.makeImage() else { throw ExportError.render }
        for key in coverage.keys {
            guard let tile = tiles[key] else { continue }
            let local = CGRect(origin: .zero, size: tile.rect.size)
            let context = tile.context
            context.saveGState()
            context.clear(local)
            if let base = tile.base { BrushRaster.draw(base, in: local, mask: false, context: context) }
            if let selectionClip {
                context.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
                context.concatenate(pixelToDocument.inverted())
                selectionClip.apply(to: context)
                context.concatenate(pixelToDocument)
                context.translateBy(x: tile.rect.minX, y: tile.rect.minY)
            }
            BrushRaster.draw(healed, in: region.offsetBy(dx: -tile.rect.minX, dy: -tile.rect.minY), mask: false, context: context)
            context.restoreGState()
            tiles[key]?.image = context.makeImage()
        }
    }

    /// Painting only adds alpha. Existing content bounds remain valid, so only the
    /// changed 256px tiles need inspecting; there is no full-document bounds scan.
    func paintSnapshot() throws -> (asset: ImportedImage, transform: LayerTransform, bounds: CGRect, hasPixels: Bool) {
        var bounds: CGRect? = source == nil ? nil : sourceRect
        for tile in tiles.values where !isMask {
            guard let bytes = tile.context.data else { throw ExportError.render }
            var edges = [Int](repeating: 0, count: 4)
            brush_alpha_bounds(bytes.assumingMemoryBound(to: UInt8.self), Int(tile.rect.width), Int(tile.rect.height), tile.context.bytesPerRow, &edges)
            guard edges[2] > edges[0], edges[3] > edges[1] else { continue }
            let rect = CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
                .offsetBy(dx: tile.rect.minX, dy: tile.rect.minY)
            bounds = bounds.map { $0.union(rect) } ?? rect
        }
        // A mask keeps every tile the stroke touched: painted past its old pixels, it grows to hold them.
        let crop = isMask ? committedBounds : bounds ?? committedBounds
        let raster = RasterSnapshot.replacing(source: isMask ? layer.mask?.asset : layer.asset, sourceRect: sourceRect, patches: patches, crop: crop,
                                              isMask: isMask, fill: maskBackground)
        if !isMask, let asset = layer.asset, deepClone != nil || light != nil, let deep = try deepPainted(asset, crop: crop) {
            return (try DeepLayer.asset(deep, name: layer.name), transform(for: crop), crop, bounds != nil)
        }
        // Painted over a region at once (a Smudge or Liquify result): drawn again over the 16-bit pixels.
        if !isMask, let asset = layer.asset, asset.deep != nil, let paint = canvasPaintAgain(over: crop),
           let deep = try DeepLayer.flattened(asset) {
            let wide = try DeepLayer.context(width: Int(crop.width), height: Int(crop.height), hdr: DeepLayer.isHDR(deep))
            BrushRaster.draw(deep, in: sourceRect.offsetBy(dx: -crop.minX, dy: -crop.minY), mask: false, context: wide)
            wide.saveGState()
            try paint(wide)
            wide.restoreGState()
            if let painted = wide.makeImage() { return (try DeepLayer.asset(painted, name: layer.name), transform(for: crop), crop, bounds != nil) }
        }
        let image = try raster.makeImage()
        // A 16-bit layer stays one: its 16-bit pixels are still this raster's base, with the strokes over them.
        let source = isMask ? nil : layer.asset
        let deep = source?.deep.flatMap { raster.base === (source?.raster?.base ?? source?.image) ? $0 : nil }
        return (ImportedImage(image: image, thumbnail: try raster.thumbnail(), name: layer.name, raster: raster, deep: deep),
                transform(for: crop), crop, bounds != nil)
    }

    /// What `paintCanvas` drew into each tile, drawn again into a context holding `bounds` of the stroke's grid at once:
    /// for a 16-bit layer, at 16 bits. Nil when nothing was painted that way.
    private func canvasPaintAgain(over bounds: CGRect) -> ((CGContext) throws -> Void)? {
        guard let canvasPaint else { return nil }
        let inverse = pixelToDocument.inverted(), region = canvasPaint.region, selectionClip = selectionClip
        let within = canvasPaint.withinSource ? sourceRect.offsetBy(dx: -bounds.minX, dy: -bounds.minY) : nil
        return { context in
            if let within { context.clip(to: within) }
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            context.concatenate(inverse)
            context.clip(to: region)
            selectionClip?.apply(to: context)
            try canvasPaint.draw(context)
        }
    }

    /// Paint Light and clone strokes over the full-precision source using the preview's coverage.
    private func deepPainted(_ asset: ImportedImage, crop: CGRect) throws -> CGImage? {
        guard let deep = try DeepLayer.flattened(asset) else { return nil }
        let wide = try DeepLayer.context(width: Int(crop.width), height: Int(crop.height), hdr: DeepLayer.isHDR(deep))
        BrushRaster.draw(deep, in: sourceRect.offsetBy(dx: -crop.minX, dy: -crop.minY), mask: false, context: wide)
        for (key, tile) in tiles {
            guard let coverage = coverage[key] else { continue }
            wide.saveGState()
            wide.translateBy(x: tile.rect.minX - crop.minX, y: tile.rect.minY - crop.minY)
            wide.clip(to: CGRect(origin: .zero, size: tile.rect.size))
            if let selectionClip {
                wide.translateBy(x: -tile.rect.minX, y: -tile.rect.minY)
                wide.concatenate(pixelToDocument.inverted())
                selectionClip.apply(to: wide)
                wide.concatenate(pixelToDocument)
                wide.translateBy(x: tile.rect.minX, y: tile.rect.minY)
            }
            if let light {
                try light.draw(coverage, sample: tile.tones, in: wide)
            } else if let deepClone, let mask = coverage.makeImage(),
                      let piece = Self.piece(of: deepClone, render: deepCloneRender, tile: tile.rect, pixelToDocument: pixelToDocument) {
                drawClone(piece, inGrid: deepClone.inGrid, coverage: mask, tile: tile.rect, in: wide)
            }
            wide.restoreGState()
        }
        return wide.makeImage()
    }

    func commitInput() -> BrushCommit.Input {
        let bounds = committedBounds
        let deepPaint = isMask ? nil : canvasPaintAgain(over: bounds)
        return BrushCommit.Input(width: Int(bounds.width), height: Int(bounds.height), source: source,
            patches: patches.map { BrushPatch(rect: $0.rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY), image: $0.image) },
            mask: isMask, name: layer.name, sourceRect: sourceRect.offsetBy(dx: -bounds.minX, dy: -bounds.minY), fill: maskBackground,
            deepSource: isMask || layer.asset?.deep == nil ? nil : layer.asset, deepPaint: deepPaint)
    }
}

actor BrushCommit {
    static let shared = BrushCommit()
    nonisolated struct Input: @unchecked Sendable {
        let width: Int, height: Int
        let source: CGImage?
        let patches: [BrushPatch]
        let mask: Bool
        let name: String
        let sourceRect: CGRect
        /// A mask's background: what a grown mask is where neither its old pixels nor the edit reach.
        var fill: CGFloat = 1
        /// A 16-bit layer's asset (`source` is its 8-bit copy): the edit is laid onto its 16-bit pixels, so the layer stays 16-bit.
        var deepSource: ImportedImage?
        /// The edit's drawing, when it's one drawing over the canvas (a gradient, a fill), to draw again at 16 bits
        /// into `deepSource`'s 16-bit pixels, set up for the committed area.
        var deepPaint: ((CGContext) throws -> Void)?
    }
    nonisolated struct Output: @unchecked Sendable {
        let asset: ImportedImage
        let pixelBounds: CGRect
    }
    func expandMask(_ asset: ImportedImage, for input: Input, croppedTo crop: CGRect) throws -> ImportedImage {
        if input.sourceRect == crop { return asset }
        let bounds = CGRect(origin: .zero, size: crop.size)
        let context = try BrushRaster.context(width: Int(crop.width), height: Int(crop.height), mask: true)
        // New canvas area has no pre-existing mask restriction. Existing coverage stays aligned.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        BrushRaster.draw(asset.image, in: input.sourceRect.offsetBy(dx: -crop.minX, dy: -crop.minY), mask: true, context: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return try LayerMask.asset(from: image)
    }
    func render(_ input: Input) throws -> Output {
        let context = try BrushRaster.context(width: input.width, height: input.height, mask: input.mask)
        if input.mask {
            context.setFillColor(gray: input.fill, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: input.width, height: input.height))
        }
        if let source = input.source {
            BrushRaster.draw(source, in: input.sourceRect, mask: input.mask, context: context)
        }
        for patch in input.patches { BrushRaster.draw(patch.image, in: patch.rect, mask: input.mask, context: context) }
        guard let fullImage = context.makeImage() else { throw ExportError.render }
        let fullBounds = CGRect(x: 0, y: 0, width: input.width, height: input.height)
        if input.mask { return Output(asset: try LayerMask.asset(from: fullImage), pixelBounds: fullBounds) }
        // Scan once on the commit actor, never during pointer movement. Keep every
        // nonzero-alpha pixel, including the faint outer edge of a soft brush.
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        var edges = [Int](repeating: 0, count: 4)
        brush_alpha_bounds(bytes, input.width, input.height, context.bytesPerRow, &edges)
        let crop = edges[2] <= edges[0] ? fullBounds : CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
        let image: CGImage
        if crop == fullBounds { image = fullImage }
        else {
            guard let cropped = fullImage.cropping(to: crop) else { throw ExportError.render }
            // A CGImage crop can retain the full backing allocation. Copy just the
            // tight raster so small painted layers do not retain large empty buffers.
            let tight = try BrushRaster.context(width: Int(crop.width), height: Int(crop.height), mask: false)
            BrushRaster.draw(cropped, in: CGRect(origin: .zero, size: crop.size), mask: false, context: tight)
            guard let result = tight.makeImage() else { throw ExportError.render }
            image = result
        }
        if let layer = input.deepSource, let deep = try sixteenBit(layer, painted: context, input: input)?.cropping(to: crop) {
            return Output(asset: try DeepLayer.asset(deep, name: input.name), pixelBounds: crop)
        }
        let factor = min(1, 96 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
        let thumb = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: thumb)
        guard let thumbnail = thumb.makeImage() else { throw ExportError.render }
        return Output(asset: ImportedImage(image: image, thumbnail: thumbnail, name: input.name), pixelBounds: crop)
    }

    /// The edit at 16 bits: the layer's 16-bit pixels, taking the edit's value wherever it changed the 8-bit ones
    /// (`painted`, the source with the patches over it), as `DeepLayer.flattened` does for strokes.
    private func sixteenBit(_ layer: ImportedImage, painted: CGContext, input: Input) throws -> CGImage? {
        guard let deep = try DeepLayer.flattened(layer) else { return nil }
        let hdr = DeepLayer.isHDR(deep)
        let wide = try DeepLayer.context(width: input.width, height: input.height, hdr: hdr)
        BrushRaster.draw(deep, in: input.sourceRect, mask: false, context: wide)
        // A gradient or fill drawn again at 16 bits, smooth where its 8-bit tiles would step.
        if let deepPaint = input.deepPaint {
            wide.saveGState()
            try deepPaint(wide)
            wide.restoreGState()
            return wide.makeImage()
        }
        let unpainted = try BrushRaster.context(width: input.width, height: input.height, mask: false)
        if let source = input.source { BrushRaster.draw(source, in: input.sourceRect, mask: false, context: unpainted) }
        guard let wideData = wide.data, let paintedData = painted.data, let unpaintedData = unpainted.data,
              painted.bytesPerRow == unpainted.bytesPerRow else { throw ExportError.render }
        // Held to the end of the call: optimized, Swift may free a context right after its last use, its `data`.
        withExtendedLifetime(unpainted) {
            let paintedBytes = paintedData.assumingMemoryBound(to: UInt8.self), unpaintedBytes = unpaintedData.assumingMemoryBound(to: UInt8.self)
            if hdr {
                deep_take_painted_hdr(wideData.assumingMemoryBound(to: UInt16.self), wide.bytesPerRow, paintedBytes, unpaintedBytes,
                                      painted.bytesPerRow, input.width, input.height)
            } else {
                deep_take_painted(wideData.assumingMemoryBound(to: UInt16.self), wide.bytesPerRow, paintedBytes, unpaintedBytes,
                                  painted.bytesPerRow, input.width, input.height)
            }
        }
        return wide.makeImage()
    }
}
