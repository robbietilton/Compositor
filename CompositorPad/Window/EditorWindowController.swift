import PhotosUI
import Symbols
import UIKit
import UniformTypeIdentifiers

/// A window of the iPad app, laid out as the Mac's window is: a toolbar with the projects as tabs and the zoom
/// controls at its end; the tool in hand's settings under it; the tools down the left, the canvas, and the Layers
/// panel on the right; and the status line along the foot. Each tab is a document of its own, saved as it changes; a
/// window can hold several, and several windows can be open. It sits in a navigation controller for its bar, which
/// is the Mac's toolbar here.
final class EditorWindowController: UIViewController, UIDocumentPickerDelegate, PHPickerViewControllerDelegate,
                                    UIDropInteractionDelegate {
    /// The activity a window's tabs are kept in for iPadOS to bring back, which the Info.plist lists: both named for the
    /// app's bundle identifier, so the two can't drift apart, and a build of your own under another has its own.
    static let restorationActivityType = (Bundle.main.bundleIdentifier ?? "Compositor") + ".window"
    /// Every window's controller, so a project already open in one is brought forward rather than opened twice.
    private static let controllers = NSHashTable<EditorWindowController>.weakObjects()

    private(set) var tabs: [EditorTab] = []
    private var activeID: UUID?
    var activeTab: EditorTab? { tabs.first { $0.id == activeID } }
    /// The system's color picker over the Shape bar's Fill or Stroke swatch, while the tab in front picks one of them.
    private var shapePicker: SessionColorPicker?
    /// The Shape bar asked for the foreground: with no shape selected, Fill sets it, as the Mac's does.
    private var shapePickerTakesForeground = false

    /// The Shape bar's picker for `session`, made again when another tab comes forward. A picking left behind there is
    /// kept, as the Mac keeps a color picked when its window loses focus.
    private func shapePicker(for session: EditorSession) -> SessionColorPicker {
        if let picker = shapePicker, picker.session === session { return picker }
        if let old = shapePicker, old.isPicking { old.session.closeColorPicker(commit: true) }
        let picker = SessionColorPicker(session: session) { [weak self] target in
            switch target {
            case .shapeFill, .shapeStroke: true
            case .palette(background: false): self?.shapePickerTakesForeground == true
            default: false
            }
        }
        picker.presenter = self
        picker.onPick = { [weak session] in session?.previewShapeColor() }
        shapePicker = picker
        return picker
    }

    private let tabStrip = TabStripView()
    private lazy var newTabItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { [weak self] _ in self?.newCanvasTab(nil) })
        item.accessibilityLabel = "New canvas"
        return item
    }()
    // While text is typed, they take back what was typed, as the Mac's Edit menu does then.
    private lazy var undoItem = barItem(symbol: "arrow.uturn.backward", label: "Undo") { [weak self] session in
        if let text = self?.textUndo { text.undo() } else { session.undo() }
    }
    private lazy var redoItem = barItem(symbol: "arrow.uturn.forward", label: "Redo") { [weak self] session in
        if let text = self?.textUndo { text.redo() } else { session.redo() }
    }
    /// Who draws, and with what: for the whole app rather than a tool, so it sits by Undo and Redo, not among the
    /// tools. It's there once Apple Pencil has turned up: a switch between Apple Pencil alone and fingers too, or, with
    /// a Pencil that reports its force, a menu of those and Pressure Sensitivity.
    private lazy var inputItem: UIBarButtonItem = {
        let item = UIBarButtonItem(title: nil, image: nil, primaryAction: switchAction)
        item.isHidden = true
        return item
    }()
    private lazy var switchAction = UIAction { [weak self] _ in self?.switchInput() }
    /// Who draws, which the toolbar's item shows and the canvas follows.
    var input = DrawingInput.shared
    /// The mode the item last showed, and whether as a menu, so a change morphs one symbol into the other and the menu
    /// is made again only then.
    private var shownInput: (mode: DrawingInput.Mode, menu: Bool)?
    private lazy var typePickers: TypePickers = {
        let pickers = TypePickers()
        pickers.session = { [weak self] in self?.activeTab?.session }
        pickers.returnFocus = { [weak self] in self?.activeTab?.canvas.textEditor?.textView.becomeFirstResponder() }
        return pickers
    }()

    /// The undo of the text being typed, while there is some.
    private var textUndo: UndoManager? {
        guard activeTab?.session.textDraft != nil else { return nil }
        return activeTab?.canvas.textEditor?.textView.undoManager
    }
    private lazy var fitItem = barItem(title: "Fit", label: "Fit canvas in window") { $0.fit() }
    private lazy var actualItem = barItem(title: "100%", label: "Actual pixels") { $0.zoom(to: 1) }
    private lazy var zoomInItem = barItem(symbol: "plus.magnifyingglass", label: "Zoom in") { $0.zoomKeyboard(by: 1) }
    private lazy var zoomOutItem = barItem(symbol: "minus.magnifyingglass", label: "Zoom out") { $0.zoomKeyboard(by: -1) }
    private let optionsBar = ToolOptionsBar()
    private let rail = ToolRailView()
    private let canvasHost = UIView()
    private let newCanvas = NewCanvasView()
    private let loadingCard = ProgressCardView()
    private let exportCard = ProgressCardView()
    /// The outline around the canvas while something dragged over the window can be dropped, as on the Mac.
    private let dropTarget = UIView()
    private let layersPanel = LayersPanelView()
    private let statusBar = StatusBarView()
    /// The lines between the bars, the rail, the canvas and the Layers panel, put away with them for the canvas alone.
    private var chromeLines: [UIView] = []
    /// The canvas between the rail and the Layers panel, or filling the window alone (View › Toggle Fullscreen).
    private var canvasBetween: [NSLayoutConstraint] = [], canvasAlone: [NSLayoutConstraint] = []
    /// Whether the window shows the canvas alone now.
    private var showsCanvasAlone = false
    /// Brings the bars and panels back from a canvas shown alone, for a finger without a keyboard, in the corner as the
    /// system's own controls sit.
    private lazy var exitFullscreen: UIButton = {
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(systemName: "arrow.down.right.and.arrow.up.left")
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.toggleFullscreen(nil) })
        button.accessibilityLabel = "Exit Fullscreen"
        button.isHidden = true
        return button
    }()

    private enum Picking { case project, images }
    private var picking: Picking?
    /// The adjustment layer whose editor is getting the pixels beneath it.
    private var startingAdjustment: UUID?

    // MARK: Layout

    override func loadView() {
        let view = WindowView()
        view.tintAdjusted = { [weak self] in self?.presentationChanged() }
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.controllers.add(self)
        view.backgroundColor = UIColor(white: 0.14, alpha: 1)

        // The Mac's toolbar, group for group: New Canvas; the tabs, with no background of their own; and at the end
        // Fit, 100%, and zooming in and out, each group sharing a glass background. Undo and Redo lead the trailing
        // groups, for a window that may have no keyboard or menu bar in reach.
        navigationItem.leadingItemGroups = [UIBarButtonItemGroup(barButtonItems: [newTabItem], representativeItem: nil)]
        navigationItem.titleView = tabStrip
        navigationItem.trailingItemGroups = [[inputItem], [undoItem, redoItem], [fitItem], [actualItem], [zoomInItem, zoomOutItem]]
            .map { UIBarButtonItemGroup(barButtonItems: $0, representativeItem: nil) }

        tabStrip.onSelect = { [weak self] in self?.select($0) }
        tabStrip.onClose = { [weak self] in self?.close($0) }
        tabStrip.menu = { [weak self] in self?.tabMenu($0) }

        rail.presenter = self
        rail.canPresent = { [weak self] in self?.isClear == true }
        optionsBar.canPresent = { [weak self] in self?.isClear == true }
        optionsBar.onChooseForeground = { [weak self] in self?.rail.chooseColor(background: false, from: $0) }
        optionsBar.onPickShapeColor = { [weak self] stroke, source in
            guard let self, let session = self.activeTab?.session else { return }
            let picker = self.shapePicker(for: session)
            // A picking whose picker went without a word, as UIKit can put it away, ended as its OK.
            if picker.isPicking, self.presentedViewController == nil { session.closeColorPicker(commit: true) }
            guard session.colorPicker == nil else { return }
            picker.source = source
            self.shapePickerTakesForeground = !stroke
            if stroke { session.openShapeStrokePicker() } else { session.openShapeFillPicker() }
            self.setNeedsUpdateProperties()
        }
        // Apple Pencil's pressure is purple in the bar, and so is what the status line says of it.
        optionsBar.input = input
        optionsBar.onFlash = { [weak self] in self?.statusBar.flash($0, color: .systemPurple) }
        // What can't follow the pressure warns in orange.
        optionsBar.onWarn = { [weak self] in self?.statusBar.flash($0, color: .systemOrange) }
        optionsBar.onChooseFont = { [weak self] source in
            guard let self else { return }
            self.typePickers.chooseFont(from: source, presenter: self)
        }
        optionsBar.onChooseTextColor = { [weak self] source in
            guard let self else { return }
            self.typePickers.chooseTextColor(from: source, presenter: self)
        }
        layersPanel.presenter = self
        layersPanel.canPresent = { [weak self] in self?.isClear == true }

        newCanvas.onCreate = { [weak self] in self?.createCanvas(width: $0, height: $1) ?? false }
        newCanvas.onOpen = { [weak self] in self?.openProject(nil) }
        newCanvas.onImportPhotos = { [weak self] in self?.importPhotos(nil) }
        newCanvas.onImportFiles = { [weak self] in self?.importImages(nil) }
        newCanvas.onOpenRecent = { [weak self] in self?.open([$0]) }

        dropTarget.isUserInteractionEnabled = false
        dropTarget.isHidden = true
        dropTarget.layer.borderWidth = 3
        dropTarget.layer.cornerRadius = 8
        dropTarget.layer.borderColor = view.tintColor.cgColor
        view.addInteraction(UIDropInteraction(delegate: self))

        let optionsLine = Self.separator(vertical: false)
        let railLine = Self.separator(vertical: true), panelLine = Self.separator(vertical: true)
        let statusLine = Self.separator(vertical: false)
        chromeLines = [optionsLine, railLine, panelLine, statusLine]
        for subview in [optionsBar, optionsLine, rail, railLine, canvasHost, newCanvas, loadingCard, exportCard, dropTarget,
                        panelLine, layersPanel, statusLine, statusBar, exitFullscreen] as [UIView] {
            view.addSubview(subview)
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        // Under the bar, which keeps clear of the window controls iPadOS puts at the window's leading top corner.
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            optionsBar.topAnchor.constraint(equalTo: safe.topAnchor),
            optionsBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            optionsBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            optionsLine.topAnchor.constraint(equalTo: optionsBar.bottomAnchor),
            // The tools, the canvas and the Layers panel side by side, between the settings and the status line.
            rail.topAnchor.constraint(equalTo: optionsLine.bottomAnchor), rail.bottomAnchor.constraint(equalTo: statusLine.topAnchor),
            rail.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            railLine.leadingAnchor.constraint(equalTo: rail.trailingAnchor),
            railLine.topAnchor.constraint(equalTo: rail.topAnchor), railLine.bottomAnchor.constraint(equalTo: rail.bottomAnchor),
            newCanvas.leadingAnchor.constraint(equalTo: canvasHost.leadingAnchor), newCanvas.trailingAnchor.constraint(equalTo: canvasHost.trailingAnchor),
            newCanvas.topAnchor.constraint(equalTo: canvasHost.topAnchor), newCanvas.bottomAnchor.constraint(equalTo: canvasHost.bottomAnchor),
            loadingCard.leadingAnchor.constraint(equalTo: canvasHost.leadingAnchor), loadingCard.trailingAnchor.constraint(equalTo: canvasHost.trailingAnchor),
            loadingCard.topAnchor.constraint(equalTo: canvasHost.topAnchor), loadingCard.bottomAnchor.constraint(equalTo: canvasHost.bottomAnchor),
            exportCard.leadingAnchor.constraint(equalTo: canvasHost.leadingAnchor), exportCard.trailingAnchor.constraint(equalTo: canvasHost.trailingAnchor),
            exportCard.topAnchor.constraint(equalTo: canvasHost.topAnchor), exportCard.bottomAnchor.constraint(equalTo: canvasHost.bottomAnchor),
            dropTarget.leadingAnchor.constraint(equalTo: canvasHost.leadingAnchor), dropTarget.trailingAnchor.constraint(equalTo: canvasHost.trailingAnchor),
            dropTarget.topAnchor.constraint(equalTo: canvasHost.topAnchor), dropTarget.bottomAnchor.constraint(equalTo: canvasHost.bottomAnchor),
            panelLine.topAnchor.constraint(equalTo: rail.topAnchor), panelLine.bottomAnchor.constraint(equalTo: rail.bottomAnchor),
            layersPanel.leadingAnchor.constraint(equalTo: panelLine.trailingAnchor),
            layersPanel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            layersPanel.topAnchor.constraint(equalTo: rail.topAnchor), layersPanel.bottomAnchor.constraint(equalTo: rail.bottomAnchor),
            statusLine.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: StatusBarView.height),
            exitFullscreen.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            exitFullscreen.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
        ] + [optionsLine, statusLine].flatMap { line in
            [line.leadingAnchor.constraint(equalTo: view.leadingAnchor), line.trailingAnchor.constraint(equalTo: view.trailingAnchor)]
        })
        canvasBetween = [canvasHost.leadingAnchor.constraint(equalTo: railLine.trailingAnchor),
                         canvasHost.trailingAnchor.constraint(equalTo: panelLine.leadingAnchor),
                         canvasHost.topAnchor.constraint(equalTo: rail.topAnchor), canvasHost.bottomAnchor.constraint(equalTo: rail.bottomAnchor)]
        canvasAlone = [canvasHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                       canvasHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                       canvasHost.topAnchor.constraint(equalTo: view.topAnchor), canvasHost.bottomAnchor.constraint(equalTo: view.bottomAnchor)]
        NSLayoutConstraint.activate(canvasBetween)
        if tabs.isEmpty { addTab() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override var canBecomeFirstResponder: Bool { true }
    /// Undo and Redo in the menu bar, on the keyboard and in the system's gestures go to the tab in front.
    override var undoManager: UndoManager? { activeTab?.undoManager }

    /// Follows the tab in front: UIKit calls this again whenever anything it read from that tab's editor changes.
    override func updateProperties() {
        super.updateProperties()
        showInputSwitch()
        // A tab asked for while the window was held comes forward once it's free.
        if heldSwitch != nil || !afterHeldSwitch.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.switchIfFree() }
        }
        guard let tab = activeTab else { return }
        let session = tab.session
        // While the window is held on this tab, by what it shows over it or an adjustment's edit, the other tabs, the
        // close buttons and New Canvas are dimmed, as on the Mac.
        let held = holdingTab != nil
        tabStrip.show(tabs.map { .init(id: $0.id, title: $0.title, modified: $0.document != nil && $0.session.isModified) },
                      active: activeID, held: held)
        newTabItem.isEnabled = !held
        // A menu over the window, which UIKit shows without dimming the window's tint, says nothing as it goes, and may
        // have gone already: while the window is held and its tint isn't dimmed, it looks again twice a second.
        if held, view.tintAdjustmentMode != .dimmed { recheckRequests() }
        // Typing changes the draft, which brings this round again.
        _ = session.textDraft
        undoItem.isEnabled = textUndo?.canUndo ?? session.canUndo
        redoItem.isEnabled = textUndo?.canRedo ?? session.canRedo
        let hasDocument = session.document != nil
        for item in [fitItem, actualItem, zoomInItem, zoomOutItem] { item.isEnabled = hasDocument }
        tab.canvas.consumeFocusRequest(session.canvasFocusRequest, hasDocument: hasDocument)
        newCanvas.isHidden = !tab.isEmpty
        // The opening tab's Loading card, in the same pass that hides New canvas.
        loadingCard.progress = tab.loading
        loadingCard.updatePropertiesIfNeeded()
        // The Export card of the tab whose export makes its file, from the refresh the export is chosen in.
        exportCard.progress = exporting.flatMap { $0.tab === tab ? $0.progress : nil }
        exportCard.updatePropertiesIfNeeded()
        view.window?.windowScene?.title = tab.title
        showCanvasAlone(session.canvasOnly)
        tab.canvas.showSurround()
        rail.session = session
        optionsBar.session = session
        optionsBar.strokePressure = tab.canvas.strokePressure
        // The Shape bar's color picker, shown, moved or taken away to match the tab's picking.
        let shapePicker = shapePicker(for: session)
        shapePicker.follow()
        if session.colorPicker == nil { shapePickerTakesForeground = false }
        layersPanel.session = session
        statusBar.session = session
        followClear()
        // An opening tab isn't empty, though it has nothing yet; its canvas's handles and outlines wait for its picture.
        let opening = tab.loading?.isShowing == true
        layersPanel.isOpening = opening
        statusBar.isOpening = opening
        tab.canvas.overlayView.isHidden = opening
        // Who draws, and whether with Apple Pencil's pressure, which Apple Pencil turning up and the toolbar's item
        // change.
        statusBar.fingerPaints = input.fingerPaints
        tab.canvas.fingerPaints = input.fingerPaints
        tab.canvas.followsPressure = input.followsPressure
        // What the editor asks of whoever shows it: a Photoshop file's conversion report, a RAW file's development,
        // and the errors it runs into. Shown once the update is over.
        if session.showsConversionSheet || session.showsRawDevelop || session.importError != nil || session.brushError != nil
            || session.cropError != nil || session.saveError != nil || session.changedOnDisk || session.selectionAmountOperation != nil {
            DispatchQueue.main.async { [weak self] in self?.presentEditorRequests(for: tab) }
        }
        // A RAW's develop dialog stays up while the full frame develops (`rawImporting`), so it can't take itself down
        // as the other dialogs do, or the window would put it up again meanwhile; it goes once the editor is done with
        // it, as the Mac's sheet goes.
        if !session.showsRawDevelop, let shown = presentedViewController as? UINavigationController, !shown.isBeingDismissed,
           (shown.viewControllers.first as? RawDevelopController)?.session === session {
            dismiss(animated: true)
        }
        // What an export made, once what came up over the window meanwhile has gone.
        if exportShows != nil { DispatchQueue.main.async { [weak self] in self?.showExportWhenClear() } }
        // Whether the editor shown is still open, whichever tab's project it edits, so it goes once its edit ends.
        _ = (presentedViewController as? AdjustmentEditorController)?.isOpen
        if session.adjustmentEditingID != nil || session.levels != nil || session.hueSaturation != nil || session.filterEdit != nil
            || session.effectsEditing != nil || session.colorRange != nil || presentedViewController is AdjustmentEditorController {
            DispatchQueue.main.async { [weak self] in self?.followAdjustmentEditing(for: tab) }
        }
    }

    /// Opens the editor for the edit the editor has open, as the Mac's floating panels open, beside the Layers panel with
    /// the canvas still free to move and zoom; and closes it when the edit ends. An adjustment layer chosen for editing
    /// first gets the pixels beneath it, as on the Mac.
    private func followAdjustmentEditing(for tab: EditorTab) {
        guard tab.id == activeID else { return }
        let session = tab.session
        // An effect undone, or gone with its layer, takes its editing with it.
        session.endEffectsEditingIfGone()
        let shown = presentedViewController as? AdjustmentEditorController
        if let shown, !shown.isOpen {
            guard !shown.isBeingDismissed else { return }
            // With whatever is over it, as its color picker; then the tab asked for meanwhile comes forward, or the next
            // editor opens, as one effect's follows another's.
            dismiss(animated: true) { [weak self] in
                guard let self else { return }
                setNeedsUpdateProperties()
                switchIfFree()
                followAdjustmentEditing(for: tab)
            }
            return
        }
        if let id = session.adjustmentEditingID, session.adjustmentOriginal == nil, session.levels == nil,
           session.hueSaturation == nil, session.filterEdit == nil {
            guard startingAdjustment != id else { return }
            // Only kinds the iPad has an editor for: any other would hold the project with nothing to close it.
            guard let kind = session.document?.layers.first(where: { $0.id == id })?.adjustment?.kind,
                  AdjustmentEditors.kinds.contains(kind) else {
                session.adjustmentEditingID = nil
                return
            }
            startingAdjustment = id
            Task {
                await session.beginAdjustmentEditing(id)
                startingAdjustment = nil
                setNeedsUpdateProperties()
            }
            return
        }
        if let shown {
            // Kept pointing at its effect's row as the Layers panel changes.
            if let popover = shown.popoverPresentationController, !shown.isBeingDismissed { point(popover, for: session) }
            return
        }
        guard presentedViewController == nil else {
            // An edit begun while something else was over the window, as a question that came up while an adjustment
            // layer got the pixels beneath it, gets its editor once that has gone; it holds the window on its tab
            // meanwhile.
            if session.levels != nil || session.hueSaturation != nil || session.filterEdit != nil || session.colorRange != nil {
                recheckRequests()
            }
            return
        }
        guard let editor = AdjustmentEditors.editor(for: session) else { return }
        editor.modalPresentationStyle = .popover
        // An editor makes way while its drag on the canvas moves, as Progressive Blur's line.
        editor.editDrag = tab.canvas.editDrag
        if let popover = editor.popoverPresentationController {
            popover.sourceView = layersPanel
            point(popover, for: session)
            popover.permittedArrowDirections = .right
            // Every editor, an effect's panel as any other, takes the window over but for the canvas, to move and zoom.
            popover.passthroughViews = [canvasHost]
        }
        present(editor, animated: true)
    }

    /// Points an editor beside the Layers panel at the row of what it edits, as it opens and as the panel changes: an
    /// effect's at the effect's row, any other at the row of the layer it edits, the adjustment layer or the active
    /// layer; at the panel's upper part while that has no row.
    private func point(_ popover: UIPopoverPresentationController, for session: EditorSession) {
        let place = session.effectsEditing.flatMap { layersPanel.pointer(to: $0.layerID, effect: $0.kind) }
            ?? (session.adjustmentEditingID ?? session.activeLayerID).flatMap { layersPanel.pointer(to: $0) }
        let shown = place ?? CGRect(x: 0, y: 140, width: 1, height: 1)
        if popover.sourceRect != shown { popover.sourceRect = shown }
    }

    private func presentEditorRequests(for tab: EditorTab) {
        guard tab.id == activeID else { return }
        let session = tab.session
        guard isClear else {
            // A failed save or a change made elsewhere comes whenever it comes: it waits for what's over the window to
            // go, checked twice a second.
            if session.saveError != nil || (session.changedOnDisk && presentedViewController !== changeQuestion) {
                recheckRequests()
            }
            return
        }
        if session.showsConversionSheet {
            presentSheet(PSDConversionController(session: session))
        } else if session.showsRawDevelop, let develop = session.rawDevelop {
            presentSheet(RawDevelopController(session: session, url: develop.url, settings: develop.settings))
        } else if let message = session.importError {
            session.importError = nil
            showMessage("Import couldn’t finish", message)
        } else if let message = session.brushError {
            session.brushError = nil
            showMessage("Couldn’t paint", message)
        } else if let message = session.cropError {
            session.cropError = nil
            showMessage("Couldn’t crop", message)
        } else if let message = session.saveError {
            session.saveError = nil
            showMessage("Couldn’t save the project", message)
        } else if session.changedOnDisk, let document = tab.document {
            askAboutChange(to: tab, document: document)
        } else if let operation = session.selectionAmountOperation {
            askSelectionAmount(operation, for: session)
        }
    }

    /// Something else changed the project's file while it has unsaved work: the Mac's question, whether to take that
    /// version up. Return reverts, as the Mac's default button does, and Escape keeps what the editor has.
    private func askAboutChange(to tab: EditorTab, document: CompositorDocument) {
        let alert = UIAlertController(title: "“\(tab.url?.lastPathComponent ?? "Untitled")” was changed on disk.",
                                      message: "Another app changed this project. You can revert to the version on disk, losing your unsaved changes, or keep what you have.",
                                      preferredStyle: .alert)
        let revert = UIAlertAction(title: "Revert", style: .destructive) { _ in document.answerChangeOnDisk(revert: true) }
        alert.addAction(revert)
        alert.addAction(UIAlertAction(title: "Keep Mine", style: .cancel) { _ in document.answerChangeOnDisk(revert: false) })
        alert.preferredAction = revert
        changeQuestion = alert
        present(alert, animated: true)
    }

    /// The question a change made elsewhere asks, while it's shown.
    private weak var changeQuestion: UIAlertController?

    /// Nothing over the window, nor asked for and yet to come up, as UIKit readies a share sheet or a picker, nor on its
    /// way while an export makes the image its dialog or share sheet is to show.
    private var isClear: Bool { exporting == nil && showsNothingElse }

    /// Nothing over the window, as `isClear` asks, whether or not an export is under way: what the export shows once its
    /// image is made waits for this.
    private var showsNothingElse: Bool { presenting == nil && presentedViewController == nil }

    /// Dims what shows something over the window from the tools and their options while the window isn't clear, as the
    /// commands that show something are dimmed: whenever the window looks again, as it does when it asks for something
    /// or an export begins, and as what's over it begins to go. Not while what's over the window is a picker they
    /// opened, though they show nothing more meanwhile: nothing in them can be reached under it, and their swatches show
    /// its color as it's picked; but from the moment it begins to go, as they can be reached then. The Layers panel's
    /// Rename… is dimmed as its menu is made.
    private func followClear() {
        let clear = isClear
        let shown = presenting ?? presentedViewController
        let source = shown?.isBeingDismissed == true ? nil : shown?.popoverPresentationController?.sourceView
        let picking = source.map { $0.isDescendant(of: rail) || $0.isDescendant(of: optionsBar) } == true
        rail.dimsPickerControls = !clear && !picking
        optionsBar.dimsPickerControls = !clear && !picking
    }

    /// The tab the window is held on, which no other tab comes forward over: the tab in front while the window shows
    /// anything over it, a dialog, an alert, a sheet, a picker or a menu, from the moment it's asked for until it has
    /// gone, and while an export makes its image, until what it shows can come up; an editor's, an effect's panel's as
    /// any other's, bound to its tab's project; and the tab in front while Levels, Curves, Hue/Saturation, a filter or
    /// an effect is open, or an adjustment layer from the moment it's chosen for editing. Each keeps its tab in front, as
    /// the Mac's sheets and panels keep theirs. Not a closing tab for its editor, which goes with it, though its
    /// question holds it.
    private var holdingTab: EditorTab? {
        let shown: EditorTab? = switch presenting ?? presentedViewController {
        case nil: nil
        case let editor as AdjustmentEditorController: tabs.first { $0.session === editor.session && !closing.contains($0.id) }
        default: activeTab
        }
        let editing = activeTab.flatMap { tab -> EditorTab? in
            let session = tab.session
            return session.levels != nil || session.hueSaturation != nil || session.filterEdit != nil
                || session.adjustmentEditingID != nil || session.effectsEditing != nil || session.colorRange != nil ? tab : nil
        }
        return shown ?? exporting?.tab ?? editing.flatMap { closing.contains($0.id) ? nil : $0 }
    }

    /// Whether another tab may come forward, or a tab close, as the Mac's `canSwitch` asks: not while the window is
    /// held on its tab, nor while anything is over the window.
    private var canSwitch: Bool { isClear && holdingTab == nil }

    /// The tab asked for last while the window was held, to come forward once it's free.
    private var heldSwitch: UUID?
    /// What waits for the window to be free before bringing its tab forward, after the tab asked for meanwhile: a
    /// closing tab's question.
    private var afterHeldSwitch: [(EditorWindowController) -> Void] = []

    /// Runs `action` on the window once it isn't held on a tab: now, or once what held it has gone.
    private func whenFree(_ action: @escaping (EditorWindowController) -> Void) {
        if holdingTab == nil { action(self) } else { afterHeldSwitch.append(action) }
    }

    /// Brings forward the tab asked for while the window was held, then what waited for it, once it's free: one at a
    /// time, as a closing tab's question holds the window again, the rest waiting for it to go.
    private func switchIfFree() {
        guard holdingTab == nil else { return }
        if let id = heldSwitch {
            heldSwitch = nil
            select(id)
        }
        while holdingTab == nil, !afterHeldSwitch.isEmpty {
            afterHeldSwitch.removeFirst()(self)
        }
    }

    /// What's shown holds the window from the moment it's asked for, as UIKit readies a popover or a picker before it
    /// shows.
    override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        presenting = controller
        setNeedsUpdateProperties()
        let shown = { [weak self] in
            if self?.presenting === controller { self?.presenting = nil }
            completion?()
        }
        super.present(controller, animated: animated, completion: shown)
    }
    /// What the window has asked to show, until it's up.
    private weak var presenting: UIViewController?

    /// What's over the window came up, or began to go. Nothing else says so for all of it: UIKit dims the window's tint
    /// behind whatever it shows over it but a menu, and brings it back as the last of it begins to go, however it goes,
    /// by its own buttons, put away by a picker itself or by a tap off a popover. The window looks again once that's
    /// over, when what held it on its tab has gone.
    private func presentationChanged() {
        // What opens the pickers is dimmed from the moment one of them begins to go.
        followClear()
        guard let transition = presentedViewController?.transitionCoordinator else { return setNeedsUpdateProperties() }
        // At once, should the transition be over before it could say so.
        if !transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.setNeedsUpdateProperties() }) {
            setNeedsUpdateProperties()
        }
    }
    /// A check for what the editor asks is due, once what's over the window may have gone.
    private var rechecksRequests = false
    /// Looks at what the editor asks, and what holds the window, again in half a second, for what goes without the
    /// window's tint saying so: a menu, and what an editor shows over itself.
    private func recheckRequests() {
        guard !rechecksRequests else { return }
        rechecksRequests = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.rechecksRequests = false
            self?.setNeedsUpdateProperties()
        }
    }

    /// Expand, Contract or Feather from the Select menu asks by how many pixels, as the Mac's sheet does.
    private func askSelectionAmount(_ operation: EditorSession.SelectionAmountOperation, for session: EditorSession) {
        let (title, maximum) = switch operation {
        case .expand: ("Expand Selection", 500)
        case .contract: ("Contract Selection", 500)
        case .feather: ("Feather Selection", 250)
        }
        // The amount the bar's buttons share, which can be more than Feather accepts.
        let amount = min(session.selectionModifyAmount, maximum)
        let alert = UIAlertController(title: title, message: "A whole number from 1 to \(maximum) px.", preferredStyle: .alert)
        alert.addTextField { field in
            field.text = String(amount)
            field.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in session.selectionAmountOperation = nil })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            if let value = Int(text), (1...maximum).contains(value) { session.confirmSelectionAmount(value) }
            else { session.selectionAmountOperation = nil }
        })
        present(alert, animated: true)
    }

    // MARK: Tabs

    @discardableResult private func addTab() -> EditorTab {
        let tab = EditorTab()
        // A RAW develops at 8 bits here, as it did before 16-bit layers: at 16, a 48-megapixel frame (Photos' ProRAW
        // among them) peaks near 1.3 GB and keeps close to 1 GB, which the 3 GB iPad Air can't spare, while the import's
        // size check and the pixel budget still count four bytes a pixel. Lifted once 16-bit layers are counted at their
        // cost and the import is measured on the device.
        tab.session.developsRawAtSixteenBits = false
        tabs.append(tab)
        select(tab.id)
        return tab
    }

    func select(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        // What's over the window, or an adjustment's editor, is bound to its tab's project, so another tab waits for it
        // to go, as on the Mac, rather than coming forward under it; the one asked for last comes forward then.
        if let holding = holdingTab, holding !== tab {
            heldSwitch = id
            setNeedsUpdateProperties()
            return
        }
        heldSwitch = nil
        if let editor = presentedViewController as? AdjustmentEditorController, editor.session !== tab.session,
                  !editor.isBeingDismissed {
            // An editor left is a closing tab's, which goes with it, cancelled as the tab settles.
            dismiss(animated: true) { [weak self] in self?.setNeedsUpdateProperties() }
        }
        // Keys held go with the canvas that had them: one let up after the switch never reaches this window.
        releaseKeys()
        activeID = id
        canvasHost.subviews.forEach { $0.removeFromSuperview() }
        let canvas = tab.canvas
        canvas.fingerPaints = input.fingerPaints
        canvas.followsPressure = input.followsPressure
        canvas.pencilSeen = { [weak self, weak canvas] pressure in
            guard let self else { return }
            self.pencilTurnedUp(pressure: pressure)
            // At once, not at the window's next update: the touch that brought the pressure paints with it.
            canvas?.fingerPaints = self.input.fingerPaints
            canvas?.followsPressure = self.input.followsPressure
        }
        canvas.keysSeen = { [weak self] in self?.holdKeys($0) }
        // Space lends the Hand, which the rail shows in hand while it's held.
        canvas.spaceChanged = { [weak self] held in self?.rail.heldTool = held ? .hand : nil }
        canvasHost.addSubview(canvas)
        canvas.frame = canvasHost.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        newCanvas.showRecent(PadRecentProjects.shared.urls)
        setNeedsUpdateProperties()
        becomeFirstResponder()
    }

    /// Saves and closes the tab's project, keeping what's in progress as the Mac's Quit does. A project that can't be
    /// saved keeps its tab, which says why, as the Mac's close does when its Save fails. The last tab is replaced by an
    /// empty one, as on the Mac.
    func close(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }), !closing.contains(id) else { return }
        // A change made elsewhere is asked about first, as the Mac's question keeps its window open.
        if tab.session.changedOnDisk {
            select(id)
            return
        }
        // Text that can't be drawn keeps the tab, as it keeps the Mac from quitting.
        guard tab.session.finishText() else { return }
        // Its dialog, which holds the project, ends as its Cancel would.
        if dialogSession === tab.session { cancelDialog() }
        // Before its canvas goes, which takes back a stroke still being drawn.
        tab.session.finishBrushImmediately()
        // Its editor goes with it; closing cancels the edit.
        if let editor = presentedViewController as? AdjustmentEditorController, editor.session === tab.session {
            dismiss(animated: true) { [weak self] in self?.setNeedsUpdateProperties() }
        }
        guard let document = tab.document else {
            remove(tab)
            return
        }
        closing.insert(id)
        Task {
            defer { closing.remove(id) }
            await tab.settle()
            // A change made elsewhere is settled first, in front, where its question shows: taken up, there may be
            // nothing left to save. What holds the window on another tab meanwhile goes first.
            if document.changeWaits, tabs.contains(where: { $0 === tab }) {
                whenFree { window in if window.tabs.contains(where: { $0 === tab }) { window.select(id) } }
            }
            await document.settleChange()
            if tab.session.isModified || document.hasUnsavedChanges {
                do { try await document.saveNow() } catch {
                    whenFree { window in
                        guard window.tabs.contains(where: { $0 === tab }) else { return }
                        window.select(id)
                        window.askToClose(tab, unsaved: error)
                    }
                    return
                }
            }
            // What was asked for over it as it saved, as Rename, keeps it in front: it closes once that's done, saving
            // what that did.
            if holdingTab === tab {
                whenFree { $0.close(id) }
                return
            }
            remove(tab)
        }
    }

    /// Tabs saving as they close.
    private var closing: Set<UUID> = []

    /// Takes the tab out of the window and closes its file.
    private func remove(_ tab: EditorTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        Task { await tab.close() }
        if tabs.isEmpty { addTab() }
        else if activeID == tab.id { select(tabs[min(index, tabs.count - 1)].id) }
        else { setNeedsUpdateProperties() }
    }

    /// A tab's project couldn't be saved as it closed. It stays, unless what isn't saved is let go, as the Mac's close
    /// asks.
    private func askToClose(_ tab: EditorTab, unsaved error: any Error) {
        let alert = UIAlertController(title: "Couldn’t save the project",
                                      message: error.localizedDescription + " Your changes will be lost if you don’t save them.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Don’t Save", style: .destructive) { [weak self] _ in self?.closeWithoutSaving(tab.id) })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    /// Closes the tab, letting go of what its project hasn't saved: Don't Save, once a save has failed as it closed.
    func closeWithoutSaving(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.document?.stopSaving()
        remove(tab)
    }

    private func tabMenu(_ id: UUID) -> UIMenu? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return nil }
        // Each brings the tab forward or closes it, so they're dimmed while the window can't switch tabs.
        let attributes: UIMenuElement.Attributes = canSwitch ? [] : .disabled
        let fileActions: [UIMenuElement] = tab.document == nil ? [] : [
            UIAction(title: "Rename…", image: UIImage(systemName: "pencil"), attributes: attributes) { [weak self] _ in
                self?.select(id); self?.renameProject(nil)
            },
            UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square"), attributes: attributes) { [weak self] _ in
                self?.select(id); self?.duplicateProject(nil)
            },
            UIAction(title: "Export PNG…", image: UIImage(systemName: "square.and.arrow.up"), attributes: attributes) { [weak self] _ in
                self?.select(id); self?.exportPNG(nil)
            },
            UIAction(title: "Export As…", image: UIImage(systemName: "square.and.arrow.up"), attributes: attributes) { [weak self] _ in
                self?.select(id); self?.exportAs(nil)
            },
        ]
        let close = UIAction(title: "Close Tab", image: UIImage(systemName: "xmark"), attributes: attributes) { [weak self] _ in
            self?.close(id)
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: fileActions), close])
    }

    /// Apple Pencil turned up on this window's canvas, reporting its force (`pressure`) when it touched. The first time
    /// since launch it takes drawing from fingers, unless the switch was left with fingers drawing too, and its first
    /// touch reporting its force brings Pressure Sensitivity; the status line says what changed.
    private func pencilTurnedUp(pressure: Bool) {
        if let mode = input.pencilTurnedUp(pressure: pressure) { inputSwitched(to: mode) }
    }

    /// Flips who draws, from the toolbar's switch: Apple Pencil alone or fingers too.
    func switchInput() {
        chooseInput(input.mode == .finger ? .pencil : .finger)
    }

    /// Who draws, from the toolbar's switch or its menu.
    func chooseInput(_ mode: DrawingInput.Mode) {
        guard mode != input.mode else { return }
        input.mode = mode
        inputSwitched(to: mode)
    }

    /// Says who draws now, as it just changed.
    private func inputSwitched(to mode: DrawingInput.Mode) {
        statusBar.flash(DrawingInput.description(of: mode, hasPressure: input.hasPressure))
    }

    /// The menu of who draws, with a Pencil that reports its force: each mode with its symbol, the one in use checked.
    private func inputMenu() -> UIMenu {
        UIMenu(children: input.modes.map { mode in
            UIAction(title: DrawingInput.title(of: mode), image: UIImage(systemName: DrawingInput.symbol(of: mode)),
                     state: mode == input.mode ? .on : .off) { [weak self] _ in self?.chooseInput(mode) }
        })
    }

    /// The item for who draws: there once Apple Pencil has turned up, coming in as it does, and showing who draws now
    /// in its symbol and color, one symbol morphing into the other as it changes. A switch, or a menu once the Pencil
    /// has reported its force.
    private func showInputSwitch() {
        let mode = input.mode, menu = input.hasPressure
        inputItem.accessibilityLabel = DrawingInput.title(of: mode)
        inputItem.accessibilityValue = DrawingInput.description(of: mode, hasPressure: menu)
        inputItem.tintColor = DrawingInput.tint(of: mode)
        let switchedToMenu = shownInput?.menu != menu
        // A menu shows on a tap of an item without an action. Before the symbol, as an action given to the item brings
        // its own, which is none.
        if switchedToMenu { inputItem.primaryAction = menu ? nil : switchAction }
        if switchedToMenu || shownInput?.mode != mode { inputItem.menu = menu ? inputMenu() : nil }
        if let image = UIImage(systemName: DrawingInput.symbol(of: mode)) {
            if shownInput == nil || switchedToMenu || inputItem.isHidden { inputItem.image = image }
            else if shownInput?.mode != mode { inputItem.setSymbolImage(image, contentTransition: .replace) }
        }
        shownInput = (mode, menu)
        guard inputItem.isHidden == input.hasPencil else { return }
        if input.hasPencil, view.window != nil, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.35) {
                self.inputItem.isHidden = false
                self.navigationController?.navigationBar.layoutIfNeeded()
            }
        } else {
            inputItem.isHidden = !input.hasPencil
        }
    }

    // MARK: Opening

    /// Opens projects in tabs of their own (bringing forward one that's already open) and brings images into the
    /// project in front, as a drop on the Mac's window does.
    func open(_ urls: [URL]) {
        let projects = urls.filter { Self.isProject($0) }
        let images = urls.filter { !Self.isProject($0) }
        for url in projects { open(project: url) }
        if !images.isEmpty { Task { await bringIn(images) } }
    }

    private func open(project url: URL) {
        for controller in Self.controllers.allObjects {
            guard let tab = controller.tabs.first(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) else { continue }
            controller.select(tab.id)
            if controller !== self, let scene = controller.view.window?.windowScene {
                UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session))
            }
            return
        }
        // An empty tab in front takes the project, unless the window is held on it; otherwise it gets a tab of its own.
        let tab = activeTab.flatMap { $0.isEmpty && holdingTab == nil ? $0 : nil } ?? addTab()
        let opening = tab.open(url) { [weak self] error in
            // Closed while it opened, it says nothing.
            guard let self, tabs.contains(where: { $0 === tab }) else { return }
            // The tab opened for it goes again, unless it's the window's last.
            if tab.isEmpty, tabs.count > 1 { close(tab.id) }
            showError("Couldn’t open “\(url.deletingPathExtension().lastPathComponent)”", error)
            setNeedsUpdateProperties()
        }
        setNeedsUpdateProperties()
        Task {
            if (try? await opening.value) != nil { PadRecentProjects.shared.note(url) }
            setNeedsUpdateProperties()
        }
    }

    /// Images into the project in front, centered on `point` (in document pixels) or on the canvas; into an empty tab,
    /// the first one sets the canvas and the project gets a file.
    private func bringIn(_ images: [URL], into target: EditorTab? = nil, at point: CGPoint? = nil) async {
        guard !images.isEmpty, let tab = target ?? activeTab ?? tabs.first else { return }
        let importing = Timing.begin("Import images")
        tab.incoming += 1
        await tab.session.importImages(images, at: point)
        tab.incoming -= 1
        Timing.end(importing, Timing.counted(images.count, "image"))
        do { try await tab.createDocument(named: images.first?.deletingPathExtension().lastPathComponent ?? "Untitled") }
        catch { showError("Couldn’t save the new project", error) }
        setNeedsUpdateProperties()
    }

    /// Images dropped on the window or picked in Photos, into the project in front: centered where they land when
    /// dropped on the canvas (`canvasPoint`, in the canvas's coordinates), as on the Mac, or else on the canvas's middle.
    func receive(_ providers: [NSItemProvider], at canvasPoint: CGPoint? = nil) async {
        guard let tab = activeTab else { return }
        // On their way in from the moment they're handed over, which can take a while from iCloud.
        tab.incoming += 1
        defer { tab.incoming -= 1 }
        let session = tab.session
        let point = canvasPoint.flatMap { point in
            session.document.map { session.viewport.documentPoint(from: point, documentSize: $0.size) }
        }
        // Copies are named as Photos and other apps name the images, rather than after the files handed over.
        let (urls, unreadable) = await ItemProviderFiles.urls(from: providers, suggestedNames: true)
        await bringIn(urls, into: tab, at: point)
        if unreadable {
            let message = "Some items couldn’t be read. Bring in JPEG, PNG, GIF, HEIC, HEIF, TIFF, WebP, OpenEXR, Radiance HDR, camera RAW, PDF, or Photoshop (PSD) images from Photos or Files."
            session.importError = [session.importError, message].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    /// A project dragged in from Files opens where it is, as it does from Files' Open; one that can only be copied
    /// comes in as a copy among the app's own projects.
    private func openDropped(_ provider: NSItemProvider) {
        provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.compositorProject.identifier) { [weak self] url, inPlace, _ in
            guard let url else { return }
            // A copy lasts only until this returns, so it's kept first.
            let kept = inPlace ? url : CompositorDocument.unusedURL(named: url.deletingPathExtension().lastPathComponent)
            if !inPlace {
                do { try FileManager.default.copyItem(at: url, to: kept) } catch { return }
            }
            Task { @MainActor [weak self] in self?.open(project: kept) }
        }
    }

    private func createCanvas(width: Int, height: Int) -> Bool {
        guard let tab = activeTab, tab.session.createNewProject(width: width, height: height) else { return false }
        Task {
            do { try await tab.createDocument(named: "Untitled") }
            catch { showError("Couldn’t save the new project", error) }
            setNeedsUpdateProperties()
        }
        return true
    }

    private static func isProject(_ url: URL) -> Bool {
        // A project is a package, a folder, so its type is looked up among packages rather than files.
        UTType(filenameExtension: url.pathExtension, conformingTo: .package)?.conforms(to: .compositorProject) == true
    }

    private func pick(_ kind: Picking) {
        picking = kind
        // Images are copied in, as the importer reads them once; projects are opened where they are.
        let picker = kind == .project
            ? UIDocumentPickerViewController(forOpeningContentTypes: [.compositorProject], asCopy: false)
            : UIDocumentPickerViewController(forOpeningContentTypes: UTType.importableImages.filter { $0 != .svg }, asCopy: true)
        picker.allowsMultipleSelection = kind == .images
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        switch picking {
        // Once the picker has gone, should it still be going, so an empty tab in front takes the project as it would
        // with nothing over the window.
        case .project: urls.first.map { url in whenFree { $0.open(project: url) } }
        case .images: Task { await bringIn(urls) }
        case nil: break
        }
        picking = nil
    }

    /// Photos runs the picker in its own process, so the app needs no access to the library; it gets the photos picked,
    /// as they are, HEIC and RAW included.
    @objc func importPhotos(_ sender: Any?) {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 0
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return }
        Task { await receive(results.map(\.itemProvider)) }
    }

    // MARK: Drag and drop

    /// Images, PDFs and projects dropped on the window, as on the Mac: images and PDFs into the project in front,
    /// centered where they land on the canvas; projects in tabs of their own.
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [UTType.image.identifier, UTType.pdf.identifier, UTType.compositorProject.identifier])
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        dropTarget.isHidden = !acceptsDrop
        return UIDropProposal(operation: acceptsDrop ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) { dropTarget.isHidden = true }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) { dropTarget.isHidden = true }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        dropTarget.isHidden = true
        let providers = session.items.map(\.itemProvider)
        let projects = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.compositorProject.identifier) }
        projects.forEach(openDropped)
        let images = providers.filter { !projects.contains($0) }
        let location = session.location(in: canvasHost)
        guard !images.isEmpty else { return }
        Task { await receive(images, at: canvasHost.bounds.contains(location) ? location : nil) }
    }

    /// Not while the project is busy or a dialog is up, as on the Mac, nor while an export makes its image.
    private var acceptsDrop: Bool {
        guard let session = activeTab?.session, isClear else { return false }
        return session.levels == nil && !session.isProjectBusy && !session.showsNewDocument && !session.showsImporter
            && session.renamingLayerID == nil
    }

    // MARK: Commands (the menu bar, the keyboard and the buttons)

    @objc func newCanvasTab(_ sender: Any?) {
        if let empty = tabs.first(where: \.isEmpty) { select(empty.id) } else { addTab() }
    }
    @objc func openProject(_ sender: Any?) { pick(.project) }
    @objc func importImages(_ sender: Any?) { pick(.images) }
    /// File › Open Recent › Clear Menu, as on the Mac.
    @objc func clearRecentProjects(_ sender: Any?) {
        PadRecentProjects.shared.clear()
        newCanvas.showRecent(PadRecentProjects.shared.urls)
    }
    @objc func openRecentProject(_ sender: UICommand) {
        if let reference = sender.propertyList as? Data, let url = PadRecentProjects.resolve(reference) { open([url]) }
    }

    /// The app menu's About: the app's version and license, in a sheet over the tab in front, as the Mac's About panel.
    @objc func showAbout(_ sender: Any?) {
        guard isClear else { return }
        presentSheet(AboutController())
    }

    /// Saves now, though the project saves itself as it changes; ⌘S is a habit worth keeping. Each failure says why, as
    /// on the Mac.
    @objc func saveProject(_ sender: Any?) {
        guard let tab = activeTab, let document = tab.document, beginSave(on: tab.session) else { return }
        saving = Task {
            do { try await document.saveNow() }
            catch { tab.session.saveError = error.localizedDescription }
        }
    }

    @objc func duplicateProject(_ sender: Any?) {
        guard let tab = activeTab, let document = tab.document, beginSave(on: tab.session) else { return }
        Task {
            do { open(project: try await document.duplicate()) }
            catch { showError("Couldn’t duplicate the project", error) }
        }
    }

    @objc func renameProject(_ sender: Any?) {
        guard let tab = activeTab, let document = tab.document else { return }
        let alert = UIAlertController(title: "Rename", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = tab.title
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, name != tab.title else { return }
            Task {
                do { try await document.rename(to: name) }
                catch { self?.showError("Couldn’t rename the project", error) }
                self?.setNeedsUpdateProperties()
            }
        })
        present(alert, animated: true)
    }

    /// Readies the project for something that works on all of it, as the Mac's project operations begin: a crop in
    /// progress is set aside and a transform kept. Not while an editor or a dialog is open over the window, or an
    /// export makes its image, which what the operation shows would have to wait for.
    private func beginProjectOperation(on session: EditorSession) -> Bool {
        guard isClear, session.canStartProjectOperation else { return false }
        session.cancelCrop()
        session.commitTransform()
        return true
    }

    /// Readies the project for a save, as the Mac's Save begins: not while text is being typed, a stroke drawn or an
    /// adjustment layer edited, which the Mac's Save waits for; a crop in progress is set aside and a transform kept.
    private func beginSave(on session: EditorSession) -> Bool {
        guard session.canStartProjectOperation else { return false }
        session.cancelCrop()
        session.commitTransform()
        return true
    }

    /// The project as an export takes it: the export holds the project while it makes its image.
    private func exportSnapshot(of session: EditorSession) -> ProjectSnapshot? {
        guard beginProjectOperation(on: session) else { return nil }
        return session.projectSnapshot()
    }

    /// The resize a size dialog set going, if any. Tests wait for it.
    private(set) var resizing: Task<Void, Never>?

    /// Image › Canvas Size…, as the Mac's sheet. The project waits while it's open; OK resizes the canvas as one step to
    /// undo.
    @objc func canvasSize(_ sender: Any?) {
        if let dialog = canvasSizeDialog() { present(dialog, animated: true) }
    }
    func canvasSizeDialog() -> CanvasSizeController? {
        guard let session = activeTab?.session, let document = session.document, beginProjectOperation(on: session) else { return nil }
        session.isProjectBusy = true
        dialogSession = session
        return CanvasSizeController(document: document, session: session) { [weak self] options in
            self?.dismiss(animated: true)
            guard let options, let snapshot = session.projectSnapshot() else {
                session.isProjectBusy = false
                return
            }
            self?.resizing = Task { [weak self] in
                defer { session.isProjectBusy = false }
                do {
                    // Keeping the zoom, so added or trimmed canvas shows as such, as on the Mac.
                    session.applyDocumentSize(try await CanvasResizer.shared.resize(snapshot, to: options), actionName: "Canvas Size",
                                              keepingZoom: true)
                }
                catch { self?.showError("Couldn’t change canvas size", error) }
            }
        }
    }

    /// Image › Image Size…, as the Mac's sheet. The project waits while it's open; Resize resamples the layers, or sets
    /// only the resolution, as one step to undo.
    @objc func imageSize(_ sender: Any?) {
        if let dialog = imageSizeDialog() { present(dialog, animated: true) }
    }
    func imageSizeDialog() -> ImageSizeController? {
        guard let session = activeTab?.session, let document = session.document, beginProjectOperation(on: session) else { return nil }
        session.isProjectBusy = true
        dialogSession = session
        return ImageSizeController(document: document) { [weak self] options in
            self?.dismiss(animated: true)
            guard let options, let snapshot = session.projectSnapshot() else {
                session.isProjectBusy = false
                return
            }
            self?.resizing = Task { [weak self] in
                defer { session.isProjectBusy = false }
                do { session.applyImageSize(try await ImageResizer.shared.resize(snapshot, to: options)) }
                catch { self?.showError("Couldn’t resize the image", error) }
            }
        }
    }

    /// Image › Trim…, as the Mac's sheet. The project waits while it's open; OK cuts away the edges chosen, as one step
    /// to undo, and nothing changes when there are none to cut.
    @objc func trim(_ sender: Any?) {
        if let dialog = trimDialog() { present(dialog, animated: true) }
    }
    func trimDialog() -> TrimController? {
        guard let session = activeTab?.session, session.document != nil, beginProjectOperation(on: session) else { return nil }
        session.isProjectBusy = true
        dialogSession = session
        return TrimController { [weak self] options in
            self?.dismiss(animated: true)
            guard let options, let snapshot = session.projectSnapshot() else {
                session.isProjectBusy = false
                return
            }
            self?.resizing = Task { [weak self] in
                defer { session.isProjectBusy = false }
                do {
                    guard let trimmed = try await ImageTrim.trim(snapshot, options: options) else { return }
                    session.applyDocumentSize(trimmed, actionName: "Trim")
                } catch { self?.showError("Couldn’t trim image", error) }
            }
        }
    }

    /// View › Grid Settings…, as the Mac's panel, in a popover over the canvas so the grid shows as it changes. OK keeps
    /// the settings, which are the person's rather than the project's, so nothing is saved or undone; Cancel puts back
    /// what was there.
    @objc func gridSettings(_ sender: Any?) {
        guard let dialog = gridSettingsDialog(), let canvas = activeTab?.canvas else { return }
        if let popover = dialog.popoverPresentationController {
            popover.sourceView = canvas
            popover.sourceRect = CGRect(x: canvas.bounds.maxX - 32, y: canvas.bounds.minY, width: 1, height: 1)
            popover.permittedArrowDirections = .up
        }
        present(dialog, animated: true)
    }
    func gridSettingsDialog() -> GridSettingsController? {
        guard let session = activeTab?.session, session.document != nil, isClear, session.canStartProjectOperation else { return nil }
        session.gridPreview = (session.layoutGrid, session.gridAppearance)
        dialogSession = session
        return GridSettingsController(session: session) { [weak self] settings in
            if let (grid, appearance) = settings {
                session.layoutGrid = grid
                session.gridAppearance = appearance
            }
            session.gridPreview = nil
            if self?.presentedViewController is GridSettingsController { self?.dismiss(animated: true) }
        }
    }

    /// The flattened image as PNG, to share, save to Photos or keep in Files.
    @objc func exportPNG(_ sender: Any?) {
        guard let tab = activeTab, let snapshot = exportSnapshot(of: tab.session) else { return }
        let session = tab.session, name = tab.title
        // The project waits while the image its share sheet offers is made, as on the Mac and as Export As's does,
        // and the window waits on its tab, the export's card over its canvas saying how far the export has come.
        let progress = ExportProgress(name: name, kind: .png, width: snapshot.manifest.width, height: snapshot.manifest.height)
        session.isProjectBusy = true
        exporting = (tab, progress)
        setNeedsUpdateProperties()
        makingExport = Task { [weak self] in
            do {
                let data = try await ImageExporter.shared.pngData(snapshot, progress: { progress.said($0) })
                guard let self else {
                    session.isProjectBusy = false
                    return
                }
                progress.opening()
                // Something else may have come up meanwhile, as a menu, which the share sheet waits for, as UIKit
                // wouldn't show it over that; or the tab may have closed, as its window went.
                showExportWhenClear { [weak self] in
                    guard let self else { return }
                    guard isStillOpen(tab) else {
                        session.isProjectBusy = false
                        endExport(progress)
                        return
                    }
                    do {
                        // Once it has gone, the canvas has the keyboard again, which UIKit gives back to nothing once
                        // the sheet has taken it, as a tap on Save Image does.
                        let share = try shareSheet(for: data, named: tab.exportName(.png)) { _ in session.canvasFocusRequest += 1 }
                        // Export As then starts on PNG too, as on the Mac.
                        tab.exportedFormat = .png
                        ExportFormat.last = .png
                        share.popoverPresentationController?.sourceView = tabStrip
                        share.popoverPresentationController?.sourceRect = tabStrip.bounds
                        // The project is free, and the card goes, once the share sheet is up.
                        let presenting = Timing.begin("Share sheet")
                        present(share, animated: true) { [weak self] in
                            Timing.end(presenting)
                            session.isProjectBusy = false
                            self?.endExport(progress)
                        }
                    } catch {
                        session.isProjectBusy = false
                        endExport(progress)
                        showError("Couldn’t export the image", error)
                    }
                }
            } catch {
                session.isProjectBusy = false
                self?.endExport(progress)
                self?.showError("Couldn’t export the image", error)
            }
        }
    }

    /// File › Export As…, as the Mac's: the flattened image in a format and at a size, previewed as it will be written,
    /// opening on the format the project was last exported in, or the format of the image it began as, or the one last
    /// used. Then, as Export PNG does, to share, save to Photos or keep in Files.
    @objc func exportAs(_ sender: Any?) {
        guard let tab = activeTab, let snapshot = exportSnapshot(of: tab.session) else { return }
        let session = tab.session, name = tab.title
        // The formats offered depend on the layers: EXR only with an HDR layer, as on the Mac.
        let format = ExportAsController.Sources.offered(tab.exportedFormat ?? .starting(source: session.sourceImageURL, projectURL: tab.url),
                                                        for: snapshot)
        // The project waits while the dialog is open, as on the Mac, and the window waits on its tab from now on, the
        // export's card over its canvas saying how far it has come, while the image the dialog previews is made and
        // encoded at the dialog's settings, until the dialog is up.
        let progress = ExportProgress(name: name, kind: .exportAs(format), width: snapshot.manifest.width, height: snapshot.manifest.height)
        session.isProjectBusy = true
        exporting = (tab, progress)
        setNeedsUpdateProperties()
        makingExport = Task { [weak self] in
            do {
                let raster = try await ImageExporter.shared.render(snapshot, progress: { progress.said($0) })
                let sources = ExportAsController.Sources(raster: raster, snapshot: snapshot)
                let encoded = try await ExportAsController.encode(sources, sources.startingSettings(format),
                                                                  progress: { progress.said($0) })
                guard let self else {
                    session.isProjectBusy = false
                    return
                }
                progress.opening()
                // Something else may have come up meanwhile, as a menu, which the dialog waits for; or the tab may
                // have closed, as its window went.
                showExportWhenClear { [weak self] in
                    guard let self else { return }
                    guard isStillOpen(tab) else {
                        session.isProjectBusy = false
                        endExport(progress)
                        return
                    }
                    dialogSession = session
                    // Once the dialog has gone, however it goes, the canvas has the keyboard again, which UIKit gives
                    // back to nothing once a share sheet has been over the dialog.
                    let dialog = ExportAsController(sources: sources, session: session, format: format, encoded: encoded) { [weak self] data, format in
                        // Export…: the file, offered over the dialog. Shared, the dialog goes with the share sheet, as the
                        // Mac's goes once the file is saved; put away, the sheet leaves the dialog, to export again. The
                        // format is the one Export As opens on next, as on the Mac, once it's chosen.
                        guard let self else { return nil }
                        tab.exportedFormat = format
                        ExportFormat.last = format
                        do {
                            return try shareSheet(for: data, named: tab.exportName(format)) { [weak self] shared in
                                guard shared else { return }
                                session.isProjectBusy = false
                                self?.dismiss(animated: true) { session.canvasFocusRequest += 1 }
                            }
                        } catch {
                            showError("Couldn’t export", error)
                            return nil
                        }
                    } cancelled: { [weak self] in
                        session.isProjectBusy = false
                        self?.dismiss(animated: true) { session.canvasFocusRequest += 1 }
                    }
                    // Its dialog holds the window from here; the card goes once it's up.
                    let presenting = Timing.begin("Export As dialog")
                    present(dialog, animated: true) { [weak self] in
                        Timing.end(presenting)
                        self?.endExport(progress)
                    }
                }
            } catch {
                session.isProjectBusy = false
                self?.endExport(progress)
                self?.showError("Couldn’t export", error)
            }
        }
    }

    /// Whether `tab` is still there for its export to show what it made: not closed meanwhile, as when its window goes.
    private func isStillOpen(_ tab: EditorTab) -> Bool {
        tabs.contains { $0 === tab } && !closing.contains(tab.id) && !tab.isClosed
    }

    /// What the export under way shows once its image is made, its dialog or its share sheet, while it waits for anything
    /// else that came up over the window meanwhile to go, as a menu. The export holds the window on its tab until then.
    private var exportShows: (() -> Void)?

    /// Shows what the export under way made, `show` or what waits already, once nothing else is over the window: now, or
    /// as the window looks again once what's over it has gone.
    private func showExportWhenClear(_ show: (() -> Void)? = nil) {
        if let show { exportShows = show }
        guard let shows = exportShows, showsNothingElse else { return }
        exportShows = nil
        shows()
    }

    /// The export on its way, and how far it has come, for the card over its tab's canvas: while the image its dialog
    /// previews or its share sheet offers is made, and until the dialog or the share sheet is up.
    private var exporting: (tab: EditorTab, progress: ExportProgress)?

    /// The export `progress` is of is over: what it shows is up, or it failed or stopped. Its card goes.
    private func endExport(_ progress: ExportProgress) {
        progress.ended()
        if exporting?.progress === progress { exporting = nil }
        setNeedsUpdateProperties()
    }

    /// The export set going last, while it makes its image. Tests wait for it.
    private(set) var makingExport: Task<Void, Never>?

    /// A share sheet offering `data` as a file named `name`, to share, save to Photos or keep in Files, from a folder of
    /// its own. `done` hears whether the file was shared, as UIKit says so as the sheet goes, however it goes.
    private func shareSheet(for data: Data, named name: String, done: @escaping (Bool) -> Void = { _ in }) throws -> UIActivityViewController {
        let url = try ExportFolders.write(data, named: name)
        offeredFile = url
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.completionWithItemsHandler = { _, completed, _, _ in
            ExportFolders.release(url)
            done(completed)
        }
        return share
    }
    /// The file the share sheet offered last. Tests read it.
    private(set) var offeredFile: URL?

    @objc func closeTab(_ sender: Any?) { if let id = activeID { close(id) } }
    @objc func fitCanvas(_ sender: Any?) { activeTab?.session.fit() }
    @objc func actualPixels(_ sender: Any?) { activeTab?.session.zoom(to: 1) }
    @objc func zoomIn(_ sender: Any?) { activeTab?.session.zoomKeyboard(by: 1) }
    @objc func zoomOut(_ sender: Any?) { activeTab?.session.zoomKeyboard(by: -1) }

    /// A switch in the View menu: which of the window's settings it turns on and off.
    enum ViewSwitch: String {
        case pixelGrid, transformControls, grid, guides, distances, rulers, snap, snapToGuides, snapToGrid, snapToLayers,
             snapToDocumentBounds, lockGuides

        var setting: ReferenceWritableKeyPath<EditorSession, Bool> {
            switch self {
            case .pixelGrid: \.showsPixelGrid
            case .transformControls: \.showsTransformControls
            case .grid: \.showsGrid
            case .guides: \.showsGuides
            case .distances: \.showsDistances
            case .rulers: \.showsRulers
            case .snap: \.snapEnabled
            case .snapToGuides: \.snapToGuides
            case .snapToGrid: \.snapToGrid
            case .snapToLayers: \.snapToLayers
            case .snapToDocumentBounds: \.snapToDocumentBounds
            case .lockGuides: \.locksGuides
            }
        }
        /// Whether the iPad does what it says yet: it doesn't draw the pixel grid or rulers, and guides can't be
        /// dragged, which locking them stops.
        var isAvailable: Bool { ![.pixelGrid, .rulers, .lockGuides].contains(self) }
    }
    /// Turns the View menu's switch on or off, as named by the command.
    @objc func toggleView(_ sender: UICommand) {
        guard let session = activeTab?.session, let name = sender.propertyList as? String,
              let viewSwitch = ViewSwitch(rawValue: name), viewSwitch.isAvailable else { return }
        session[keyPath: viewSwitch.setting].toggle()
    }
    @objc func clearGuides(_ sender: Any?) { activeTab?.session.clearGuides() }

    // Cut, Copy and Paste reach here from the menu bar and the keyboard when no text field is being edited, as the
    // Mac's do when the canvas has focus.
    @objc override func cut(_ sender: Any?) {
        guard let session = activeTab?.session, session.selection != nil, session.canCopyPixels else { Platform.beep(); return }
        Task { await session.cutSelection() }
    }
    @objc override func copy(_ sender: Any?) {
        guard let session = activeTab?.session, session.canCopyPixels || session.canCopyLayer else { Platform.beep(); return }
        session.copySelection()
    }
    @objc func copyMerged(_ sender: Any?) { activeTab?.session.copyMergedSelection() }
    /// ⌘T: the selection's pixels when there's a selection, or else the layer, in an edit that waits for Apply.
    @objc func transformLayer(_ sender: Any?) { activeTab?.session.transformCommand() }
    /// ⌘J: the selection's pixels as a new layer, or with no selection a copy of the layer.
    @objc func layerViaCopy(_ sender: Any?) { activeTab?.session.layerViaCopy() }

    // Arranging layers, as the Mac's Layer menu does.
    @objc func toggleClippingMask(_ sender: Any?) {
        guard let session = activeTab?.session, let id = session.activeLayerID else { return }
        session.toggleClippingMask(id)
    }
    @objc func groupLayers(_ sender: Any?) { activeTab?.session.groupSelectedLayers() }
    @objc func ungroupLayers(_ sender: Any?) { activeTab?.session.ungroupLayers() }
    @objc func moveOutOfFolder(_ sender: Any?) { activeTab?.session.moveActiveLayerOutOfGroup() }
    @objc func newBlankLayer(_ sender: Any?) { activeTab?.session.addBlankLayer() }
    /// Asks for the layer's new name as the Layers panel's Rename… does, where the Mac opens the name in its panel for
    /// typing.
    @objc func renameLayer(_ sender: Any?) {
        if let id = activeTab?.session.activeLayerID { layersPanel.rename(id) }
    }
    @objc func toggleLayerVisibility(_ sender: Any?) {
        guard let session = activeTab?.session, let id = session.activeLayerID else { return }
        session.toggleLayerVisibility(id)
    }
    /// ⌘] and ⌘[: the layer up or down among those beside it, by the command's offset.
    @objc func moveLayer(_ sender: UICommand) {
        guard let offset = sender.propertyList as? Int else { return }
        activeTab?.session.moveActiveLayer(by: offset)
    }
    @objc func mergeLayers(_ sender: Any?) { activeTab?.session.mergeLayers() }
    /// Flip Layer Horizontal or Vertical, by the command's direction.
    @objc func flipLayers(_ sender: UICommand) {
        guard let horizontally = sender.propertyList as? Bool else { return }
        activeTab?.session.flipLayers(horizontally: horizontally)
    }
    /// View › Toggle Fullscreen (F), as the Mac's: the canvas alone on black, filling the window, every bar and panel
    /// put away; again, or Escape with nothing else to cancel, or the button in the corner, brings them back.
    @objc func toggleFullscreen(_ sender: Any?) {
        guard let session = activeTab?.session, session.canvasOnly || session.canToggleCanvasOnly else { return }
        session.canvasOnly.toggle()
    }

    /// Puts the bars and panels away for the canvas alone, or brings them back.
    private func showCanvasAlone(_ alone: Bool) {
        guard alone != showsCanvasAlone else { return }
        showsCanvasAlone = alone
        for view in [optionsBar, rail, layersPanel, statusBar] + chromeLines { view.isHidden = alone }
        NSLayoutConstraint.deactivate(alone ? canvasBetween : canvasAlone)
        NSLayoutConstraint.activate(alone ? canvasAlone : canvasBetween)
        navigationController?.setNavigationBarHidden(alone, animated: false)
        exitFullscreen.isHidden = !alone
        if alone { view.bringSubviewToFront(exitFullscreen) }
    }

    /// Image › Rotate Canvas 90°: clockwise for `true`, as the Mac's.
    @objc func rotateCanvas(_ sender: UICommand) {
        guard let clockwise = sender.propertyList as? Bool else { return }
        activeTab?.session.rotateCanvas(clockwise: clockwise)
    }

    /// Image › Flip Canvas Horizontal or Vertical, by the command's direction.
    @objc func flipCanvas(_ sender: UICommand) {
        guard let horizontally = sender.propertyList as? Bool else { return }
        activeTab?.session.flipCanvas(horizontally: horizontally)
    }
    @objc func deleteLayer(_ sender: Any?) { activeTab?.session.deleteLayerOrMask() }

    // Adjustments, as the Mac's Layer and Image menus have them: as layers, or applied to a layer's own pixels.
    @objc func newAdjustmentLayer(_ sender: UICommand) {
        guard let name = sender.propertyList as? String, let kind = AdjustmentKind(rawValue: name) else { return }
        activeTab?.session.addAdjustment(kind)
    }
    @objc func editAdjustment(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        session.adjustmentEditingID = session.activeLayerID
    }
    @objc func levels(_ sender: Any?) { activeTab?.session.beginLevels() }
    /// The filters and adjustments with an editor on iPad, which the Filter and Image menus offer; the others are listed
    /// there dimmed.
    static var filterEditors: Set<FilterKind> { FilterEditorController.kinds }
    /// A filter or adjustment from the Filter, Image or Edit menu, by its kind.
    @objc func applyFilter(_ sender: UICommand) {
        guard let raw = sender.propertyList as? String, let kind = FilterKind(rawValue: raw), Self.filterEditors.contains(kind) else { return }
        activeTab?.session.beginFilter(kind)
    }
    /// Filter › Last Filter: the filter applied last, again, with its settings and no editor, as on the Mac.
    @objc func repeatLastFilter(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        repeatingFilter = Task { await session.repeatLastFilter() }
    }
    /// Last Filter's work, while it applies the filter.
    private(set) var repeatingFilter: Task<Void, Never>?

    @objc func curves(_ sender: Any?) { activeTab?.session.beginFilter(.curves) }
    @objc func hueSaturation(_ sender: Any?) { activeTab?.session.beginHueSaturation() }
    @objc func invertPixels(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        Task { await session.invertPixels() }
    }

    // The Select menu and the Edit menu's fills, as on the Mac. A field being edited keeps its own Select All.
    @objc override func selectAll(_ sender: Any?) { activeTab?.session.selectAll() }
    @objc func deselect(_ sender: Any?) { activeTab?.session.deselect() }
    @objc func invertSelection(_ sender: Any?) { activeTab?.session.invertSelection() }
    @objc func selectLayerPixels(_ sender: Any?) {
        guard let session = activeTab?.session, let id = session.activeLayerID else { return }
        session.loadLayerSelection(layerID: id)
    }
    @objc func selectMaskBlackAreas(_ sender: Any?) {
        guard let session = activeTab?.session, let id = session.activeLayerID else { return }
        session.loadMaskSelection(layerID: id)
    }
    /// Select › Color Range…, whose editor opens beside the Layers panel as an adjustment's does.
    @objc func selectColorRange(_ sender: Any?) { activeTab?.session.beginColorRange() }
    @objc func selectSubject(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        Task { await session.selectSubject() }
    }
    @objc func expandSelection(_ sender: Any?) { activeTab?.session.promptSelectionAmount(.expand) }
    @objc func contractSelection(_ sender: Any?) { activeTab?.session.promptSelectionAmount(.contract) }
    @objc func featherSelection(_ sender: Any?) { activeTab?.session.promptSelectionAmount(.feather) }
    @objc func fillWithForeground(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        Task { await session.fillSelection(with: .foreground) }
    }
    @objc func fillWithBackground(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        Task { await session.fillSelection(with: .background) }
    }
    @objc func clearSelectionPixels(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        Task { await session.clearSelectedPixels() }
    }
    /// A layer copied whole comes back as a copy above it; pixels go back where they were copied from; an image another
    /// app copied comes in centered.
    @objc override func paste(_ sender: Any?) {
        guard let session = activeTab?.session else { return }
        if let ids = copiedLayers(in: session) { session.duplicateLayers(ids, editName: "Paste") }
        else if session.canPaste { session.paste() }
        else { Platform.beep() }
    }
    /// The layers Copy took whole from this project, while nothing has been copied since, as the Mac's Paste finds them.
    private func copiedLayers(in session: EditorSession) -> [UUID]? {
        guard session.canEditLayers, let copied = session.copiedLayer, copied.changeCount == SystemPasteboard.changeCount,
              let layers = session.document?.layers else { return nil }
        let ids = copied.ids.filter { id in layers.contains { $0.id == id } }
        return ids.isEmpty ? nil : ids
    }

    /// The canvas's own keys. Beside Hue/Saturation and Curves they work, as on the Mac, and Escape and Return answer
    /// the editor; under Levels, which the Mac's canvas ignores them under, or a dialog, which has its own Return and
    /// Escape, they wait.
    private static let canvasKeys: Set<Selector> = [
        #selector(toolKey(_:)), #selector(eraserKey(_:)), #selector(shapeKindKey(_:)), #selector(swapColorsKey(_:)), #selector(defaultColorsKey(_:)),
        #selector(brushSizeKey(_:)), #selector(escapeKey(_:)), #selector(returnKey(_:)), #selector(deleteKey(_:)), #selector(arrowKey(_:)),
        #selector(toolModeKey(_:)), #selector(opacityKey(_:)), #selector(brushHardnessKey(_:)), #selector(blendModeKey(_:)),
    ]

    /// Whether a field in the window or the text on the canvas has the keyboard, as the Mac asks whether an NSText is
    /// the first responder.
    var isTyping: Bool {
        func typing(in view: UIView) -> Bool {
            (view.isFirstResponder && view is UITextInput) || view.subviews.contains(where: typing)
        }
        return typing(in: view)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let hasFile = activeTab?.document != nil
        let hasDocument = activeTab?.session.document != nil
        let session = activeTab?.session
        if Self.canvasKeys.contains(action) {
            // Beside an adjustment's editor the canvas keeps its keys, as on the Mac, but Levels holds them; over a dialog
            // there are none. Escape and Return are the editor's.
            if let presented = presentedViewController {
                // Over the Shape bar's color picker, Escape and Return are its Cancel and OK, as on the Mac.
                if presented is UIColorPickerViewController, shapePicker?.isPicking == true {
                    return action == #selector(escapeKey(_:)) || action == #selector(returnKey(_:))
                }
                guard let editor = presented as? AdjustmentEditorController else { return false }
                // Escape and Return are the editor's Cancel and OK, as on the Mac.
                if action == #selector(escapeKey(_:)) || action == #selector(returnKey(_:)) { return editor.isOpen }
                // Over what the editor shows, its color picker, there are none, as over any dialog.
                guard editor.presentedViewController == nil, session?.levels == nil else { return false }
            }
            // A stroke being drawn takes no key but Escape, as on the Mac.
            if session?.brushStroke != nil || session?.warpStroke != nil, action != #selector(escapeKey(_:)) { return false }
        }
        // A field or the text being typed that can't cut, copy, paste or select all doesn't pass the key on to the canvas,
        // as on the Mac, where they're the text's whenever it has the keyboard.
        if [#selector(cut(_:)), #selector(copy(_:)), #selector(paste(_:)), #selector(selectAll(_:))].contains(action), isTyping {
            return false
        }
        switch action {
        case #selector(saveProject(_:)):
            return hasFile && session?.canStartProjectOperation == true && session?.changedOnDisk == false
        // Duplicate's copy opens in a tab of its own; Rename asks in an alert, which can't come over another.
        case #selector(duplicateProject(_:)):
            return hasFile && session?.canStartProjectOperation == true && session?.changedOnDisk == false && canSwitch
        case #selector(renameProject(_:)): return hasFile && canSwitch
        case #selector(exportPNG(_:)), #selector(exportAs(_:)), #selector(canvasSize(_:)), #selector(imageSize(_:)), #selector(trim(_:)):
            return hasDocument && session?.canStartProjectOperation == true && isClear
        case #selector(fitCanvas(_:)), #selector(actualPixels(_:)),
             #selector(zoomIn(_:)), #selector(zoomOut(_:)): return hasDocument
        // Not while an adjustment's editor holds the window on its tab, as on the Mac, nor over anything but an effect's
        // panel: they bring another tab forward or close one, or show a picker, which can't come over what's shown.
        case #selector(newCanvasTab(_:)), #selector(openProject(_:)), #selector(importImages(_:)), #selector(importPhotos(_:)),
             #selector(openRecentProject(_:)), #selector(closeTab(_:)): return canSwitch
        case #selector(clearRecentProjects(_:)): return !PadRecentProjects.shared.urls.isEmpty
        // A sheet, which can't come over another.
        case #selector(showAbout(_:)): return isClear
        // Not while an F belongs to a field or the text being typed, or an editor is open, as on the Mac.
        case #selector(toggleFullscreen(_:)):
            guard let session, !isTyping, isClear else { return false }
            return session.canvasOnly || session.canToggleCanvasOnly
        case #selector(gridSettings(_:)): return hasDocument && isClear && session?.canStartProjectOperation == true
        case #selector(cut(_:)): return session.map { $0.selection != nil && $0.canCopyPixels } ?? false
        case #selector(copy(_:)): return session.map { $0.canCopyPixels || $0.canCopyLayer } ?? false
        case #selector(copyMerged(_:)): return session?.canCopyMerged ?? false
        case #selector(paste(_:)): return session.map { copiedLayers(in: $0) != nil || $0.canPaste } ?? false
        case #selector(transformLayer(_:)): return session.map { $0.canTransform || $0.canTransformSelection } ?? false
        case #selector(layerViaCopy(_:)):
            return session.map { $0.canCopyPixels || ($0.selection == nil && $0.canEditLayers && $0.activeLayer != nil) } ?? false
        case #selector(toggleClippingMask(_:)): return session.map { session in session.activeLayerID.map(session.canToggleClippingMask) ?? false } ?? false
        case #selector(groupLayers(_:)), #selector(newBlankLayer(_:)), #selector(flipCanvas(_:)), #selector(rotateCanvas(_:)):
            return session?.canEditLayers ?? false
        case #selector(ungroupLayers(_:)): return session?.canUngroupLayers ?? false
        case #selector(moveOutOfFolder(_:)): return session.map { $0.canEditLayers && $0.activeLayer?.parentID != nil } ?? false
        case #selector(renameLayer(_:)):
            // It asks in an alert, which can't come over another.
            return session.map { $0.canEditLayers && $0.activeLayer != nil } == true && isClear
        case #selector(toggleLayerVisibility(_:)), #selector(deleteLayer(_:)):
            return session.map { $0.canEditLayers && $0.activeLayer != nil } ?? false
        case #selector(moveLayer(_:)):
            guard let offset = (sender as? UICommand)?.propertyList as? Int else { return false }
            return session?.canMoveActiveLayer(by: offset) ?? false
        case #selector(mergeLayers(_:)): return session?.canMergeLayers ?? false
        case #selector(flipLayers(_:)): return session?.canTransform ?? false
        case #selector(toggleView(_:)):
            guard let viewSwitch = ((sender as? UICommand)?.propertyList as? String).flatMap(ViewSwitch.init),
                  viewSwitch.isAvailable else { return false }
            // Show Transform Controls is the Move tool's.
            return hasDocument && (viewSwitch != .transformControls || session?.tool == .move)
        case #selector(clearGuides(_:)): return session?.canClearGuides ?? false
        case #selector(selectAll(_:)): return hasDocument
        case #selector(deselect(_:)), #selector(invertSelection(_:)):
            return session.map { $0.selection != nil && $0.canEditSelection } ?? false
        case #selector(selectLayerPixels(_:)): return session.map { $0.activeLayer?.asset != nil && $0.canEditSelection } ?? false
        case #selector(selectMaskBlackAreas(_:)): return session.map { $0.activeLayer?.mask != nil && $0.canEditSelection } ?? false
        case #selector(selectSubject(_:)): return session?.canSelectSubject ?? false
        // Its editor can't come over anything else, as an adjustment's can't.
        case #selector(selectColorRange(_:)): return session?.canSelectColorRange == true && isClear
        case #selector(expandSelection(_:)), #selector(contractSelection(_:)), #selector(featherSelection(_:)):
            return session?.canModifySelection ?? false
        case #selector(fillWithForeground(_:)), #selector(fillWithBackground(_:)): return session?.canEditPixels ?? false
        case #selector(clearSelectionPixels(_:)): return session.map { $0.selection != nil && $0.canEditPixels } ?? false
        // An adjustment's editor can't come over anything else, as an alert can't come over another, so none is opened
        // under anything else, where it would hold the window on its tab with nothing to show yet.
        case #selector(newAdjustmentLayer(_:)):
            // The kinds the iPad has an editor for, and Invert, which has nothing to set.
            guard let name = (sender as? UICommand)?.propertyList as? String, let kind = AdjustmentKind(rawValue: name),
                  AdjustmentEditors.kinds.contains(kind) ? isClear : kind == .invert else { return false }
            return session.map { $0.canEditLayers && $0.document != nil } ?? false
        case #selector(editAdjustment(_:)):
            return session.map { session in
                session.canEditLayers && session.activeLayer?.adjustment.map { AdjustmentEditors.kinds.contains($0.kind) } == true
            } == true && isClear
        case #selector(levels(_:)), #selector(curves(_:)):
            return session.map { $0.canAdjustColors && $0.hueSaturation == nil } == true && isClear
        case #selector(applyFilter(_:)):
            // Never without an editor to close it, since an open filter holds the project.
            guard let session, isClear, let raw = (sender as? UICommand)?.propertyList as? String, let kind = FilterKind(rawValue: raw),
                  Self.filterEditors.contains(kind) else { return false }
            if kind == .contentAwareFill { return session.canContentAwareFill }
            return (kind == .vignette ? session.canVignette : session.canAdjustColors) && session.hueSaturation == nil
        case #selector(hueSaturation(_:)): return session?.canAdjustColors == true && isClear
        case #selector(repeatLastFilter(_:)): return session?.canRepeatLastFilter == true && isClear
        case #selector(invertPixels(_:)): return session?.canInvert ?? false
        case #selector(escapeKey(_:)), #selector(returnKey(_:)): return canvasTakes(action)
        case #selector(deleteKey(_:)): return hasDocument
        case #selector(levelsPreviewKey(_:)): return session?.levels != nil
        case #selector(toolModeKey(_:)):
            // Only while the canvas has the keyboard, since it goes before a field's or the text's own Tab.
            return hasDocument && session?.textDraft == nil && (isFirstResponder || activeTab?.canvas.isFirstResponder == true)
        case #selector(opacityKey(_:)): return hasDocument && session?.usesOpacityKeys == true
        case #selector(brushSizeKey(_:)), #selector(brushHardnessKey(_:)): return session?.tool.isBrushTool == true
        case #selector(blendModeKey(_:)): return session?.activeLayer != nil
        case #selector(arrowKey(_:)):
            guard let session, hasDocument else { return false }
            // ⌘ moves the selected pixels with any tool; otherwise a selection tool nudges the outline and Move the layer.
            if (sender as? UIKeyCommand)?.modifierFlags.contains(.command) == true {
                return session.selection?.isEmpty == false && session.lassoDraft == nil
            }
            // Option moves a copy of the layer, with the Move tool only.
            if (sender as? UIKeyCommand)?.modifierFlags.contains(.alternate) == true { return session.tool == .move }
            return session.tool == .move || (session.tool.isSelectionTool && session.selection?.isEmpty == false && session.lassoDraft == nil)
        default: return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        // Named as the Mac's Layer menu names them for what they'll do.
        if command.action == #selector(transformLayer(_:)) {
            command.title = activeTab?.session.canTransformSelection == true ? "Transform Selection" : "Transform Layer"
        } else if command.action == #selector(layerViaCopy(_:)) {
            command.title = activeTab?.session.selection == nil ? "Duplicate Layer" : "Layer via Copy"
        } else if command.action == #selector(invertPixels(_:)) {
            command.title = activeTab?.session.isMaskSelected == true ? "Invert Mask" : "Invert"
        } else if command.action == #selector(toggleClippingMask(_:)) {
            command.title = activeTab?.session.activeLayer?.maskSourceID == nil ? "Create Clipping Mask" : "Release Clipping Mask"
        } else if command.action == #selector(toggleLayerVisibility(_:)) {
            command.title = activeTab?.session.activeLayer?.isVisible == false ? "Show Layer" : "Hide Layer"
        } else if command.action == #selector(toggleFullscreen(_:)) {
            command.state = activeTab?.session.canvasOnly == true ? .on : .off
        } else if command.action == #selector(repeatLastFilter(_:)) {
            command.title = activeTab?.session.lastFilter.map { "Last Filter: " + $0.rawValue } ?? "Last Filter"
        } else if command.action == #selector(mergeLayers(_:)) {
            command.title = activeTab?.session.mergeTitle ?? "Merge Down"
        } else if command.action == #selector(toggleView(_:)), let session = activeTab?.session,
                  let viewSwitch = (command.propertyList as? String).flatMap(ViewSwitch.init), viewSwitch.isAvailable {
            command.state = session[keyPath: viewSwitch.setting] ? .on : .off
        } else if command.action == #selector(deleteLayer(_:)), let session = activeTab?.session {
            command.title = if let effect = session.selectedEffect { "Delete " + effect.kind.rawValue }
                else if session.isMaskSelected && session.activeLayer?.mask != nil { "Delete Layer Mask" }
                else if session.selectedLayerIDs.count > 1 { "Delete Layers" }
                else { "Delete Layer" }
        }
    }

    /// The canvas's keys, as the Mac's Keyboard Shortcuts lists them, on a hardware keyboard.
    override var keyCommands: [UIKeyCommand]? { Self.canvasCommands }

    // Space held down moves the canvas under a touch, as on the Mac. It's no key command: those come when a key goes
    // down, not up. A field or the text being typed takes it as a space before it reaches here.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        heldKeysChange(presses, down: true, event: event)
        let space = presses.filter { $0.key?.keyCode == .keyboardSpacebar }
        if !space.isEmpty, holdSpace() { takenPresses.formUnion(space) }
        let enter = presses.filter { $0.key?.keyCode == .keypadEnter }
        if !enter.isEmpty, keypadEnter() { takenPresses.formUnion(enter) }
        let rest = presses.subtracting(takenPresses)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        heldKeysChange(presses, down: false, event: event)
        if presses.contains(where: { $0.key?.keyCode == .keyboardSpacebar }) { releaseSpace() }
        let rest = presses.subtracting(takenPresses)
        takenPresses.subtract(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseKeys()
        let rest = presses.subtracting(takenPresses)
        takenPresses.subtract(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
    /// Presses the window kept from the responders above it, as Space held for the canvas: they don't hear its end
    /// either.
    private var takenPresses: Set<UIPress> = []
    /// The modifier keys down, left and right apart, as presses reported them.
    private var modifierKeysDown: Set<UIKeyboardHIDUsage> = []
    /// The modifier keys among the keys `presses` put `down` or let up, and the ones the event says are held besides.
    private func heldKeysChange(_ presses: Set<UIPress>, down: Bool, event: UIPressesEvent?) {
        let codes = presses.compactMap { $0.key?.keyCode }
        guard !codes.isEmpty || event != nil else { return }
        holdKeys(Self.heldKeys(event?.modifierFlags ?? heldKeys, changing: codes, down: down, keysDown: &modifierKeysDown))
    }
    /// The modifier keys held once the keys `codes` go `down` or up, from the ones `flags` says are held and those in
    /// `keysDown`, the modifier keys down so far, which it keeps: a key let up while the same one on the keyboard's
    /// other side stays down leaves it held.
    static func heldKeys(_ flags: UIKeyModifierFlags, changing codes: [UIKeyboardHIDUsage], down: Bool,
                         keysDown: inout Set<UIKeyboardHIDUsage>) -> UIKeyModifierFlags {
        var held = flags
        for code in codes {
            guard let flag = modifierKeys[code] else { continue }
            if down {
                keysDown.insert(code)
                held.insert(flag)
            } else {
                keysDown.remove(code)
                if keysDown.contains(where: { modifierKeys[$0] == flag }) { held.insert(flag) } else { held.remove(flag) }
            }
        }
        return held
    }
    private static let modifierKeys: [UIKeyboardHIDUsage: UIKeyModifierFlags] = [
        .keyboardLeftShift: .shift, .keyboardRightShift: .shift, .keyboardLeftAlt: .alternate, .keyboardRightAlt: .alternate,
        .keyboardLeftControl: .control, .keyboardRightControl: .control, .keyboardLeftGUI: .command, .keyboardRightGUI: .command,
    ]
    /// Holds Space down for the canvas in front, when it has the keyboard and no stroke is being drawn, which takes no
    /// key but Escape on the Mac; whether it did.
    func holdSpace() -> Bool {
        guard let tab = activeTab, isFirstResponder || tab.canvas.isFirstResponder,
              tab.session.brushStroke == nil, tab.session.warpStroke == nil else { return false }
        tab.canvas.spaceHeld = true
        return true
    }
    /// The modifier keys held now, for what a held key changes at once, as on the Mac: Shift and Option show the
    /// selection's mode, Command and Shift flip Auto Select and the aspect-ratio lock, Option shows Clone Stamp's
    /// crosshair, and a marquee or crop being dragged follows them.
    private(set) var heldKeys: UIKeyModifierFlags = []
    /// Holds `flags` down, as the keyboard, a touch or the pointer reports them. Keys held while typing in a field or
    /// the text don't count, as on the Mac: ⌘A there shouldn't flicker the options bar.
    func holdKeys(_ flags: UIKeyModifierFlags) {
        let held = isTyping ? [] : flags.intersection([.command, .shift, .alternate, .control])
        guard held != heldKeys else { return }
        heldKeys = held
        optionsBar.heldKeys = held
        activeTab?.session.updateHeldSelectionKeys(shift: held.contains(.shift), option: held.contains(.alternate))
        activeTab?.canvas.keysChanged(held)
    }
    /// Lets go of every key held: they came up, or went with the keyboard or the app.
    func releaseKeys() {
        releaseSpace()
        modifierKeysDown = []
        holdKeys([])
    }
    /// Keypad Enter applies as Return does, as on the Mac; whether it did. It's known by its key, as UIKit may not give
    /// it Return's character, and a field or the text being typed takes it first.
    func keypadEnter() -> Bool {
        guard canPerformAction(#selector(returnKey(_:)), withSender: nil) else { return false }
        returnKey(nil)
        return true
    }
    /// Lets Space go: it came up, or went with the keyboard or the app.
    func releaseSpace() {
        for tab in tabs { tab.canvas.spaceHeld = false }
    }
    /// The keyboard going from the window to a field takes Space's coming up with it, so Space is let go; going to the
    /// canvas, as a touch takes it, Space stays held for the touch.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            Task { @MainActor [weak self] in
                guard let self, let tab = activeTab, !isFirstResponder, !tab.canvas.isFirstResponder else { return }
                releaseKeys()
            }
        }
        return resigned
    }

    /// The canvas's keys, by the names the Mac's Keyboard Shortcuts list gives them. Made once: whether each applies is
    /// asked when it's pressed.
    private static let canvasCommands: [UIKeyCommand] = {
        let tools: [(String, NavigationTool, String)] = [
            ("v", .move, "Move / Transform tool"), ("m", .marquee, "Marquee / cycle shape"), ("l", .lasso, "Lasso / cycle mode"),
            ("w", .wand, "Magic"), ("c", .crop, "Crop tool"), ("b", .brush, "Brush tool"), ("j", .spotHealing, "Spot Healing"),
            ("s", .cloneStamp, "Clone Stamp"), ("r", .blur, "Blur / Smudge / Liquify"), ("g", .gradient, "Gradient tool"),
            ("u", .shape, "Shape tool"), ("t", .type, "Type tool"), ("i", .eyedropper, "Eyedropper tool"), ("h", .hand, "Hand tool"),
            ("z", .zoom, "Zoom tool"), ("a", .idle, "Select tool"),
        ]
        let letters: [UIKeyCommand] = tools.map { key, tool, name in
            UIKeyCommand(title: name, action: #selector(toolKey(_:)), input: key, propertyList: tool.rawValue)
        }
        // Shift with a letter does what the letter does, as on the Mac, which reads it without Shift; Shift-U has its own.
        let shiftedTools: [UIKeyCommand] = tools.filter { $0.0 != "u" }.map { key, tool, _ in
            UIKeyCommand(title: "", action: #selector(toolKey(_:)), input: key, modifierFlags: .shift, propertyList: tool.rawValue)
        }
        let shiftedOthers: [UIKeyCommand] = [("e", #selector(eraserKey(_:))), ("x", #selector(swapColorsKey(_:))),
                                             ("d", #selector(defaultColorsKey(_:)))].map { key, action in
            UIKeyCommand(title: "", action: action, input: key, modifierFlags: .shift)
        }
        let digits: [UIKeyCommand] = (0...9).map { (digit: Int) -> UIKeyCommand in
            UIKeyCommand(title: "Opacity digit \(digit) (type two for exact %)", action: #selector(opacityKey(_:)), input: String(digit),
                         propertyList: NSNumber(value: digit))
        }
        // Tab switches the tool's mode, ahead of the system's own use of it, which would otherwise take it.
        let toolMode = UIKeyCommand(title: "Cycle tool mode", action: #selector(toolModeKey(_:)), input: "\t")
        toolMode.wantsPriorityOverSystemBehavior = true
        let others: [UIKeyCommand] = [
            toolMode,
            UIKeyCommand(title: "Eraser", action: #selector(eraserKey(_:)), input: "e"),
            UIKeyCommand(title: "Cycle shape kind", action: #selector(shapeKindKey(_:)), input: "u", modifierFlags: .shift),
            UIKeyCommand(title: "Swap foreground/background", action: #selector(swapColorsKey(_:)), input: "x"),
            UIKeyCommand(title: "Reset colors", action: #selector(defaultColorsKey(_:)), input: "d"),
            UIKeyCommand(title: "Decrease brush size", action: #selector(brushSizeKey(_:)), input: "[", propertyList: false),
            UIKeyCommand(title: "Increase brush size", action: #selector(brushSizeKey(_:)), input: "]", propertyList: true),
            UIKeyCommand(title: "Decrease brush hardness", action: #selector(brushHardnessKey(_:)), input: "[", modifierFlags: .shift,
                         propertyList: false),
            UIKeyCommand(title: "Increase brush hardness", action: #selector(brushHardnessKey(_:)), input: "]", modifierFlags: .shift,
                         propertyList: true),
            UIKeyCommand(title: "Previous blend mode", action: #selector(blendModeKey(_:)), input: "-", modifierFlags: .shift,
                         propertyList: false),
            UIKeyCommand(title: "Next blend mode", action: #selector(blendModeKey(_:)), input: "=", modifierFlags: .shift,
                         propertyList: true),
            // ⌘+ is ⌘ and Shift with =: it zooms in as ⌘= does, as on the Mac.
            UIKeyCommand(title: "", action: #selector(zoomIn(_:)), input: "=", modifierFlags: [.command, .shift]),
            // ⌥⇧⌘W, Photoshop's newer Export As key, opens it as the menu's ⌥⇧⌘S does, as on the Mac.
            UIKeyCommand(title: "", action: #selector(exportAs(_:)), input: "w", modifierFlags: [.command, .alternate, .shift]),
            UIKeyCommand(title: "Cancel current canvas operation", action: #selector(escapeKey(_:)), input: UIKeyCommand.inputEscape),
            UIKeyCommand(title: "Apply current canvas operation", action: #selector(returnKey(_:)), input: "\r"),
            UIKeyCommand(title: "Delete selection / layer / effect / lasso point", action: #selector(deleteKey(_:)),
                         input: UIKeyCommand.inputDelete),
            UIKeyCommand(title: "Toggle Levels preview", action: #selector(levelsPreviewKey(_:)), input: "p", modifierFlags: .alternate),
        ]
        let arrows: [UIKeyCommand] = [("Left", UIKeyCommand.inputLeftArrow), ("Right", UIKeyCommand.inputRightArrow),
                                      ("Up", UIKeyCommand.inputUpArrow), ("Down", UIKeyCommand.inputDownArrow)].flatMap { name, arrow in
            // Option moves a copy of the layer, as on the Mac, whose list of keys doesn't name it.
            [([], "Nudge \(name) 1 px"), (.shift, "Nudge \(name) 10 px"), (.command, "Move selected pixels \(name) 1 px"),
             ([.command, .shift], "Move selected pixels \(name) 10 px"), (.alternate, ""),
             ([.alternate, .shift], "")].map { (flags: UIKeyModifierFlags, title: String) in
                UIKeyCommand(title: title, action: #selector(arrowKey(_:)), input: arrow, modifierFlags: flags)
            }
        }
        return letters + shiftedTools + shiftedOthers + digits + others + arrows
    }()
    @objc private func toolKey(_ command: UIKeyCommand) {
        guard let raw = command.propertyList as? String, let tool = NavigationTool(rawValue: raw),
              let session = activeTab?.session, session.document != nil else { return }
        session.selectTool(tool)
        if tool == .brush { session.brushMode = .paint }
    }
    @objc private func eraserKey(_ command: UIKeyCommand) {
        guard let session = activeTab?.session, session.document != nil else { return }
        session.selectTool(.brush)
        session.brushMode = .erase
    }
    /// Shift-U steps the Shape tool through Rectangle, Ellipse and Line, or chooses it, as on the Mac.
    @objc private func shapeKindKey(_ command: UIKeyCommand) {
        guard let session = activeTab?.session, session.document != nil else { return }
        if session.tool == .shape { session.toggleShapeKind() } else { session.selectTool(.shape) }
    }
    @objc private func swapColorsKey(_ command: UIKeyCommand) { activeTab?.session.swapPaletteColors() }
    @objc private func defaultColorsKey(_ command: UIKeyCommand) { activeTab?.session.resetPaletteColors() }
    @objc private func toolModeKey(_ command: UIKeyCommand) { activeTab?.session.cycleToolMode() }
    /// Option-P turns Levels' preview off and on, as on the Mac.
    @objc private func levelsPreviewKey(_ command: UIKeyCommand) {
        guard let session = activeTab?.session, let levels = session.levels else { return }
        session.updateLevels(levels.settings, preview: !levels.preview)
    }
    /// 1 to 9 set a tenth to nine tenths, 0 all of it; two typed quickly set the exact percentage, as on the Mac.
    @objc private func opacityKey(_ command: UIKeyCommand) {
        guard let digit = command.propertyList as? Int else { return }
        activeTab?.session.typeOpacityDigit(digit)
    }
    @objc private func brushHardnessKey(_ command: UIKeyCommand) {
        activeTab?.session.changeBrushHardness(increase: command.propertyList as? Bool == true)
    }
    @objc private func blendModeKey(_ command: UIKeyCommand) {
        activeTab?.session.cycleBlendMode(forward: command.propertyList as? Bool == true)
    }
    /// Whether the canvas has an edit under way that Escape or Return (`action`) answers. A stroke takes Escape only,
    /// unless the project is busy; text and a box for it take it too, as on the Mac.
    private func canvasTakes(_ action: Selector) -> Bool {
        guard let tab = activeTab else { return false }
        let session = tab.session
        if action == #selector(escapeKey(_:)) {
            if session.brushStroke != nil || session.warpStroke != nil { return !session.isProjectBusy }
            // In fullscreen, Escape with nothing else to cancel leaves it, as on the Mac.
            if session.canvasOnly, session.escapeHasNothingToCancel, tab.canvas.input.textBox == nil { return true }
            return tab.canvas.input.textBox != nil || session.textDraft != nil || session.lassoDraft != nil
                || session.shapeDraft != nil || session.gradientEdit != nil || (session.tool == .crop && session.cropRect != nil)
                || session.transformEdit != nil
        }
        return session.brushStroke == nil && session.warpStroke == nil
            && (session.lassoDraft != nil || session.gradientEdit != nil || (session.tool == .crop && session.cropRect != nil)
                || session.transformEdit != nil)
    }

    // Escape, Return, Delete and the arrows on the canvas, in the Mac's order: an outline being drawn first, then a shape
    // or a gradient, a crop, and a transform. The arrows move a step, or ten with Shift: with ⌘ the selected pixels, with a selection tool the
    // outline, and with the Move tool the layer.
    @objc private func escapeKey(_ command: UIKeyCommand) {
        // The Shape bar's color being picked first: put back, as the Mac picker's Cancel puts it back.
        if let picker = shapePicker, picker.isPicking {
            picker.session.closeColorPicker(commit: false)
            setNeedsUpdateProperties()
            return
        }
        if let editor = presentedViewController as? AdjustmentEditorController {
            // A color being picked first: put back, as the Mac picker's Cancel puts it back.
            if editor.isPicking {
                editor.session.closeColorPicker(commit: false)
                return
            }
            editor.cancel()
            return
        }
        guard let tab = activeTab else { return }
        let session = tab.session, input = tab.canvas.input
        if input.textBox != nil { input.endDrag(); return }
        if session.canvasOnly, session.escapeHasNothingToCancel {
            session.canvasOnly = false
            return
        }
        if session.textDraft != nil { session.cancelText(); return }
        if session.brushStroke != nil || session.warpStroke != nil {
            if !session.isProjectBusy { session.cancelBrush() }
            return
        }
        // The finger still down draws no new frame or line, as on the Mac.
        input.endDrag()
        if session.lassoDraft != nil { session.cancelLasso() }
        else if session.shapeDraft != nil { session.cancelShape() }
        else if session.gradientEdit != nil { session.cancelGradient() }
        else if session.tool == .crop, session.cropRect != nil { session.cancelCrop() }
        else { session.cancelTransform() }
    }
    @objc private func returnKey(_ sender: Any?) {
        // The Shape bar's color being picked first: kept, as the Mac picker's OK keeps it.
        if let picker = shapePicker, picker.isPicking {
            picker.session.closeColorPicker(commit: true)
            setNeedsUpdateProperties()
            return
        }
        if let editor = presentedViewController as? AdjustmentEditorController {
            // A color being picked first: kept, as the Mac picker's OK keeps it.
            if editor.isPicking {
                editor.session.closeColorPicker(commit: true)
                return
            }
            editor.commit()
            return
        }
        guard let tab = activeTab else { return }
        let session = tab.session
        tab.canvas.input.endDrag()
        if session.lassoDraft != nil { session.finishLasso() }
        else if session.gradientEdit != nil { Task { await session.commitGradient() } }
        else if session.tool == .crop, session.cropRect != nil { Task { await session.commitCrop() } }
        else { session.commitTransform() }
    }
    /// A polygonal outline's last corner, or else the selection's pixels, or with no selection the layer or mask.
    @objc private func deleteKey(_ command: UIKeyCommand) {
        guard let session = activeTab?.session else { return }
        if session.lassoDraft != nil { session.removeLastLassoPoint() } else { session.deleteKeyPressed() }
    }
    @objc private func arrowKey(_ command: UIKeyCommand) {
        guard let session = activeTab?.session, let arrow = command.input else { return }
        let step: CGFloat = command.modifierFlags.contains(.shift) ? 10 : 1
        let dx = arrow == UIKeyCommand.inputLeftArrow ? -step : arrow == UIKeyCommand.inputRightArrow ? step : 0
        let dy = arrow == UIKeyCommand.inputUpArrow ? -step : arrow == UIKeyCommand.inputDownArrow ? step : 0
        if command.modifierFlags.contains(.command) { Task { await session.nudgePixels(dx: dx, dy: dy) } }
        else if command.modifierFlags.contains(.alternate) { session.duplicateAndNudgeLayer(dx: dx, dy: dy) }
        else if session.tool.isSelectionTool { session.nudgeSelection(dx: dx, dy: dy) }
        else { session.nudgeLayer(dx: dx, dy: dy) }
    }
    @objc private func brushSizeKey(_ command: UIKeyCommand) {
        guard let session = activeTab?.session, session.tool.isBrushTool else { return }
        session.changeBrushSize(increase: command.propertyList as? Bool == true)
    }

    // MARK: Restoration and the app's life

    /// The window's projects and the one in front, to open again when iPadOS brings the window back.
    var restorationActivity: NSUserActivity {
        let activity = NSUserActivity(activityType: Self.restorationActivityType)
        let open = tabs.compactMap { tab in tab.url.flatMap { PadRecentProjects.reference(to: $0) }.map { (tab, $0) } }
        activity.addUserInfoEntries(from: [
            "tabs": open.map(\.1),
            "active": open.firstIndex { $0.0.id == activeID } ?? 0,
        ])
        return activity
    }

    func restore(from activity: NSUserActivity) {
        guard activity.activityType == Self.restorationActivityType,
              let references = activity.userInfo?["tabs"] as? [Data], !references.isEmpty else { return }
        // A project moved or deleted since is left out.
        let urls = references.map { PadRecentProjects.resolve($0) }
        urls.forEach { $0.map { open(project: $0) } }
        if let active = activity.userInfo?["active"] as? Int, urls.indices.contains(active), let url = urls[active],
           let tab = tabs.first(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) {
            select(tab.id)
        }
    }

    /// The save Save or `saveAll` set going last. Tests wait for it.
    private(set) var saving: Task<Void, Never>?

    /// Before iPadOS may quit the app in the background, every changed project is saved, each on its own, with time
    /// asked for to finish. What's in progress stays as it is, for coming back to. An edit already OK'd and still being
    /// worked out goes in first if it's done in a moment, but a dialog left open, which holds its project too, doesn't
    /// hold the save up. Text being typed stays open, as in Apple's own apps, and is saved as Done would put it.
    func saveAll() {
        let tabs = tabs
        saving = Self.withBackgroundTime("Save projects") {
            await withTaskGroup { group in
                for tab in tabs {
                    guard let document = tab.document else { continue }
                    group.addTask { @MainActor in
                        for _ in 0..<20 where tab.session.isProjectBusy { try? await Task.sleep(for: .milliseconds(100)) }
                        // Including an edit just made, which hasn't marked the document changed yet.
                        if tab.session.isModified || tab.session.textDraft != nil { document.updateChangeCount(.done) }
                        _ = await document.autosave()
                    }
                }
            }
        }
    }

    /// The window is gone: a dialog over it ends as its Cancel would, and every tab saves and closes, with time asked
    /// for to finish.
    func closeAll() {
        cancelDialog()
        // So does an export whose dialog or share sheet waits to come up.
        if exportShows != nil, let export = exporting {
            exportShows = nil
            export.tab.session.isProjectBusy = false
            endExport(export.progress)
        }
        let tabs = tabs
        _ = Self.withBackgroundTime("Close projects") {
            await withTaskGroup { group in
                for tab in tabs { group.addTask { await tab.close() } }
            }
        }
    }

    /// The project whose dialog is over the window, or was last.
    private weak var dialogSession: EditorSession?

    /// Ends a dialog over the window as its Cancel would, freeing the project it holds.
    private func cancelDialog() {
        switch presentedViewController {
        case let dialog as SizeDialogController: dialog.cancel()
        case let dialog as ExportAsController: dialog.cancel()
        default: break
        }
    }

    /// Runs `work`, with time asked of iPadOS to finish it should the app leave the screen meanwhile.
    private static func withBackgroundTime(_ name: String, _ work: @escaping () async -> Void) -> Task<Void, Never> {
        final class Identifier { var value = UIBackgroundTaskIdentifier.invalid }
        let identifier = Identifier()
        let end = {
            guard identifier.value != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier.value)
            identifier.value = .invalid
        }
        identifier.value = UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: end)
        return Task {
            await work()
            end()
        }
    }

    // MARK: Helpers

    /// A toolbar item acting on the tab in front's editor.
    private func barItem(title: String? = nil, symbol: String? = nil, label: String,
                         action: @escaping (EditorSession) -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(title: title, image: symbol.flatMap { UIImage(systemName: $0) }, primaryAction: UIAction { [weak self] _ in
            guard let session = self?.activeTab?.session else { return }
            action(session)
        })
        item.accessibilityLabel = label
        return item
    }

    private func presentSheet(_ controller: UIViewController) {
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    private func showError(_ title: String, _ error: any Error) { showMessage(title, error.localizedDescription) }

    /// Says `message` over whatever the window shows, or from the window itself over what's going, which it couldn't
    /// come up over.
    private func showMessage(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        let shown = presentedViewController.flatMap { $0.isBeingDismissed ? nil : $0 }
        (shown ?? self).present(alert, animated: true)
    }

    /// A one-point line between regions, as the Mac's dividers are.
    static func separator(vertical: Bool) -> UIView {
        let line = UIView()
        line.backgroundColor = UIColor(white: 1, alpha: 0.08)
        line.translatesAutoresizingMaskIntoConstraints = false
        (vertical ? line.widthAnchor : line.heightAnchor).constraint(equalToConstant: 1).isActive = true
        return line
    }
}

/// The window's view, which says when UIKit dims its tint or brings it back: as it shows something over the window, and
/// as the last of that begins to go.
private final class WindowView: UIView {
    var tintAdjusted: () -> Void = {}

    override func tintColorDidChange() {
        super.tintColorDidChange()
        tintAdjusted()
    }
}
