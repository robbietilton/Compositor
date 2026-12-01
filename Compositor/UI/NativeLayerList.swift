import AppKit
import SwiftUI

/// Native mouse-down selection and drag tracking, without a double-click delay.
struct NativeLayerList: NSViewRepresentable {
    let session: EditorSession
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = LayerTableView()
        table.session = session
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.rowHeight = 52
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        // Letters are the tools' and the menus' keys here as on the canvas, never typing to jump to a layer's name.
        table.allowsTypeSelect = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("layer"))
        column.width = 252
        table.addTableColumn(column)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.renameClickedLayer(_:))
        table.action = #selector(Coordinator.clickedLayer(_:))
        table.registerForDraggedTypes([Coordinator.layerType, Coordinator.maskType, Coordinator.effectType])
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.setAccessibilityIdentifier("layersList")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        context.coordinator.update(table)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let table = scroll.documentView as? NSTableView { context.coordinator.update(table) }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
        static let layerType = NSPasteboard.PasteboardType("com.compositor.layer-row")
        /// An Option-drag from a mask thumbnail: the id of the layer whose mask is being copied.
        static let effectType = NSPasteboard.PasteboardType("com.compositor.layer-effect")
        static let maskType = NSPasteboard.PasteboardType("com.compositor.layer-mask")
        let session: EditorSession
        var rows: [ImageLayer] = []
        private var rowDetails: [UUID: LayerHierarchy.Entry] = [:]
        private var oldCollapsed: Set<UUID> = []
        private var editingEnabled = false
        private var synchronizing = false
        private var activeLayerID: UUID?
        init(session: EditorSession) { self.session = session }

        func update(_ table: NSTableView) {
            session.layerList = table
            let selectionChanged = activeLayerID != session.activeLayerID
            activeLayerID = session.activeLayerID
            // The panel's search and type filter narrow what is listed; every row index below is one of these.
            let entries = session.filteredLayerRows
            let byID = Dictionary(uniqueKeysWithValues: (session.document?.layers ?? []).map { ($0.id, $0) })
            let next = entries.compactMap { byID[$0.layer.id] }
            let previousDetails = rowDetails
            rowDetails = Dictionary(uniqueKeysWithValues: entries.map { ($0.layer.id, $0) })
            let expansionChanged = oldCollapsed != session.collapsedGroupIDs
            oldCollapsed = session.collapsedGroupIDs
            let enabled = session.layersLookEditable
            synchronizing = true
            defer { synchronizing = false }
            let old = rows
            rows = next
            let editableChanged = editingEnabled != enabled
            editingEnabled = enabled
            if old.map(\.id) != next.map(\.id) {
                table.reloadData()
            } else {
                // Selection never reloads cells or recreates thumbnails. A depth change can keep the very same picture
                // (Convert to 16-Bit on an 8-bit layer), so its tag is compared too.
                let changed = IndexSet(next.indices.filter {
                    editableChanged || expansionChanged || (old[$0].name != next[$0].name || old[$0].isVisible != next[$0].isVisible || old[$0].size != next[$0].size || old[$0].parentID != next[$0].parentID || old[$0].isGroup != next[$0].isGroup || old[$0].asset?.image !== next[$0].asset?.image || old[$0].depthLabel != next[$0].depthLabel || (old[$0].liveText != nil) != (next[$0].liveText != nil) || old[$0].effects != next[$0].effects || old[$0].mask != next[$0].mask || old[$0].maskSourceID != next[$0].maskSourceID) || previousDetails[next[$0].id]?.depth != rowDetails[next[$0].id]?.depth || previousDetails[next[$0].id]?.visible != rowDetails[next[$0].id]?.visible
                })
                let resized = IndexSet(next.indices.filter { (old[$0].effects?.kinds.count ?? 0) != (next[$0].effects?.kinds.count ?? 0) })
                // Adding or removing an effect only changes how tall a row is. Left to AppKit that is animated, and
                // the row appears to be taken away and put back; here it simply becomes its new height.
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
                if !changed.isEmpty { table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0)) }
                NSAnimationContext.endGrouping()
            }
            let indices = IndexSet(next.indices.filter { session.selectedEffect == nil && session.selectedLayerIDs.contains(next[$0].id) })
            if table.selectedRowIndexes != indices { table.selectRowIndexes(indices, byExtendingSelection: false) }
            // Reveal a newly selected layer, without undoing a manual scroll on later display updates.
            if selectionChanged, let id = activeLayerID, let row = next.firstIndex(where: { $0.id == id }) {
                table.scrollRowToVisible(row)
            }
            // Border-only updates: selecting a target never rebuilds thumbnails or canvas pixels.
            let visible = table.rows(in: table.visibleRect)
            if visible.location != NSNotFound {
                for row in visible.location..<min(next.count, NSMaxRange(visible)) {
                    (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? LayerCell)?.updateTarget()
                }
            }
            // A rename — double-click, the row's menu, or the Layer menu — is typed in the row itself.
            if let id = session.renamingLayerID, let row = next.firstIndex(where: { $0.id == id }) {
                table.scrollRowToVisible(row)
                DispatchQueue.main.async {
                    (table.view(atColumn: 0, row: row, makeIfNecessary: true) as? LayerCell)?.beginRenaming()
                }
            }
        }

        func layer(for row: Int) -> ImageLayer? {
            guard rows.indices.contains(row) else { return nil }
            return rows[row]
        }

        func contextMenu(for row: Int) -> NSMenu? {
            guard rows.indices.contains(row) else { return nil }
            if session.selectedLayerIDs.isEmpty {
                session.selectLayer(rows[row].id)
            }
            let menu = NSMenu()

            // 1. Duplicate Layer
            let duplicateItem = NSMenuItem(title: "Duplicate Layer", action: #selector(duplicateLayerAction), keyEquivalent: "")
            duplicateItem.target = self
            duplicateItem.isEnabled = validateMenuItem(duplicateItem)
            menu.addItem(duplicateItem)

            // 2. Rename…
            let renameItem = NSMenuItem(title: "Rename…", action: #selector(renameLayerAction), keyEquivalent: "")
            renameItem.target = self
            renameItem.isEnabled = validateMenuItem(renameItem)
            menu.addItem(renameItem)

            // 3. Delete Layer / Delete Selected Layers
            let deleteTitle: String
            if session.isMaskSelected, let layer = session.activeLayer, session.selectedMask(for: layer) != nil {
                deleteTitle = "Delete Mask"
            } else if session.selectedLayerIDs.count > 1 {
                deleteTitle = "Delete Selected Layers"
            } else {
                deleteTitle = "Delete Layer"
            }
            let deleteItem = NSMenuItem(title: deleteTitle, action: #selector(deleteLayerAction), keyEquivalent: "")
            deleteItem.target = self
            deleteItem.isEnabled = validateMenuItem(deleteItem)
            menu.addItem(deleteItem)

            menu.addItem(NSMenuItem.separator())

            // 4. Create Clipping Mask / Release Clipping Mask
            let clippingItem = NSMenuItem(title: session.selectedClippingTitle, action: #selector(toggleClippingMaskAction), keyEquivalent: "")
            clippingItem.target = self
            clippingItem.isEnabled = validateMenuItem(clippingItem)
            menu.addItem(clippingItem)

            // 5. Group Selected Layers
            let groupItem = NSMenuItem(title: "Group Selected Layers", action: #selector(groupSelectedLayersAction), keyEquivalent: "")
            groupItem.target = self
            groupItem.isEnabled = validateMenuItem(groupItem)
            menu.addItem(groupItem)

            // A folder right-clicked can be ungrouped: its layers stay where they are, and the folder goes.
            if rows[row].isGroup {
                let ungroupItem = NSMenuItem(title: "Ungroup Layers", action: #selector(ungroupLayersAction), keyEquivalent: "")
                ungroupItem.target = self
                ungroupItem.isEnabled = validateMenuItem(ungroupItem)
                menu.addItem(ungroupItem)
            }

            // 6. Move Out of Folder
            let moveOutItem = NSMenuItem(title: "Move Out of Folder", action: #selector(moveOutOfFolderAction), keyEquivalent: "")
            moveOutItem.target = self
            moveOutItem.isEnabled = validateMenuItem(moveOutItem)
            menu.addItem(moveOutItem)

            // 7. Merge Down / Merge Layers / Merge Group
            let mergeItem = NSMenuItem(title: session.mergeTitle, action: #selector(mergeLayersAction), keyEquivalent: "")
            mergeItem.target = self
            mergeItem.isEnabled = validateMenuItem(mergeItem)
            menu.addItem(mergeItem)

            // 7b. Convert to 16-Bit / Convert to 8-Bit: whichever would change a selected layer, both for a mix (an HDR
            // layer can go to 16 bits as well as to 8). Shown, greyed, for layers neither applies to.
            let sixteen = session.canConvertToSixteenBit, eight = session.canConvertToEightBit
            if sixteen || !eight {
                let sixteenItem = NSMenuItem(title: "Convert to 16-Bit", action: #selector(convertToSixteenBitAction), keyEquivalent: "")
                sixteenItem.target = self
                sixteenItem.isEnabled = validateMenuItem(sixteenItem)
                menu.addItem(sixteenItem)
            }
            if eight {
                let eightItem = NSMenuItem(title: "Convert to 8-Bit", action: #selector(convertToEightBitAction), keyEquivalent: "")
                eightItem.target = self
                eightItem.isEnabled = validateMenuItem(eightItem)
                menu.addItem(eightItem)
            }

            menu.addItem(NSMenuItem.separator())

            // 8. Add Mask >
            let addMaskItem = NSMenuItem(title: "Add Mask", action: nil, keyEquivalent: "")
            let addMaskSubmenu = NSMenu(title: "Add Mask")
            let revealAllItem = NSMenuItem(title: "Reveal All (White)", action: #selector(addWhiteMaskAction), keyEquivalent: "")
            revealAllItem.target = self
            revealAllItem.isEnabled = validateMenuItem(revealAllItem)
            addMaskSubmenu.addItem(revealAllItem)
            let hideAllItem = NSMenuItem(title: "Hide All (Black)", action: #selector(addBlackMaskAction), keyEquivalent: "")
            hideAllItem.target = self
            hideAllItem.isEnabled = validateMenuItem(hideAllItem)
            addMaskSubmenu.addItem(hideAllItem)
            addMaskItem.submenu = addMaskSubmenu
            addMaskItem.isEnabled = session.canEditMask && session.activeLayer?.mask == nil
            menu.addItem(addMaskItem)

            // 9. Enable Mask / Disable Mask
            let toggleMaskTitle = session.activeLayer?.mask?.isEnabled == false ? "Enable Mask" : "Disable Mask"
            let toggleMaskItem = NSMenuItem(title: toggleMaskTitle, action: #selector(toggleMaskAction), keyEquivalent: "")
            toggleMaskItem.target = self
            toggleMaskItem.isEnabled = validateMenuItem(toggleMaskItem)
            menu.addItem(toggleMaskItem)

            // 10. Delete Mask
            let deleteMaskItem = NSMenuItem(title: "Delete Mask", action: #selector(deleteMaskAction), keyEquivalent: "")
            deleteMaskItem.target = self
            deleteMaskItem.isEnabled = validateMenuItem(deleteMaskItem)
            menu.addItem(deleteMaskItem)

            // 11. Link Mask / Unlink Mask
            let linkMaskTitle = session.activeLayer?.mask?.isLinked == false ? "Link Mask" : "Unlink Mask"
            let linkMaskItem = NSMenuItem(title: linkMaskTitle, action: #selector(toggleMaskLinkAction), keyEquivalent: "")
            linkMaskItem.target = self
            linkMaskItem.isEnabled = validateMenuItem(linkMaskItem)
            menu.addItem(linkMaskItem)

            menu.addItem(NSMenuItem.separator())

            // 12. Hide Layer / Show Layer, or Layers with several selected
            let visibilityItem = NSMenuItem(title: session.visibilityTitle, action: #selector(toggleVisibilityAction), keyEquivalent: "")
            visibilityItem.target = self
            visibilityItem.isEnabled = validateMenuItem(visibilityItem)
            menu.addItem(visibilityItem)

            // 13. Edit RAW Development… (for RAW-backed layers)
            if let activeLayer = session.activeLayer, activeLayer.rawDevelopment != nil {
                let editRawItem = NSMenuItem(title: "Edit RAW Development…", action: #selector(editRawDevelopmentAction), keyEquivalent: "")
                editRawItem.target = self
                editRawItem.isEnabled = validateMenuItem(editRawItem)
                menu.addItem(editRawItem)
            }

            menu.addItem(NSMenuItem.separator())

            // 14. Export Layer as PNG… / Export Layers as PNGs…
            let exportTitle = session.selectedLayerIDs.count > 1 ? "Export Layers as PNGs…" : "Export Layer as PNG…"
            let exportItem = NSMenuItem(title: exportTitle, action: #selector(exportLayersAction), keyEquivalent: "")
            exportItem.target = self
            exportItem.isEnabled = validateMenuItem(exportItem)
            menu.addItem(exportItem)

            return menu
        }

        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            switch menuItem.action {
            case #selector(duplicateLayerAction):
                return session.canEditLayers && session.activeLayer != nil
            case #selector(renameLayerAction):
                return session.canEditLayers && session.activeLayer != nil && session.selectedLayerIDs.count == 1
            case #selector(deleteLayerAction):
                return session.canEditLayers && session.activeLayer != nil
            case #selector(toggleClippingMaskAction):
                return session.canToggleSelectedClipping
            case #selector(groupSelectedLayersAction):
                return session.canEditLayers && session.document != nil && (session.document?.layers.count ?? 0) < 10_000 && !session.selectedLayerIDs.isEmpty
            case #selector(ungroupLayersAction):
                return session.canUngroupLayers
            case #selector(moveOutOfFolderAction):
                return session.canEditLayers && session.activeLayer?.parentID != nil
            case #selector(mergeLayersAction):
                return session.canMergeLayers
            case #selector(convertToSixteenBitAction):
                return session.canConvertToSixteenBit
            case #selector(convertToEightBitAction):
                return session.canConvertToEightBit
            case #selector(addWhiteMaskAction), #selector(addBlackMaskAction):
                return session.canEditMask && session.activeLayer?.mask == nil
            case #selector(toggleMaskAction):
                return session.canEditMask && session.activeLayer?.mask != nil
            case #selector(deleteMaskAction):
                return session.canEditMask && session.activeLayer?.mask != nil
            case #selector(toggleMaskLinkAction):
                return session.canEditLayers && session.activeLayer?.mask != nil && session.activeLayer?.isGroup == false && session.activeLayer?.adjustment == nil
            case #selector(toggleVisibilityAction):
                return session.canEditLayers && session.activeLayer != nil
            case #selector(exportLayersAction):
                return session.canStartProjectOperation && session.activeLayer != nil && session.exportsLayers != nil
            case #selector(editRawDevelopmentAction):
                return session.canEditLayers && session.activeLayer?.rawDevelopment != nil
            default:
                if menuItem.submenu != nil && menuItem.title == "Add Mask" {
                    return session.canEditMask && session.activeLayer?.mask == nil
                }
                return true
            }
        }

        @objc func exportLayersAction(_ sender: Any?) {
            guard let export = session.exportsLayers else { return }
            Task { await export() }
        }

        @objc func editRawDevelopmentAction(_ sender: Any?) {
            guard let id = session.activeLayerID,
                  session.document?.layers.first(where: { $0.id == id })?.rawDevelopment != nil else { return }
            // Assign the layer ID before showing the sheet, so the sheet binds to the
            // actually-right-clicked layer and not a previously active one.
            session.rawDevelopEditorLayerID = id
            _ = session.beginRawDevelopmentEdit(layerID: id)
            session.showRawDevelopEditor = true
        }

        @objc func duplicateLayerAction(_ sender: Any?) {
            session.duplicateActiveLayer()
        }

        @objc func renameLayerAction(_ sender: Any?) {
            guard session.canEditLayers, let id = session.activeLayerID else { return }
            session.renamingLayerID = id
        }

        @objc func deleteLayerAction(_ sender: Any?) {
            session.deleteLayerOrMask()
        }

        @objc func toggleClippingMaskAction(_ sender: Any?) {
            session.toggleSelectedClipping()
        }

        @objc func groupSelectedLayersAction(_ sender: Any?) {
            session.groupSelectedLayers()
        }

        @objc func ungroupLayersAction(_ sender: Any?) {
            session.ungroupLayers()
        }

        @objc func moveOutOfFolderAction(_ sender: Any?) {
            session.moveActiveLayerOutOfGroup()
        }

        @objc func mergeLayersAction(_ sender: Any?) {
            session.mergeLayers()
        }

        @objc func convertToSixteenBitAction(_ sender: Any?) {
            session.convertLayers(toSixteenBit: true)
        }

        @objc func convertToEightBitAction(_ sender: Any?) {
            session.convertLayers(toSixteenBit: false)
        }

        @objc func addWhiteMaskAction(_ sender: Any?) {
            guard let id = session.activeLayerID else { return }
            session.selectLayerTarget(id, mask: false)
            session.addMask(revealing: true)
        }

        @objc func addBlackMaskAction(_ sender: Any?) {
            guard let id = session.activeLayerID else { return }
            session.selectLayerTarget(id, mask: false)
            session.addMask(revealing: false)
        }

        @objc func toggleMaskAction(_ sender: Any?) {
            guard let id = session.activeLayerID else { return }
            session.selectLayerTarget(id, mask: false)
            session.toggleLayerMask()
        }

        @objc func deleteMaskAction(_ sender: Any?) {
            guard let id = session.activeLayerID else { return }
            session.selectLayerTarget(id, mask: false)
            session.deleteLayerMask()
        }

        @objc func toggleMaskLinkAction(_ sender: Any?) {
            if let id = session.activeLayerID { session.toggleMaskLink(id) }
        }

        @objc func toggleVisibilityAction(_ sender: Any?) {
            session.toggleSelectedLayersVisibility()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            52 + CGFloat(rows[row].effects?.kinds.count ?? 0) * 24
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let identifier = NSUserInterfaceItemIdentifier("layerCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? LayerCell ?? LayerCell()
            cell.identifier = identifier
            cell.configure(rows[row], enabled: editingEnabled, session: session, depth: rowDetails[rows[row].id]?.depth ?? 0, visible: rowDetails[rows[row].id]?.visible ?? true)
            return cell
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !synchronizing, let table = notification.object as? NSTableView else { return }
            let selected = table.selectedRowIndexes.filter { rows.indices.contains($0) }
            let ids = Set(selected.map { rows[$0].id })
            let primary = selected.contains(table.clickedRow) ? rows[table.clickedRow].id : selected.first.map { rows[$0].id }
            session.selectLayers(ids, primary: primary)
        }
        /// A click on a row's name (its thumbnails are buttons of their own) targets the layer itself, even when its
        /// mask was selected — so transforming then moves layer and mask together.
        @objc func clickedLayer(_ table: NSTableView) {
            guard rows.indices.contains(table.clickedRow), session.isMaskSelected,
                  session.selectedLayerIDs == [rows[table.clickedRow].id],
                  // Clicks on the row's buttons (the mask thumbnail among them) reach the table too.
                  let event = NSApp.currentEvent,
                  (table.view(atColumn: 0, row: table.clickedRow, makeIfNecessary: false) as? LayerCell)?.isOnControl(event.locationInWindow) != true
            else { return }
            session.commitTransform()
            session.selectLayerTarget(rows[table.clickedRow].id, mask: false)
        }
        @objc func renameClickedLayer(_ table: NSTableView) {
            guard session.canEditLayers, rows.indices.contains(table.clickedRow) else { return }
            let id = rows[table.clickedRow].id
            session.activeLayerID = id
            // On the thumbnail (or another of the row's controls) a double-click opens what the layer holds: its
            // text, or an adjustment's settings. On the name it renames the layer, as it does for every other layer.
            let point = NSApp.currentEvent?.locationInWindow ?? .zero
            let cell = table.view(atColumn: 0, row: table.clickedRow, makeIfNecessary: false) as? LayerCell
            if cell?.isOnControl(point) == true {
                if rows[table.clickedRow].liveText != nil { session.editActiveText(); return }
                if rows[table.clickedRow].adjustment?.kind.isEditable == true { session.adjustmentEditingID = id; return }
            }
            session.renamingLayerID = id
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard session.canEditLayers, rows.indices.contains(row) else { return nil }
            let item = NSPasteboardItem()
            item.setString(rows[row].id.uuidString, forType: Self.layerType)
            return item
        }
        /// The dragged rows are drawn at half strength, so the list shows through them as they move.
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                       forRowIndexes rowIndexes: IndexSet) {
            session.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                let frame = item.draggingFrame
                guard let components = item.imageComponents, !components.isEmpty, frame.width > 0, frame.height > 0 else { return }
                let image = NSImage(size: frame.size, flipped: false) { _ in
                    for component in components {
                        let contents: NSImage?
                        if let image = component.contents as? NSImage { contents = image }
                        else if let raw = component.contents, CFGetTypeID(raw as CFTypeRef) == CGImage.typeID {
                            contents = NSImage(cgImage: raw as! CGImage, size: component.frame.size)
                        } else { contents = nil }
                        contents?.draw(in: component.frame, from: .zero, operation: .sourceOver, fraction: 0.5)
                    }
                    return true
                }
                item.setDraggingFrame(frame, contents: image)
            }
        }
        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                       proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            if let source = info.draggingSource as? LayerEffectRow {
                let target = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
                guard source.session === session, rows.indices.contains(target),
                      session.canCopyEffect(source.kind, from: source.layerID, to: rows[target].id) else { return [] }
                tableView.setDropRow(target, dropOperation: .on)
                return .copy
            }
            if let source = draggedMask(info) {
                // A mask lands on whichever row is under the pointer.
                let target = tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
                guard rows.indices.contains(target), session.canCopyMask(from: source, to: rows[target].id) else { return [] }
                tableView.setDropRow(target, dropOperation: .on)
                return .copy
            }
            guard session.canEditLayers, Self.isOwnRowDrag(info, of: tableView),
                  (0...rows.count).contains(row) else { return [] }
            let ids = draggedLayers(info)
            guard !ids.isEmpty else { return [] }
            // With Option held the drag offers only Copy, including complete folder trees.
            let copying = info.draggingSourceOperationMask == .copy
            let intoFolder = operation == .on && rows.indices.contains(row) && rows[row].isGroup
            let parent = intoFolder ? rows[row].id : (rows.indices.contains(row) ? rows[row].parentID : nil)
            guard ids.allSatisfy({ session.canPlaceLayer($0, in: parent) }) else { return [] }
            tableView.setDropRow(row, dropOperation: intoFolder ? .on : .above)
            return copying ? .copy : .move
        }
        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                       row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            if let source = info.draggingSource as? LayerEffectRow {
                guard source.session === session, rows.indices.contains(row),
                      session.canCopyEffect(source.kind, from: source.layerID, to: rows[row].id) else { return false }
                session.copyEffect(source.kind, from: source.layerID, to: rows[row].id)
                return true
            }
            if let source = draggedMask(info) {
                guard rows.indices.contains(row), session.canCopyMask(from: source, to: rows[row].id) else { return false }
                session.copyMask(from: source, to: rows[row].id)
                return true
            }
            guard Self.isOwnRowDrag(info, of: tableView) else { return false }
            let ids = draggedLayers(info)
            guard !ids.isEmpty else { return false }
            let copying = info.draggingSourceOperationMask == .copy
            let intoFolder = dropOperation == .on && rows.indices.contains(row) && rows[row].isGroup
            return place(ids, at: row, intoFolder: intoFolder, copying: copying)
        }
        /// Reorders one layer to the row a drop above it would use: the list's own move, without the dragging
        /// plumbing, so anything that picks a row by itself — a test, a keyboard command — can reach it.
        @discardableResult func moveLayer(_ id: UUID, to row: Int) -> Bool {
            // `session.placeLayer` already refuses an unknown layer and a session that cannot edit layers, so the
            // only thing left to reject is a row that is not a drop target. `place` treats a row past the end as
            // the bottom, so what this actually catches is a negative one; the bound is written the way
            // `validateDrop` writes it, so the two accept the same rows.
            guard (0...rows.count).contains(row) else { return false }
            return place([id], at: row, intoFolder: false, copying: false)
        }
        private func place(_ ids: [UUID], at row: Int, intoFolder: Bool, bottomOf folder: UUID? = nil,
                           clippedTo base: UUID? = nil, unclipped: Bool = false, copying: Bool) -> Bool {
            // Where the drop lands is worked out once: each layer placed shifts the rows beneath it.
            // The filtered rows, so a drop's indexes mean the rows the panel is showing.
            let current = session.filteredLayerRows
            let parent: UUID?, above: UUID?, atBottom: Bool
            if intoFolder {
                parent = rows[row].id; above = nil; atBottom = false
            } else if let folder {
                parent = folder; above = nil; atBottom = true
            } else if row >= current.count {
                parent = nil; above = nil; atBottom = true
            } else {
                let target = current[row].layer
                parent = target.parentID; above = target.id; atBottom = false
            }
            // Dropped above a layer (or at the very bottom) the last one placed ends up nearest it, so they go in
            // from the top down; dropped into a folder each lands on top, so they go in from the bottom up.
            let order = intoFolder ? Array(ids.reversed()) : ids
            session.beginEdit(copying ? (ids.count > 1 ? "Duplicate Layers" : "Duplicate Layer")
                                      : (ids.count > 1 ? "Move Layers" : "Move Layer"))
            var placed = false
            var landed: [UUID] = []
            var copiesOf: [UUID: UUID] = [:]
            for id in order {
                let done = copying ? session.duplicateLayer(id, in: parent, above: above, atBottom: atBottom)
                                   : session.placeLayer(id, in: parent, above: above, atBottom: atBottom)
                placed = done || placed
                if done, let copy = copying ? session.activeLayerID : id {
                    landed.append(copy)
                    if copying { copiesOf[id] = copy }
                }
            }
            // Over the top of a clipping group, the drop said which side: joining the group, or above it, unclipped.
            if placed, base != nil || unclipped {
                for id in landed {
                    guard let index = session.document?.layers.firstIndex(where: { $0.id == id }),
                          session.document?.layers[index].isGroup == false else { continue }
                    session.document?.layers[index].maskSourceID = base
                }
            }
            // A base copied with its clipped layers stays their base, wherever the copies land.
            if placed, copying { session.relinkCopiedClipping(copiesOf) }
            // The layers that moved stay selected, so they can be dragged on as a group.
            if placed, !copying { session.selectLayers(Set(ids), primary: ids.first) }
            session.endEdit()
            return placed
        }
        /// A drag of this list's own rows: started by the list, or carried on outside it by `LayerRowDragSource`.
        static func isOwnRowDrag(_ info: NSDraggingInfo, of table: NSTableView) -> Bool {
            if let list = info.draggingSource as? NSTableView { return list === table }
            return (info.draggingSource as? LayerRowDragSource)?.table === table
        }
        /// Whether `ids` may go above `row`, or into it when it's a folder: what `validateDrop` allows.
        func canDrop(_ ids: [UUID], at row: Int, intoFolder: Bool, bottomOf folder: UUID? = nil) -> Bool {
            guard session.canEditLayers, !ids.isEmpty, (0...rows.count).contains(row) else { return false }
            if intoFolder, !(rows.indices.contains(row) && rows[row].isGroup) { return false }
            let parent = intoFolder ? rows[row].id : folder ?? (rows.indices.contains(row) ? rows[row].parentID : nil)
            return ids.allSatisfy { session.canPlaceLayer($0, in: parent) }
        }
        /// Moves (or copies) `ids` to `row`, as a drop there would.
        @discardableResult func drop(_ ids: [UUID], at row: Int, intoFolder: Bool, bottomOf folder: UUID? = nil,
                                     clippedTo base: UUID? = nil, unclipped: Bool = false, copying: Bool) -> Bool {
            guard canDrop(ids, at: row, intoFolder: intoFolder, bottomOf: folder) else { return false }
            return place(ids, at: row, intoFolder: intoFolder, bottomOf: folder, clippedTo: base, unclipped: unclipped,
                         copying: copying)
        }
        private func draggedMask(_ info: NSDraggingInfo) -> UUID? {
            info.draggingPasteboard.string(forType: Self.maskType).flatMap(UUID.init(uuidString:))
        }
        /// Every layer being dragged, in the order the list shows them: a row's pasteboard item each, leaving out
        /// anything inside a dragged folder, which the folder brings along itself.
        private func draggedLayers(_ info: NSDraggingInfo) -> [UUID] {
            let dropped = (info.draggingPasteboard.pasteboardItems ?? []).compactMap {
                $0.string(forType: Self.layerType).flatMap(UUID.init(uuidString:))
            }
            let dragged = Set(dropped)
            let carried = dragged.reduce(into: Set<UUID>()) { $0.formUnion(session.descendantIDs(of: $1)) }
            return session.filteredLayerRows.map(\.layer.id).filter { dragged.contains($0) && !carried.contains($0) }
        }
    }
}

final class LayerTableView: NSTableView {
    weak var session: EditorSession?
    /// The layers the list is showing: the panel's filtered rows when a search or filter is on, so a row
    /// index here means the same row it does in the coordinator.
    var displayedRows: [ImageLayer] {
        if let coordinator = delegate as? NativeLayerList.Coordinator { return coordinator.rows }
        // Without the coordinator (never in the panel) there is no honest answer; an empty list only
        // disables the row's cursor and clicks, where a wrong-order guess would act on the wrong layer.
        return []
    }
    private var clippingTracking: NSTrackingArea?
    private var clippingMonitor: Any?
    private var clippingCursorActive = false
    private var middleScrollY: CGFloat?

    /// Grab the layer list with the middle button without selecting or dragging any rows.
    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, enclosingScrollView != nil else { super.otherMouseDown(with: event); return }
        middleScrollY = event.locationInWindow.y
        NSCursor.closedHand.set()
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard event.buttonNumber == 2, let lastY = middleScrollY, let scroll = enclosingScrollView else {
            super.otherMouseDragged(with: event)
            return
        }
        let y = event.locationInWindow.y
        middleScrollY = y
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += (y - lastY) * (clip.isFlipped ? 1 : -1)
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, middleScrollY != nil else { super.otherMouseUp(with: event); return }
        middleScrollY = nil
        NSCursor.arrow.set()
        refreshClippingCursor(event.modifierFlags, at: event.locationInWindow)
        window?.invalidateCursorRects(for: self)
    }

    /// Cmd-A selects the whole canvas, as Select > All does, even with the Layers panel just clicked — never every layer.
    /// A layer's name being edited keeps its own Select All: its field editor answers first.
    override func selectAll(_ sender: Any?) {
        guard let session = session ?? (delegate as? NativeLayerList.Coordinator)?.session, session.document != nil else { return }
        session.selectAll()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0, row < numberOfRows else { return nil }
        guard let coordinator = delegate as? NativeLayerList.Coordinator else { return nil }
        guard let targetLayer = coordinator.layer(for: row) else { return nil }
        let currentSession = session ?? coordinator.session

        let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? LayerCell
        let isEffect = cell?.selectEffect(at: event.locationInWindow, editing: false) == true
        if !isEffect {
            currentSession.effectSelection = nil
            let thumb = thumbnail(at: point)
            let isMaskThumb = thumb?.isMaskTarget == true
            let isLayerThumb = thumb?.loadsSelection == true

            if selectedRowIndexes.contains(row) {
                if isMaskThumb {
                    currentSession.selectLayerTarget(targetLayer.id, mask: true)
                } else if isLayerThumb {
                    currentSession.selectLayerTarget(targetLayer.id, mask: false)
                } else {
                    currentSession.selectLayers(currentSession.selectedLayerIDs, primary: targetLayer.id)
                }
            } else {
                selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                window?.makeFirstResponder(self)
                if isMaskThumb {
                    currentSession.selectLayerTarget(targetLayer.id, mask: true)
                } else {
                    currentSession.selectLayerTarget(targetLayer.id, mask: false)
                }
            }
        }

        return coordinator.contextMenu(for: row)
    }
    private static func clippingCursor(releasing: Bool) -> NSCursor {
        let image = NSImage(size: NSSize(width: 30, height: 28), flipped: false) { _ in
            let arrow = NSImage(systemSymbolName: "arrow.turn.down.right", accessibilityDescription: nil)!
            let box = NSImage(systemSymbolName: releasing ? "rectangle.badge.minus" : "rectangle.badge.plus", accessibilityDescription: nil)!
            func drawOutlined(_ symbol: NSImage, in rect: NSRect) {
                let white = symbol.withSymbolConfiguration(.init(paletteColors: [.white]))!
                let black = symbol.withSymbolConfiguration(.init(paletteColors: [.black]))!
                for step in 0..<16 {
                    let angle = CGFloat(step) * .pi / 8
                    white.draw(in: rect.offsetBy(dx: cos(angle), dy: sin(angle)))
                }
                black.draw(in: rect)
            }
            drawOutlined(arrow, in: NSRect(x: 1, y: 11, width: 16, height: 15))
            drawOutlined(box, in: NSRect(x: 10, y: 1, width: 19, height: 17))
            return true
        }
        image.accessibilityDescription = releasing ? "Release clipping mask" : "Create clipping mask"
        return NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 3))
    }
    private static let createClippingCursor = clippingCursor(releasing: false)
    private static let releaseClippingCursor = clippingCursor(releasing: true)
    /// Option over a mask thumbnail: the duplicate pointer with a small eye at its lower right — an Option-click shows
    /// the mask alone on the canvas, and an Option-drag still copies it onto another layer.
    private static let showMaskCursor: NSCursor = {
        let base = CanvasView.duplicateCursor
        let eye = NSRect(x: base.hotSpot.x + 15, y: base.hotSpot.y + 18, width: 7.5, height: 5.5)
        let size = NSSize(width: max(base.image.size.width, eye.maxX + 2), height: max(base.image.size.height, eye.maxY + 2))
        let image = NSImage(size: size, flipped: true) { _ in
            // The eye first, so the arrows sit in front of it.
            let symbol = NSImage(systemSymbolName: "eye.fill", accessibilityDescription: nil)!
            let white = symbol.withSymbolConfiguration(.init(paletteColors: [.white]))!
            let black = symbol.withSymbolConfiguration(.init(paletteColors: [.black]))!
            for step in 0..<16 {
                let angle = CGFloat(step) * .pi / 8
                white.draw(in: eye.offsetBy(dx: cos(angle), dy: sin(angle)))
            }
            black.draw(in: eye)
            base.image.draw(in: NSRect(origin: .zero, size: base.image.size), from: .zero, operation: .sourceOver,
                            fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        image.accessibilityDescription = "Show mask alone"
        return NSCursor(image: image, hotSpot: base.hotSpot)
    }()
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let clippingTracking { removeTrackingArea(clippingTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self)
        addTrackingArea(area); clippingTracking = area
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        middleScrollY = nil
        if let clippingMonitor { NSEvent.removeMonitor(clippingMonitor); self.clippingMonitor = nil }
        if window != nil {
            clippingMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                guard let self else { return event }
                self.refreshClippingCursor(event.modifierFlags)
                // A modifier change is not a mouse event: AppKit restores its own cursor once this one is handled,
                // so the cursor is worked out again right after, from wherever the pointer is by then.
                DispatchQueue.main.async { [weak self] in self?.refreshClippingCursor(NSEvent.modifierFlags) }
                return event
            }
        }
    }
    /// Keeps the cursor right over the layer list: with Option held, the clipping cursor over the bottom quarter
    /// of a row, as in Photoshop, and the duplicate cursor over the rest of it (a mask thumbnail shows the mask alone); a thumbnail's own cursor with Command held over
    /// it; otherwise the arrow — even when a
    /// tool's cursor followed the mouse in. `location` is in window coordinates; without one
    /// (a modifier change) the current mouse position is used.
    func refreshClippingCursor(_ flags: NSEvent.ModifierFlags, at location: NSPoint? = nil) {
        if middleScrollY != nil { NSCursor.closedHand.set(); return }
        guard let window else { return }
        let point = convert(location ?? window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = visibleRect.contains(point)
        guard inside, flags.contains(.option), !flags.contains(.command) else {
            // Outside the list, a modifier change must not touch another view's cursor.
            if clippingCursorActive || (inside && !thumbnailOwnsCursor(at: point, flags: flags)) { NSCursor.arrow.set() }
            clippingCursorActive = false
            return
        }
        clippingCursorActive = true
        (clippingCursor(at: point) ?? .arrow).set()
    }

    /// With Option held, the cursor for whatever is under `point`: the clipping cursor over the bottom of a row,
    /// the duplicate cursor over the rest of it, and over a mask thumbnail the one for showing the mask alone.
    private func clippingCursor(at point: NSPoint) -> NSCursor? {
        let index = row(at: point)
        guard let session, displayedRows.indices.contains(index) else { return nil }
        let layer = displayedRows[index]
        // Option-click on a mask shows it alone (Option-dragging it onto another layer still copies it).
        if let thumbnail = thumbnail(at: point), thumbnail.isMaskTarget, !thumbnail.isHidden {
            return Self.showMaskCursor
        }
        guard isClippingZone(point, row: index) else {
            return session.canEditLayers ? CanvasView.duplicateCursor : NSCursor.arrow
        }
        guard session.canToggleClippingMask(layer.id) else { return NSCursor.arrow }
        return layer.maskSourceID == nil ? Self.createClippingCursor : Self.releaseClippingCursor
    }

    /// Option-click clips along the bottom edge of a row: a fixed strip, not a share of the row's height, so a row
    /// listing several effects keeps the rest of itself free for Option-dragging those effects.
    private static let clippingStrip: CGFloat = 10
    private func isClippingZone(_ point: NSPoint, row: Int) -> Bool {
        guard row >= 0 else { return false }
        if displayedRows.indices.contains(row), displayedRows[row].isGroup == true { return false }
        let rect = rect(ofRow: row)
        return point.y >= rect.maxY - min(Self.clippingStrip, rect.height / 3)
    }
    /// Command held over a thumbnail that loads a selection: that thumbnail shows its cursor.
    private func thumbnailOwnsCursor(at point: NSPoint, flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.command), let thumbnail = thumbnail(at: point) else { return false }
        return thumbnail.cmdClickLoads && thumbnail.isEnabled
    }
    /// The layer or mask thumbnail under a point in this view's coordinates, if any.
    private func thumbnail(at point: NSPoint) -> LayerThumbnailButton? {
        guard let superview else { return nil }
        var view = superview.hitTest(convert(point, to: superview))
        while let current = view, current !== self {
            if let thumbnail = current as? LayerThumbnailButton { return thumbnail }
            view = current.superview
        }
        return nil
    }
    override func mouseEntered(with event: NSEvent) { refreshClippingCursor(event.modifierFlags, at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { refreshCursorAfterMove(event) }
    override func cursorUpdate(with event: NSEvent) { refreshCursorAfterMove(event) }
    /// The panel around the list puts its own arrow back as the pointer moves, after the list has set its cursor, which
    /// lost the duplicate cursor the moment Option-held hovering moved at all. So with Option held the list sets it
    /// again once this event is through, as it does for a modifier change.
    private func refreshCursorAfterMove(_ event: NSEvent) {
        refreshClippingCursor(event.modifierFlags, at: event.locationInWindow)
        guard event.modifierFlags.contains(.option) else { return }
        DispatchQueue.main.async { [weak self] in self?.refreshClippingCursor(NSEvent.modifierFlags) }
    }
    override func mouseExited(with event: NSEvent) {
        // Reloading rows (after a brush stroke, say) rebuilds the tracking areas, which sends an exit even though
        // the pointer never left: taking the cursor back then makes it flicker. Only a real exit resets it.
        if let window, visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            refreshClippingCursor(NSEvent.modifierFlags)
            return
        }
        if clippingCursorActive { NSCursor.arrow.set(); clippingCursorActive = false }
    }

    /// Effect rows are interactive subviews. In the clipping zone, Option-click belongs to the table
    /// instead, so the same region that advertises the clipping cursor also handles the click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil else { return nil }
        // Middle dragging belongs to the list even over thumbnails, visibility buttons and effects.
        if let event = NSApp.currentEvent, event.buttonNumber == 2,
           [.otherMouseDown, .otherMouseDragged, .otherMouseUp].contains(event.type) { return self }
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        let local = convert(point, from: superview)
        guard flags.contains(.option), !flags.contains(.command),
              isClippingZone(local, row: row(at: local)) else { return hit }
        // Option-dragging a mask thumbnail must still copy its mask.
        var target = hit
        while let view = target, view !== self {
            if let thumbnail = view as? LayerThumbnailButton, thumbnail.isMaskTarget { return hit }
            target = view.superview
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        // Handle clipping before effect selection: effects occupy the lower portion of taller rows.
        // A press that drags from there is still an Option-drag, a copy: only a click clips. Taken at once, a duplicate
        // dragged from low on its row did nothing but clip.
        if event.modifierFlags.contains(.option), !event.modifierFlags.contains(.command), isClippingZone(point, row: row),
           thumbnail(at: point)?.isMaskTarget != true, displayedRows.indices.contains(row) {
            session?.effectSelection = nil
            let id = displayedRows[row].id
            trackRowPress(event) { [weak self] in
                self?.session?.toggleClippingMask(id)
                self?.refreshClippingCursor(event.modifierFlags)
            }
            return
        }
        if row >= 0, let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? LayerCell,
           cell.selectEffect(at: event.locationInWindow, editing: event.clickCount > 1) {
            window?.makeFirstResponder(self)
            return
        }
        session?.effectSelection = nil
        if row >= 0, event.modifierFlags.intersection([.command, .shift]).isEmpty,
           !(selectedRowIndexes.count > 1 && selectedRowIndexes.contains(row)) {
            // Paint selection before AppKit enters its click/drag tracking loop.
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            window?.makeFirstResponder(self)
            displayIfNeeded()
        }
        trackRowPress(event)
    }

    // MARK: Dragging rows, drawn by the list itself, as Photoshop does

    /// The source of a row drag carried on outside the list, kept while it lasts.
    fileprivate var outsideDragSource: LayerRowDragSource?
    /// Each step of a row drag, for tests: the picked-up row's picture and where a release would land.
    static var rowDragStepForTesting: ((LayerTableView, NSView, DropTarget?) -> Void)?
    /// How each row drag ended, for tests: "up", "late up", "no up".
    static var rowDragEndForTesting: ((String) -> Void)?
    /// Takes over from the list's own drag once the pointer leaves the Layers panel; tests swap it to watch.
    var beginsOutsideDrag: (LayerTableView, [UUID], NSImage?, NSRect, NSEvent) -> Void = { table, ids, image, frame, event in
        table.beginSystemDrag(ids: ids, image: image, frame: frame, event: event)
    }

    /// A press on a row: a click is the list's own, as before; a drag moves the rows within the list, and over the
    /// blend and opacity controls too, where a release puts them first, until the pointer leaves the Layers panel or
    /// rises above those controls, when it becomes an ordinary drag, to copy into another tab or onto the canvas. The
    /// system's own drag, used before, left the list the moment the pointer did.
    /// `click`, when given, is what a press that doesn't drag does, in place of the list's own click.
    private func trackRowPress(_ down: NSEvent, click: (() -> Void)? = nil) {
        let start = convert(down.locationInWindow, from: nil)
        let pressed = row(at: start)
        guard let window, let session, session.canEditLayers, displayedRows.indices.contains(pressed),
              down.modifierFlags.intersection([.command, .shift]).isEmpty, down.clickCount == 1 else {
            if let click { click() } else { super.mouseDown(with: down) }
            return
        }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp {
                if let click { click(); return }
                // A click: handed back, so the list takes it as it always has.
                window.postEvent(event, atStart: true)
                super.mouseDown(with: down)
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - start.x, point.y - start.y) >= 4 {
                dragRows(pressed: pressed, start: start, event: event)
                return
            }
        }
    }

    /// The rows a drag from `pressed` carries: the selection when it's one of them, otherwise just that row, in list
    /// order, leaving out anything inside a dragged folder, which the folder brings along.
    private func draggedIDs(pressed: Int) -> [UUID] {
        let rows = displayedRows
        let indexes = selectedRowIndexes.contains(pressed) ? selectedRowIndexes : IndexSet(integer: pressed)
        let picked = indexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
        guard let session else { return picked }
        let carried = picked.reduce(into: Set<UUID>()) { $0.formUnion(session.descendantIDs(of: $1)) }
        return picked.filter { !carried.contains($0) }
    }

    /// Where a dragged row would land: above `row` (or below the last row), into the folder at `row`, or, in the gap
    /// under a folder's last layer, at the bottom of that folder, `bottomOf`. In the gap over the top of a clipping
    /// group the drop says which side it's on: `clippedTo` the group's base, joining it, or `unclipped`, above it.
    struct DropTarget: Equatable {
        var row: Int
        var intoFolder = false
        var bottomOf: UUID?
        var clippedTo: UUID?
        var unclipped = false
    }

    /// Where a release at `y` (list coordinates) of `ids` lands: above a row, past the last, or into a folder over its
    /// middle.
    private func dropTarget(at y: CGFloat, for ids: [UUID]) -> DropTarget {
        let rows = displayedRows
        guard !rows.isEmpty else { return DropTarget(row: 0) }
        if y < rect(ofRow: 0).minY { return DropTarget(row: 0, unclipped: rows[0].maskSourceID != nil) }
        let index = row(at: NSPoint(x: 1, y: y))
        if index >= 0 {
            let frame = rect(ofRow: index)
            if rows[index].isGroup, abs(y - frame.midY) < frame.height / 4 { return DropTarget(row: index, intoFolder: true) }
        }
        let gap = index < 0 ? rows.count : (y < rect(ofRow: index).midY ? index : index + 1)
        return choice(at: gap, y: y, for: ids)
    }

    /// One way a gap between rows can be taken, from the top of the gap down.
    private enum GapChoice { case bottomOf(UUID), beside, clippedTo(UUID) }

    /// Some gaps can be taken more than one way, and there the gap is split by height, as in Photoshop, each choice
    /// nearer the row it goes with:
    /// - under a folder's last layer, with the next row outside the folder: nearer the layer, the bottom of the folder
    ///   (the innermost first, when the layer closes several); nearer the next row, beside the folder.
    /// - over the top of a clipping group: nearer the row above, unclipped above the group; nearer the group, clipped
    ///   to its base along with the rest.
    private func choice(at gap: Int, y: CGFloat, for ids: [UUID]) -> DropTarget {
        let rows = displayedRows
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var choices: [GapChoice] = []
        let outer = rows.indices.contains(gap) ? rows[gap].parentID : nil
        if gap > 0, rows.indices.contains(gap - 1) {
            // The folders the gap closes, innermost first: none under a folder's own row, or where the row below
            // isn't outside them.
            var closing: [UUID] = []
            var parent = rows[gap - 1].parentID
            while let id = parent, id != outer, closing.count < 64 {
                closing.append(id)
                parent = byID[id]?.parentID
            }
            if parent == outer { choices += closing.map(GapChoice.bottomOf) }
        }
        choices.append(.beside)
        // Over the top of a clipping group (the row below clipped, the row above not clipped to the same base), when
        // what's dragged can be clipped: layers, not folders, and not the base itself.
        if rows.indices.contains(gap), let base = rows[gap].maskSourceID,
           gap == 0 || rows[gap - 1].maskSourceID != base,
           ids.allSatisfy({ $0 != base && byID[$0]?.isGroup == false }) {
            choices.append(.clippedTo(base))
        }
        let clips = choices.count > 1 && { if case .clippedTo = choices.last { true } else { false } }()
        guard choices.count > 1 else { return DropTarget(row: gap) }
        // The span a drop at this gap covers: from the middle of the row above (or the top of the first) to the middle
        // of the row below (a folder's quarter, its middle being "into"), or half a row past the last row.
        let top: CGFloat, bottom: CGFloat
        if gap > 0 { top = rect(ofRow: gap - 1).midY } else { top = rect(ofRow: 0).minY }
        if rows.indices.contains(gap) {
            let below = rect(ofRow: gap)
            bottom = rows[gap].isGroup ? below.minY + below.height / 4 : below.midY
        } else {
            let above = rect(ofRow: gap - 1)
            bottom = above.maxY + above.height / 2
        }
        let band = min(choices.count - 1, max(0, Int((y - top) / max(1, bottom - top) * CGFloat(choices.count))))
        switch choices[band] {
        case .bottomOf(let folder): return DropTarget(row: gap, bottomOf: folder)
        case .beside: return DropTarget(row: gap, unclipped: clips)
        case .clippedTo(let base): return DropTarget(row: gap, clippedTo: base)
        }
    }

    /// Whether a plain drop above `row` lands clipped: between two rows of the same clipping group, it joins the group,
    /// as `adoptClipping` has it.
    private func joinsClipping(at row: Int) -> Bool {
        let rows = displayedRows
        guard row > 0, rows.indices.contains(row), let base = rows[row - 1].maskSourceID else { return false }
        return rows[row].id == base || rows[row].maskSourceID == base
    }

    /// How deep `id` sits among folders, for indenting the drop line.
    private func depth(of id: UUID?) -> Int {
        let byID = Dictionary(displayedRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var depth = 0, parent = id.flatMap { byID[$0] }?.parentID
        while let current = parent, depth < 64 { depth += 1; parent = byID[current]?.parentID }
        return depth
    }

    /// Whether a drag at `event` is still the list's: over the Layers panel and no higher than its blend and opacity
    /// controls. Past either, it leaves for an ordinary drag.
    private func dragStaysInList(_ event: NSEvent) -> Bool {
        guard let window, let content = window.contentView, let session, !session.layersPanelFrame.isEmpty else { return true }
        let point = CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
        guard session.layersPanelFrame.contains(point) else { return false }
        return session.layerControlsFrame.isEmpty || point.y >= session.layerControlsFrame.minY
    }

    private func snapshot(of view: NSView) -> NSImage? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    private func dragRows(pressed: Int, start: NSPoint, event first: NSEvent) {
        guard let window, let scroll = enclosingScrollView, let content = window.contentView,
              let coordinator = delegate as? NativeLayerList.Coordinator else { return }
        let ids = draggedIDs(pressed: pressed)
        guard !ids.isEmpty else { return }
        let rowFrame = rect(ofRow: pressed)
        let image = rowView(atRow: pressed, makeIfNecessary: false).flatMap(snapshot)
        // The picked-up row: half strength, so the list shows through it. It sits over the whole window, so it can follow
        // the pointer up over the blend and opacity controls.
        let picture = NSImageView(frame: .zero)
        picture.image = image
        picture.imageScaling = .scaleNone
        picture.alphaValue = 0.5
        content.addSubview(picture, positioned: .above, relativeTo: nil)
        let marker = NSView(frame: .zero)
        marker.wantsLayer = true
        addSubview(marker)
        // The Layers panel readies its controls for the drag now, in case it leaves the list and comes straight back.
        session?.layerDragIsOutside = true
        var leftList = false
        defer {
            picture.removeFromSuperview()
            marker.removeFromSuperview()
            if !leftList { session?.layerDragIsOutside = false }
        }
        let grab = NSPoint(x: start.x - rowFrame.minX, y: start.y - rowFrame.minY)
        var target: DropTarget?

        func follow(_ event: NSEvent) {
            var pointer = convert(event.locationInWindow, from: nil)
            // Held at or past the list's top or bottom edge, the list scrolls on.
            let visible = scroll.contentView.bounds
            let most = max(0, bounds.height - visible.height)
            if pointer.y < visible.minY + 6 { scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: max(0, visible.minY - 8))) }
            else if pointer.y > visible.maxY - 6 { scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: min(most, visible.minY + 8))) }
            scroll.reflectScrolledClipView(scroll.contentView)
            let shown = scroll.contentView.bounds
            // The picture follows the pointer, up over the controls too, but no lower than the list's last rows.
            let top = min(pointer.y - grab.y, shown.maxY - rowFrame.height)
            let x = convert(event.locationInWindow, from: nil).x - grab.x
            let corner = content.convert(NSPoint(x: x, y: top), from: self)
            picture.frame = NSRect(x: corner.x, y: content.isFlipped ? corner.y : corner.y - rowFrame.height,
                                   width: rowFrame.width, height: rowFrame.height)
            // Above the list, the release puts the rows first.
            pointer.y = min(max(pointer.y, shown.minY), shown.maxY - 1)
            let candidate = dropTarget(at: pointer.y, for: ids)
            if coordinator.canDrop(ids, at: candidate.row, intoFolder: candidate.intoFolder, bottomOf: candidate.bottomOf) {
                target = candidate
                let rows = displayedRows
                if candidate.intoFolder {
                    marker.frame = rect(ofRow: candidate.row).insetBy(dx: 2, dy: 1)
                    marker.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
                    marker.layer?.cornerRadius = 5
                } else {
                    let lineY = candidate.row < rows.count ? rect(ofRow: candidate.row).minY : rect(ofRow: rows.count - 1).maxY
                    // Indented to the depth the layer would land at: inside a folder, in line with its layers, and
                    // clipped, in line with the clipped layers.
                    let level: Int
                    if let folder = candidate.bottomOf { level = depth(of: folder) + 1 }
                    else if candidate.row < rows.count {
                        let clipped = candidate.clippedTo != nil || (!candidate.unclipped && joinsClipping(at: candidate.row))
                        level = depth(of: rows[candidate.row].id) + (clipped ? 1 : 0)
                    } else { level = 0 }
                    let indent = 4 + CGFloat(min(level, 8)) * 24
                    marker.frame = NSRect(x: indent, y: max(0, lineY - 1), width: bounds.width - indent - 4, height: 2)
                    marker.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                    marker.layer?.cornerRadius = 1
                }
                marker.isHidden = false
            } else {
                target = nil
                marker.isHidden = true
            }
            Self.rowDragStepForTesting?(self, picture, target)
        }

        follow(first)
        var last = first
        // A copy with Option held as the drag began or as it's dropped: let go of a moment before the button, it used to
        // be a move, which right above the original changed nothing.
        func release(option: Bool) {
            guard let target else { return }
            coordinator.drop(ids, at: target.row, intoFolder: target.intoFolder, bottomOf: target.bottomOf,
                             clippedTo: target.clippedTo, unclipped: target.unclipped,
                             copying: first.modifierFlags.contains(.option) || option)
        }
        while true {
            guard let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                               until: Date(timeIntervalSinceNow: 0.05), inMode: .eventTracking, dequeue: true) else {
                if NSEvent.pressedMouseButtons & 1 != 0 {
                    follow(last) // held near an edge: it keeps scrolling
                    continue
                }
                // The button is up but its mouse-up hasn't arrived: let go just as the wait ran out, the mouse-up is
                // usually on its way. Taken as no release at all, about one quick drag in three dropped nothing.
                let up = window.nextEvent(matching: .leftMouseUp, until: Date(timeIntervalSinceNow: 0.25), inMode: .eventTracking, dequeue: true)
                Self.rowDragEndForTesting?(up == nil ? "no up" : "late up")
                if let up { follow(up) }
                release(option: (up ?? last).modifierFlags.contains(.option) || NSEvent.modifierFlags.contains(.option))
                return
            }
            switch event.type {
            case .leftMouseUp:
                Self.rowDragEndForTesting?("up")
                follow(event)
                release(option: event.modifierFlags.contains(.option))
                return
            case .keyDown where event.keyCode == 53:
                return
            case .leftMouseDragged:
                last = event
                if !dragStaysInList(event) {
                    // Out of the Layers panel, or above its controls: the ordinary drag, to copy into another tab or
                    // onto the canvas.
                    let pointer = convert(event.locationInWindow, from: nil)
                    let frame = NSRect(x: pointer.x - grab.x, y: pointer.y - grab.y, width: rowFrame.width, height: rowFrame.height)
                    picture.removeFromSuperview()
                    marker.removeFromSuperview()
                    leftList = true
                    beginsOutsideDrag(self, ids, image, frame, event)
                    return
                }
                follow(event)
            default:
                break
            }
        }
    }

    /// The system's drag, carrying each row's layer as the list's own drags did, so the tabs and the canvas take it.
    func beginSystemDrag(ids: [UUID], image row: NSImage?, frame: NSRect, event: NSEvent) {
        // macOS draws a drag a little see-through on its own; faded further, the picture reads at the same half strength
        // it has in the list, wherever it goes.
        let image = row.map { row in
            NSImage(size: row.size, flipped: false) { rect in
                row.draw(in: rect, from: .zero, operation: .copy, fraction: 0.6)
                return true
            }
        }
        session?.layerDragImage = image
        session?.layerDragIsOutside = true
        let items = ids.enumerated().map { index, id in
            let item = NSPasteboardItem()
            item.setString(id.uuidString, forType: NativeLayerList.Coordinator.layerType)
            let dragging = NSDraggingItem(pasteboardWriter: item)
            dragging.setDraggingFrame(frame.offsetBy(dx: 0, dy: CGFloat(index) * 4), contents: image)
            return dragging
        }
        // Its own source rather than the list, which would redo the dragged picture at its own, smaller size.
        let source = LayerRowDragSource(table: self)
        outsideDragSource = source
        let dragging = beginDraggingSession(with: items, event: event, source: source)
        // Kept as the row looks in the list, full size, rather than gathered into the smaller stacked image.
        dragging.draggingFormation = .none
        // Handed its picture afresh, macOS shows it smaller until it's set again; set again now, before the drag's first
        // frame, rather than as it first moves.
        if let image {
            dragging.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                item.setDraggingFrame(NSRect(origin: item.draggingFrame.origin, size: image.size), contents: image)
            }
        }
    }
    override func keyDown(with event: NSEvent) {
        guard let event = ShortcutSettings.shared.canvasEvent(event) else { return }
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if event.keyCode == 53, session?.transformEdit != nil {
            session?.cancelTransform()
        } else if [36, 76].contains(event.keyCode), session?.transformEdit != nil {
            session?.commitTransform()
        } else if plain, event.keyCode == 48 {
            session?.cycleToolMode()
        } else if plain, event.charactersIgnoringModifiers?.lowercased() == "x" {
            session?.swapPaletteColors()
        } else if plain, event.charactersIgnoringModifiers?.lowercased() == "d" {
            session?.resetPaletteColors()
        } else if plain, event.charactersIgnoringModifiers?.lowercased() == "t" {
            session?.selectTool(.type)
        } else if plain, event.charactersIgnoringModifiers?.lowercased() == "f" {
            // Toggle Fullscreen, through its menu item, as on the canvas; the list used to take it as typing to a row.
            _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
        } else if plain, ["a", "v", "h", "z", "b", "e", "g", "l", "m", "w", "j", "s", "u", "r", "i", "c"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "") {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "m" { if !event.isARepeat { session?.pressMarqueeKey() } }
            else if key == "l" { if !event.isARepeat { session?.pressLassoKey() } }
            else if key == "b" || key == "e" {
                session?.selectTool(.brush)
                session?.brushMode = key == "e" ? .erase : .paint
            }
            else if key == "w" { if !event.isARepeat { session?.pressWandKey() } }
            else { session?.selectTool(key == "a" ? .idle : key == "i" ? .eyedropper : key == "c" ? .crop : key == "r" ? .blur : key == "b" ? .brush : key == "g" ? .gradient : key == "l" ? .lasso : key == "m" ? .marquee : key == "j" ? .spotHealing : key == "s" ? .cloneStamp : key == "u" ? .shape : key == "v" ? .move : key == "h" ? .hand : .zoom) }
        } else if plain, let digit = Int(event.charactersIgnoringModifiers ?? ""), session?.usesOpacityKeys == true {
            session?.typeOpacityDigit(digit)
        // With the Move tool the arrows move the layer, as on the canvas, rather than changing the row selection.
        } else if event.modifierFlags.intersection([.command, .control]).isEmpty,
                  session?.transformEdit != nil || session?.tool == .move, [123, 124, 125, 126].contains(event.keyCode) {
            // Shift for 10 px; Option moves a copy, leaving the layer where it was.
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            if event.modifierFlags.contains(.option) { session?.duplicateAndNudgeLayer(dx: dx, dy: dy) }
            else { session?.nudgeLayer(dx: dx, dy: dy) }
        } else if [51, 117].contains(event.keyCode), plain {
            session?.deleteKeyPressed()
        } else { super.keyDown(with: event) }
    }
}

private final class LayerCell: NSTableCellView, NSTextFieldDelegate {
    /// The layer's own name, without the mark a clipped layer's row shows in front of it.
    private var layerName = ""
    private var renaming = false
    private let eye = EyeSwipeButton()
    private let effectRows = NSStackView()
    private var effectButtons: [LayerEffectRow] = []
    private let disclosure = NSButton()
    private var indentation: NSLayoutConstraint!
    private let thumbnail = LayerThumbnailButton()
    private let maskThumbnail = LayerThumbnailButton()
    private let disabledMaskMark = MaskDisabledMark(labelWithString: "╱")
    /// "GIF" after the size of an animated layer, or "16-Bit" or "HDR" after that of a layer keeping more than 8 bits a
    /// channel (`DeepLayer`), gone once it's rasterized to 8.
    private let depthTag = LayerTag()
    /// Holds the tag inside the row while it shows; hidden, it gives its room back to the size.
    private var depthTagFits: NSLayoutConstraint!
    /// Between the thumbnails: the chain while layer and mask are linked, empty (still clickable) once unlinked.
    private let linkButton = NSButton()
    private var maskGap: NSLayoutConstraint!
    /// The chain symbol runs corner to corner; turned 45° counterclockwise it stands upright in a narrow gap.
    private static let linkImage: NSImage? = {
        guard let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: "Linked")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)) else { return nil }
        let side = max(symbol.size.width, symbol.size.height)
        let image = NSImage(size: NSSize(width: ceil(side * 0.7), height: ceil(side * 1.45)), flipped: false) { rect in
            let turn = NSAffineTransform()
            turn.translateX(by: rect.midX, yBy: rect.midY)
            turn.rotate(byDegrees: 45)
            turn.concat()
            symbol.draw(in: NSRect(x: -symbol.size.width / 2, y: -symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }()
    private var maskWidth: NSLayoutConstraint!
    /// Fixed slots keep names aligned while the thumbnails inside take the canvas's shape.
    private let thumbnailSlot = NSLayoutGuide()
    private let maskSlot = NSLayoutGuide()
    private var thumbnailWidth: NSLayoutConstraint!
    private var thumbnailHeight: NSLayoutConstraint!
    private var maskThumbnailWidth: NSLayoutConstraint!
    private var maskThumbnailHeight: NSLayoutConstraint!
    private let nameLabel = NSTextField(labelWithString: "")
    private let dimensions = NSTextField(labelWithString: "")
    private var layerID: UUID?
    private weak var session: EditorSession?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        effectRows.orientation = .vertical
        effectRows.alignment = .leading
        effectRows.spacing = 0
        effectRows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectRows)
        NSLayoutConstraint.activate([
            effectRows.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectRows.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectRows.topAnchor.constraint(equalTo: topAnchor, constant: 52)
        ])
        disclosure.isBordered = false
        disclosure.target = self
        disclosure.action = #selector(toggleExpansion)
        eye.isBordered = false
        eye.target = self
        eye.action = #selector(toggleVisibility)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        for button in [thumbnail, maskThumbnail] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.wantsLayer = true
            button.layer?.cornerRadius = 3
            button.target = self
        }
        thumbnail.action = #selector(selectImage)
        maskThumbnail.action = #selector(selectMask)
        maskThumbnail.isMaskTarget = true
        thumbnail.loadsSelection = true
        thumbnail.toolTip = "Select layer; Cmd-click to select its pixels (Cmd-Shift adds, Cmd-Option subtracts)"
        maskThumbnail.imageScaling = .scaleProportionallyUpOrDown
        linkButton.isBordered = false
        linkButton.title = ""
        linkButton.imagePosition = .imageOnly
        linkButton.contentTintColor = .secondaryLabelColor
        linkButton.target = self
        linkButton.action = #selector(toggleMaskLink)
        disabledMaskMark.font = .systemFont(ofSize: 32, weight: .medium)
        disabledMaskMark.textColor = .systemRed
        disabledMaskMark.isHidden = true
        depthTag.isHidden = true
        nameLabel.lineBreakMode = .byTruncatingTail
        // One line, whatever the name holds: a text layer named after a paragraph would otherwise grow the row.
        nameLabel.usesSingleLineMode = true
        nameLabel.maximumNumberOfLines = 1
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.wantsLayer = true
        dimensions.font = .systemFont(ofSize: 10)
        dimensions.textColor = .secondaryLabelColor
        for view in [eye, disclosure, thumbnail, linkButton, maskThumbnail, disabledMaskMark, depthTag, nameLabel, dimensions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // A faint hairline along the bottom of each row marks where one layer ends and the next begins.
        let edge = RowEdgeLine()
        edge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(edge)
        NSLayoutConstraint.activate([
            edge.leadingAnchor.constraint(equalTo: leadingAnchor), edge.trailingAnchor.constraint(equalTo: trailingAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor), edge.heightAnchor.constraint(equalToConstant: 1),
        ])
        indentation = disclosure.leadingAnchor.constraint(equalTo: eye.trailingAnchor, constant: 0)
        addLayoutGuide(thumbnailSlot)
        addLayoutGuide(maskSlot)
        maskWidth = maskSlot.widthAnchor.constraint(equalToConstant: 0)
        maskGap = maskSlot.leadingAnchor.constraint(equalTo: thumbnailSlot.trailingAnchor, constant: 5)
        thumbnailWidth = thumbnail.widthAnchor.constraint(equalToConstant: 36)
        thumbnailHeight = thumbnail.heightAnchor.constraint(equalToConstant: 36)
        maskThumbnailWidth = maskThumbnail.widthAnchor.constraint(equalToConstant: 30)
        maskThumbnailHeight = maskThumbnail.heightAnchor.constraint(equalToConstant: 30)
        NSLayoutConstraint.activate([
            eye.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            eye.centerYAnchor.constraint(equalTo: topAnchor, constant: 26),
            eye.widthAnchor.constraint(equalToConstant: 20), eye.heightAnchor.constraint(equalToConstant: 32),
            indentation,
            disclosure.centerYAnchor.constraint(equalTo: topAnchor, constant: 26),
            disclosure.widthAnchor.constraint(equalToConstant: 16), disclosure.heightAnchor.constraint(equalToConstant: 24),
            thumbnailSlot.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor, constant: -2),
            thumbnailSlot.widthAnchor.constraint(equalToConstant: 36),
            thumbnailSlot.topAnchor.constraint(equalTo: topAnchor), thumbnailSlot.bottomAnchor.constraint(equalTo: topAnchor, constant: 52),
            thumbnail.centerXAnchor.constraint(equalTo: thumbnailSlot.centerXAnchor),
            thumbnail.centerYAnchor.constraint(equalTo: topAnchor, constant: 26),
            thumbnailWidth, thumbnailHeight,
            maskGap,
            linkButton.centerXAnchor.constraint(equalTo: maskSlot.leadingAnchor, constant: -6.5),
            linkButton.centerYAnchor.constraint(equalTo: topAnchor, constant: 26),
            linkButton.widthAnchor.constraint(equalToConstant: 9), linkButton.heightAnchor.constraint(equalToConstant: 20),
            maskWidth,
            maskSlot.topAnchor.constraint(equalTo: topAnchor), maskSlot.bottomAnchor.constraint(equalTo: topAnchor, constant: 52),
            maskThumbnail.centerXAnchor.constraint(equalTo: maskSlot.centerXAnchor),
            maskThumbnail.centerYAnchor.constraint(equalTo: topAnchor, constant: 26),
            maskThumbnailWidth, maskThumbnailHeight,
            // Inside the 2 pt selection outline, touching it on the right and bottom.
            disabledMaskMark.centerXAnchor.constraint(equalTo: maskThumbnail.centerXAnchor),
            disabledMaskMark.centerYAnchor.constraint(equalTo: maskThumbnail.centerYAnchor),
            nameLabel.leadingAnchor.constraint(equalTo: maskSlot.trailingAnchor, constant: 5),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            dimensions.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            dimensions.trailingAnchor.constraint(lessThanOrEqualTo: nameLabel.trailingAnchor),
            dimensions.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3),
            depthTag.leadingAnchor.constraint(equalTo: dimensions.trailingAnchor, constant: 5),
            depthTag.centerYAnchor.constraint(equalTo: dimensions.centerYAnchor)
        ])
        depthTagFits = depthTag.trailingAnchor.constraint(lessThanOrEqualTo: nameLabel.trailingAnchor)
        // A narrow panel truncates the size before the tag.
        dimensions.lineBreakMode = .byTruncatingTail
        dimensions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ layer: ImageLayer, enabled: Bool, session: EditorSession, depth: Int, visible: Bool) {
        self.session = session
        for row in effectButtons { effectRows.removeArrangedSubview(row); row.removeFromSuperview() }
        effectButtons = (layer.effects?.kinds ?? []).map { kind in
            let row = LayerEffectRow(session: session, layerID: layer.id, kind: kind,
                                     enabled: layer.effects?.isEnabled(kind) == true,
                                     // The same step in as the row above them, so a clipped layer's effects sit
                                     // under its name rather than out to the left of it.
                                     indent: CGFloat(min(depth, 8)) * 24 + (layer.maskSourceID == nil ? 0 : 24))
            effectRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: effectRows.widthAnchor).isActive = true
            return row
        }
        // A folder steps its contents in by the same distance a clipping mask does; the two add up.
        indentation.constant = CGFloat(min(depth, 8)) * 24 + (layer.maskSourceID == nil ? 0 : 24)
        disclosure.isHidden = !layer.isGroup
        // While the panel filters, folders list themselves opened; the chevron says so, and collapsing
        // waits until the filter is off (toggling now would change nothing the list shows).
        disclosure.isEnabled = enabled && !session.isFilteringLayers
        disclosure.image = NSImage(systemSymbolName: session.isFilteringLayers || !session.collapsedGroupIDs.contains(layer.id) ? "chevron.down" : "chevron.right", accessibilityDescription: "Expand or collapse folder")
        // Pixel layers and masks show the whole canvas with their pixels where they sit, as Photoshop does;
        // editable text, adjustments and folders keep a square icon. Pictures redraw only when what they show changes.
        let canvas = session.document?.size ?? CGSize(width: 1, height: 1)
        let editableText = layer.liveText != nil
        let framed = layer.adjustment == nil && !layer.isGroup && !editableText
        let layerSize = framed ? CanvasThumbnail.fittedSize(canvas: canvas, box: 36) : CGSize(width: 36, height: 36)
        thumbnailWidth.constant = layerSize.width
        thumbnailHeight.constant = layerSize.height
        updateThumbnail(for: layer, canvas: canvas)
        let maskSize = CanvasThumbnail.fittedSize(canvas: canvas, box: 30)
        maskThumbnailWidth.constant = maskSize.width
        maskThumbnailHeight.constant = maskSize.height
        let maskKey = ThumbnailKey(image: layer.mask.map { ObjectIdentifier($0.asset.thumbnail) }, transform: layer.maskTransform, canvas: canvas)
        if layerID != layer.id || maskThumbnailKey != maskKey {
            maskThumbnail.image = layer.mask.map { CanvasThumbnail.mask($0.asset.thumbnail, transform: layer.maskTransform, canvas: canvas, box: 30) }
            maskThumbnailKey = maskKey
        }
        layerID = layer.id
        maskThumbnail.isHidden = layer.mask == nil
        maskThumbnail.layerID = layer.id
        maskWidth.constant = layer.mask == nil ? 0 : 30
        disabledMaskMark.isHidden = layer.mask?.isEnabled != false
        thumbnail.isEnabled = !session.showsBusy && !session.isImporting
        maskThumbnail.isEnabled = thumbnail.isEnabled
        let linkable = layer.mask != nil && layer.adjustment == nil && !layer.isGroup
        maskGap.constant = linkable ? 13 : 5
        linkButton.isHidden = !linkable
        linkButton.image = layer.mask?.isLinked == false ? nil : Self.linkImage
        linkButton.isEnabled = thumbnail.isEnabled
        linkButton.toolTip = layer.mask?.isLinked == false ? "Link layer and mask so they move together"
            : "Unlink layer and mask to move or transform them separately"
        linkButton.setAccessibilityLabel(layer.mask?.isLinked == false ? "Link mask: \(layer.name)" : "Unlink mask: \(layer.name)")
        thumbnail.toolTip = editableText ? "Editable text layer" : "Select image pixels"
        maskThumbnail.toolTip = "Select layer mask; Option-click to view it alone; Shift-click to enable/disable; Cmd-click to select its black areas (Cmd-Shift adds, Cmd-Option subtracts)"
        thumbnail.setAccessibilityLabel("Select \(editableText ? "text" : "image"): \(layer.name)")
        maskThumbnail.setAccessibilityLabel("Select mask: \(layer.name)")
        updateTarget()
        layerName = layer.name
        // A reused cell must not carry another row's half-finished rename.
        if renaming, layerID != layer.id { restoreLabel() }
        if !renaming { nameLabel.stringValue = (layer.maskSourceID == nil ? "" : "↳ ") + layer.name }
        dimensions.stringValue = layer.liveText != nil ? "Text · Double-click to edit" : layer.adjustment != nil ? "Adjustment · Double-click to edit" : layer.isGroup ? "Folder" : layer.sizeLabel
        depthTag.text = layer.depthLabel ?? ""
        depthTag.toolTip = layer.gifAnimation != nil ? "Animated GIF: select it to show its frames under the canvas"
            : layer.asset?.isHDR == true ? "HDR layer: keeps light brighter than white, shown as white"
            : "16-bit layer: keeps 16 bits a channel"
        depthTag.isHidden = layer.depthLabel == nil || layer.maskSourceID != nil
        depthTagFits.isActive = !depthTag.isHidden
        if let source = layer.maskSourceID {
            let sourceName = session.document?.layers.first(where: { $0.id == source })?.name ?? "Missing source"
            dimensions.stringValue = "Clipped to \(sourceName)"
            dimensions.toolTip = "Clipping mask based on \(sourceName). Option-click the bottom of its row to release."
        } else { dimensions.toolTip = nil }
        eye.image = NSImage(systemSymbolName: layer.isVisible ? "eye" : "eye.slash", accessibilityDescription: nil)
        eye.setAccessibilityLabel("\(layer.isVisible ? "Hide" : "Show") \(layer.name)")
        eye.isEnabled = enabled
        eye.layerID = layer.id
        eye.session = session
        alphaValue = visible ? 1 : 0.35
    }
    private var maskThumbnailKey: ThumbnailKey?
    func selectEffect(at point: NSPoint, editing: Bool) -> Bool {
        guard let row = effectButtons.first(where: { $0.bounds.contains($0.convert(point, from: nil)) }) else { return false }
        row.select(editing: editing)
        return true
    }
    func updateTarget() {
        effectButtons.forEach { $0.updateSelection() }
        if let layer = session?.document?.layers.first(where: { $0.id == layerID }),
           let sourceID = layer.maskSourceID,
           let source = session?.document?.layers.first(where: { $0.id == sourceID }) {
            dimensions.stringValue = "Clipped to \(source.name)"
            dimensions.toolTip = "Clipping mask based on \(source.name). Option-click the bottom of its row to release."
        }
        let active = session?.activeLayerID == layerID && session?.selectedLayerIDs.count == 1
        let mask = session?.isMaskSelected == true
        thumbnail.layer?.borderColor = NSColor.controlAccentColor.cgColor
        maskThumbnail.layer?.borderColor = NSColor.controlAccentColor.cgColor
        thumbnail.layer?.borderWidth = active && !mask ? 2 : 0
        maskThumbnail.layer?.borderWidth = active && mask ? 2 : 0
        // Shown alone on the canvas, the mask is outlined in white rather than the accent.
        if active, session?.maskAloneLayer?.id == layerID { maskThumbnail.layer?.borderColor = NSColor.white.cgColor }
    }
    /// Types the layer's name in the row: Return keeps it, Escape leaves it as it was, as does clicking away.
    func beginRenaming() {
        // Not `canEditLayers`: that is false while a rename is pending, which is exactly when this runs.
        guard !renaming, let session, layerID != nil,
              session.document != nil, !session.isProjectBusy, !session.isImporting else { return }
        renaming = true
        nameLabel.isEditable = true
        nameLabel.isSelectable = true
        nameLabel.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        nameLabel.delegate = self
        nameLabel.stringValue = layerName
        window?.makeFirstResponder(nameLabel)
        nameLabel.currentEditor()?.selectAll(nil)
    }
    private func restoreLabel() {
        renaming = false
        nameLabel.isEditable = false
        nameLabel.isSelectable = false
        nameLabel.layer?.backgroundColor = nil
        nameLabel.delegate = nil
    }
    private func endRenaming(keeping: Bool) {
        guard renaming, let session, let layerID else { return }
        let typed = nameLabel.stringValue
        restoreLabel()
        if keeping { session.renameLayer(layerID, to: typed) }
        if session.renamingLayerID == layerID { session.renamingLayerID = nil }
        // Show whatever name the layer ended up with, marked as the row shows it.
        if let layer = session.document?.layers.first(where: { $0.id == layerID }) {
            layerName = layer.name
            nameLabel.stringValue = (layer.maskSourceID == nil ? "" : "↳ ") + layer.name
        }
        // Hand focus back to the list, so tool shortcuts and the arrow keys work straight away.
        var ancestor = superview
        while ancestor != nil && !(ancestor is NSTableView) { ancestor = ancestor?.superview }
        if let table = ancestor { window?.makeFirstResponder(table) }
    }
    func controlTextDidEndEditing(_ notification: Notification) { endRenaming(keeping: true) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        endRenaming(keeping: false)
        return true
    }
    @objc private func selectImage() { if let layerID { session?.selectLayerTarget(layerID, mask: false) } }
    @objc private func toggleMaskLink() { if let layerID { session?.toggleMaskLink(layerID) } }
    /// Whether a window point lands on one of the row's buttons rather than its name.
    func isOnControl(_ windowPoint: NSPoint) -> Bool {
        [eye, disclosure, thumbnail, linkButton, maskThumbnail].contains { !$0.isHidden && $0.bounds.contains($0.convert(windowPoint, from: nil)) }
    }
    @objc func loadMaskSelection() {
        guard let layerID else { return }
        session?.loadMaskSelection(layerID: layerID, mode: Self.loadMode)
    }
    @objc func loadLayerSelection() {
        guard let layerID else { return }
        session?.loadLayerSelection(layerID: layerID, mode: Self.loadMode)
    }
    /// Cmd-Shift adds and Cmd-Option subtracts, as in Photoshop.
    private static var loadMode: SelectionMode {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        return flags.contains(.option) ? .subtract : flags.contains(.shift) ? .add : .replace
    }
    @objc func toggleMaskAlone() {
        guard let layerID else { return }
        session?.toggleMaskAlone(layerID)
    }
    @objc private func selectMask() {
        guard let layerID else { return }
        session?.selectLayerTarget(layerID, mask: true)
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { session?.toggleLayerMask() }
    }
    @objc private func toggleExpansion() { if let layerID { session?.toggleGroupExpansion(layerID) } }
    private var thumbnailKey: ThumbnailKey?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let document = session?.document, let layer = document.layers.first(where: { $0.id == layerID }) else { return }
        updateThumbnail(for: layer, canvas: document.size)
    }

    private func updateThumbnail(for layer: ImageLayer, canvas: CGSize) {
        let editableText = layer.liveText != nil
        let framed = layer.adjustment == nil && !layer.isGroup && !editableText
        let light = framed && CompositorAppearance.isLight(effectiveAppearance)
        let key = ThumbnailKey(image: layer.asset.map { ObjectIdentifier($0.thumbnail) }, transform: layer.transform,
                               canvas: canvas, editableText: editableText, lightAppearance: light)
        guard layerID != layer.id || thumbnailKey != key else { return }
        thumbnail.image = layer.adjustment.map { Self.adjustmentIcon($0.kind.symbol, description: $0.kind.rawValue, quarterTurnClockwise: $0.kind == .curves) }
            ?? (layer.isGroup ? Self.folderIcon
                : editableText ? Self.adjustmentIcon("textformat", description: "Editable text")
                : CanvasThumbnail.layer(layer.asset?.thumbnail, transform: layer.transform, canvas: canvas,
                                       box: 36, lightAppearance: light))
        thumbnailKey = key
    }
    @objc private func toggleVisibility() { if let layerID { session?.toggleLayerVisibility(layerID) } }
    /// Adjustment layers' icons, a little smaller than a bare symbol shows in the thumbnail (roughly
    /// 15.5 pt instead of 18). Drawn into a 36 pt template image (the thumbnail's size), which the button
    /// shows 1:1 and still tints; 1.21× the symbol's natural size lands the glyph there.
    private static var adjustmentIcons: [String: NSImage] = [:]
    /// The folder symbol at 80% of the size it would fill the thumbnail slot with.
    private static let folderIcon: NSImage? = {
        guard let symbol = NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder") else { return nil }
        let fit = 36 * 0.8 / max(symbol.size.width, symbol.size.height)
        let size = NSSize(width: symbol.size.width * fit, height: symbol.size.height * fit)
        let icon = NSImage(size: NSSize(width: 36, height: 36), flipped: false) { bounds in
            symbol.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Folder"
        return icon
    }()
    private static func adjustmentIcon(_ symbolName: String, description: String, quarterTurnClockwise: Bool = false) -> NSImage? {
        if let icon = adjustmentIcons[symbolName] { return icon }
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: description) else { return nil }
        let size = NSSize(width: symbol.size.width * 1.21, height: symbol.size.height * 1.21)
        let icon = NSImage(size: NSSize(width: 36, height: 36), flipped: false) { bounds in
            let transform = NSAffineTransform()
            transform.translateX(by: bounds.midX, yBy: bounds.midY)
            // y points up in this image, so a negative angle turns clockwise.
            if quarterTurnClockwise { transform.rotate(byDegrees: -90) }
            transform.concat()
            symbol.draw(in: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = description
        adjustmentIcons[symbolName] = icon
        return icon
    }
}

/// An effect belongs visually to its layer but has its own selection and visibility control.
private final class LayerEffectRow: NSView, NSDraggingSource {
    fileprivate weak var session: EditorSession?
    fileprivate let layerID: UUID
    fileprivate let kind: LayerEffectKind
    private var copyDown: NSEvent?
    private let eye = NSButton()
    private let label: NSTextField
    init(session: EditorSession, layerID: UUID, kind: LayerEffectKind, enabled: Bool, indent: CGFloat) {
        self.session = session; self.layerID = layerID; self.kind = kind
        label = NSTextField(labelWithString: kind.rawValue)
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        eye.isBordered = false
        eye.image = NSImage(systemSymbolName: enabled ? "eye" : "eye.slash", accessibilityDescription: nil)
        eye.imagePosition = .imageOnly
        eye.contentTintColor = .secondaryLabelColor
        eye.target = self; eye.action = #selector(toggle)
        eye.isEnabled = session.canEditLayers
        eye.setAccessibilityLabel((enabled ? "Hide " : "Show ") + kind.rawValue)
        label.font = .systemFont(ofSize: 11)
        label.textColor = enabled ? .labelColor : .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        for view in [eye, label] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            eye.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 38 + indent),
            eye.centerYAnchor.constraint(equalTo: centerYAnchor),
            eye.widthAnchor.constraint(equalToConstant: 20), eye.heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: eye.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
        toolTip = "Click to select; double-click to edit; Option-drag to copy " + kind.rawValue.lowercased()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(kind.rawValue + " effect")
        updateSelection()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        if flags.contains(.option), !flags.contains(.command) { return self }
        return eye.frame.contains(local) ? eye : self
    }
    func select(editing: Bool) {
        session?.selectEffect(kind, on: layerID, editing: editing)
        var ancestor = superview
        while let view = ancestor, !(view is NSTableView) { ancestor = view.superview }
        if let ancestor { window?.makeFirstResponder(ancestor) }
        updateSelection()
    }
    override func mouseDown(with event: NSEvent) {
        copyDown = nil
        if event.modifierFlags.contains(.option), !event.modifierFlags.contains(.command), session?.canEditLayers == true {
            copyDown = event
        } else { select(editing: event.clickCount > 1) }
    }
    override func mouseUp(with event: NSEvent) {
        if copyDown != nil { copyDown = nil; select(editing: false) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down = copyDown else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard dx * dx + dy * dy >= 9 else { return }
        copyDown = nil
        guard event.modifierFlags.contains(.option), session?.canEditLayers == true else { return }
        let item = NSPasteboardItem()
        item.setString(layerID.uuidString + ":" + kind.rawValue, forType: NativeLayerList.Coordinator.effectType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let snapshot = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            snapshot.addRepresentation(rep)
        }
        dragging.setDraggingFrame(bounds, contents: snapshot)
        beginDraggingSession(with: [dragging], event: down, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { select(editing: false); return true }
    @objc private func toggle() { session?.toggleEffect(kind, on: layerID) }
    func updateSelection() {
        let selected = session?.selectedEffect == LayerEffectSelection(layerID: layerID, kind: kind)
        layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor : NSColor.clear.cgColor
    }
}

/// Select on mouse-down, then let the table retain native drag and multiselect tracking.
private final class LayerThumbnailButton: NSButton, NSDraggingSource {
    /// The row's layer, for a mask thumbnail's Option-drag.
    var layerID: UUID?
    var isMaskTarget = false { didSet { updateTrackingAreas() } }
    /// Image thumbnails also load a selection on Cmd-click (masks always do).
    var loadsSelection = false { didSet { updateTrackingAreas() } }
    var cmdClickLoads: Bool { isMaskTarget || loadsSelection }
    private var hoverArea: NSTrackingArea?
    private var hovering = false
    private var modifierMonitor: Any?

    // Mask thumbnails show the load-selection cursor while hovered with Cmd held.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard cmdClickLoads else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                                                         .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) {
        guard cmdClickLoads else { return }
        hovering = true
        if modifierMonitor == nil {
            modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                guard let self else { return event }
                self.updateCursor(event.modifierFlags)
                DispatchQueue.main.async { [weak self] in self?.updateCursor(NSEvent.modifierFlags) }
                return event
            }
        }
        updateCursor(event.modifierFlags)
    }
    override func mouseMoved(with event: NSEvent) { if hovering { updateCursor(event.modifierFlags) } }
    override func cursorUpdate(with event: NSEvent) {
        if hovering { updateCursor(event.modifierFlags) } else { super.cursorUpdate(with: event) }
    }
    override func mouseExited(with event: NSEvent) {
        guard hovering else { return }
        hovering = false
        if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
        modifierMonitor = nil
        // The list decides what the cursor is anywhere else in the row; leaving a thumbnail is not a reason to
        // drop the clipping or duplicate cursor it is showing.
        var ancestor = superview
        while ancestor != nil && !(ancestor is LayerTableView) { ancestor = ancestor?.superview }
        if let table = ancestor as? LayerTableView { table.refreshClippingCursor(NSEvent.modifierFlags) }
        else { NSCursor.arrow.set() }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, let modifierMonitor { NSEvent.removeMonitor(modifierMonitor); self.modifierMonitor = nil }
    }
    private func updateCursor(_ flags: NSEvent.ModifierFlags) {
        guard hovering, isEnabled else { return }
        if flags.contains(.option), !flags.contains(.command) {
            var ancestor = superview
            while ancestor != nil && !(ancestor is LayerTableView) { ancestor = ancestor?.superview }
            (ancestor as? LayerTableView)?.refreshClippingCursor(flags)
            return
        }
        (flags.contains(.command) ? CanvasView.loadSelectionCursor : NSCursor.arrow).set()
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        var ancestor = superview
        while ancestor != nil && !(ancestor is NSTableView) { ancestor = ancestor?.superview }
        guard let table = ancestor as? NSTableView else { super.mouseDown(with: event); return }
        if event.modifierFlags.contains(.option), !event.modifierFlags.contains(.command) {
            if isMaskTarget, !isHidden { dragMaskCopy(event); return }
            table.mouseDown(with: event)
            return
        }
        if cmdClickLoads && event.modifierFlags.contains(.command) {
            // Cmd-click on a thumbnail loads a selection; elsewhere in the row it multi-selects.
            _ = target?.perform(isMaskTarget ? #selector(LayerCell.loadMaskSelection) : #selector(LayerCell.loadLayerSelection))
            return
        }
        if isMaskTarget && event.modifierFlags.contains(.shift) {
            sendAction(action, to: target)
            return
        }
        if event.modifierFlags.intersection([.command, .shift]).isEmpty { sendAction(action, to: target) }
        table.mouseDown(with: event)
    }
}

extension LayerThumbnailButton {
    /// Option-drag from a mask thumbnail carries a copy of the mask to another row; a click without a drag shows
    /// the mask alone on the canvas, or the composite again, as in Photoshop.
    fileprivate func dragMaskCopy(_ down: NSEvent) {
        guard let window, let layerID else { return }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { _ = target?.perform(#selector(LayerCell.toggleMaskAlone)); return }
            let dx = event.locationInWindow.x - down.locationInWindow.x, dy = event.locationInWindow.y - down.locationInWindow.y
            guard dx * dx + dy * dy >= 9 else { continue }
            let item = NSPasteboardItem()
            item.setString(layerID.uuidString, forType: NativeLayerList.Coordinator.maskType)
            let dragging = NSDraggingItem(pasteboardWriter: item)
            let snapshot = NSImage(size: bounds.size)
            if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
                cacheDisplay(in: bounds, to: rep)
                snapshot.addRepresentation(rep)
            }
            dragging.setDraggingFrame(bounds, contents: snapshot)
            beginDraggingSession(with: [dragging], event: down, source: self)
            return
        }
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }
}
/// One device pixel of faint white, ignored by clicks.
private final class RowEdgeLine: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? 2
        NSColor.white.withAlphaComponent(0.06).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1 / scale).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
/// A layer's eye. Pressing it shows or hides the layer; keeping the button down and dragging up or down the list
/// gives every eye passed over the same state, as in Photoshop.
private final class EyeSwipeButton: NSButton {
    var layerID: UUID?
    weak var session: EditorSession?
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let layerID, let session, let window,
              let visible = session.beginVisibilitySwipe(layerID) else { return }
        // Showing or hiding a layer reloads its row, which can take this very button out of the list; tracking the
        // drag here, rather than waiting for mouseDragged and mouseUp to arrive, keeps the undo step from being left
        // open if it does.
        defer { session.endVisibilitySwipe() }
        var ancestor = superview
        while ancestor != nil && !(ancestor is LayerTableView) { ancestor = ancestor?.superview }
        guard let table = ancestor as? LayerTableView else { return }
        let rows = table.displayedRows
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return }
            let row = table.row(at: table.convert(next.locationInWindow, from: nil))
            guard rows.indices.contains(row) else { continue }
            session.setVisibilityInSwipe(rows[row].id, visible: visible)
            table.autoscroll(with: next)
        }
    }
}
/// A small rounded tag after a layer's size, naming something about its pixels ("16-Bit", "HDR"). Clicks go to the row.
private final class LayerTag: NSView {
    var text = "" { didSet { if text != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private var attributed: NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium),
                                                      .foregroundColor: NSColor.secondaryLabelColor])
    }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(attributed.size().width) + 10, height: 14) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let text = attributed, size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class MaskDisabledMark: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What a row's canvas-framed thumbnail shows, so it redraws only when one of these changes.
