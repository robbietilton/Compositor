import UIKit

/// The Layers panel, as the Mac's: how many layers there are, the active layer's blend mode and opacity, the layers
/// top first with their visibility, thumbnails and masks, and the buttons that add and delete them. A long press on a
/// layer opens the Mac's menu for it; dragging it moves it, above another layer or into a folder.
final class LayersPanelView: UIView, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    var session: EditorSession? {
        didSet {
            guard session !== oldValue else { return }
            // Another tab's layers: none of this one's rows carry over.
            rows = []
            rowsByID = [:]
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            dataSource.apply(snapshot, animatingDifferences: false)
            setNeedsUpdateProperties()
        }
    }
    /// A project is opening in the tab: it has no layers yet, but isn't waiting for any to be made.
    var isOpening = false { didSet { if isOpening != oldValue { setNeedsUpdateProperties() } } }
    /// Shows the rename prompt.
    weak var presenter: UIViewController?
    /// Whether the window can show it now: not while it shows anything else, nor while an export
    /// is under way, as its commands that show something wait then. Asked the moment Rename… is chosen, as a menu's
    /// choice comes once the menu has gone, before the window looks again; Rename… is dimmed in a menu made meanwhile.
    var canPresent: () -> Bool = { true }

    static let width: CGFloat = 252

    private let count = UILabel()
    private let blend = PopUpButton()
    private let opacity = SliderField(caption: "Opacity", unit: "%", sliderRange: 0...1, fieldRange: 0...1, fieldScale: 100,
                                      sensitivity: 0.01, sliderWidth: nil)
    private lazy var list = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!
    private let empty = UIStackView()
    private let emptyDetail = UILabel()
    private let dropLine = UIView()
    private let dropFolder = UIView()
    private var footer: [(button: UIButton, enabled: (EditorSession) -> Bool)] = []

    /// A layer's row as last shown; one that differs from the next is drawn again.
    fileprivate struct Row: Equatable {
        let layer: ImageLayer
        let depth: Int
        let visible: Bool
        let selected: Bool
        /// Whether the row's picture or its mask's is the paint target: outlined, as on the Mac.
        let target: Target?
        let collapsed: Bool
        let enabled: Bool
        let canvas: CGSize
        let clippedTo: String?
        /// The layer's effect that's selected, highlighted in place of the layer, as on the Mac.
        let effect: LayerEffectKind?
        var id: UUID { layer.id }
        enum Target { case image, mask }
    }
    private var rows: [Row] = []
    private var rowsByID: [UUID: Row] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        let title = UILabel()
        title.text = "Layers"
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .tertiaryLabel
        let header = OptionControls.row([title, UIView(), count])

        blend.accessibilityLabel = "Blend mode"
        blend.onChoose = { [weak self] name in
            guard let mode = LayerBlendMode(rawValue: name) else { return }
            self?.session?.setLayerBlendMode(mode)
        }
        blend.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let blendRow = OptionControls.row([OptionControls.caption("Blend", color: .secondaryLabel), blend])
        opacity.arrowStep = 1
        opacity.onStart = { [weak self] in self?.session?.beginOpacityEdit() }
        opacity.onChange = { [weak self] in self?.session?.setLayerOpacity($0) }
        opacity.onFinish = { [weak self] in self?.session?.finishOpacityEdit() }
        opacity.onCommit = { [weak self] in self?.session?.canvasFocusRequest += 1 }
        let appearance = UIStackView(arrangedSubviews: [blendRow, opacity])
        appearance.axis = .vertical
        appearance.spacing = 10

        list.backgroundColor = .clear
        list.delegate = self
        list.dragDelegate = self
        list.dropDelegate = self
        list.dragInteractionEnabled = true
        list.accessibilityIdentifier = "layersList"
        let registration = UICollectionView.CellRegistration<LayerRowCell, UUID> { [weak self] cell, _, id in
            guard let self, let session = self.session, let row = self.rowsByID[id] else { return }
            cell.configure(row, session: session)
            cell.onRename = { [weak self] in self?.rename(id) }
            cell.onEditAdjustment = { [weak self] in self?.editAdjustment(id) }
            cell.onEditText = { [weak self] in self?.editText(id) }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: list) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        for indicator in [dropLine, dropFolder] {
            indicator.isHidden = true
            indicator.isUserInteractionEnabled = false
            indicator.layer.zPosition = 10
            list.addSubview(indicator)
        }
        dropLine.backgroundColor = .tintColor
        dropLine.layer.cornerRadius = 1
        dropFolder.layer.borderColor = UIColor.tintColor.cgColor
        dropFolder.layer.borderWidth = 2
        dropFolder.layer.cornerRadius = 8

        let emptyIcon = UIImageView(image: UIImage(systemName: "square.3.layers.3d",
                                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .light)))
        emptyIcon.tintColor = .secondaryLabel
        let emptyTitle = UILabel()
        emptyTitle.text = "No layers yet"
        emptyTitle.font = .preferredFont(forTextStyle: .callout).withWeight(.medium)
        emptyTitle.textColor = .secondaryLabel
        emptyDetail.font = .preferredFont(forTextStyle: .caption1)
        emptyDetail.textColor = .secondaryLabel
        emptyDetail.numberOfLines = 0
        emptyDetail.textAlignment = .center
        for view in [emptyIcon, emptyTitle, emptyDetail] as [UIView] { empty.addArrangedSubview(view) }
        empty.axis = .vertical
        empty.alignment = .center
        empty.spacing = 10

        let footerRow = UIStackView()
        footerRow.alignment = .center
        func footerButton(_ symbol: String, _ label: String, help: String? = nil, hint: String? = nil, enabled: @escaping (EditorSession) -> Bool,
                          action: ((EditorSession) -> Void)?) -> UIButton {
            var configuration = UIButton.Configuration.plain()
            configuration.image = UIImage(systemName: symbol)
            configuration.baseForegroundColor = .secondaryLabel
            let button = UIButton(configuration: configuration)
            button.accessibilityLabel = label
            button.setHelp(help ?? label, hint: hint)
            button.widthAnchor.constraint(equalToConstant: 40).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            if let action {
                button.addAction(UIAction { [weak self] _ in if let session = self?.session { action(session) } }, for: .primaryActionTriggered)
            }
            footer.append((button, enabled))
            return button
        }
        let add = footerButton("plus.square", "New blank layer", enabled: { $0.canEditLayers }) { $0.addBlankLayer() }
        let group = footerButton("folder.badge.plus", "New folder", enabled: { $0.canEditLayers }) { $0.groupSelectedLayers() }
        let mask = footerButton("rectangle.inset.filled", "Add layer mask",
                                enabled: { $0.canEditMask && $0.activeLayer?.mask == nil }) { $0.addMask(revealing: true) }
        // The Mac's effects, each opening its panel; its help, as the Mac's has it.
        let effects = footerButton("sparkles", "Layer effects", help: "Add layer effect", hint: "Adds a layer effect.",
                                   enabled: { $0.canEditEffects }, action: nil)
        effects.menu = UIMenu(children: LayerEffectKind.allCases.map { kind in
            UIAction(title: kind.rawValue + "…") { [weak self] _ in self?.session?.addEffect(kind) }
        })
        effects.showsMenuAsPrimaryAction = true
        let adjustments = footerButton("circle.lefthalf.filled", "New adjustment layer", enabled: { $0.canEditLayers && $0.document != nil },
                                       action: nil)
        // The Mac's list, titled and grouped as its Layers panel has them: the Image menu's adjustments, then the Filter
        // menu's filters. A kind the iPad has no editor for yet is listed dimmed, as the Layer menu lists it; Invert has
        // nothing to set.
        adjustments.menu = UIMenu(children: [AdjustmentKind.imageAdjustments, AdjustmentKind.filters].map { group in
            UIMenu(options: .displayInline, children: group.map { kind in
                UIAction(title: kind.rawValue, attributes: AdjustmentEditors.kinds.contains(kind) || !kind.isEditable ? [] : .disabled) {
                    [weak self] _ in self?.session?.addAdjustment(kind)
                }
            })
        })
        adjustments.showsMenuAsPrimaryAction = true
        let delete = footerButton("trash", "Delete", enabled: { $0.canEditLayers && $0.activeLayer != nil }) { $0.deleteLayerOrMask() }
        for view in [add, group, mask, effects, adjustments, UIView(), delete] as [UIView] { footerRow.addArrangedSubview(view) }

        let lines = (0..<3).map { _ in EditorWindowController.separator(vertical: false) }
        for view in [header, lines[0], appearance, lines[1], list, empty, lines[2], footerRow] as [UIView] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            lines[0].topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            appearance.topAnchor.constraint(equalTo: lines[0].bottomAnchor, constant: 12),
            appearance.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), appearance.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            lines[1].topAnchor.constraint(equalTo: appearance.bottomAnchor, constant: 12),
            list.topAnchor.constraint(equalTo: lines[1].bottomAnchor),
            list.leadingAnchor.constraint(equalTo: leadingAnchor), list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.bottomAnchor.constraint(equalTo: lines[2].topAnchor),
            empty.centerYAnchor.constraint(equalTo: list.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            footerRow.topAnchor.constraint(equalTo: lines[2].bottomAnchor),
            footerRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), footerRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            footerRow.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
        ] + lines.flatMap { [$0.leadingAnchor.constraint(equalTo: leadingAnchor), $0.trailingAnchor.constraint(equalTo: trailingAnchor)] })
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func layout() -> UICollectionViewLayout {
        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.showsSeparators = false
        configuration.backgroundColor = .clear
        return UICollectionViewCompositionalLayout.list(using: configuration)
    }

    // MARK: Following the editor

    override func updateProperties() {
        super.updateProperties()
        guard let session else { return }
        let layers = session.document?.layers ?? []
        count.text = "\(layers.count)"
        let active = session.activeLayer
        blend.show(LayerBlendMode.groups.map { $0.map(\.rawValue) }, chosen: (active.map { session.displayedBlendMode(for: $0) } ?? .normal).rawValue)
        blend.isEnabled = session.canEditAppearance
        opacity.show(active?.opacity ?? 1)
        opacity.isEnabled = session.canEditOpacity
        for (button, enabled) in footer { button.isEnabled = enabled(session) }
        let deleteTitle = session.selectedEffect != nil ? "Delete selected effect" : session.isMaskSelected ? "Delete layer mask"
            : session.selectedLayerIDs.count > 1 ? "Delete selected layers" : "Delete selected layer"
        footer.last?.button.accessibilityLabel = deleteTitle
        footer.last?.button.setHelp(deleteTitle, hint: nil)

        empty.isHidden = !layers.isEmpty || session.document == nil && isOpening
        emptyDetail.text = session.document == nil ? "Create a canvas or import an image." : "Import an image or add a blank layer."
        show(rows(of: session))
    }

    private func rows(of session: EditorSession) -> [Row] {
        let byID = Dictionary(uniqueKeysWithValues: (session.document?.layers ?? []).map { ($0.id, $0) })
        let enabled = session.canEditLayers
        let canvas = session.document?.size ?? CGSize(width: 1, height: 1)
        let single = session.selectedLayerIDs.count == 1
        return session.layerRows.compactMap { entry in
            guard let layer = byID[entry.layer.id] else { return nil }
            let target: Row.Target? = single && session.activeLayerID == layer.id ? (session.isMaskSelected ? .mask : .image) : nil
            return Row(layer: layer, depth: entry.depth, visible: entry.visible,
                       selected: session.selectedEffect == nil && session.selectedLayerIDs.contains(layer.id),
                       target: target, collapsed: session.collapsedGroupIDs.contains(layer.id), enabled: enabled, canvas: canvas,
                       clippedTo: layer.maskSourceID.map { source in byID[source]?.name ?? "Missing source" },
                       effect: session.selectedEffect.flatMap { $0.layerID == layer.id ? $0.kind : nil })
        }
    }

    private func show(_ next: [Row]) {
        let old = rows
        rows = next
        rowsByID = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(next.map(\.id))
        let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let changed = next.filter { row in oldByID[row.id].map { $0 != row } ?? false }.map(\.id)
        snapshot.reconfigureItems(changed)
        let reordered = old.map(\.id) != next.map(\.id)
        guard reordered || !changed.isEmpty else { return }
        dataSource.apply(snapshot, animatingDifferences: reordered && !old.isEmpty && window != nil)
    }

    /// Where an editor beside this panel points to show what it edits: the row of `effect` on `layerID`, or with none,
    /// the layer's own row, above its effects'; at the row's middle, kept within the part of the list that shows, on the
    /// panel's leading edge. Nil while the layer has no row.
    func pointer(to layerID: UUID, effect: LayerEffectKind? = nil) -> CGRect? {
        updatePropertiesIfNeeded()
        layoutIfNeeded()
        list.layoutIfNeeded()
        guard let indexPath = dataSource.indexPath(for: layerID),
              var row = list.layoutAttributesForItem(at: indexPath)?.frame else { return nil }
        row.size.height = LayerRowCell.height
        if let effect, let cell = list.cellForItem(at: indexPath) as? LayerRowCell {
            cell.layoutIfNeeded()
            if let frame = cell.frame(of: effect) { row = list.convert(frame, from: cell.contentView) }
        }
        let shows = list.bounds
        let y = convert(CGPoint(x: 0, y: min(max(row.midY, shows.minY), shows.maxY)), from: list).y
        return CGRect(x: 0, y: y.rounded(), width: 1, height: 1)
    }

    // MARK: Selecting

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        // The editor holds the selection; a tap goes to it (see `LayerRowCell`), and the rows draw what it says.
        false
    }

    fileprivate static func select(_ id: UUID, in session: EditorSession, rows: [UUID], modifiers: UIKeyModifierFlags) {
        if modifiers.contains(.command) {
            var ids = session.selectedLayerIDs
            if ids.contains(id), ids.count > 1 { ids.remove(id) } else { ids.insert(id) }
            session.selectLayers(ids, primary: ids.contains(id) ? id : session.activeLayerID)
        } else if modifiers.contains(.shift), let anchor = session.activeLayerID.flatMap({ rows.firstIndex(of: $0) }),
                  let index = rows.firstIndex(of: id) {
            session.selectLayers(Set(rows[min(anchor, index)...max(anchor, index)]), primary: id)
        } else if session.selectedLayerIDs == [id] {
            // A tap on the row of the one selected layer targets the layer itself, even when its mask was the target,
            // so transforming then moves layer and mask together.
            if session.isMaskSelected {
                session.commitTransform()
                session.selectLayerTarget(id, mask: false)
            }
        } else {
            session.selectLayers([id], primary: id)
        }
    }

    /// Asks for layer `id`'s new name, and names it so.
    func rename(_ id: UUID) {
        guard canPresent(), let session, session.canEditLayers, let layer = session.document?.layers.first(where: { $0.id == id }),
              let presenter else { return }
        let alert = UIAlertController(title: "Rename Layer", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = layer.name
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak session, weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, name != layer.name else { return }
            session?.renameLayer(id, to: name)
        })
        presenter.present(alert, animated: true)
    }

    // MARK: The layer's menu

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let session, let indexPath = indexPaths.first, let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        // As on the Mac, an effect pressed is selected, so the menu deletes it; otherwise the row pressed becomes the
        // selection unless it's already part of it.
        if let cell = collectionView.cellForItem(at: indexPath) as? LayerRowCell,
           let kind = cell.effect(at: cell.contentView.convert(point, from: collectionView)) {
            session.selectEffect(kind, on: id)
        } else {
            session.effectSelection = nil
            if !session.selectedLayerIDs.contains(id) { session.selectLayerTarget(id, mask: false) }
            else if session.activeLayerID != id { session.selectLayers(session.selectedLayerIDs, primary: id) }
        }
        return UIContextMenuConfiguration(identifier: id as NSUUID, previewProvider: nil) { [weak self] _ in
            self?.menu(for: id, in: session)
        }
    }

    /// An adjustment layer's editor, as a double click on its thumbnail opens it on the Mac, for the kinds the iPad has one
    /// for.
    private func editAdjustment(_ id: UUID) {
        guard let session, session.canEditLayers,
              let kind = session.document?.layers.first(where: { $0.id == id })?.adjustment?.kind,
              AdjustmentEditors.kinds.contains(kind) else { return }
        session.selectLayer(id)
        session.adjustmentEditingID = id
    }

    /// A text layer's text, opened for typing, as a double click on its thumbnail opens it on the Mac.
    private func editText(_ id: UUID) {
        guard let session else { return }
        session.selectLayer(id)
        session.editActiveText()
    }

    /// The Mac's menu for a layer's row, in its order.
    func menu(for id: UUID, in session: EditorSession) -> UIMenu {
        let layer = session.activeLayer
        func action(_ title: String, _ symbol: String? = nil, enabled: Bool, destructive: Bool = false,
                    _ perform: @escaping (EditorSession) -> Void) -> UIAction {
            var attributes: UIMenuElement.Attributes = enabled ? [] : .disabled
            if destructive { attributes.insert(.destructive) }
            return UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) }, attributes: attributes) { [weak session] _ in
                if let session { perform(session) }
            }
        }
        let editable = session.canEditLayers && layer != nil
        let deleteTitle = session.selectedEffect.map { "Delete " + $0.kind.rawValue }
            ?? (session.isMaskSelected && layer?.mask != nil ? "Delete Mask"
                : session.selectedLayerIDs.count > 1 ? "Delete Selected Layers" : "Delete Layer")
        let adjustment = session.document?.layers.first { $0.id == id }?.adjustment
        let basics = UIMenu(options: .displayInline, children: (adjustment == nil ? [] : [
            action("Edit Adjustment…", "slider.horizontal.3", enabled: editable && AdjustmentEditors.kinds.contains(adjustment!.kind)) {
                [weak self] _ in self?.editAdjustment(id)
            },
        ]) + [
            action("Duplicate Layer", "plus.square.on.square", enabled: editable) { $0.duplicateActiveLayer() },
            action("Rename…", "pencil", enabled: editable && session.selectedLayerIDs.count == 1 && canPresent()) { [weak self] _ in
                self?.rename(id)
            },
            action(deleteTitle, "trash", enabled: editable, destructive: true) { $0.deleteLayerOrMask() },
        ])
        var arranging: [UIMenuElement] = [
            action(layer?.maskSourceID != nil ? "Release Clipping Mask" : "Create Clipping Mask",
                   enabled: session.activeLayerID.map { session.canToggleClippingMask($0) } ?? false) { session in
                if let id = session.activeLayerID { session.toggleClippingMask(id) }
            },
            action("Group Selected Layers", "folder.badge.plus",
                   enabled: session.canEditLayers && (session.document?.layers.count ?? 0) < 10_000 && !session.selectedLayerIDs.isEmpty) {
                $0.groupSelectedLayers()
            },
        ]
        // A folder can be ungrouped: its layers stay where they are, and the folder goes.
        if layer?.isGroup == true {
            arranging.append(action("Ungroup Layers", enabled: session.canUngroupLayers) { $0.ungroupLayers() })
        }
        arranging.append(action("Move Out of Folder", enabled: session.canEditLayers && layer?.parentID != nil) { $0.moveActiveLayerOutOfGroup() })
        arranging.append(action(session.mergeTitle, enabled: session.canMergeLayers) { $0.mergeLayers() })
        // Convert to 16-Bit, or to 8-Bit on a 16-bit or HDR layer, which the iPad doesn't do yet, listed as on the Mac,
        // dimmed; an HDR layer can go to 16 bits as well as to 8.
        if layer?.asset?.isHDR == true { arranging.append(action("Convert to 16-Bit", enabled: false) { _ in }) }
        arranging.append(action(layer?.asset?.deep == nil ? "Convert to 16-Bit" : "Convert to 8-Bit", enabled: false) { _ in })
        let hasMask = layer?.mask != nil
        let canAddMask = session.canEditMask && !hasMask
        let addMask: UIMenuElement = canAddMask
            ? UIMenu(title: "Add Mask", image: UIImage(systemName: "rectangle.inset.filled"), children: [
                action("Reveal All (White)", enabled: true) { $0.selectLayerTarget(id, mask: false); $0.addMask(revealing: true) },
                action("Hide All (Black)", enabled: true) { $0.selectLayerTarget(id, mask: false); $0.addMask(revealing: false) },
            ])
            : action("Add Mask", "rectangle.inset.filled", enabled: false) { _ in }
        let masks = UIMenu(options: .displayInline, children: [
            addMask,
            action(layer?.mask?.isEnabled == false ? "Enable Mask" : "Disable Mask", enabled: session.canEditMask && hasMask) {
                $0.selectLayerTarget(id, mask: false)
                $0.toggleLayerMask()
            },
            action("Delete Mask", enabled: session.canEditMask && hasMask) {
                $0.selectLayerTarget(id, mask: false)
                $0.deleteLayerMask()
            },
            action(layer?.mask?.isLinked == false ? "Link Mask" : "Unlink Mask",
                   enabled: session.canEditLayers && hasMask && layer?.isGroup == false && layer?.adjustment == nil) { session in
                if let id = session.activeLayerID { session.toggleMaskLink(id) }
            },
        ])
        let visibility = action(layer?.isVisible == false ? "Show Layer" : "Hide Layer", layer?.isVisible == false ? "eye" : "eye.slash",
                                enabled: editable) { session in
            if let id = session.activeLayerID { session.toggleLayerVisibility(id) }
        }
        return UIMenu(children: [basics, UIMenu(options: .displayInline, children: arranging), masks,
                                 UIMenu(options: .displayInline, children: [visibility])])
    }

    // MARK: Moving layers

    /// An effect dragged from its row, to copy onto the layer it's dropped on.
    struct EffectDrag {
        let layerID: UUID
        let kind: LayerEffectKind
    }
    /// The effect's row a drag lifted, in its cell, so the drag shows that row alone.
    private var liftedEffect: (indexPath: IndexPath, frame: CGRect)?

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning dragSession: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        liftedEffect = nil
        guard let session, session.canEditLayers, let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
        // From an effect's row, the effect alone, to copy onto another layer, as the Mac's Option-drag copies it: a touch
        // has no Option, and the Mac's effect rows don't move their layer either.
        if let cell = collectionView.cellForItem(at: indexPath) as? LayerRowCell,
           let kind = cell.effect(at: cell.contentView.convert(dragSession.location(in: collectionView), from: collectionView)),
           let frame = cell.frame(of: kind) {
            let item = UIDragItem(itemProvider: NSItemProvider())
            item.localObject = EffectDrag(layerID: id, kind: kind)
            liftedEffect = (indexPath, frame)
            return [item]
        }
        // The row dragged brings the other selected rows along when it's one of them, as on the Mac.
        let ids = dragged(session.selectedLayerIDs.contains(id) ? session.selectedLayerIDs : [id], in: session)
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = ids
        return [item]
    }

    /// Every layer being dragged, in the order the list shows them, leaving out anything inside a dragged folder,
    /// which the folder brings along itself.
    private func dragged(_ ids: Set<UUID>, in session: EditorSession) -> [UUID] {
        let carried = ids.reduce(into: Set<UUID>()) { $0.formUnion(session.descendantIDs(of: $1)) }
        return session.layerRows.map(\.layer.id).filter { ids.contains($0) && !carried.contains($0) }
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let liftedEffect, liftedEffect.indexPath == indexPath else { return nil }
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: liftedEffect.frame.insetBy(dx: 4, dy: 0), cornerRadius: 6)
        return parameters
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) { liftedEffect = nil }

    private func draggedIDs(_ dropSession: UIDropSession) -> [UUID]? {
        guard dropSession.localDragSession != nil, dropSession.items.count == 1 else { return nil }
        return dropSession.items.first?.localObject as? [UUID]
    }

    private func draggedEffect(_ dropSession: UIDropSession) -> EffectDrag? {
        guard dropSession.localDragSession != nil, dropSession.items.count == 1 else { return nil }
        return dropSession.items.first?.localObject as? EffectDrag
    }

    /// The row an effect dropped at `point` goes onto: the layer under it, when the effect can be copied there, as on
    /// the Mac.
    private func effectTarget(for effect: EffectDrag, at point: CGPoint) -> Int? {
        guard let session, let indexPath = list.indexPathForItem(at: point), rows.indices.contains(indexPath.item),
              session.canCopyEffect(effect.kind, from: effect.layerID, to: rows[indexPath.item].id) else { return nil }
        return indexPath.item
    }

    /// Where a drop of `ids` at `point` goes, as the Mac's list places it: above the row it's over (or below, past the
    /// row's middle), into a folder over a folder's middle, and in the gaps under a folder's last layer and over the top
    /// of a clipping group, the way nearer the row it goes with.
    private func dropTarget(at point: CGPoint, for ids: [UUID]) -> LayerDropTarget {
        LayerDropTarget.at(point.y, rows: rows.map(\.layer), frame: { [list] in
            list.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame ?? .zero
        }, dragging: ids)
    }

    private func accepts(_ ids: [UUID], at target: LayerDropTarget) -> Bool {
        guard let session, session.canEditLayers, !ids.isEmpty else { return false }
        let parent = target.intoFolder ? rows[target.row].id
            : target.bottomOf ?? (rows.indices.contains(target.row) ? rows[target.row].layer.parentID : nil)
        return ids.allSatisfy { session.canPlaceLayer($0, in: parent) }
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate dropSession: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        // An effect goes onto the layer it's over, outlined as a folder taking layers is.
        if let effect = draggedEffect(dropSession) {
            guard let row = effectTarget(for: effect, at: dropSession.location(in: list)) else {
                showDropTarget(nil)
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            showDropTarget(LayerDropTarget(row: row, intoFolder: true))
            return UICollectionViewDropProposal(operation: .copy, intent: .unspecified)
        }
        guard let ids = draggedIDs(dropSession),
              case let target = dropTarget(at: dropSession.location(in: list), for: ids), accepts(ids, at: target) else {
            showDropTarget(nil)
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        showDropTarget(target)
        return UICollectionViewDropProposal(operation: .move, intent: .unspecified)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        showDropTarget(nil)
        if let effect = draggedEffect(coordinator.session) {
            guard let row = effectTarget(for: effect, at: coordinator.session.location(in: list)) else { return }
            session?.copyEffect(effect.kind, from: effect.layerID, to: rows[row].id)
            return
        }
        guard let ids = draggedIDs(coordinator.session),
              case let target = dropTarget(at: coordinator.session.location(in: list), for: ids), accepts(ids, at: target) else { return }
        place(ids, at: target)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) { showDropTarget(nil) }
    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) { showDropTarget(nil) }

    /// A line where the layers will go, or an outline around the folder they'll go into or the layer an effect will go
    /// onto, as the Mac's list shows.
    private func showDropTarget(_ target: LayerDropTarget?) {
        dropLine.isHidden = target == nil || target?.intoFolder == true
        dropFolder.isHidden = target?.intoFolder != true
        guard let target, !rows.isEmpty else { return }
        let frame = { (row: Int) in self.list.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame ?? .zero }
        if target.intoFolder {
            dropFolder.frame = frame(target.row).insetBy(dx: 4, dy: 1)
        } else {
            // Indented to the depth the layers would land at, in line with the layers there: inside a folder, or
            // clipped.
            let y = target.row < rows.count ? frame(target.row).minY : frame(rows.count - 1).maxY
            let indent = 8 + CGFloat(min(target.depth(among: rows.map(\.layer)), 8)) * 20
            dropLine.frame = CGRect(x: indent, y: y - 1, width: list.bounds.width - indent - 8, height: 2)
        }
    }

    /// Moves the layers to the drop: above the row, into the folder, to the bottom of a folder, or to the bottom, and
    /// over the top of a clipping group, clipped or not as the drop says. The layers that moved stay selected, so they
    /// can be dragged on together.
    @discardableResult private func place(_ ids: [UUID], at target: LayerDropTarget) -> Bool {
        guard let session else { return false }
        let row = target.row, intoFolder = target.intoFolder
        // Where the drop lands is worked out once: each layer placed shifts the rows beneath it.
        let current = session.layerRows
        let parent: UUID?, above: UUID?, atBottom: Bool
        if intoFolder {
            parent = rows[row].id; above = nil; atBottom = false
        } else if let folder = target.bottomOf {
            parent = folder; above = nil; atBottom = true
        } else if row >= current.count {
            parent = nil; above = nil; atBottom = true
        } else {
            let target = current[row].layer
            parent = target.parentID; above = target.id; atBottom = false
        }
        // Dropped above a layer (or at the very bottom) the last one placed ends up nearest it, so they go in from the
        // top down; dropped into a folder each lands on top, so they go in from the bottom up.
        let order = intoFolder ? Array(ids.reversed()) : ids
        session.beginEdit(ids.count > 1 ? "Move Layers" : "Move Layer")
        var placed: [UUID] = []
        for id in order {
            if session.placeLayer(id, in: parent, above: above, atBottom: atBottom) { placed.append(id) }
        }
        // Over the top of a clipping group, the drop said which side: joining the group, or above it, unclipped.
        if target.clippedTo != nil || target.unclipped {
            for id in placed {
                guard let index = session.document?.layers.firstIndex(where: { $0.id == id }),
                      session.document?.layers[index].isGroup == false else { continue }
                session.document?.layers[index].maskSourceID = target.clippedTo
            }
        }
        if !placed.isEmpty { session.selectLayers(Set(ids), primary: ids.first) }
        session.endEdit()
        return !placed.isEmpty
    }
}

