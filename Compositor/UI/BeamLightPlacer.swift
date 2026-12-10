import AppKit
import simd
import SwiftUI

/// Volumetric Beam's light, placed in space: the canvas seen at an angle, with the layer on it, and the light on a
/// hemisphere behind it, where two half circles over the canvas cross: one turned around the canvas's x axis by Angle
/// Around X, one around its y axis by Angle Around Y, dotted where the canvas hides them. Dragging a half circle slides
/// the light along it: the green one up and down changes Angle Around X, the red one across, Angle Around Y; dragging
/// where they cross, or the light, turns both. The light itself is a sphere as big as Light Size, where it really is: on
/// the line from the canvas's middle through where the half circles cross, at Light Distance; drawn no farther out than
/// `farthest`, with its distance beside it when it's beyond. Dragging anywhere else turns the view, and scrolling zooms it.
struct BeamLightPlacer: View {
    @Bindable var session: EditorSession
    /// The view's turn around the canvas's upright axis and its tilt, in degrees.
    /// Turned only a little at first, so the canvas keeps nearly its own proportions.
    @State private var yaw: Double = -20
    @State private var pitch: Double = 12
    @State private var drag: Drag?
    /// How far the view is zoomed in, scrolling over it: 1 fits the canvas. Out a little at first, so the whole
    /// hemisphere shows.
    @State private var zoom: Double = 0.75
    /// Watches the scroll wheel while the pointer is over the view, to zoom it.
    @State private var scrollMonitor: Any?

    fileprivate enum Drag {
        /// The light, turned both ways, held where the half circles cross or by its sphere; or one half circle, turned
        /// around its axis from the angle it had.
        case light(sphere: Bool)
        case aroundX(start: Double)
        case aroundY(start: Double)
        case turn(yaw: Double, pitch: Double)
    }

    /// The scene's units: the canvas's longer side is 1, centered on its middle; x right, y up, z away from the viewer.
    private struct Scene {
        let canvas: CGSize
        let side: Double
        var halfWidth: Double { canvas.width / side / 2 }
        var halfHeight: Double { canvas.height / side / 2 }
        var middle: CGPoint { CGPoint(x: canvas.width / 2, y: canvas.height / 2) }
        func point(_ document: CGPoint, depth: Double) -> SIMD3<Double> {
            SIMD3((document.x - canvas.width / 2) / side, (canvas.height / 2 - document.y) / side, depth)
        }
        func document(_ point: SIMD3<Double>) -> CGPoint {
            CGPoint(x: point.x * side + canvas.width / 2, y: canvas.height / 2 - point.y * side)
        }
    }

    private var edit: FilterEdit? { session.filterEdit }
    private var scene: Scene? {
        guard let size = session.document?.size, size.width > 0, size.height > 0 else { return nil }
        return Scene(canvas: size, side: max(size.width, size.height))
    }
    private var settings: VolumetricBeamSettings { edit?.settings.volumetricBeam ?? VolumetricBeamSettings() }
    /// How far a half circle turns for each point the pointer moves.
    private static let degreesPerPoint = 0.5

    /// The hemisphere's radius, in the scene's units.
    private static let radius = 0.75

    /// The farthest out the light is drawn, in the scene's units: beyond, it's drawn here, its distance written beside it.
    private static let farthest = 2.0

    /// Where the light's sphere is drawn at these angles (degrees): on the line from the canvas's middle toward them, at
    /// Light Distance, but no farther than `farthest`.
    private func sphereCenter(aroundX: Double, aroundY: Double, scene: Scene) -> SIMD3<Double> {
        var at = settings
        at.angleAroundX = aroundX; at.angleAroundY = aroundY
        let out = at.isInfinitelyFar ? Self.farthest : min(Self.farthest, at.distance / scene.side)
        return at.direction * out
    }
    /// Whether the light's farther out than it's drawn.
    private func beyondDrawn(_ scene: Scene) -> Bool {
        settings.isInfinitelyFar || settings.distance / scene.side > Self.farthest
    }

