import SwiftUI

/// The Presets button at the top of the Camera Raw panel, named for the look in use, and its list of saved looks.
struct CameraRawPresetMenu: View {
    @Bindable var session: EditorSession
    var store: CameraRawPresetStore = .shared
    @State private var showing = false
    @State private var picked: String?

    private var current: CameraRawPreset? {
        session.cameraRawPresetSettings.flatMap { store.preset(matching: $0, picked: picked) }
    }

    /// A long name is cut, so it can't widen the panel.
    private var title: String {
        guard let name = current?.name else { return "Presets" }
        return name.count > 32 ? name.prefix(31).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.stack")
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Save these settings under a name, or apply a saved look")
        .accessibilityLabel("Presets")
        .accessibilityValue(current?.name ?? "None")
        .disabled(session.filterEdit?.committing != false)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            CameraRawPresetList(session: session, store: store, current: current?.name, picked: $picked)
        }
    }
}

/// The saved looks. Clicking one applies it and leaves the list open to try another; pointing at one shows Rename and
/// Delete, which both happen on its row. The field below them names the panel's settings as a new one.
struct CameraRawPresetList: View {
    let session: EditorSession
    let store: CameraRawPresetStore
    let current: String?
    @Binding var picked: String?

    private static let rowHeight: CGFloat = 28
    @State private var renaming: String?
    @State private var typed = ""
    @State private var newName = ""
    @State private var deleting: String?
    @State private var hovered: String?
    @State private var failure: String?
    @FocusState private var nameFocused: Bool
    @FocusState private var newNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.presets.isEmpty {
                Text("No presets yet")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: Self.rowHeight)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(store.presets) { row($0) } }
                }
                .frame(height: CGFloat(min(store.presets.count, 10)) * Self.rowHeight)
            }
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            Divider().padding(.vertical, 5)
            HStack(spacing: 6) {
                TextField("New preset name", text: $newName)
                    .focused($newNameFocused)
                    .outlinedField(focused: newNameFocused)
                    .onSubmit(save)
                    .onChange(of: newName) { failure = nil }
                Button("Save", action: save)
                    .disabled(CameraRawPresetStore.validName(newName) == nil)
                    .help("Save these settings as a preset")
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
        }
        .padding(6)
        .frame(width: 250)
        // A popover gives its first field the keyboard; most openings are to pick a look, not to type.
        .onAppear { DispatchQueue.main.async { newNameFocused = false } }
        // Clicking away keeps a name as typed, if it can be used.
        .onDisappear { finishRenaming() }
    }

    @ViewBuilder private func row(_ preset: CameraRawPreset) -> some View {
        let name = preset.name
        if renaming == name {
            nameField
        } else if deleting == name {
            HStack(spacing: 10) {
                Text("Delete “\(name)”?").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button("Cancel") { deleting = nil }
                Button("Delete") { delete(name) }.foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .rowShape(highlighted: true)
        } else {
            HStack(spacing: 6) {
                Button { apply(preset) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").opacity(current == name ? 1 : 0).frame(width: 14)
                        Text(name).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(name)
                .accessibilityAddTraits(current == name ? .isSelected : [])
                Group {
                    Button { rename(name) } label: { Image(systemName: "pencil").frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .help("Rename")
                        .accessibilityLabel("Rename \(name)")
                    Button { askToDelete(name) } label: { Image(systemName: "trash").frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .help("Delete")
                        .accessibilityLabel("Delete \(name)")
                }
                .foregroundStyle(.secondary)
                .opacity(hovered == name ? 1 : 0)
            }
            .buttonStyle(.plain)
            .rowShape(highlighted: hovered == name)
            .onHover { inside in
                if inside { hovered = name } else if hovered == name { hovered = nil }
            }
        }
    }

    private var nameField: some View {
        TextField("Name", text: $typed)
            .focused($nameFocused)
            .outlinedField(focused: nameFocused)
            .onAppear { nameFocused = true }
            .onSubmit { finishRenaming() }
            .onExitCommand { renaming = nil; failure = nil }
            .onChange(of: typed) { failure = nil }
            .padding(.horizontal, 4)
            .frame(height: Self.rowHeight)
    }

    private func apply(_ preset: CameraRawPreset) {
        guard finishRenaming() else { return }
        deleting = nil
        picked = preset.name
        Task { await session.applyCameraRawPreset(preset) }
    }

    private func save() {
        guard CameraRawPresetStore.validName(newName) != nil, finishRenaming(),
              let settings = session.cameraRawPresetSettings else { return }
        deleting = nil
        guard attempt({ try store.save(settings, as: newName) }) else { newNameFocused = true; return }
        picked = CameraRawPresetStore.validName(newName)
        newName = ""
        newNameFocused = false
    }

    private func rename(_ name: String) {
        guard finishRenaming() else { return }
        deleting = nil
        typed = name
        renaming = name
    }

    private func askToDelete(_ name: String) {
        guard finishRenaming() else { return }
        deleting = name
    }

    private func delete(_ name: String) {
        deleting = nil
        attempt { try store.delete(name) }
    }

    /// Takes the name being typed. False, saying why, when it can't be used; the field stays open to change it.
    @discardableResult private func finishRenaming() -> Bool {
        guard let old = renaming else { failure = nil; return true }
        guard attempt({ try store.rename(old, to: typed) }) else { nameFocused = true; return false }
        if picked == old { picked = CameraRawPresetStore.validName(typed) }
        renaming = nil
        return true
    }

    @discardableResult private func attempt(_ change: () throws -> Void) -> Bool {
        do { try change(); failure = nil; return true } catch { failure = error.localizedDescription; return false }
    }
}

private extension View {
    /// The layer and font searches' look: a thin accent outline while typing, in place of the system's thick focus ring.
    func outlinedField(focused: Bool) -> some View {
        let box = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return textFieldStyle(.plain)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: box)
            .overlay { box.strokeBorder(focused ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: 1) }
    }

    func rowShape(highlighted: Bool) -> some View {
        padding(.horizontal, 6)
            .frame(height: 28)
            .contentShape(Rectangle())
            .background(highlighted ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