/// A layer's row: its visibility, the folder's disclosure, its picture framed by the canvas, its mask and the link
/// between them, its name and size, and its effects under it, as the Mac's rows are.
final class LayerRowCell: UICollectionViewCell, UIGestureRecognizerDelegate {
    static let height: CGFloat = 56
    static let effectHeight: CGFloat = 28

    var onRename: () -> Void = {}
    /// A double tap on an adjustment layer's thumbnail or its mask's.
    var onEditAdjustment: () -> Void = {}
    /// A double tap on a text layer's thumbnail or its mask's.
    var onEditText: () -> Void = {}
    private weak var session: EditorSession?
    private(set) var layerID: UUID?
    private var rowIDs: () -> [UUID] = { [] }
    /// The effects listed under the layer, in their rows' order.
    private var effectKinds: [LayerEffectKind] = []

    private let background = UIView()
    private let eye = UIButton(configuration: .plain())
    private let disclosure = UIButton(configuration: .plain())
    private let thumbnail = ThumbnailControl()
    private let link = UIButton(configuration: .plain())
    private let maskThumbnail = ThumbnailControl()
    private let maskOff = UILabel()
    private let name = UILabel()
    private let detail = UILabel()
    private let effects = UIStackView()
    private var indentation: NSLayoutConstraint!
    private var thumbnailSize: [NSLayoutConstraint] = []
    private var maskSize: [NSLayoutConstraint] = []
    private var maskSlotWidth: NSLayoutConstraint!
    private var maskGap: NSLayoutConstraint!
    private var height: NSLayoutConstraint!
    private var thumbnailKey: ThumbnailKey?
    private var maskKey: ThumbnailKey?