    /// The light on the hemisphere, at these angles (degrees).
    private static func onHemisphere(aroundX: Double, aroundY: Double) -> SIMD3<Double> {
        var at = VolumetricBeamSettings()
        at.angleAroundX = aroundX; at.angleAroundY = aroundY
        return at.direction * radius
    }
    /// The half circle turned around the x axis by `angle`, from the canvas's left edge over the back to its right, at
    /// `s` (−90° to 90°) along it; and the one turned around the y axis, from the bottom over to the top.
    private static func onCircleAroundX(_ angle: Double, at s: Double) -> SIMD3<Double> {
        let a = angle * .pi / 180, t = s * .pi / 180
        return SIMD3(sin(t), sin(a) * cos(t), cos(a) * cos(t)) * radius
    }
    private static func onCircleAroundY(_ angle: Double, at s: Double) -> SIMD3<Double> {
        let a = angle * .pi / 180, t = s * .pi / 180
        return SIMD3(sin(a) * cos(t), sin(t), cos(a) * cos(t)) * radius
    }

    /// How far the view's camera is from the middle of the scene, in the scene's units: near enough to show depth.
    private static let camera = 2.2

    /// `p` turned and tilted as the view sees it, around the middle of the scene: x right, y up, z away from the camera.
    private func turned(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let a = yaw * .pi / 180, b = pitch * .pi / 180
        // Centered a little behind the canvas, between it and where the light usually is.
        let q = p - SIMD3(0, 0, 0.3)
        let x1 = q.x * cos(a) + q.z * sin(a), z1 = -q.x * sin(a) + q.z * cos(a)
        return SIMD3(x1, q.y * cos(b) + z1 * sin(b), -q.y * sin(b) + z1 * cos(b))
    }

    /// How much nearer things are drawn bigger, and farther ones smaller, at `p`: 1 at the middle of the scene.
    private func foreshortening(_ p: SIMD3<Double>) -> Double {
        Self.camera / max(0.2, Self.camera + turned(p).z)
    }

    /// How many points across one of the scene's units is drawn, at `p`.
    private func pointsPerUnit(at p: SIMD3<Double>, in size: CGSize) -> Double {
        min(size.width, size.height * 1.6) * 0.42 * zoom * foreshortening(p)
    }

