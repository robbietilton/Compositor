import SwiftUI
import UniformTypeIdentifiers
import Sparkle

@main
struct CompositorApp: App {
    @NSApplicationDelegateAdaptor(CompositorApplicationDelegate.self) private var applicationDelegate
    @AppStorage("navigator.visible") private var showsNavigator = false
    private var session: EditorSession { applicationDelegate.session }
    private func filterMenuItem(_ kind: FilterKind) -> some View {
        Button("\(kind.rawValue)…") { session.beginFilter(kind) }
            .disabled(!(kind == .vignette ? session.canVignette : session.canAdjustColors) || session.hueSaturation != nil)
    }
    var body: some Scene {
        Window("Compositor", id: "editor") {
            ProjectWorkspaceView(applicationDelegate: applicationDelegate).roundedControls()
        }
            .defaultSize(width: 1180, height: 780)
            // Files opened from Finder or dropped on the Dock icon go to the app delegate, which imports them into
            // the open window. Left to SwiftUI, each one builds a throwaway window and fades the editor out and back.
            .handlesExternalEvents(matching: [])
            // A first launch fills the screen (without going full screen); after that macOS reopens the window at the
            // size it was left.
            .defaultWindowPlacement { _, context in
                WindowPlacement(size: context.defaultDisplay.visibleRect.size)
            }
            // The project's name is already on its tab, so the toolbar doesn't repeat it as a window title.
            .windowToolbarStyle(.unifiedCompact(showsTitle: false))
            .commands {
                CommandGroup(replacing: .undoRedo) {
                    // Dialog text fields keep native text undo; document history
                    // is unavailable while an import or modal edit is active.
                    if session.textDraft != nil || session.levels != nil || session.isProjectBusy || session.showsNewDocument || session.showsImporter || session.renamingLayerID != nil || session.transformEdit?.persistent == true {
                        Button("Undo") {
                            if NSApp.isEditingText {
                                NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: nil)
                            }
                        }
                            .configuredKeyboardShortcut("z")
                        Button("Redo") {
                            if NSApp.isEditingText {
                                NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: nil)
                            }
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift])
                    } else if session.filterEdit != nil {
                        // A filter's panel has its own undo, of its settings, apart from the document's. A field being
                        // typed in gives up its typing first, so it shows the settings undone.
                        Button("Undo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.undoFilterChange()
                        }
                            .configuredKeyboardShortcut("z").disabled(!session.canUndoFilterChange)
                        Button("Redo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.redoFilterChange()
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedoFilterChange)
                    } else if session.hueSaturation != nil {
                        // Hue/Saturation's panel undoes its own settings too.
                        Button("Undo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.undoHueSaturationChange()
                        }
                            .configuredKeyboardShortcut("z").disabled(!session.canUndoHueSaturationChange)
                        Button("Redo") {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            session.redoHueSaturationChange()
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedoHueSaturationChange)
                    } else {
                        // A Save or Open panel's name field undoes its own typing (see `isEditingText`).
                        Button(session.history.canUndo ? "Undo \(session.history.undoName)" : "Undo") {
                            if NSApp.keyWindow is NSSavePanel { NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: nil) }
                            else { session.undo() }
                        }
                            .configuredKeyboardShortcut("z").disabled(!session.canUndo)
                        Button(session.history.canRedo ? "Redo \(session.history.redoName)" : "Redo") {
                            if NSApp.keyWindow is NSSavePanel { NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: nil) }
                            else { session.redo() }
                        }
                            .configuredKeyboardShortcut("z", modifiers: [.command, .shift]).disabled(!session.canRedo)
                    }
                }
                CommandGroup(replacing: .newItem) {
                    Button("New Canvas…") {
                        applicationDelegate.showEditor?()
                        Task { await applicationDelegate.projects.newCanvas() }
                    }.configuredKeyboardShortcut("n")
                        .disabled(!applicationDelegate.projects.canStart)
                    Button("Open Project…") {
                        applicationDelegate.showEditor?()
                        Task { await applicationDelegate.projects.open() }
                    }
                        .configuredKeyboardShortcut("o").disabled(!applicationDelegate.projects.canStart)
                    Menu("Open Recent") {
                        ForEach(RecentProjects.shared.urls, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                applicationDelegate.showEditor?()
                                Task { await applicationDelegate.projects.open(url) }
                            }
                        }
                        Divider()
                        Button("Clear Menu") { RecentProjects.shared.clear() }
                            .disabled(RecentProjects.shared.urls.isEmpty)
                    }
                        .disabled(!applicationDelegate.projects.canStart)
                    Button("Import…") { session.showsImporter = true }
                        .disabled(session.levels != nil || session.showsBusy || session.isImporting || session.showsNewDocument)
                }
                CommandGroup(replacing: .saveItem) {
                    Button("Save") { Task { await applicationDelegate.projects.save() } }
                        .configuredKeyboardShortcut("s").disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    Button("Save As…") { Task { await applicationDelegate.projects.save(asNew: true) } }
                        .configuredKeyboardShortcut("s", modifiers: [.command, .shift])
                        .disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    Divider()
                    Button("Export PNG…") { Task { await applicationDelegate.projects.exportPNG() } }
                        .configuredKeyboardShortcut("e", modifiers: [.command, .shift])
                        .disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    // Still images or GIF timelines, sized and previewed; ⌥⇧⌘S, Photoshop's long-standing Save for Web, beside
                    // Save and Save As. Its newer Export As key, ⌥⇧⌘W, works too (see the app delegate).
                    Button("Export As…") { Task { await applicationDelegate.projects.exportAs() } }
                        .configuredKeyboardShortcut("s", modifiers: [.command, .option, .shift])
                        .disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    Divider()
                    Button("Close Project") {
                        if let window = NSApp.keyWindow, window.identifier == SettingsWindowMarker.identifier {
                            window.close()
                            return
                        }
                        if let window = applicationDelegate.projects.window {
                            Task { await applicationDelegate.projects.close(window) }
                        }
                    }.configuredKeyboardShortcut("w").disabled(!applicationDelegate.projects.canStart)
                }
                // Grouped: a commands builder takes at most ten items.
                Group {
                    CommandGroup(after: .appInfo) {
                        Button("Check for Updates…") { applicationDelegate.updater.checkForUpdates() }
                    }
                    CommandGroup(after: .toolbar) {
                        Button("Search Commands…") {
                            CommandPaletteController.shared.toggle(session: session, over: applicationDelegate.projects.window)
                        }
                        .configuredKeyboardShortcut("f", modifiers: [.command])
                        // A plain F, shown as menus show keys; the app hands an F meant for a text field to the field
                        // first (see CompositorApplicationDelegate).
                        Toggle("Toggle Fullscreen", isOn: Binding(get: { session.canvasOnly },
                                                            set: { _ in applicationDelegate.toggleCanvasOnly() }))
                            .keyboardShortcut("f", modifiers: [])
                            .disabled(!session.canToggleCanvasOnly)
                        Divider()
                        // With a dialog's preview open (Export As), these zoom that preview rather than the canvas.
                        Button("Fit Canvas") {
                            if let preview = session.previewZoom { preview(.fit) } else { session.fit() }
                        }.configuredKeyboardShortcut("0").disabled(session.document == nil)
                        Button("Actual Pixels") {
                            if let preview = session.previewZoom { preview(.actual) } else { session.zoom(to: 1) }
                        }.configuredKeyboardShortcut("1").disabled(session.document == nil)
                        Button("Zoom In") {
                            guard !(NSApp.keyWindow?.firstResponder is NSText) else { return }
                            if let preview = session.previewZoom { preview(.zoomIn) } else { session.zoomKeyboard(by: 1) }
                        }
                            .configuredKeyboardShortcut("=").disabled(session.document == nil)
                        Button("Zoom Out") {
                            guard !(NSApp.keyWindow?.firstResponder is NSText) else { return }
                            if let preview = session.previewZoom { preview(.zoomOut) } else { session.zoomKeyboard(by: -1) }
                        }
                            .configuredKeyboardShortcut("-").disabled(session.document == nil)
                        Toggle("Navigator (300% and above)", isOn: $showsNavigator)
                        Toggle("Pixel Grid (800% and above)", isOn: Binding(get: { session.showsPixelGrid },
                                                                              set: { session.showsPixelGrid = $0 }))
                        // ⌘H: the Move tool's transform box there; the selection's outline and the guides everywhere else.
                        if session.tool == .move {
                            Toggle("Show Transform Controls", isOn: Binding(get: { session.showsTransformControls },
                                                                              set: { session.showsTransformControls = $0 }))
                                .configuredKeyboardShortcut("h").disabled(session.document == nil)
                        } else {
                            Toggle("Show Extras", isOn: Binding(get: { session.showsExtras }, set: { session.showsExtras = $0 }))
                                .configuredKeyboardShortcut("h").disabled(session.document == nil)
                        }
                        Divider()
                        // Print: the canvas as the chosen CMYK profile will print it, tucked in a submenu as few need it. No
                        // shortcuts (Photoshop's ⌘Y sits by ⌘U and would be hit by mistake); Search Commands finds them.
                        Menu("CMYK") {
                            Toggle("Proof Colors", isOn: Binding(get: { session.proofsColors }, set: { session.proofsColors = $0 }))
                                .assignableShortcut("CMYK Proof Colors")
                                .disabled(session.document == nil)
                            Toggle("Gamut Warning", isOn: Binding(get: { session.showsGamutWarning },
                                                                  set: { session.showsGamutWarning = $0 }))
                                .assignableShortcut("CMYK Gamut Warning")
                                .disabled(session.document == nil)
                            Divider()
                            Menu("Profile") {
                                let current = session.proofProfile ?? CMYK.chosen
                                ForEach(CMYK.installed()) { profile in
                                    Toggle(profile.name, isOn: Binding(get: { current?.name == profile.name },
                                                                       set: { if $0 { session.proofProfile = profile } }))
                                }
                                Divider()
                                Button("Load Profile…") { loadCMYKProfile() }
                            }
                        }
                        Group {
                            Divider()
                            Menu("Show") {
                                Toggle("Grid", isOn: Binding(get: { session.showsGrid }, set: { session.showsGrid = $0 }))
                                    .configuredKeyboardShortcut("'").disabled(session.document == nil)
                                Toggle("Guides", isOn: Binding(get: { session.showsGuides }, set: { session.showsGuides = $0 }))
                                    .configuredKeyboardShortcut(";").disabled(session.document == nil)
                                Toggle("Distances", isOn: Binding(get: { session.showsDistances }, set: { session.showsDistances = $0 }))
                                    .disabled(session.document == nil)
                            }
                            Button("Grid Settings…") { applicationDelegate.projects.gridSettings() }
                                .disabled(session.document == nil)
                            Toggle("Rulers", isOn: Binding(get: { session.showsRulers }, set: { session.showsRulers = $0 }))
                                .configuredKeyboardShortcut("r").disabled(session.document == nil)
                            Divider()
                            Toggle("Snap", isOn: Binding(get: { session.snapEnabled }, set: { session.snapEnabled = $0 }))
                                .configuredKeyboardShortcut(";", modifiers: [.command, .shift]).disabled(session.document == nil)
                            Menu("Snap To") {
                                Toggle("Guides", isOn: Binding(get: { session.snapToGuides }, set: { session.snapToGuides = $0 }))
                                    .disabled(session.document == nil)
                                Toggle("Grid", isOn: Binding(get: { session.snapToGrid }, set: { session.snapToGrid = $0 }))
                                    .disabled(session.document == nil)
                                Toggle("Layers", isOn: Binding(get: { session.snapToLayers }, set: { session.snapToLayers = $0 }))
                                    .disabled(session.document == nil)
                                Toggle("Document Bounds", isOn: Binding(get: { session.snapToDocumentBounds },
                                                                        set: { session.snapToDocumentBounds = $0 }))
                                    .disabled(session.document == nil)
                            }
                            Divider()
                            Toggle("Lock Guides", isOn: Binding(get: { session.locksGuides }, set: { session.locksGuides = $0 }))
                                .configuredKeyboardShortcut(";", modifiers: [.command, .option]).disabled(session.document == nil)
                            Button("Clear Guides") { session.clearGuides() }
                                .disabled(!session.canClearGuides)
                        }
                    }
                    // ⌘H toggles the transform controls or extras instead of hiding the app, so Hide keeps its
                    // place in the app menu without the shortcut.
                    CommandGroup(replacing: .appVisibility) {
                        Button("Hide Compositor") { NSApp.hide(nil) }
                            .assignableShortcut("Hide Compositor")
                        Button("Hide Others") { NSApp.hideOtherApplications(nil) }
                            .configuredKeyboardShortcut("h", modifiers: [.command, .option])
                        Button("Show All") { NSApp.unhideAllApplications(nil) }
                    }
                    // No Services: it acts on selected text and files, which an image editor rarely has.
                    CommandGroup(replacing: .systemServices) {}
                }
                CommandGroup(replacing: .pasteboard) {
                    // Canvas pixels when the canvas has focus; text fields keep their own editing.
                    // Cut, Copy and Paste check when chosen rather than through .disabled: what they depend on
                    // (the pasteboard, the copied pixels, the busy flag) isn't observed, so a disabled state could
                    // go stale — the first Paste after a Copy used to beep until something else refreshed the menu.
                    Button("Cut") {
                        if NSApp.isEditingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
                        else if session.selection != nil, session.canCopyPixels { Task { await session.cutSelection() } }
                        else { NSSound.beep() }
                    }
                        .configuredKeyboardShortcut("x")
                    Button("Copy") {
                        if NSApp.isEditingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
                        else if session.canCopyPixels || session.canCopyLayer { session.copySelection() }
                        else { NSSound.beep() }
                    }
                        .configuredKeyboardShortcut("c")
                    Button("Copy Merged") { session.copyMergedSelection() }
                        .configuredKeyboardShortcut("c", modifiers: [.command, .shift]).disabled(!session.canCopyMerged)
                    Button("Paste") {
                        // On the New canvas screen an image on the clipboard makes the canvas, even with a size field
                        // being typed in; a size copied as text still goes into the field.
                        if session.canPasteImageAsNewCanvas { Task { await session.pasteImageAsNewCanvas() } }
                        else if NSApp.isEditingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
                        else if applicationDelegate.workspace.pasteCopiedLayer() { }
                        else if session.canPaste { session.paste() }
                        else { NSSound.beep() }
                    }
                        .configuredKeyboardShortcut("v")
                }
                CommandGroup(after: .pasteboard) {
                    Divider()
                    // Photoshop's fill shortcuts; in a text field they keep their text meaning.
                    Button("Fill with Foreground Color") {
                        if NSApp.isEditingText {
                            NSApp.sendAction(#selector(NSResponder.deleteWordBackward(_:)), to: nil, from: nil)
                        } else { Task { await session.fillSelection(with: .foreground) } }
                    }
                        .configuredKeyboardShortcut(.delete, modifiers: .option).disabled(!session.canEditPixels)
                    Button("Fill with Background Color") {
                        if NSApp.isEditingText {
                            NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
                        } else { Task { await session.fillSelection(with: .background) } }
                    }
                        .configuredKeyboardShortcut(.delete, modifiers: .command).disabled(!session.canEditPixels)
                    Button("Clear Selection Pixels") { Task { await session.clearSelectedPixels() } }
                        .disabled(session.selection == nil || !session.canEditPixels)
                    Button("Content-Aware Fill…") { session.beginFilter(.contentAwareFill) }
                        .configuredKeyboardShortcut(.delete, modifiers: .shift).disabled(!session.canContentAwareFill)
                }
                CommandMenu("Select") {
                    // A field being edited keeps its own Select All: offer it to the responder chain
                    // first, which covers every kind of text control rather than NSTextView alone,
                    // and select the canvas only when nothing there wanted it.
                    Button("All") {
                        if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) { return }
                        guard session.document != nil else { return }
                        session.selectAll()
                    }
                        // Never disabled: on macOS this menu item is what binds Cmd-A to selectAll:, so
                        // switching it off takes Select All away from every text field too. With no
                        // document and nothing being edited the action simply does nothing.
                        .configuredKeyboardShortcut("a")
                    Button("Deselect") { session.deselect() }
                        .configuredKeyboardShortcut("d").disabled(session.selection == nil || !session.canEditSelection)
                    Button("Inverse") { session.invertSelection() }
                        .configuredKeyboardShortcut("i", modifiers: [.command, .shift])
                        .disabled(session.selection == nil || !session.canEditSelection)
                    Button("Layer's Pixels") {
                        if let id = session.activeLayerID { session.loadLayerSelection(layerID: id) }
                    }
                        .disabled(session.activeLayer?.asset == nil || !session.canEditSelection)
                    Button("Subject") { Task { await session.selectSubject() } }
                        .configuredKeyboardShortcut("a", modifiers: [.command, .option])
                        .disabled(!session.canSelectSubject)
                    Button("Color Range…") { session.beginColorRange() }
                        .disabled(!session.canSelectColorRange)
                    Button("Mask's Black Areas") {
                        if let id = session.activeLayerID { session.loadMaskSelection(layerID: id) }
                    }
                        .disabled(session.activeLayer.flatMap { session.selectedMask(for: $0) } == nil || !session.canEditSelection)
                    Divider()
                    Button("Expand…") { session.promptSelectionAmount(.expand) }
                        .disabled(!session.canModifySelection)
                    Button("Contract…") { session.promptSelectionAmount(.contract) }
                        .disabled(!session.canModifySelection)
                    Button("Feather…") { session.promptSelectionAmount(.feather) }
                        .disabled(!session.canModifySelection)
                }
                CommandMenu("Image") {
                    Button("Curves…") { session.beginFilter(.curves) }
                        .configuredKeyboardShortcut("m").disabled(!session.canAdjustColors || session.hueSaturation != nil)
                    Button("Levels…") { session.beginLevels() }
                        .configuredKeyboardShortcut("l").disabled(!session.canAdjustColors || session.hueSaturation != nil)
                    Button("Hue/Saturation…") { session.beginHueSaturation() }
                        .configuredKeyboardShortcut("u").disabled(!session.canAdjustColors)
                    ForEach([FilterKind.blackWhite, .colorBalance, .exposure, .gradientMap, .grain], id: \.self) { kind in
                        Button("\(kind.rawValue)…") { session.beginFilter(kind) }
                            .disabled(!session.canAdjustColors || session.hueSaturation != nil)
                    }
                    Button(session.isMaskSelected ? "Invert Mask" : "Invert") { Task { await session.invertPixels() } }
                        .configuredKeyboardShortcut("i")
                        .disabled(!session.canInvert)
                    Divider()
                    Button("Canvas Size…") { Task { await applicationDelegate.projects.canvasSize() } }
                        .configuredKeyboardShortcut("c", modifiers: [.command, .option])
                        .disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    Button("Image Size…") { Task { await applicationDelegate.projects.imageSize() } }
                        .configuredKeyboardShortcut("i", modifiers: [.command, .option])
                        .disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    Button("Trim…") { Task { await applicationDelegate.projects.trim() } }
                        .disabled(session.document == nil || !applicationDelegate.projects.canStart)
                    Group {
                        Divider()
                        Button("Rotate Canvas 90° Clockwise") { session.rotateCanvas(clockwise: true) }
                            .disabled(!session.canEditLayers)
                        Button("Rotate Canvas 90° Counterclockwise") { session.rotateCanvas(clockwise: false) }
                            .disabled(!session.canEditLayers)
                        Button("Flip Canvas Horizontal") { session.flipCanvas(horizontally: true) }
                            .disabled(!session.canEditLayers)
                        Button("Flip Canvas Vertical") { session.flipCanvas(horizontally: false) }
                            .disabled(!session.canEditLayers)
                    }
                }
                CommandMenu("Filter") {
                    Button(session.lastFilter.map { "Last Filter: " + $0.rawValue } ?? "Last Filter") {
                        Task { await session.repeatLastFilter() }
                    }
                        // ⌃⌘F, as in Photoshop; ⌘F is the command palette.
                        .configuredKeyboardShortcut("f", modifiers: [.command, .control]).disabled(!session.canRepeatLastFilter)
                    Divider()
                    // Those that can also be adjustment layers, in that menu's order, then the rest.
                    let layered = AdjustmentKind.filters.compactMap(\.filterKind)
                    let others = FilterKind.allCases.filter { $0 != .contentAwareFill && !$0.isImageAdjustment && !layered.contains($0) }
                    ForEach(layered, id: \.self) { filterMenuItem($0) }
                    Divider()
                    ForEach(others, id: \.self) { filterMenuItem($0) }
                }
                CommandMenu("Layer") {
                    Menu("New Adjustment Layer") {
                        // The Image menu's adjustments, then the Filter menu's filters.
                        ForEach(AdjustmentKind.imageAdjustments, id: \.self) { kind in
                            Button(kind.rawValue + (kind.isEditable ? "…" : "")) { session.addAdjustment(kind) }
                        }
                        Divider()
                        ForEach(AdjustmentKind.filters, id: \.self) { kind in
                            Button(kind.rawValue + "…") { session.addAdjustment(kind) }
                        }
                    }.disabled(!session.canEditLayers || session.document == nil)
                    Button("Edit Adjustment…") {
                        session.adjustmentEditingID = session.activeLayerID
                    }.disabled(!session.canEditLayers || session.activeLayer?.adjustment == nil)
                    Divider()
                    Button(session.canTransformSelection ? "Transform Selection" : "Transform Layer") { session.transformCommand() }
                        .configuredKeyboardShortcut("t").disabled(!session.canTransform && !session.canTransformSelection)
                    Button(session.selection == nil ? "Duplicate Layer" : "Layer via Copy") { session.layerViaCopy() }
                        .configuredKeyboardShortcut("j").disabled(!session.canCopyPixels && !(session.selection == nil && session.canEditLayers && session.activeLayer != nil))
                    Divider()
                    Button(session.selectedClippingTitle) { session.toggleSelectedClipping() }
                    .configuredKeyboardShortcut("g", modifiers: [.command, .option])
                    .disabled(!session.canToggleSelectedClipping)
                    Divider()
                    Button("Group Selected Layers") { session.groupSelectedLayers() }
                        .configuredKeyboardShortcut("g").disabled(!session.canEditLayers)
                    Button("Ungroup Layers") { session.ungroupLayers() }
                        .configuredKeyboardShortcut("g", modifiers: [.command, .shift]).disabled(!session.canUngroupLayers)
                    Button("Move Out of Folder") { session.moveActiveLayerOutOfGroup() }
                        .disabled(!session.canEditLayers || session.activeLayer?.parentID == nil)
                    Button("New Blank Layer") { session.addBlankLayer() }
                        .configuredKeyboardShortcut("n", modifiers: [.command, .shift]).disabled(!session.canEditLayers)
                    Button("Rename Layer…") { session.renamingLayerID = session.activeLayerID }
                        .disabled(!session.canEditLayers || session.activeLayer == nil)
                    Button(session.visibilityTitle) {
                        session.toggleSelectedLayersVisibility()
                    }.disabled(!session.canEditLayers || session.activeLayer == nil)
                    Divider()
                    Button("Move Layer Up") { session.moveActiveLayer(by: 1) }
                        .configuredKeyboardShortcut("]").disabled(!session.canMoveActiveLayer(by: 1))
                    Button("Move Layer Down") { session.moveActiveLayer(by: -1) }
                        .configuredKeyboardShortcut("[").disabled(!session.canMoveActiveLayer(by: -1))
                    Group {
                        Button(session.mergeTitle) { session.mergeLayers() }
                            .configuredKeyboardShortcut("e").disabled(!session.canMergeLayers)
                        // As in the Layers panel's menu: whichever would change a selected layer, both for a mix.
                        if session.canConvertToSixteenBit || !session.canConvertToEightBit {
                            Button("Convert to 16-Bit") { session.convertLayers(toSixteenBit: true) }
                                .disabled(!session.canConvertToSixteenBit)
                        }
                        if session.canConvertToEightBit {
                            Button("Convert to 8-Bit") { session.convertLayers(toSixteenBit: false) }
                        }
                        Divider()
                        Button("Flip Layer Horizontal") { session.flipLayers(horizontally: true) }
                            .disabled(!session.canTransform)
                        Button("Flip Layer Vertical") { session.flipLayers(horizontally: false) }
                            .disabled(!session.canTransform)
                        Menu("Align") {
                            ForEach(LayerAlignment.allCases, id: \.self) { alignment in
                                Button(alignment.rawValue) { session.alignLayers(alignment) }
                            }
                            Divider()
                            Button("Auto-Align Layers") { Task { await session.autoAlignLayers() } }
                                .disabled(!session.canAutoAlignLayers)
                        }
                            .disabled(!session.canAlignLayers)
                        Menu("Distribute") {
                            ForEach(LayerDistribution.allCases, id: \.self) { distribution in
                                Button(distribution.rawValue) { session.distributeLayers(distribution) }
                            }
                        }
                            .disabled(!session.canDistributeLayers)
                    }
                    Divider()
                    Button(session.selectedEffect != nil ? "Delete " + session.selectedEffect!.kind.rawValue : session.isMaskSelected && session.activeLayer.flatMap({ session.selectedMask(for: $0) }) != nil ? "Delete Layer Mask" : session.selectedLayerIDs.count > 1 ? "Delete Layers" : "Delete Layer") {
                        session.deleteLayerOrMask()
                    }
                        .disabled(!session.canEditLayers || session.activeLayer == nil)
                }
            }
        Settings {
            CompositorSettingsView(updater: applicationDelegate.updater).roundedControls()
        }
    }

    /// View › CMYK › Profile › Load Profile: a CMYK ICC profile picked from anywhere, kept and chosen.
    private func loadCMYKProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data, UTType(filenameExtension: "icm") ?? .data]
        panel.message = "Choose a CMYK ICC profile, such as the one your printer gave you"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { session.proofProfile = try CMYK.load(url) }
        catch { session.importError = error.localizedDescription }
    }
}

extension NSApplication {
    /// Whether the keyboard is in a text field, so Cut, Copy, Paste, Undo and the fill shortcuts act on its text rather
    /// than the canvas. A Save or Open panel counts: the sandbox runs it in another process, so its file name field
    /// isn't a text view of ours, and copying or pasting a name there reached the canvas instead.
    var isEditingText: Bool { keyWindow?.firstResponder is NSTextView || keyWindow is NSSavePanel }
}