    override init(frame: CGRect) {
        super.init(frame: frame)
        background.layer.cornerRadius = 8
        background.layer.cornerCurve = .continuous
        background.isUserInteractionEnabled = false
        eye.configuration?.baseForegroundColor = .secondaryLabel
        eye.addAction(UIAction { [weak self] _ in self?.perform { $0.toggleLayerVisibility($1) } }, for: .primaryActionTriggered)
        disclosure.configuration?.baseForegroundColor = .secondaryLabel
        disclosure.configuration?.contentInsets = .zero
        disclosure.addAction(UIAction { [weak self] _ in self?.perform { $0.toggleGroupExpansion($1) } }, for: .primaryActionTriggered)
        thumbnail.addAction(UIAction { [weak self] _ in self?.perform { $0.selectLayerTarget($1, mask: false) } }, for: .primaryActionTriggered)
        maskThumbnail.addAction(UIAction { [weak self] _ in self?.perform { $0.selectLayerTarget($1, mask: true) } }, for: .primaryActionTriggered)
        link.configuration?.baseForegroundColor = .secondaryLabel
        link.configuration?.contentInsets = .zero
        // The chain symbol runs corner to corner; turned 45° counterclockwise it stands upright in the narrow gap.
        link.transform = CGAffineTransform(rotationAngle: -.pi / 4)
        link.addAction(UIAction { [weak self] _ in self?.perform { $0.toggleMaskLink($1) } }, for: .primaryActionTriggered)
        maskOff.text = "╱"
        maskOff.font = .systemFont(ofSize: 32, weight: .medium)
        maskOff.textColor = .systemRed
        maskOff.isUserInteractionEnabled = false
        name.font = .systemFont(ofSize: 14)
        name.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabel
        detail.lineBreakMode = .byTruncatingTail
        effects.axis = .vertical

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        for gesture in [tap, doubleTap] {
            gesture.delegate = self
            contentView.addGestureRecognizer(gesture)
        }

        let thumbnailSlot = UILayoutGuide(), maskSlot = UILayoutGuide()
        contentView.addLayoutGuide(thumbnailSlot)
        contentView.addLayoutGuide(maskSlot)
        for view in [background, eye, disclosure, thumbnail, link, maskThumbnail, maskOff, name, detail, effects] as [UIView] {
            contentView.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let middle = Self.height / 2
        indentation = disclosure.leadingAnchor.constraint(equalTo: eye.trailingAnchor)
        maskSlotWidth = maskSlot.widthAnchor.constraint(equalToConstant: 0)
        maskGap = maskSlot.leadingAnchor.constraint(equalTo: thumbnailSlot.trailingAnchor, constant: 5)
        thumbnailSize = [thumbnail.widthAnchor.constraint(equalToConstant: 36), thumbnail.heightAnchor.constraint(equalToConstant: 36)]
        maskSize = [maskThumbnail.widthAnchor.constraint(equalToConstant: 30), maskThumbnail.heightAnchor.constraint(equalToConstant: 30)]
        height = contentView.heightAnchor.constraint(equalToConstant: Self.height)
        height.priority = .init(999)
        NSLayoutConstraint.activate([
            height,
            background.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            background.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            background.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            background.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
            eye.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            eye.centerYAnchor.constraint(equalTo: contentView.topAnchor, constant: middle),
            eye.widthAnchor.constraint(equalToConstant: 32), eye.heightAnchor.constraint(equalToConstant: 44),
            indentation,
            disclosure.centerYAnchor.constraint(equalTo: contentView.topAnchor, constant: middle),
            disclosure.widthAnchor.constraint(equalToConstant: 18), disclosure.heightAnchor.constraint(equalToConstant: 44),
            thumbnailSlot.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor),
            thumbnailSlot.widthAnchor.constraint(equalToConstant: 36),
            thumbnail.centerXAnchor.constraint(equalTo: thumbnailSlot.centerXAnchor),
            thumbnail.centerYAnchor.constraint(equalTo: contentView.topAnchor, constant: middle),
            maskGap, maskSlotWidth,
            link.centerXAnchor.constraint(equalTo: maskSlot.leadingAnchor, constant: -6.5),
            link.centerYAnchor.constraint(equalTo: contentView.topAnchor, constant: middle),
            link.widthAnchor.constraint(equalToConstant: 12), link.heightAnchor.constraint(equalToConstant: 30),
            maskThumbnail.centerXAnchor.constraint(equalTo: maskSlot.centerXAnchor),
            maskThumbnail.centerYAnchor.constraint(equalTo: contentView.topAnchor, constant: middle),
            maskOff.centerXAnchor.constraint(equalTo: maskThumbnail.centerXAnchor),
            maskOff.centerYAnchor.constraint(equalTo: maskThumbnail.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: maskSlot.trailingAnchor, constant: 8),
            name.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            name.bottomAnchor.constraint(equalTo: contentView.topAnchor, constant: middle - 1),
            detail.leadingAnchor.constraint(equalTo: name.leadingAnchor), detail.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            detail.topAnchor.constraint(equalTo: contentView.topAnchor, constant: middle + 2),
            effects.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            effects.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            effects.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Self.height),
        ] + thumbnailSize + maskSize)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    fileprivate func configure(_ row: LayersPanelView.Row, session: EditorSession) {
        let layer = row.layer
        let changedLayer = layerID != layer.id
        self.session = session
        layerID = layer.id
        rowIDs = { [weak session] in session?.layerRows.map(\.layer.id) ?? [] }
        let indent = CGFloat(min(row.depth, 8)) * 20 + (layer.maskSourceID == nil ? 0 : 20)
        indentation.constant = indent

        eye.configuration?.image = UIImage(systemName: layer.isVisible ? "eye" : "eye.slash",
                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 13))
        eye.accessibilityLabel = "\(layer.isVisible ? "Hide" : "Show") \(layer.name)"
        eye.isEnabled = row.enabled
        disclosure.isHidden = !layer.isGroup
        disclosure.isEnabled = row.enabled
        disclosure.configuration?.image = UIImage(systemName: row.collapsed ? "chevron.right" : "chevron.down",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        disclosure.accessibilityLabel = row.collapsed ? "Expand folder" : "Collapse folder"

        // Pixel layers and masks show the whole canvas with their pixels where they sit, as Photoshop does; editable
        // text, adjustments and folders show a symbol. Pictures are drawn again only when what they show changes.
        let editableText = layer.liveText != nil
        let framed = layer.adjustment == nil && !layer.isGroup && !editableText
        let size = framed ? CanvasThumbnail.fittedSize(canvas: row.canvas, box: 36) : CGSize(width: 36, height: 36)
        thumbnailSize[0].constant = size.width
        thumbnailSize[1].constant = size.height
        let key = ThumbnailKey(image: layer.asset.map { ObjectIdentifier($0.thumbnail) }, transform: layer.transform,
                               canvas: row.canvas, editableText: editableText, symbol: Self.symbol(for: layer))
        if changedLayer || key != thumbnailKey {
            thumbnailKey = key
            if let symbol = key.symbol {
                thumbnail.show(symbol: symbol, quarterTurn: layer.adjustment?.kind == .curves)
            } else {
                thumbnail.show(CanvasThumbnail.layer(layer.asset?.thumbnail, transform: layer.transform, canvas: row.canvas, box: 36))
            }
        }
        let maskFitted = CanvasThumbnail.fittedSize(canvas: row.canvas, box: 30)
        maskSize[0].constant = maskFitted.width
        maskSize[1].constant = maskFitted.height
        let maskKey = ThumbnailKey(image: layer.mask.map { ObjectIdentifier($0.asset.thumbnail) }, transform: layer.maskTransform, canvas: row.canvas)
        if changedLayer || maskKey != self.maskKey {
            self.maskKey = maskKey
            if let mask = layer.mask {
                maskThumbnail.show(CanvasThumbnail.mask(mask.asset.thumbnail, transform: layer.maskTransform, canvas: row.canvas, box: 30))
            }
        }
        maskThumbnail.isHidden = layer.mask == nil
        maskSlotWidth.constant = layer.mask == nil ? 0 : 30
        maskOff.isHidden = layer.mask?.isEnabled != false
        let linkable = layer.mask != nil && layer.adjustment == nil && !layer.isGroup
        maskGap.constant = linkable ? 13 : 5
        link.isHidden = !linkable
        link.configuration?.image = layer.mask?.isLinked == false ? nil
            : UIImage(systemName: "link", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .medium))
        link.accessibilityLabel = layer.mask?.isLinked == false ? "Link mask: \(layer.name)" : "Unlink mask: \(layer.name)"
        let usable = !session.showsBusy && !session.isImporting
        for control in [thumbnail, maskThumbnail, link] as [UIControl] { control.isEnabled = usable }
        thumbnail.accessibilityLabel = "Select \(editableText ? "text" : "image"): \(layer.name)"
        maskThumbnail.accessibilityLabel = "Select mask: \(layer.name)"
        thumbnail.outline(row.target == .image ? .tintColor : nil)
        maskThumbnail.outline(row.target == .mask ? .tintColor : nil)