private struct ThumbnailKey: Equatable {
    let image: ObjectIdentifier?
    let transform: LayerTransform
    let canvas: CGSize
    var editableText = false
    var lightAppearance = false
}

extension ImageLayer {
    /// The layer's size on the canvas and, once it's scaled, by how much, for its row. A photo shrunk to 5% keeps
    /// every one of its pixels; the percentage says so, where the size alone reads as if it had been resampled small.
    var sizeLabel: String {
        let text = "\(Int(size.width.rounded())) × \(Int(size.height.rounded())) px"
        guard let pixels = asset?.image.width, pixels > 0 else { return text }
        // Measured across the width, as the Transform bar's Scale field is.
        let percent = Double(size.width) / Double(pixels) * 100
        guard abs(percent - 100) >= 0.05 else { return text }
        return text + " · " + percent.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    /// The tag after the size of an animated GIF layer, or of a layer keeping 16 bits a channel or light brighter than
    /// white (`DeepLayer`), which goes once it's rasterized to 8.
    var depthLabel: String? {
        if movie != nil { return "MOV" }
        if gifAnimation != nil { return "GIF" }
        guard let asset, asset.deep != nil, liveText == nil, adjustment == nil, !isGroup else { return nil }
        return asset.isHDR ? "HDR" : "16-Bit"
    }
}

/// The source of a row drag once it has left the Layers list (see `LayerTableView.beginSystemDrag`): moves within the
/// app, copies with Option held, and when it ends, wherever that is, the panel's controls stop taking it back.
final class LayerRowDragSource: NSObject, NSDraggingSource {
    weak var table: LayerTableView?
    init(table: LayerTableView) { self.table = table }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : []
    }
    /// Where the drag was when it last moved: over the blend and opacity controls, over the list, or elsewhere; nil
    /// before it first moves.
    private enum Area { case controls, list, elsewhere }
    private var lastArea: Area?
    /// macOS draws a drag as a smaller preview of its picture whenever it's handed one afresh (as the drag begins, and as
    /// it leaves the controls or the list, which show it their own way) and keeps doing so until the picture is set
    /// again. So it's set again each time the drag moves into a different area, and stays full size throughout.
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard let image = table?.session?.layerDragImage else { return }
        let area = self.area(at: screenPoint)
        defer { lastArea = area }
        guard area != lastArea else { return }
        session.draggingFormation = .none
        session.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            item.setDraggingFrame(NSRect(origin: item.draggingFrame.origin, size: image.size), contents: image)
        }
    }
    private func area(at screenPoint: NSPoint) -> Area {
        guard let table, let window = table.window, let content = window.contentView, let session = table.session else { return .elsewhere }
        let inWindow = window.convertPoint(fromScreen: screenPoint)
        let point = CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)
        if session.layerControlsFrame.contains(point) { return .controls }
        if let scroll = table.enclosingScrollView, scroll.bounds.contains(scroll.convert(inWindow, from: nil)) { return .list }
        return .elsewhere
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        table?.session?.layerDragIsOutside = false
        table?.session?.layerDragImage = nil
        table?.outsideDragSource = nil
    }
}