    /// The scene seen from the front, turned and tilted, in perspective.
    private func project(_ p: SIMD3<Double>, in size: CGSize) -> CGPoint {
        let q = turned(p)
        let scale = pointsPerUnit(at: p, in: size)
        return CGPoint(x: size.width / 2 + q.x * scale, y: size.height / 2 - q.y * scale)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, size in
                guard let scene else { return }
                draw(scene, in: &context, size: size)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in changed(value, size: size) }
                .onEnded { _ in drag = nil })
        }
        .onHover { inside in
            if inside, scrollMonitor == nil {
                scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    // Scrolling up zooms in; the event's taken, so the panel around the view doesn't scroll with it.
                    let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
                    zoom = min(4, max(0.4, zoom * exp(delta * 0.01)))
                    return nil
                }
            } else if !inside, let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
                scrollMonitor = nil
            }
        }
        .onDisappear {
            if let monitor = scrollMonitor { NSEvent.removeMonitor(monitor) }
            scrollMonitor = nil
        }
        .frame(height: 210)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .help("Drag a half circle to turn the light around the canvas's x or y axis, or drag where they cross, or the light, to turn it both ways. Drag elsewhere to turn the view, and scroll to zoom it")
    }

    private func draw(_ scene: Scene, in context: inout GraphicsContext, size: CGSize) {
        let light = Self.onHemisphere(aroundX: settings.angleAroundX, aroundY: settings.angleAroundY)
        func at(_ p: SIMD3<Double>) -> CGPoint { project(p, in: size) }
        let w = scene.halfWidth, h = scene.halfHeight
        let corners = [SIMD3(-w, h, 0), SIMD3(w, h, 0), SIMD3(w, -h, 0), SIMD3(-w, -h, 0)]
        let beamColor = Color(red: 1, green: 0.92, blue: 0.7)
        // The canvas, and the layer on it.
        var frame = Path(); frame.addLines(corners.map(at)); frame.closeSubpath()
        context.fill(frame, with: .color(.white.opacity(0.06)))
        if let edit {
            let image = edit.previewSource
            let mapping = edit.previewMapping
            func onCanvas(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                at(scene.point(CGPoint(x: x, y: y).applying(mapping), depth: 0))
            }
            var layer = context
            layer.clip(to: frame)
            // In perspective the layer is no longer a parallelogram, which an image can't be mapped onto in one go: it's
            // drawn in tiles, each mapped onto the canvas on its own, overlapping a little so no seams show between them.
            // Each is drawn at its own pixel size, then mapped: an image is fitted into the rectangle it's drawn in,
            // keeping its proportions, so a square one would squash a wide tile.
            let tiles = 12
            let width = CGFloat(image.width), height = CGFloat(image.height)
            for row in 0..<tiles {
                for column in 0..<tiles {
                    let x0 = (width * CGFloat(column) / CGFloat(tiles)).rounded(.down)
                    let y0 = (height * CGFloat(row) / CGFloat(tiles)).rounded(.down)
                    let x1 = min(width, (width * CGFloat(column + 1) / CGFloat(tiles)).rounded(.up) + 1)
                    let y1 = min(height, (height * CGFloat(row + 1) / CGFloat(tiles)).rounded(.up) + 1)
                    guard x1 > x0, y1 > y0,
                          let tile = image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else { continue }
                    let tl = onCanvas(x0, y0), tr = onCanvas(x1, y0), bl = onCanvas(x0, y1)
                    let w = CGFloat(tile.width), h = CGFloat(tile.height)
                    var piece = layer
                    piece.concatenate(CGAffineTransform(a: (tr.x - tl.x) / w, b: (tr.y - tl.y) / w, c: (bl.x - tl.x) / h,
                                                        d: (bl.y - tl.y) / h, tx: tl.x, ty: tl.y))
                    piece.draw(Image(decorative: tile, scale: 1), in: CGRect(x: 0, y: 0, width: w, height: h))
                }
            }
        }
        context.stroke(frame, with: .color(.white.opacity(0.45)), lineWidth: 1)
        // Whether a point behind the canvas is hidden by it, as this view sees it: the view always looks at the canvas's
        // front, so anything behind it is hidden where it falls inside the canvas as drawn.
        let outline = corners.map(at)
        func hidden(_ p: SIMD3<Double>) -> Bool {
            guard p.z > 1e-6 else { return false }
            let q = at(p)
            var sign = 0.0
            for k in 0..<4 {
                let a = outline[k], b = outline[(k + 1) % 4]
                let cross = (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x)
                if sign == 0 { sign = cross } else if cross * sign < 0 { return false }
            }
            return true
        }
        // A line through `points`, solid where it can be seen and dotted where the canvas hides it.
        func line(_ points: [SIMD3<Double>], color: Color, width: Double = 1.25) {
            guard points.count > 1 else { return }
            var start = 0, startHidden = hidden((points[0] + points[1]) / 2)
            for k in 1..<points.count {
                let isHidden = k == points.count - 1 ? startHidden : hidden((points[k] + points[k + 1]) / 2)
                guard isHidden != startHidden || k == points.count - 1 else { continue }
                var piece = Path()
                piece.addLines(points[start...k].map(at))
                context.stroke(piece, with: .color(color.opacity(startHidden ? 0.4 : 0.85)),
                               style: StrokeStyle(lineWidth: startHidden ? 1 : width, dash: startHidden ? [2, 3] : []))
                start = k; startHidden = isHidden
            }
        }
        // The hemisphere's rim, around the canvas.
        var rim = Path()
        rim.addLines((0...72).map { at(SIMD3(cos(Double($0) / 72 * 2 * .pi), sin(Double($0) / 72 * 2 * .pi), 0) * Self.radius) })
        context.stroke(rim, with: .color(.white.opacity(0.15)), lineWidth: 1)
        // The two half circles, crossing at the light: around the x axis red, around the y axis green, as axes are.
        let around = stride(from: -90.0, through: 90, by: 3)
        line(around.map { Self.onCircleAroundX(settings.angleAroundX, at: $0) }, color: Color(red: 1, green: 0.42, blue: 0.4),
             width: drag.isAroundY ? 2.5 : 1.5)
        line(around.map { Self.onCircleAroundY(settings.angleAroundY, at: $0) }, color: Color(red: 0.45, green: 0.9, blue: 0.45),
             width: drag.isAroundX ? 2.5 : 1.5)
        // Where the half circles cross: a handle on the hemisphere.
        let crossing = at(light)
        context.fill(Path(ellipseIn: CGRect(x: crossing.x - 3.5, y: crossing.y - 3.5, width: 7, height: 7)), with: .color(.white.opacity(0.9)))
        // The line from the canvas's middle through the crossing to the light, dotted where the canvas hides it; on past
        // where the light's drawn, a little way, when it's farther than that.
        let sphere = sphereCenter(aroundX: settings.angleAroundX, aroundY: settings.angleAroundY, scene: scene)
        let beyond = beyondDrawn(scene)
        // At least as far as the hemisphere, where the half circles cross, when the light's nearer than that.
        let end = beyond ? sphere * 1.15 : simd_length(sphere) < Self.radius ? light : sphere
        line((0...64).map { end * Double($0) / 64 }, color: .white, width: 1)
        // The light: a sphere as big as Light Size, shaded as lit from within; a point's drawn as a small one.
        let center = at(sphere)
        let perUnit = pointsPerUnit(at: sphere, in: size)
        let radius = max(4, settings.lightSize / scene.side / 2 * perUnit)
        let glow = radius + 14 * foreshortening(sphere)
        // Seen through the canvas, it's dimmer.
        var context = context
        if hidden(sphere) { context.opacity = 0.55 }
        context.fill(Path(ellipseIn: CGRect(x: center.x - glow, y: center.y - glow, width: glow * 2, height: glow * 2)),
                     with: .radialGradient(Gradient(colors: [beamColor.opacity(0.6), beamColor.opacity(0)]), center: center,
                                           startRadius: radius * 0.8, endRadius: glow))
        let ball = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.fill(ball, with: .radialGradient(Gradient(colors: [.white, beamColor, beamColor.opacity(0.75)]),
                                                 center: CGPoint(x: center.x - radius * 0.3, y: center.y - radius * 0.3),
                                                 startRadius: 0, endRadius: radius * 1.3))
        context.stroke(ball, with: .color(.white.opacity(0.7)), lineWidth: 0.75)
        if beyond {
            let label = settings.isInfinitelyFar ? "∞" : "\(Int(settings.distance.rounded())) px"
            context.draw(Text(label).font(.caption2.bold()).foregroundStyle(.white),
                         at: CGPoint(x: center.x + radius + 6, y: center.y - radius - 4), anchor: .bottomLeading)
        }
    }

    /// How far `point` is from the line through `points`, as drawn.
    private func distance(from point: CGPoint, to points: [CGPoint]) -> Double {
        zip(points, points.dropFirst()).map { a, b in
            let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let t = max(0, min(1, ((point.x - a.x) * ab.x + (point.y - a.y) * ab.y) / max(1e-9, ab.x * ab.x + ab.y * ab.y)))
            return hypot(point.x - (a.x + ab.x * t), point.y - (a.y + ab.y * t))
        }.min() ?? .infinity
    }

    /// The angle, within `range`, that puts the drawn point `place(angle)` nearest `pointer`: searched coarsely, then
    /// finer around the best, as there's no simple way back from the drawing.
    private func nearest(_ pointer: CGPoint, in range: ClosedRange<Double>, _ place: (Double) -> Double) -> Double {
        var best = range.lowerBound, low = range.lowerBound, high = range.upperBound, step = 2.0
        for _ in 0..<3 {
            var a = low, closest = Double.infinity
            while a <= high {
                let off = place(a)
                if off < closest { closest = off; best = a }
                a += step
            }
            low = max(range.lowerBound, best - step); high = min(range.upperBound, best + step); step /= 10
        }
        return best
    }

    private func changed(_ value: DragGesture.Value, size: CGSize) {
        let x = settings.angleAroundX, y = settings.angleAroundY
        let around = Array(stride(from: -90.0, through: 90, by: 3))
        if drag == nil {
            let start = value.startLocation
            let light = project(Self.onHemisphere(aroundX: x, aroundY: y), in: size)
            if let scene, case let sphere = sphereCenter(aroundX: x, aroundY: y, scene: scene),
               case let drawn = project(sphere, in: size),
               hypot(start.x - drawn.x, start.y - drawn.y) <= max(14, settings.lightSize / scene.side / 2 * pointsPerUnit(at: sphere, in: size)) {
                drag = .light(sphere: true)
            } else if hypot(start.x - light.x, start.y - light.y) <= 10 {
                drag = .light(sphere: false)
            } else if distance(from: start, to: around.map { project(Self.onCircleAroundX(x, at: $0), in: size) }) <= 7 {
                drag = .aroundY(start: y)
            } else if distance(from: start, to: around.map { project(Self.onCircleAroundY(y, at: $0), in: size) }) <= 7 {
                drag = .aroundX(start: x)
            } else {
                drag = .turn(yaw: yaw, pitch: pitch)
            }
        }
        let pointer = value.location
        let range = VolumetricBeamSettings.angleRange
        func off(_ p: SIMD3<Double>) -> Double { let q = project(p, in: size); return hypot(q.x - pointer.x, q.y - pointer.y) }
        switch drag {
        case .light(let bySphere):
            // Each angle in turn, putting what's held nearest the pointer, a few times over: they settle at once.
            func held(_ ax: Double, _ ay: Double) -> SIMD3<Double> {
                if bySphere, let scene { return sphereCenter(aroundX: ax, aroundY: ay, scene: scene) }
                return Self.onHemisphere(aroundX: ax, aroundY: ay)
            }
            var ax = x, ay = y
            for _ in 0..<3 {
                ax = nearest(pointer, in: range) { off(held($0, ay)) }
                ay = nearest(pointer, in: range) { off(held(ax, $0)) }
            }
            session.turnVolumetricBeamLight(aroundX: ax.rounded(), aroundY: ay.rounded())
        // A half circle slides the light along it, following the pointer one way only: the green one, up and down,
        // turning it around the x axis; the red one, across, turning it around the y axis. Half a degree a point, more
        // the farther up or right.
        case .aroundX(let start):
            let angle = start - value.translation.height * Self.degreesPerPoint
            session.turnVolumetricBeamLight(aroundX: min(range.upperBound, max(range.lowerBound, angle)).rounded())
        case .aroundY(let start):
            let angle = start + value.translation.width * Self.degreesPerPoint
            session.turnVolumetricBeamLight(aroundY: min(range.upperBound, max(range.lowerBound, angle)).rounded())
        case .turn(let startYaw, let startPitch):
            let moved = value.translation
            yaw = min(80, max(-80, startYaw - moved.width * 0.5))
            pitch = min(70, max(-30, startPitch + moved.height * 0.4))
        case nil: break
        }
    }
}

private extension Optional where Wrapped == BeamLightPlacer.Drag {
    var isAroundX: Bool { if case .aroundX = self { true } else { false } }
    var isAroundY: Bool { if case .aroundY = self { true } else { false } }
}