        name.text = (layer.maskSourceID == nil ? "" : "↳ ") + layer.name
        detail.text = row.clippedTo.map { "Clipped to \($0)" }
            ?? (editableText ? "Text" : layer.adjustment != nil ? "Adjustment" : layer.isGroup ? "Folder" : layer.sizeLabel)
        background.backgroundColor = row.selected ? UIColor.tintColor.withAlphaComponent(0.28) : .clear
        contentView.alpha = row.visible ? 1 : 0.35

        // The effects' rows are made again only when the effects listed change, so a second tap on an effect's eye,
        // come down before its row shows the first, still finds the eye there, as it always finds the layer's own.
        let kinds = layer.effects?.kinds ?? []
        if kinds != effectKinds {
            effects.arrangedSubviews.forEach { $0.removeFromSuperview() }
            effectKinds = kinds
            for kind in kinds {
                effects.addArrangedSubview(EffectRowView(kind) { [weak self] in self?.perform { $0.toggleEffect(kind, on: $1) } })
            }
        }
        for case let effect as EffectRowView in effects.arrangedSubviews {
            effect.show(enabled: layer.effects?.isEnabled(effect.kind) == true, indent: indent, editable: row.enabled,
                        selected: row.effect == effect.kind)
        }
        height.constant = Self.height + CGFloat(layer.effects?.kinds.count ?? 0) * Self.effectHeight

