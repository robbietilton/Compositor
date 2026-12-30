import SwiftUI

/// One effect's controls, bound to the layer that opened the panel. Changes preview on the canvas.
struct EffectsSheet: View {
    @Bindable var session: EditorSession
    let kind: LayerEffectKind

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let color = session.editingEffects.color(kind) {
                HStack {
                    Text("Color")
                    Spacer()
                    Button { session.openEffectColorPicker(kind) } label: {
                        ColorSwatch(color: Color(red: Double(color.red), green: Double(color.green), blue: Double(color.blue)))
                    }
                    .buttonStyle(.plain)
                    .help(kind.rawValue + " color")
                    .accessibilityLabel(kind.rawValue + " color")
                }
            }
            switch kind {
            case .stroke: stroke
            case .shadow: shadow
            case .colorOverlay: colorOverlay
            case .innerShadow: innerShadow
            case .outerGlow: outerGlow
            case .innerGlow: innerGlow
            case .fill: fill
            }
            Divider()
            HStack {
                Button("Cancel") { session.finishEffectsEditing(commit: false) }
                    .configuredNativeShortcut(.escape)
                Spacer()
                Button("OK") { session.finishEffectsEditing(commit: true) }
                    .configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 340).fixedSize()
        // The picker previews its working color on the layer while it is open.
        .onChange(of: session.colorPicker?.color) { _, _ in session.previewEffectColor() }
    }

    @ViewBuilder private var stroke: some View {
        if let effect = session.editingEffects.stroke {
            slider("Size", value: Binding(get: { effect.size }, set: { size in
                session.changeEffects { $0.stroke?.size = size }
            }), range: 0...20, inputRange: 0...StrokeEffect.maxSize, unit: "px")
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.stroke?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
            HStack(spacing: 10) {
                Text("Position").frame(width: 64, alignment: .leading)
                CompositorSegmentedPicker("Position", selection: Binding(get: { effect.inside }, set: { inside in
                    session.changeEffects { $0.stroke?.inside = inside }
                }),
                                         options: [false, true]) {
                    $0 ? Text("Inside") : Text("Outside")
                }.fixedSize()
                Spacer()
            }
        }
    }

    @ViewBuilder private var shadow: some View {
        if let effect = session.editingEffects.shadow {
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.shadow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
            slider("Angle", value: Binding(get: { effect.angle }, set: { angle in
                session.changeEffects { $0.shadow?.angle = angle }
            }), range: -180...180, unit: "°")
            slider("Distance", value: Binding(get: { effect.distance }, set: { distance in
                session.changeEffects { $0.shadow?.distance = distance }
            }), range: 0...100, inputRange: 0...5000, unit: "px")
            slider("Blur", value: Binding(get: { effect.blur }, set: { blur in
                session.changeEffects { $0.shadow?.blur = blur }
            }), range: 0...100, inputRange: 0...500, unit: "px")
        }
    }

    @ViewBuilder private var colorOverlay: some View {
        if let effect = session.editingEffects.colorOverlay {
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.colorOverlay?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    @ViewBuilder private var innerShadow: some View {
        if let effect = session.editingEffects.innerShadow {
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.innerShadow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
            slider("Angle", value: Binding(get: { effect.angle }, set: { angle in
                session.changeEffects { $0.innerShadow?.angle = angle }
            }), range: -180...180, unit: "°")
            slider("Distance", value: Binding(get: { effect.distance }, set: { distance in
                session.changeEffects { $0.innerShadow?.distance = distance }
            }), range: 0...50, inputRange: 0...5000, unit: "px")
            slider("Blur", value: Binding(get: { effect.blur }, set: { blur in
                session.changeEffects { $0.innerShadow?.blur = blur }
            }), range: 0...100, inputRange: 0...500, unit: "px")
        }
    }

    @ViewBuilder private var outerGlow: some View {
        if let effect = session.editingEffects.outerGlow {
            slider("Size", value: Binding(get: { effect.size }, set: { size in
                session.changeEffects { $0.outerGlow?.size = size }
            }), range: 0...100, inputRange: 0...500, unit: "px")
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.outerGlow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    @ViewBuilder private var innerGlow: some View {
        if let effect = session.editingEffects.innerGlow {
            slider("Size", value: Binding(get: { effect.size }, set: { size in
                session.changeEffects { $0.innerGlow?.size = size }
            }), range: 0...100, inputRange: 0...500, unit: "px")
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.innerGlow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    @ViewBuilder private var fill: some View {
        if let effect = session.editingEffects.fill {
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.fill?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    private func slider(_ title: String, value: Binding<CGFloat>, range: ClosedRange<CGFloat>,
                        inputRange: ClosedRange<CGFloat>? = nil, unit: String) -> some View {
        let limits = inputRange ?? range
        let setAmount: (Double) -> Void = { amount in
            guard amount.isFinite else { return }
            value.wrappedValue = min(limits.upperBound, max(limits.lowerBound, CGFloat(amount)))
        }
        return HStack(spacing: 10) {
            Text(title).frame(width: 64, alignment: .leading)
                .scrubbable(sensitivity: 1, value: value, range: limits)
            // A manually entered larger value stays intact; only the thumb is pinned
            // to the end of the slider until the user drags it again.
            AppSlider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value.wrappedValue)) },
                                  set: { value.wrappedValue = $0 }), in: range)
            TextField(title, value: Binding(get: { Double(value.wrappedValue) },
                                            set: setAmount),
                      format: .number.precision(.fractionLength(0)))
                .frame(width: 48).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .arrowSteps(value: { Double(value.wrappedValue) },
                            change: setAmount)
            // A column the same width for every unit, so all the sliders end together and the units meet OK's edge.
            Text(unit).frame(width: 16, alignment: .trailing).padding(.leading, -8)
        }
    }
}
