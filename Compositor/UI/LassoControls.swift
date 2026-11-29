import SwiftUI

struct LassoControls: View {
    @Bindable var session: EditorSession

    var body: some View {
        HStack(spacing: 12) {
            Text(session.tool == .marquee ? "Marquee" : session.tool == .wand ? "Magic" : "Lasso").font(ToolHeaderStyle.titleFont)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    if session.tool == .marquee {
                        CompositorSegmentedPicker("Shape", selection: Binding(get: { session.marqueeKind }, set: { kind in
                            session.cancelLasso()
                            session.marqueeKind = kind
                        }),
                                                 options: LassoKind.marqueeChoices) {
                            Text($0.rawValue)
                        }.fixedSize()
                        .help("Press M to switch between Rectangle and Ellipse")
                    }
                    if session.tool == .wand {
                        CompositorSegmentedPicker("Mode", selection: Binding(get: { session.wandMode }, set: { mode in
                            session.cancelLasso()
                            session.wandMode = mode
                        }),
                                                 options: WandMode.allCases) {
                            Text($0.rawValue)
                        }.fixedSize()
                        .help("Press Tab to switch between Wand, Object and Brush")
                    }
                    if session.tool == .lasso {
                        CompositorSegmentedPicker("Lasso", selection: Binding(get: { session.lassoKind }, set: { kind in
                            session.cancelLasso()
                            session.lassoKind = kind
                        }),
                                                 options: LassoKind.lassoChoices) {
                            Text($0.rawValue)
                        }.fixedSize()
                        .help("Press L to switch between Freehand and Polygonal")
                    }
                    // Shows held Shift/Option (or an outline's mode) live; clicking sets the choice.
                    CompositorSegmentedPicker("Mode", selection: Binding(get: { session.displayedSelectionMode },
                                                      set: { session.selectionModeChoice = $0 }),
                                             options: SelectionMode.allCases) {
                        Text($0.rawValue)
                    }.fixedSize()
                                                      .help("Hold Shift to add or Option to subtract for one outline")
                    if session.tool == .wand, session.wandMode == .wand { wandControls }
                    if session.tool == .wand, session.wandMode == .object { objectSelectionControls }
                    if session.tool == .wand, session.wandMode == .brush { selectionBrushControls }
                    // Rectangles snap to whole pixels, so smoothing doesn't apply (as in Photoshop); ellipses curve.
                    if session.tool == .lasso || session.tool == .wand || (session.tool == .marquee && session.marqueeKind == .ellipse) {
                        Toggle("Anti-alias", isOn: $session.selectionAntialiased)
                            .help(session.tool == .wand && session.wandMode == .object ? "Smooth the detected object outline; turn off for the raw pixel mask" : "Smooth selection edges; turn off for hard pixel edges")
                    }
                    Divider().frame(height: 18)
                    modifyControls
                }
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            if let selection = session.selection {
                if selection.isEmpty { Text("Empty selection").foregroundStyle(.secondary) }
                Button("Deselect") { session.deselect() }.disabled(!session.canEditSelection)
            }
        }
        .padding(.horizontal, 18).toolHeaderBar().releasesFocusOnCommit(session)
        .disabled(session.showsBusy || session.document == nil)
    }

    /// Tolerance, sample size, which pixels to read, and whether matches must connect.
    private var wandControls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("Tolerance").scrubbable(sensitivity: 1, value: $session.wandSettings.tolerance, range: 0...255)
                TextField("Tolerance", value: Binding(get: { session.wandSettings.tolerance },
                                                      set: { session.wandSettings.tolerance = min(255, max(0, $0)) }),
                          format: .number)
                    .frame(width: ToolHeaderStyle.threeDigits).textFieldStyle(.roundedBorder)
                    .arrowSteps(value: { Double(session.wandSettings.tolerance) },
                                change: { session.wandSettings.tolerance = Int(min(255, max(0, $0.rounded()))) })
            }
            .help("How far each color channel (0–255) can differ from the clicked color and still be selected")
            Picker("Sample Size", selection: $session.wandSettings.sampleSize) {
                ForEach(WandSampleSize.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize()
            .help("Match the clicked pixel, or the average of the pixels around it")
            CompositorSegmentedPicker("Sample", selection: $session.wandSettings.sampleAllLayers,
                                     options: [false, true]) {
                $0 ? Text("All Layers") : Text("This Layer")
            }.fixedSize()
            .help("Read colors from the active layer only, or from every visible layer as shown")
            Toggle("Contiguous", isOn: $session.wandSettings.contiguous)
                .help("Select only similar pixels connected to the one you click; off selects them everywhere")
        }
    }

    /// The Brush's width, hardness and opacity. Hardness sets where the edge starts to fade; opacity caps the strength.
    private var selectionBrushControls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("Size").scrubbable(sensitivity: 1.0, value: $session.selectionBrushDiameter, range: 1...2000)
                TextField("Size", value: Binding<Double>(get: { Double(session.selectionBrushDiameter) },
                                                         set: { session.selectionBrushDiameter = $0.isFinite ? CGFloat(min(2000, max(1, $0))) : 40 }),
                          format: .number.precision(.fractionLength(0)))
                    .frame(width: 48).textFieldStyle(.roundedBorder)
                    .arrowSteps(value: { Double(session.selectionBrushDiameter) },
                                change: { session.selectionBrushDiameter = CGFloat(min(2000, max(1, $0.rounded()))) })
            }
            .help("The brush's width in pixels: each stroke selects the area it covers")
            HStack(spacing: 6) {
                Text("Hardness").scrubbable(sensitivity: 0.01, value: $session.selectionBrushHardness, range: 0...1)
                TextField("Hardness", value: Binding<Double>(get: { Double(session.selectionBrushHardness * 100) },
                                                             set: { session.selectionBrushHardness = $0.isFinite ? CGFloat(min(1, max(0, $0 / 100))) : 1 }),
                          format: .number.precision(.fractionLength(0)))
                    .frame(width: 42).textFieldStyle(.roundedBorder)
                    .arrowSteps(value: { Double(session.selectionBrushHardness * 100) },
                                change: { session.selectionBrushHardness = CGFloat(min(1, max(0, $0 / 100))) })
                    .unitSuffix("%")
            }
            .help("How hard the stroke's edge is: 100% selects a sharp edge, lower values fade it out toward the rim")
            HStack(spacing: 6) {
                Text("Opacity").scrubbable(sensitivity: 0.01, value: $session.selectionBrushOpacity, range: 0.01...1)
                TextField("Opacity", value: Binding<Double>(get: { Double(session.selectionBrushOpacity * 100) },
                                                            set: { session.selectionBrushOpacity = $0.isFinite ? CGFloat(min(1, max(0.01, $0 / 100))) : 1 }),
                          format: .number.precision(.fractionLength(0)))
                    .frame(width: 42).textFieldStyle(.roundedBorder)
                    .arrowSteps(value: { Double(session.selectionBrushOpacity * 100) },
                                change: { session.selectionBrushOpacity = CGFloat(min(1, max(0.01, $0 / 100))) })
                    .unitSuffix("%")
            }
            .help("The most a stroke selects: 100% selects fully, lower values select only part of the area")
        }
    }

    private var objectSelectionControls: some View {
        HStack(spacing: 12) {
            CompositorSegmentedPicker("Sample", selection: $session.objectSelectionSettings.sampleAllLayers,
                                     options: [false, true]) {
                $0 ? Text("All Layers") : Text("This Layer")
            }.fixedSize()
            .help("Analyze the active layer only, or every visible layer as shown")
            HStack(spacing: 6) {
                Text("Edge").scrubbable(sensitivity: 1, value: $session.objectSelectionSettings.edgeOffset, range: -10...10)
                TextField("Edge", value: Binding(get: { session.objectSelectionSettings.edgeOffset },
                                                 set: { session.objectSelectionSettings.edgeOffset = min(10, max(-10, $0)) }),
                          format: .number)
                    .frame(width: ToolHeaderStyle.threeDigits).textFieldStyle(.roundedBorder)
                    .arrowSteps(value: { Double(session.objectSelectionSettings.edgeOffset) },
                                change: { session.objectSelectionSettings.edgeOffset = Int(min(10, max(-10, $0.rounded()))) })
            }
            // The bar squeezes text before controls, so without this the label collapses to
            // nothing the moment a selection adds its own buttons, leaving an unlabelled number box.
            .fixedSize()
            .help("Positive values tighten the detected mask inward; negative values expand it outward")
        }
    }

    /// Expand, Contract and Feather, sharing one pixel amount (1–500, default 5); all disabled without a selection.
    private var modifyControls: some View {
        HStack(spacing: 6) {
            Text("Size").scrubbable(sensitivity: 1, value: $session.selectionModifyAmount, range: 1...500)
            TextField("Size", value: Binding(get: { session.selectionModifyAmount },
                                             set: { session.selectionModifyAmount = min(500, max(1, $0)) }),
                      format: .number)
                .frame(width: ToolHeaderStyle.threeDigits).textFieldStyle(.roundedBorder)
                .arrowSteps(value: { Double(session.selectionModifyAmount) },
                            change: { session.selectionModifyAmount = Int(min(500, max(1, $0.rounded()))) })
            ToolHeaderPill {
                ForEach(EditorSession.SelectionAmountOperation.allCases, id: \.self) { operation in
                    Button {
                        session.modifySelection(operation, by: session.selectionModifyAmount)
                    } label: {
                        SelectionModifyIcon(operation: operation).frame(width: 14, height: 14)
                    }
                    .accessibilityLabel(operation.rawValue)
                    .help("\(operation.rawValue) the selection by this many pixels")
                }
            }
        }
        .help("How many pixels to expand, contract or feather the selection by")
        .disabled(!session.canModifySelection)
    }
}