        isAccessibilityElement = false
        accessibilityElements = [eye, disclosure, thumbnail, link, maskThumbnail, name, detail, effects].filter { !$0.isHidden }
        name.accessibilityTraits = row.selected ? [.button, .selected] : .button
    }

    private func perform(_ action: (EditorSession, UUID) -> Void) {
        guard let session, let layerID else { return }
        action(session, layerID)
    }

    /// Where the effect's row is, in the cell's content.
    func frame(of kind: LayerEffectKind) -> CGRect? {
        guard let index = effectKinds.firstIndex(of: kind), effects.arrangedSubviews.indices.contains(index) else { return nil }
        return effects.convert(effects.arrangedSubviews[index].frame, to: contentView)
    }

    /// The effect whose row is at `point`, in the cell's content.
    func effect(at point: CGPoint) -> LayerEffectKind? {
        let inList = effects.convert(point, from: contentView)
        guard let index = effects.arrangedSubviews.firstIndex(where: { $0.frame.contains(inList) }),
              effectKinds.indices.contains(index) else { return nil }
        return effectKinds[index]
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) { tap(at: gesture.location(in: contentView), modifiers: gesture.modifierFlags) }
    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) { doubleTap(at: gesture.location(in: contentView)) }

    /// A tap on an effect selects it, as a click does on the Mac; anywhere else on the row, the layer, and no effect.
    func tap(at point: CGPoint, modifiers: UIKeyModifierFlags = []) {
        guard let session, let layerID else { return }
        if let kind = effect(at: point) {
            session.selectEffect(kind, on: layerID)
            return
        }
        session.effectSelection = nil
        LayersPanelView.select(layerID, in: session, rows: rowIDs(), modifiers: modifiers)
    }

    /// A double tap on an effect opens its panel; on the layer's thumbnail or its mask's it opens what the layer holds,
    /// its text or an adjustment's editor, and elsewhere it renames, as a double click does on the Mac.
    func doubleTap(at point: CGPoint) {
        if let kind = effect(at: point), let session, let layerID {
            session.selectEffect(kind, on: layerID, editing: true)
            return
        }
        let onThumbnail = [thumbnail, maskThumbnail].contains { !$0.isHidden && $0.frame.insetBy(dx: -8, dy: -8).contains(point) }
        let layer = session?.document?.layers.first { $0.id == layerID }
        // Only an adjustment with settings has an editor; an Invert layer's thumbnail renames, as on the Mac.
        if onThumbnail, layer?.liveText != nil {
            onEditText()
        } else if onThumbnail, layer?.adjustment?.kind.isEditable == true {
            onEditAdjustment()
        } else {
            onRename()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The row's buttons, its eyes, the folder's disclosure and the mask's link, take each tap themselves, as the
        // Mac's track the mouse themselves: a double tap presses one twice rather than renaming the layer or editing
        // the effect. UIKit itself keeps only a button's single tap from the row. A disabled one, which UIKit doesn't
        // hit-test, swallows its taps as the Mac's swallows a click, so the row neither selects, ending the typing or
        // the transform it's disabled for, nor renames: a button is found by where the finger is, in its own turned
        // bounds for the link. The thumbnails aren't buttons: a double tap on one opens what the layer holds, so a
        // touch UIKit hands to one is the row's, though the link's turned bounds reach under the mask's corner.
        if touch.view is ThumbnailControl { return true }
        let buttons = [eye, disclosure, link] + effects.arrangedSubviews.compactMap { ($0 as? EffectRowView)?.eye }
        return !buttons.contains { !$0.isHidden && $0.bounds.contains(touch.location(in: $0)) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // A double tap renames without holding up the single tap that selects, as the Mac's list selects on mouse down.
        gestureRecognizer.view === other.view
    }

    /// The symbol a row shows for what has no pixels to picture: an adjustment's, editable text's, a folder's.
    private static func symbol(for layer: ImageLayer) -> String? {
        if let adjustment = layer.adjustment { return adjustment.kind.symbol }
        if layer.liveText != nil { return "textformat" }
        return layer.isGroup ? "folder" : nil
    }
}

/// An effect under its layer, with its own visibility, as the Mac's effect rows: a tap selects it, highlighted, and a
/// double tap edits it.
private final class EffectRowView: UIView {
    let kind: LayerEffectKind
    let eye = UIButton(configuration: .plain())
    private let label = UILabel()
    private let highlight = UIView()
    private var indentation: NSLayoutConstraint!

    init(_ kind: LayerEffectKind, toggle: @escaping () -> Void) {
        self.kind = kind
        super.init(frame: .zero)
        eye.configuration?.baseForegroundColor = .secondaryLabel
        eye.addAction(UIAction { _ in toggle() }, for: .primaryActionTriggered)
        label.text = kind.rawValue
        label.font = .systemFont(ofSize: 12)
        label.accessibilityLabel = kind.rawValue + " effect"
        highlight.layer.cornerRadius = 6
        highlight.layer.cornerCurve = .continuous
        highlight.isUserInteractionEnabled = false
        for view in [highlight, eye, label] as [UIView] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        indentation = eye.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: LayerRowCell.effectHeight),
            highlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            highlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            highlight.topAnchor.constraint(equalTo: topAnchor), highlight.bottomAnchor.constraint(equalTo: bottomAnchor),
            indentation,
            eye.centerYAnchor.constraint(equalTo: centerYAnchor),
            eye.widthAnchor.constraint(equalToConstant: 28), eye.heightAnchor.constraint(equalToConstant: LayerRowCell.effectHeight),
            label.leadingAnchor.constraint(equalTo: eye.trailingAnchor, constant: 4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(enabled: Bool, indent: CGFloat, editable: Bool, selected: Bool) {
        eye.configuration?.image = UIImage(systemName: enabled ? "eye" : "eye.slash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        eye.accessibilityLabel = (enabled ? "Hide " : "Show ") + kind.rawValue
        eye.isEnabled = editable
        label.textColor = enabled ? .label : .secondaryLabel
        label.accessibilityTraits = selected ? [.button, .selected] : .button
        highlight.backgroundColor = selected ? UIColor.tintColor.withAlphaComponent(0.28) : .clear
        indentation.constant = 40 + indent
    }
}

/// What a row's picture shows, so it's drawn again only when one of these changes.
private struct ThumbnailKey: Equatable {
    let image: ObjectIdentifier?
    let transform: LayerTransform
    let canvas: CGSize
    var editableText = false
    var symbol: String?
}

/// A row's picture, or its mask's, which selects what it shows as the target when tapped.
private final class ThumbnailControl: UIControl {
    private let image = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        image.contentMode = .scaleAspectFit
        image.tintColor = .secondaryLabel
        image.isUserInteractionEnabled = false
        layer.cornerRadius = 3
        clipsToBounds = true
        addSubview(image)
        image.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor), image.trailingAnchor.constraint(equalTo: trailingAnchor),
            image.topAnchor.constraint(equalTo: topAnchor), image.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ picture: UIImage) {
        image.contentMode = .scaleAspectFit
        image.transform = .identity
        image.image = picture
    }

    /// A symbol at 80% of the slot, as the Mac's folder and adjustment icons are drawn; Curves' turned a quarter.
    func show(symbol: String, quarterTurn: Bool) {
        image.contentMode = .center
        image.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        image.transform = quarterTurn ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
    }

    func outline(_ color: UIColor?) {
        layer.borderColor = color?.cgColor
        layer.borderWidth = color == nil ? 0 : 2
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        UIFont.systemFont(ofSize: pointSize, weight: weight)
    }
}
