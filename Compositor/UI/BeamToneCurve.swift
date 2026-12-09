import SwiftUI

/// Volumetric Beam's tone curve: how bright light is shown, against how bright it is, with a strip under it of a blue
/// beam brightening along it, dark to far past full. Dragging the shoulder's handle moves where the highlights start to
/// be compressed; dragging the white point's, how bright light has to be to look nearly full.
struct BeamToneCurve: View {
    let settings: VolumetricBeamSettings
    let change: (VolumetricBeamSettings) -> Void
    @State private var dragging: Handle?

    private enum Handle { case shoulder, whitePoint }

    /// The brightest light shown, in times full: the graph runs from none to this.
    private static let brightest = 32.0
    /// The strip's beam, in linear light at full.
    private static let sample = SIMD3<Double>(0.12, 0.35, 1)

    /// Along the graph, from 0 to 1: by stops, roughly, so the light up to full has as much room as past it.
    private static func across(_ brightness: Double) -> Double { log2(1 + brightness) / log2(1 + brightest) }
    private static func brightness(across u: Double) -> Double { pow(2, u * log2(1 + brightest)) - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                let size = geometry.size
                Canvas { context, size in draw(in: &context, size: size) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in changed(value, size: size) }
                        .onEnded { _ in dragging = nil })
            }
            .frame(height: 110)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35)))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            strip.frame(height: 12).clipShape(RoundedRectangle(cornerRadius: 3))
            HStack {
                Text("Shoulder \(Int((settings.shoulder * 100).rounded()))%")
                Spacer()
                Text(settings.shoulder < 1 ? String(format: "White Point %.1f×", settings.whitePoint) : "Hard Clip")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .help("How the beams' brightness is shown. Light up to the shoulder is shown as it is; brighter light is compressed more and more, reaching 95% of the way from the shoulder to full at the white point, so the highlights keep their gradation. Drag the handles; a shoulder at full clips hard")
    }

    private func point(_ brightness: Double, _ shown: Double, in size: CGSize) -> CGPoint {
        CGPoint(x: Self.across(brightness) * size.width, y: (1 - shown * 0.9) * size.height - 4)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let tail = settings.tail
        // Full brightness, across and up.
        var full = Path()
        full.move(to: point(1, 0, in: size)); full.addLine(to: point(1, 1, in: size))
        full.move(to: point(0, 1, in: size)); full.addLine(to: point(Self.brightest, 1, in: size))
        context.stroke(full, with: .color(.white.opacity(0.2)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        context.draw(Text("full").font(.caption2).foregroundStyle(.secondary), at: point(1, 0, in: size), anchor: .bottomLeading)
        // A hard clip, for comparison, and the curve.
        let steps = 160
        var clip = Path(), curve = Path()
        for k in 0...steps {
            let b = Self.brightness(across: Double(k) / Double(steps))
            let c = point(b, min(b, 1), in: size), t = point(b, settings.toned(b, tail: tail), in: size)
            if k == 0 { clip.move(to: c); curve.move(to: t) } else { clip.addLine(to: c); curve.addLine(to: t) }
        }
        context.stroke(clip, with: .color(.white.opacity(0.25)), lineWidth: 1)
        context.stroke(curve, with: .color(.white), lineWidth: 1.5)
        // The handles.
        func handle(_ at: CGPoint, active: Bool) {
            let r = 4.5
            context.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2)),
                         with: .color(active ? .accentColor : .white))
            context.stroke(Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2)),
                           with: .color(.black.opacity(0.6)), lineWidth: 1)
        }
        handle(point(settings.shoulder, settings.toned(settings.shoulder, tail: tail), in: size), active: dragging == .shoulder)
        if settings.shoulder < 1 {
            handle(point(settings.whitePoint, settings.toned(settings.whitePoint, tail: tail), in: size), active: dragging == .whitePoint)
        }
    }

    /// The sample beam, from dark to the graph's brightest, as it's shown.
    private var strip: some View {
        let tail = settings.tail
        let stops = (0...48).map { k -> Gradient.Stop in
            let u = Double(k) / 48
            let shown = settings.shown(Self.sample * Self.brightness(across: u), tail: tail)
            func encoded(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
            return .init(color: Color(.sRGB, red: encoded(shown.x), green: encoded(shown.y), blue: encoded(shown.z)), location: u)
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }

    private func changed(_ value: DragGesture.Value, size: CGSize) {
        let tail = settings.tail
        if dragging == nil {
            let shoulder = point(settings.shoulder, settings.toned(settings.shoulder, tail: tail), in: size)
            let white = point(settings.whitePoint, settings.toned(settings.whitePoint, tail: tail), in: size)
            func distance(_ p: CGPoint) -> Double { hypot(value.startLocation.x - p.x, value.startLocation.y - p.y) }
            dragging = settings.shoulder < 1 && distance(white) < distance(shoulder) ? .whitePoint : .shoulder
        }
        let brightness = Self.brightness(across: min(1, max(0, value.location.x / max(1, size.width))))
        var next = settings
        switch dragging {
        case .shoulder:
            // Dragged past full, it clips hard.
            next.shoulder = min(VolumetricBeamSettings.shoulderRange.upperBound,
                                max(VolumetricBeamSettings.shoulderRange.lowerBound, (brightness * 100).rounded() / 100))
            // The white point keeps its place where it can, pushed out only as far as the curve needs.
            next.whitePoint = max(next.whitePoint, VolumetricBeamSettings.lowestWhitePoint(shoulder: next.shoulder))
        case .whitePoint:
            next.whitePoint = (brightness * 10).rounded() / 10
        case nil: break
        }
        change(next.normalized)
    }
}