/// Header icons for changing a selection. Expand is a small outline with arrows pointing out, Contract a large
/// one with arrows pointing in, and Feather a solid square whose edge fades away.
struct SelectionModifyIcon: View {
    let operation: EditorSession.SelectionAmountOperation

    var body: some View {
        Canvas { context, size in
            let unit = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            func square(_ inset: CGFloat) -> CGRect {
                CGRect(x: inset * unit, y: inset * unit, width: (18 - inset * 2) * unit, height: (18 - inset * 2) * unit)
            }
            func stroke(_ points: [CGPoint]) {
                var path = Path()
                path.addLines(points)
                context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.4 * unit, lineCap: .round, lineJoin: .round))
            }
            /// Mirrors a top-left corner's points to all four corners.
            func corners(_ draw: ((CGFloat, CGFloat) -> CGPoint) -> Void) {
                for (flipX, flipY) in [(false, false), (true, false), (false, true), (true, true)] {
                    draw { x, y in point(flipX ? 18 - x : x, flipY ? 18 - y : y) }
                }
            }
            switch operation {
            case .expand:
                context.stroke(Path(square(6.2)), with: .foreground,
                               style: StrokeStyle(lineWidth: 1.3 * unit, dash: [1.6 * unit, 1.2 * unit]))
                corners { at in
                    stroke([at(4.3, 4.3), at(1.6, 1.6)])
                    stroke([at(1.6, 4.3), at(1.6, 1.6), at(4.3, 1.6)])
                }
            case .contract:
                context.stroke(Path(square(1.4)), with: .foreground,
                               style: StrokeStyle(lineWidth: 1.3 * unit, dash: [1.8 * unit, 1.4 * unit]))
                corners { at in
                    stroke([at(4.3, 4.3), at(7.2, 7.2)])
                    stroke([at(7.2, 4.8), at(7.2, 7.2), at(4.8, 7.2)])
                }
            case .feather:
                context.fill(Path(roundedRect: square(6), cornerRadius: 1 * unit), with: .foreground)
                var middle = context
                middle.opacity = 0.6
                middle.stroke(Path(roundedRect: square(3.8), cornerRadius: 2 * unit), with: .foreground, lineWidth: 1.3 * unit)
                var outer = context
                outer.opacity = 0.28
                outer.stroke(Path(roundedRect: square(1.4), cornerRadius: 3.4 * unit), with: .foreground, lineWidth: 1.2 * unit)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Tool-rail icon for the Polygonal Lasso: the lasso's loop and rope drawn as straight segments, in the
/// line weight of the SF Symbols beside it.
struct PolygonalLassoToolIcon: View {
    var body: some View {
        Canvas { context, size in
            let unit = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            // Laid out like the SF Symbol lasso: a wide loop, a knot below its right side, a short rope.
            var loop = Path()
            loop.addLines([point(1.2, 7.0), point(4.0, 2.4), point(11.8, 1.8), point(16.8, 5.2), point(15.6, 10.4), point(7.0, 11.6)])
            loop.closeSubpath()
            var knot = Path()
            knot.addLines([point(8.9, 10.9), point(13.3, 10.5), point(11.6, 14.5)])
            knot.closeSubpath()
            var rope = Path()
            rope.addLines([point(11.6, 14.5), point(12.9, 17.3)])
            let style = StrokeStyle(lineWidth: 1.4 * unit, lineCap: .round, lineJoin: .round)
            for part in [loop, knot, rope] { context.stroke(part, with: .foreground, style: style) }
        }
        .accessibilityHidden(true)
    }
}

/// Selection modifiers share the filter panels' floating window and control layout.
struct SelectionAmountSheet: View {
    let session: EditorSession
    let operation: EditorSession.SelectionAmountOperation
    @State private var input: String
    @FocusState private var focused: Bool

    init(session: EditorSession, operation: EditorSession.SelectionAmountOperation) {
        self.session = session
        self.operation = operation
        // The shared amount can be more than Feather accepts.
        _input = State(initialValue: String(min(session.selectionModifyAmount, operation == .feather ? 250 : 500)))
    }

    private var maximum: Int { operation == .feather ? 250 : 500 }
    private var amount: Int? {
        guard let value = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...maximum).contains(value) else { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Amount").frame(minWidth: 60, alignment: .leading)
                    .scrubbable(sensitivity: 1,
                                value: Binding<Int>(get: { amount ?? 1 }, set: { input = String($0) }),
                                range: 1...maximum)
                AppSlider(value: Binding(get: { Double(amount ?? 1) },
                                      set: { input = String(Int($0.rounded())) }),
                       in: 1...Double(maximum))
                TextField("Amount", text: $input)
                    .frame(width: 56).textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing).focused($focused)
                    .unitSuffix("px")
            }
            Text("Enter a whole number from 1 to \(maximum) px.")
                .font(.callout).foregroundStyle(.secondary)
                .opacity(amount == nil ? 1 : 0)
            Divider()
            HStack {
                Button("Cancel") { session.selectionAmountOperation = nil }
                    .configuredNativeShortcut(.escape)
                Spacer()
                Button("OK") {
                    if let amount { session.confirmSelectionAmount(amount) }
                }
                .configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
                .disabled(amount == nil)
            }
        }
        .padding(24).frame(width: 380).fixedSize()
        .onAppear { focused = true }
    }
}

struct ObjectSelectionToolIcon: View {
    var body: some View {
        Canvas { context, size in
            let unit = size.width / 18
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
            let style = StrokeStyle(lineWidth: 1.6 * unit, lineCap: .round, lineJoin: .round)
            for corners in [
                [point(2, 6), point(2, 2), point(6, 2)],
                [point(12, 2), point(16, 2), point(16, 6)],
                [point(16, 12), point(16, 16), point(12, 16)],
                [point(6, 16), point(2, 16), point(2, 12)]
            ] {
                var corner = Path()
                corner.addLines(corners)
                context.stroke(corner, with: .foreground, style: style)
            }
            var cursor = Path()
            cursor.addLines([point(7, 5), point(7, 14), point(9.6, 11.7), point(11.3, 15.3),
                             point(13.2, 14.4), point(11.5, 10.9), point(14.5, 10.9)])
            cursor.closeSubpath()
            context.fill(cursor, with: .foreground)
        }
        .accessibilityHidden(true)
    }
}
