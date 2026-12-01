import SwiftUI

/// Typed text for one Camera Raw number. The field and OK both read this object, so a click on OK
/// sees the characters that are on screen even when the formatter has not committed them.
final class CameraRawNumberHolder {
    var text = ""
    var value = 0.0
    var range: ClosedRange<Double> = 0...1
    var decimals = 0
    var onCommit: (Double) -> Void = { _ in }
    var show: (String) -> Void = { _ in }

    /// Commits a valid typed number, or puts the field back to the last valid one.
    func flush() {
        switch CameraRawNumberDraft.resolve(text: text, current: value, range: range, decimals: decimals) {
        case .unchanged, .revert:
            let shown = CameraRawNumberDraft.format(value, decimals: decimals)
            text = shown
            show(shown)
        case .apply(let number):
            let shown = CameraRawNumberDraft.format(number, decimals: decimals)
            text = shown
            show(shown)
            onCommit(number)
        }
    }
}

/// The number next to a Camera Raw slider. Return, Tab, focus loss, and OK all flush a valid number
/// into the model. Invalid text is put back to the last valid value.
struct CameraRawNumberField: View {
    var title: String
    var value: Double
    var range: ClosedRange<Double>
    var decimals: Int
    var width: CGFloat = 56
    var monospaced = false
    var help: String = ""
    var inputs: CameraRawNumericInputs?
    var onCommit: (Double) -> Void

    @State private var fieldID = UUID()
    @State private var text = ""
    @State private var holder = CameraRawNumberHolder()
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: Binding(get: { text }, set: { newValue in
            text = newValue
            holder.text = newValue
            sync()
        }))
        .focused($focused)
        .frame(width: width)
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.trailing)
        .font(monospaced ? .system(size: 10, design: .monospaced) : nil)
        .help(help)
        .onSubmit { sync(); holder.flush() }
        .onAppear {
            let shown = CameraRawNumberDraft.format(value, decimals: decimals)
            text = shown
            holder.text = shown
            holder.show = { shown in text = shown }
            sync()
            inputs?.register(fieldID) { holder.flush() }
        }
        .onDisappear { inputs?.unregister(fieldID) }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { sync(); holder.flush() }
        }
        .onChange(of: value) { _, newValue in
            holder.value = newValue
            if !focused {
                let shown = CameraRawNumberDraft.format(newValue, decimals: decimals)
                text = shown
                holder.text = shown
            }
        }
    }

    private func sync() {
        holder.value = value
        holder.range = range
        holder.decimals = decimals
        holder.onCommit = onCommit
    }

}
