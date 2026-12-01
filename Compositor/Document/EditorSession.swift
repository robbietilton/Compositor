import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

extension ImageLayer {
    /// Lensfun eligibility for a persistent correction stack on this layer.
    var correctionStackLensPolicy: (CameraRawLensCorrectionPolicy.Source, Bool) {
        guard let raw = rawDevelopment else { return (.renderedImage, false) }
        let source: CameraRawLensCorrectionPolicy.Source =
            raw.source.rawData.isEmpty ? .previouslyDevelopedRaw : .redevelopableRaw
        return (source, raw.settings.lensCorrection)
    }
}

struct ImageLayer: Identifiable, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.isVisible == rhs.isVisible && lhs.transform == rhs.transform
            && lhs.asset?.image === rhs.asset?.image && lhs.parentID == rhs.parentID && lhs.isGroup == rhs.isGroup && lhs.opacity == rhs.opacity && lhs.blendMode == rhs.blendMode && lhs.mask == rhs.mask && lhs.maskSourceID == rhs.maskSourceID && lhs.adjustment == rhs.adjustment && lhs.shape == rhs.shape && lhs.text == rhs.text && lhs.effects == rhs.effects
            && lhs.gifAnimation == rhs.gifAnimation && lhs.movie == rhs.movie
            && lhs.reshape == rhs.reshape
            && lhs.correctionStack == rhs.correctionStack
            && lhs.rawDevelopment == rhs.rawDevelopment
    }
    let id: UUID
    var asset: ImportedImage?
    var transform: LayerTransform
    var origin: CGPoint { transform.origin }
    var name: String
    var isVisible = true
    var parentID: UUID?
    var isGroup = false
    var opacity: Double = 1
    var blendMode: LayerBlendMode = .normal
    var maskSourceID: UUID?
    var mask: LayerMask?
    /// Linked movie layer: bookmark, duration, and playhead in seconds; `asset` holds the selected frame.
    var movie: MovieLink?
    var gifAnimation: GIFAnimation? = nil
    /// Editable ReShape: immutable source + mesh. `asset` holds the last rendered output.
    /// When `correctionStack` is present, this is a projection of the stack's reshape node for
    /// MeshWarp tooling and v22 dual-write compatibility.
    var reshape: LayerReshape? = nil
    /// Ordered non-destructive geometry corrections. Immutable source lives on the stack;
    /// `asset` is the rendered display. Prefer this over lone `reshape` when both exist.
    var correctionStack: LayerCorrectionStack? = nil
    /// Persistent RAW development state: immutable source + versioned settings.
    /// When present, the layer's source bytes and settings survive save/reopen and
    /// `beginRawDevelopmentEdit`/`updateRawDevelopmentSettings`/`applyRawDevelopmentEdit`
    /// operate on the original sensor data rather than a developed render.
    var rawDevelopment: RawDevelopmentPersistentState? = nil
    var adjustment: LayerAdjustment?
    /// Set on layers the Shape tool made; see `liveShape`.
    var shape: LayerShape?
    /// A stroke and drop shadow drawn around the layer, kept apart from its pixels.
    var effects: LayerEffects?
    var text: LayerText?
    nonisolated var size: CGSize { transform.size }

    init(asset: ImportedImage, origin: CGPoint) {
        self.id = UUID()
        self.asset = asset
        self.transform = LayerTransform(origin: origin, size: CGSize(width: asset.image.width, height: asset.image.height))
        self.name = asset.name
        self.rawDevelopment = nil
    }

    init(name: String, blankSize: CGSize) {
        self.id = UUID()
        self.asset = nil // Allocate pixels when painting begins, not when adding an empty layer.
        self.transform = LayerTransform(origin: .zero, size: blankSize)
        self.name = name
        self.rawDevelopment = nil
    }

    init(id: UUID, asset: ImportedImage?, name: String, isVisible: Bool, transform: LayerTransform, parentID: UUID? = nil, isGroup: Bool = false, opacity: Double = 1, blendMode: LayerBlendMode = .normal, mask: LayerMask? = nil, maskSourceID: UUID? = nil, adjustment: LayerAdjustment? = nil, shape: LayerShape? = nil, effects: LayerEffects? = nil, text: LayerText? = nil, gifAnimation: GIFAnimation? = nil, movie: MovieLink? = nil, reshape: LayerReshape? = nil, correctionStack: LayerCorrectionStack? = nil, rawDevelopment: RawDevelopmentPersistentState? = nil) {
        self.id = id
        self.asset = asset
        self.name = name
        self.isVisible = isVisible
        self.transform = transform
        self.parentID = parentID
        self.isGroup = isGroup
        self.opacity = opacity
        self.blendMode = blendMode
        self.mask = mask
        self.gifAnimation = gifAnimation
        self.movie = movie
        self.reshape = reshape
        self.correctionStack = correctionStack
        self.maskSourceID = maskSourceID
        self.adjustment = adjustment
        self.shape = shape
        self.effects = effects
        self.text = text
        self.rawDevelopment = rawDevelopment
    }
}

struct CanvasDocument: Equatable {
    let id: UUID
    let width: Int
    let height: Int
    var resolution: Double = 72
    var layers: [ImageLayer] = [] // Bottom to top.
    /// User-placed alignment lines. Saved with the project; undo covers them.
    var guides: [CanvasGuide] = []
    /// Part of the document so undo/redo covers selection changes. Not saved to disk.
    var selection: DocumentSelection?
    var size: CGSize { CGSize(width: width, height: height) }
    init(id: UUID = UUID(), width: Int, height: Int, layers: [ImageLayer] = [], resolution: Double = 72, guides: [CanvasGuide] = []) {
        self.id = id
        self.width = width
        self.height = height
        self.layers = layers
        self.resolution = resolution
        self.guides = guides
    }

    // Geometry limit; raster memory limits will be established with image import.
    static func validDimension(_ value: String) -> Int? {
        guard let n = Int(value.trimmingCharacters(in: .whitespaces)),
              (1...DocumentLimits.maxSide).contains(n) else { return nil }
        return n
    }
}

enum NavigationTool: String, CaseIterable {
    case move, marquee, lasso, wand, crop, brush, spotHealing, cloneStamp, blur, reshape, gradient, shape, type, eyedropper, hand, zoom
    /// No tool (A): nothing in the tool rail is selected and canvas clicks do nothing.
    case idle
    /// Tools that paint with the brush tip, sharing its size, hardness, opacity, and keys.
    var isBrushTool: Bool { self == .brush || self == .spotHealing || self == .cloneStamp || self == .blur }
    /// Tools that draw and edit selections, sharing modifiers, moving, and nudging.
    var isSelectionTool: Bool { self == .marquee || self == .lasso || self == .wand }
    var symbol: String {
        switch self {
        case .type: return "textformat"
        case .eyedropper: return "eyedropper"
        case .marquee: return "rectangle.dashed"
        case .lasso: return "lasso"
        case .wand: return "wand.and.stars"
        case .brush: return "paintbrush.pointed"
        case .spotHealing: return "bandage"
        case .cloneStamp: return "seal"
        case .blur: return "drop"
        case .reshape: return "square.grid.3x3"
        case .gradient: return "square.bottomhalf.filled"
        case .shape: return "square.on.circle"
        case .crop: return "crop"
        case .move: return "arrow.up.left.and.arrow.down.right"
        case .hand: return "hand.raised"
        case .zoom: return "magnifyingglass"
        case .idle: return "hand.raised"
        }
    }
    var label: String {
        switch self {
        case .type: return "Type (T)"
        case .eyedropper: return "Eyedropper (I)"
        case .marquee: return "Marquee (M)"
        case .lasso: return "Lasso (L)"
        case .wand: return "Magic (W) · Tab switches Wand and Object"
        case .brush: return "Brush (B) · Eraser (E)"
        case .spotHealing: return "Spot Healing Brush (J)"
        case .cloneStamp: return "Clone Stamp (S) · Option-click sets the source"
        case .blur: return "Smear (R)"
        case .reshape: return "ReShape"
        case .gradient: return "Gradient (G)"
        case .shape: return "Shape (U) · Shift-U switches Rectangle/Ellipse"
        case .crop: return "Crop (C)"
        case .move: return "Move / Transform (V)"
        case .hand: return "Hand (H)"
        case .zoom: return "Zoom (Z)"
        case .idle: return "No tool"
        }
    }
}

private struct GIFLayerTimelineState {
    // History owns deleted animations until Undo expires; previews must not retain their source bytes forever.
    weak var source: GIFSource?
    let geometry: GIFFrameGeometry?
    var selectedFrameIndex: Int
    var sourceFrameIndex: Int
    var displayedAsset: ImportedImage?
    var isPlaying = false
}

@Observable
final class EditorSession {
    var skipsInitialClipboardCanvasSize = false
    var document: CanvasDocument?
    /// The optional Lensfun database, shared by every Lens Profile panel so its install state survives the panel
    /// closing. Reading it is cheap when nothing is installed.
    let lensfunDatabase = LensfunDatabaseManager()
    /// Runtime animation data keyed by the imported layer, so switching layers restores that GIF's timeline.
    private var gifTimelinesByLayerID: [UUID: GIFLayerTimelineState] = [:]
    private func gifTimeline(for layer: ImageLayer) -> GIFLayerTimelineState? {
        guard let animation = layer.gifAnimation else { return nil }
        if let state = gifTimelinesByLayerID[layer.id],
           state.source === animation.source, state.geometry == animation.geometry,
           animation.sourceFrameIndex(for: state.selectedFrameIndex) == state.sourceFrameIndex { return state }
        return GIFLayerTimelineState(source: animation.source, geometry: animation.geometry, selectedFrameIndex: animation.selectedFrameIndex,
                                    sourceFrameIndex: animation.sourceFrameIndex(for: animation.selectedFrameIndex) ?? animation.selectedFrameIndex,
                                    displayedAsset: layer.asset)
    }
    var gifTimelineLayerID: UUID? {
        guard let layer = activeLayer, layer.gifAnimation?.source.frames.isEmpty == false else { return nil }
        return layer.id
    }
    var gifTimelineFrames: [GIFTimelineFrame] {
        guard let animation = activeLayer?.gifAnimation else { return [] }
        // The timeline applies timing overrides for playback and needs the source delays for Original.
        return animation.sourceFrames.map { frame in
            GIFTimelineFrame(index: frame.index, thumbnail: animation.framePixels[frame.index]?.thumbnail ?? frame.thumbnail,
                             duration: frame.duration)
        }
    }
    var gifTimelineTiming: GIFFrameTiming { activeLayer?.gifAnimation?.timing ?? GIFFrameTiming() }
    var gifTimelineSelectedFrameIndex: Int {
        activeLayer.flatMap { gifTimeline(for: $0)?.selectedFrameIndex } ?? 0
    }
    var gifTimelineCanEditFrames: Bool { canEditLayers && !gifTimelineIsLoadingFrame }
    /// Timing belongs to the layer and does not depend on the frame being decoded.
    var gifTimelineCanEditTiming: Bool { canEditLayers }
    var gifTimelineIsPlaying: Bool {
        activeLayer.flatMap { gifTimeline(for: $0)?.isPlaying } ?? false
    }
    var gifTimelineCanPlay: Bool { gifTimelineFrames.count > 1 }
    private var isLoadingGIFFrame = false {
        didSet {
            if !isLoadingGIFFrame {
                let waiters = projectWaiters
                projectWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
                resumeFileRequests()
            }
        }
    }
    /// Only timeline controls observe decoding, so they re-enable when it finishes without dimming shared controls.
    var gifTimelineIsLoadingFrame: Bool { isLoadingGIFFrame }
    @ObservationIgnored private var gifFrameSelectionRequestID: UUID?

    /// Frame navigation stays in runtime state; pixel edits are immutable assets stored on the animation.
    /// A shape color being chosen is drawn in place of the committed pixels and is not part of the saved document.
    func displayedAsset(for layer: ImageLayer, onCanvas: Bool = false) -> ImportedImage? {
        if onCanvas, let preview = moviePreview, preview.id == layer.id { return preview.frame }
        let saved = savedAsset(for: layer)
        if let preview = shapeColorPreview, preview.layerID == layer.id, let saved {
            return ImportedImage(image: preview.image, thumbnail: saved.thumbnail, name: saved.name)
        }
        return saved
    }

    /// The asset a save writes: the committed layer, or a GIF frame, never a shape-color preview.
    func savedAsset(for layer: ImageLayer) -> ImportedImage? {
        guard let timeline = gifTimeline(for: layer) else { return layer.asset }
        return layer.gifAnimation?.framePixels[timeline.selectedFrameIndex] ?? timeline.displayedAsset ?? layer.asset
    }

    func displayedLayer(for layer: ImageLayer, onCanvas: Bool = false) -> ImageLayer {
        guard let asset = displayedAsset(for: layer, onCanvas: onCanvas), asset.image !== layer.asset?.image else { return layer }
        var displayed = layer
        displayed.asset = asset
        return displayed
    }

    func selectedGIFFrameIndex(for layerID: UUID) -> Int? {
        document?.layers.first(where: { $0.id == layerID }).flatMap { gifTimeline(for: $0)?.selectedFrameIndex }
    }

    /// The duplicate shares the clicked frame's raw preview, but owns a new pixel and mask edit target.
    func selectDuplicatedGIFFrame(_ index: Int, for layer: ImageLayer) {
        guard var timeline = gifTimeline(for: layer),
              let sourceIndex = layer.gifAnimation?.sourceFrameIndex(for: index) else { return }
        timeline.selectedFrameIndex = index
        timeline.sourceFrameIndex = sourceIndex
        gifTimelinesByLayerID[layer.id] = timeline
    }

    func currentGIFAnimation(for layer: ImageLayer) -> GIFAnimation? {
        guard var animation = layer.gifAnimation else { return nil }
        animation.selectedFrameIndex = gifTimeline(for: layer)?.selectedFrameIndex ?? animation.selectedFrameIndex
        return animation
    }

    var canvasFocusRequest = 0
    var showsSampleRing = true
    var adjustmentOriginal: LayerAdjustment?
    var adjustmentEditingID: UUID? { didSet { resumeFileRequests() } }
    /// The layer whose effects panel is open.
    var effectsEditing: LayerEffectSelection?
    var effectsEditingOriginal: LayerEffects?
    var effectSelection: LayerEffectSelection?
    @ObservationIgnored var effectsPreviews = EffectsPreviewCache()
    var projectURL: URL?
    /// The image file the document began as, opened or dropped into an empty window: until the document is saved as a
    /// project, Export offers that file's name, folder and format, so editing a PNG and writing it back is quick.
    @ObservationIgnored var sourceImageURL: URL?
    /// Where the Layers panel is in its window (top-left origin): a layer dragged in the list stays in the list until
    /// the pointer leaves the panel.
    @ObservationIgnored var layersPanelFrame: CGRect = .zero
    /// Where the panel's blend and opacity controls are, likewise: a row dragged up over them stays the list's, and
    /// above them it leaves the list.
    @ObservationIgnored var layerControlsFrame: CGRect = .zero
    /// A layer drag is under way that may leave the list for the system's drag (above the panel's controls, or out of
    /// the panel): set as the row is picked up, so the controls are ready to take it back for the list if it returns
    /// over them (`LayerDropForwarder`), and cleared as it ends.
    var layerDragIsOutside = false
    /// The list, and the dragged row as it draws it, for `LayerDropForwarder`.
    @ObservationIgnored weak var layerList: NSTableView?
    @ObservationIgnored var layerDragImage: NSImage?
    /// Blocks overlapping edits immediately. Not observed by the UI: controls only dim via
    /// `showsBusy`, after an operation has run long enough to be worth showing, so quick
    /// edits (invert, fills, stroke commits) never flash the interface.
    @ObservationIgnored var isProjectBusy = false {
        didSet {
            if !isProjectBusy {
                let waiters = projectWaiters
                projectWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
            resumeFileRequests()
            updateBusyIndicator()
        }
    }
    /// True once `isProjectBusy` has lasted longer than `busyIndicatorDelay`. Reading it also watches for a quicker
    /// operation ending, which `isProjectBusy`, not observed, can't tell the UI: a menu drawn during a Magic Wand click
    /// that selected what was already selected kept Deselect dimmed, with nothing after it to redraw the menu.
    var showsBusy: Bool { _ = quickOperationsEnded; return busyShowing }
    private var busyShowing = false
    private var quickOperationsEnded = 0
    static let busyIndicatorDelay: Duration = .milliseconds(250)
    @ObservationIgnored private var busyIndicatorTask: Task<Void, Never>?
    private func updateBusyIndicator() {
        if isProjectBusy {
            guard busyIndicatorTask == nil, !busyShowing else { return }
            busyIndicatorTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.busyIndicatorDelay)
                guard let self, !Task.isCancelled, self.isProjectBusy else { return }
                self.busyShowing = true
                self.busyIndicatorTask = nil
            }
        } else {
            if busyIndicatorTask != nil { quickOperationsEnded += 1 }
            busyIndicatorTask?.cancel()
            busyIndicatorTask = nil
            if busyShowing { busyShowing = false }
        }
    }
    private var projectWaiters: [CheckedContinuation<Void, Never>] = []
    private var fileRequestWaiters: [CheckedContinuation<Void, Never>] = []
    var canStartProjectOperation: Bool {
        _ = showsBusy // Re-evaluate in the UI when a long operation starts or ends.
        return selectionAmountOperation == nil && colorRange == nil && textDraft == nil && !isProjectBusy && !isImporting && brushStroke == nil && warpStroke == nil && levels == nil && !showsNewDocument && !showsImporter && renamingLayerID == nil && importError == nil && adjustmentEditingID == nil && !showsConversionSheet
    }
    func waitForFileRequest() async {
        while !canStartProjectOperation {
            await withCheckedContinuation { fileRequestWaiters.append($0) }
        }
    }
    private func resumeFileRequests() {
        guard canStartProjectOperation else { return }
        let waiters = fileRequestWaiters
        fileRequestWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
    func waitForProjectAccess() async {
        while isProjectBusy || isLoadingGIFFrame {
            await withCheckedContinuation { projectWaiters.append($0) }
        }
    }
    var viewport = CanvasViewport()
    var tool: NavigationTool = .move
    var collapsedGroupIDs: Set<UUID> = []
    /// The Layers panel's search text and type filter (see LayerType). Panel state, not saved with the project.
    var layerSearchText = ""
    var layerTypeFilter: Set<LayerType> = []
    var cropRect: CGRect?
    var cropRatioChoice = "Free"
    var cropError: String?
    var transformEdit: TransformEdit?
    @ObservationIgnored var distortPreviewCache: [UUID: DistortPreviewCache] = [:]
    @ObservationIgnored var distortEffectsCache: [UUID: DistortEffectsCache] = [:]
    /// Document positions a move has just snapped to, drawn as guides while it lasts.
    @ObservationIgnored var snapGuides: (xs: [CGFloat], ys: [CGFloat]) = ([], [])
    /// Pixel gaps the Move tool shows while a layer is dragged, or with Command held over another layer.
    @ObservationIgnored var distanceLines: [DistanceLine] = []
    /// A Move tool resize or rotation in progress: the layer's size or angle, and where the pointer is, in document pixels.
    @ObservationIgnored var resizeSize: (text: String, corner: CGPoint)?
    /// Crop, resize and selection moves follow View › Snap (⇧⌘;) too: they had a Snap item of their own, which left
    /// the View menu with two called Snap.
    var snappingEnabled: Bool {
        get { snapEnabled }
        set { snapEnabled = newValue }
    }
    /// Where the last brush stroke ended, so a Shift-click paints a straight line on from it.
    @ObservationIgnored var lastBrushPoint: (point: CGPoint, layerID: UUID, mask: Bool)?
    /// Where the brush is while Smoothing trails it behind the pointer (see `smoothed`).
    @ObservationIgnored var brushAnchor: CGPoint?
    /// The pointer itself, so a smoothed stroke can catch up to it when the button is released.
    @ObservationIgnored var brushPointer: CGPoint?
    /// The pen's latest pressure in this stroke; 1 for a mouse. Events that carry none (the release) keep it.
    @ObservationIgnored var brushPressure: CGFloat = 1
    /// Every point the stroke in progress has been given, with its pressure, so it can be painted again from the start
    /// (see `restartBrush`).
    @ObservationIgnored var brushInput: [(point: CGPoint, pressure: CGFloat)] = []
    @ObservationIgnored var maskDistortPreviewCache: MaskDistortPreviewCache?
    /// The last rounded rectangle drawn for a transform in progress, by layer, with the size it was drawn at.
    @ObservationIgnored var shapeTransformPreviewCache: [UUID: (size: CGSize, image: CGImage)] = [:]
    var locksTransformRatio = true
    /// Off by default: a Move-tool press drags the active layer; hold Cmd (or turn this on) to pick the layer under the pointer.
    var transformAutoSelect = ToolDefaults.bool("autoSelect", false) { didSet { ToolDefaults.set(transformAutoSelect, "autoSelect") } }
    /// The Move tool's transform box and handles (⌘H). Hidden, a drag anywhere just moves the layer;
    /// a pending ⌘T transform still shows its box.
    var showsTransformControls = ToolDefaults.bool("transformControls", true) { didSet { ToolDefaults.set(showsTransformControls, "transformControls") } }
    /// The selection whose outline ⌘H hid (outside the Move tool). It still limits painting and adjustments; any other
    /// selection, or none, shows its outline again, so a new one is never invisible.
    var hiddenSelectionEdges: DocumentSelection?
    /// The copies an Option-drag made, and what was selected before it, so Escape can take them away again.
    @ObservationIgnored var transformDuplicate: (copies: [UUID], source: Set<UUID>, primary: UUID?)?
    var brushSettings = BrushSettings() { didSet { refreshGradient() } }
    var spotHealingMode: SpotHealingMode = .contentAware
    var blurMode: BlurToolMode = .liquify
    /// The Brush's two modes: Paint lays down the foreground color, Erase clears pixels away (B and E).
    var brushMode: BrushToolMode = .paint
    /// The tool rail's icon, which follows the mode a tool is in.
    func symbol(for tool: NavigationTool) -> String {
        tool == .brush && brushMode == .erase ? "eraser" : tool.symbol
    }
    /// The Magic tool's two modes: Wand selects by color, Object traces the object under the pointer (Tab).
    var wandMode: WandMode = .wand
    /// Clone Stamp: the source Option-click set (document pixels), its options, and — once a
    /// stroke has started — the offset from brush to source that aligned strokes keep.
    var cloneSource: CGPoint?
    var cloneSettings = CloneSettings()
    /// The brush tip (size, hardness, opacity) of the side not in use: Clone Stamp keeps its own,
    /// soft by default, while Brush and Spot Healing share theirs.
    /// The tips of the brush families not in use: Clone Stamp and Smear each keep their own size, hardness and
    /// opacity (both starting soft); the other brushes share one.
    @ObservationIgnored var parkedBrushTips: [Int: (diameter: CGFloat, hardness: CGFloat, opacity: CGFloat)] = [1: (40, 0, 1), 2: (40, 0, 1)]
    private static func tipFamily(_ tool: NavigationTool) -> Int { tool == .cloneStamp ? 1 : tool == .blur ? 2 : 0 }
    @ObservationIgnored var cloneOffset: CGSize?
    var maskPaintWhite = false { didSet { refreshGradient() } }
    var backgroundColor = PaletteColor.white { didSet { refreshGradient() } }
    var gradientSettings = GradientSettings() { didSet { refreshGradient() } }
    var gradientEdit: GradientEdit?
    var lassoDraft: LassoDraft?
    var lassoKind = LassoKind.freehand
    var marqueeKind = LassoKind.rectangle
    var textDraft: TextDraft? { didSet { if oldValue != nil && textDraft == nil { resumeFileRequests() } } }
    var textDefaults = LayerTextStyle()
    var shapeKind = ShapeKind.rectangle
    /// Corner radius in pixels for rectangles the Shape tool draws; 0 keeps the corners square.
    var shapeCornerRadius: Double = 0
    var shapeSmoothing = false
    /// A Line shape's thickness in document pixels.
    var shapeLineWidth: Double = 4
    /// A Line shape's dash pattern and the finish on its ends (and on each dash).
    var shapeLineStyle = ShapeLineStyle.solid
    var shapeLineCap = ShapeLineCap.square
    /// The next rectangle or ellipse's inside stroke. 0 draws none, which is how every shape started.
    var shapeStrokeWidth: Double = 0
    var shapeStrokeColor = PaletteColor.black
    /// A fill picked in the Shape bar, and the foreground color when it was: the next shape uses it until the
    /// foreground changes. Otherwise the next shape is the foreground color.
    var shapeFillChoice: (fill: PaletteColor, foreground: PaletteColor)?
    /// The layer whose stroke or radius a drag is changing, so the drag is one undo step.
    var shapeStyleEditLayerID: UUID?
    /// The preview drawn while a shape's fill or stroke color is being chosen. Not part of the document or its history.
    var shapeColorPreview: (layerID: UUID, image: CGImage)?
    /// The shape being dragged out with the Shape tool, before it becomes a layer.
    var shapeDraft: ShapeDraft?
    var selectionModeChoice = SelectionMode.replace
    /// Mode implied by the Shift/Option keys currently held, nil when neither is.
    var heldSelectionMode: SelectionMode?
    /// The selection as it was when a drag-move began; the drag is one undo step.
    @ObservationIgnored var selectionMoveOrigin: DocumentSelection?
    var pixelMove: PixelMove?
    @ObservationIgnored var pixelClipboard: PixelClipboard?
    @ObservationIgnored var copiedLayer: CopiedLayer?
    var levels: LevelsEdit? { didSet { resumeFileRequests() } }
    var hueSaturation: HueSaturationEdit?
    /// The open filter (Filter menu), and the settings the next one starts from.
var filterEdit: FilterEdit?
var filterSettings = FilterSettings()
/// The trace of the last Camera Raw commit. Tests and acceptance read it; the panel does not.
var lastCameraRawCommitTrace: CameraRawRenderTrace?
/// What Filter › Last Filter runs again.
var lastFilter: FilterKind?
/// The person's Camera Raw presets, saved next to Application Support.
let cameraRawPresets = CameraRawPresets()
    @ObservationIgnored var hueSaturationTask: Task<Void, Never>?
    /// The newest preview request while one is already rendering.
    @ObservationIgnored var hueSaturationPending: HueSaturationJob?
    /// The armed eyedropper and the targeted-adjustment tool, while the panel is open.
    var hueSampleMode: HueSampleMode?
    var hueTargeting = false
    @ObservationIgnored var hueTargetDrag: HueTargetDrag?
    var selectionAntialiased = true
    /// How far Feather softens the selection's edge each time it is applied, in document pixels.
    var selectionAmountOperation: SelectionAmountOperation? { didSet { resumeFileRequests() } }
    /// Select > Color Range's panel is open; the selection shown is its preview until OK.
    var colorRange: ColorRangeEdit? { didSet { resumeFileRequests() } }
    /// The dialog whose color the picker is open on (`ColorPickerTarget.dialog`).
    @ObservationIgnored var dialogColorChange: ((PaletteColor) -> Void)?
    /// A dialog with its own zoomable preview (Export JPEG) is open: the View menu's zoom commands zoom that instead.
    @ObservationIgnored var previewZoom: ((PreviewZoomCommand) -> Void)?
    /// The text's style before the font menu started previewing faces on it (see `previewFont`).
    @ObservationIgnored var fontPreviewOriginal: LayerTextStyle?
    var wandSettings = WandSettings()
    var objectSelectionSettings = ObjectSelectionSettings()
    var showsPixelGrid = ToolDefaults.bool("pixelGrid", true) { didSet { ToolDefaults.set(showsPixelGrid, "pixelGrid") } }
    /// View › CMYK › Proof Colors: the canvas as printing through `proofProfile` would show it, on white paper (`CMYK`).
    var proofsColors = false { didSet { if proofsColors, proofProfile == nil { proofProfile = CMYK.chosen }; brushRevision += 1 } }
    /// View › RGB Proof: simulate export to this profile through the display color space.
    var rgbProofTarget: RGBProofTarget? { didSet { if rgbProofTarget != nil { proofsColors = false; showsGamutWarning = false }; brushRevision += 1 } }
    /// View › CMYK › Gamut Warning: colors the profile can't print as they are show gray, over the proof or the document's
    /// own colors.
    var showsGamutWarning = false { didSet { if showsGamutWarning, proofProfile == nil { proofProfile = CMYK.chosen }; brushRevision += 1 } }
    /// The CMYK profile proofing and CMYK export use, as View › CMYK › Profile last set it.
    var proofProfile: CMYKProfile? { didSet { CMYK.chosen = proofProfile; brushRevision += 1 } }
    /// Layout grid (View > Show > Grid). Off until turned on; independent of the 800% pixel grid.
    var showsGrid = ToolDefaults.bool("grid", false) { didSet { ToolDefaults.set(showsGrid, "grid") } }
    /// The layout grid's spacing and subdivisions (View > Grid Settings…). The person's, not the project's.
    var layoutGrid = LayoutGrid(spacing: ToolDefaults.int("gridSpacing", 64), subdivisions: ToolDefaults.int("gridSubdivisions", 8)) {
        didSet {
            ToolDefaults.set(layoutGrid.spacing, "gridSpacing")
            ToolDefaults.set(layoutGrid.subdivisions, "gridSubdivisions")
        }
    }
    /// The layout grid's color, line style and opacity (View > Grid Settings…), also the person's.
    var gridAppearance = GridAppearance(
        preset: GridAppearance.Preset(rawValue: ToolDefaults.string("gridColor", "")) ?? .lightGray,
        customColor: PaletteColor(hex: ToolDefaults.string("gridCustomColor", "")) ?? GridAppearance().customColor,
        style: GridAppearance.Style(rawValue: ToolDefaults.string("gridStyle", "")) ?? .lines,
        opacity: ToolDefaults.int("gridOpacity", GridAppearance().opacity)) {
        didSet {
            ToolDefaults.set(gridAppearance.preset.rawValue, "gridColor")
            ToolDefaults.set(gridAppearance.customColor.hex, "gridCustomColor")
            ToolDefaults.set(gridAppearance.style.rawValue, "gridStyle")
            ToolDefaults.set(gridAppearance.opacity, "gridOpacity")
        }
    }
    /// The floating Grid panel previews without writing to the saved tool preferences.
    var gridPreview: (grid: LayoutGrid, appearance: GridAppearance)?
    var visibleGrid: (grid: LayoutGrid, appearance: GridAppearance)? {
        gridPreview ?? (showsGrid ? (layoutGrid, gridAppearance) : nil)
    }
    /// User guides, as View › Show › Guides (⌘;) and ⌘H leave them. Hidden guides do not snap. Turning them on, or making
    /// a guide, also brings them back from ⌘H.
    var showsGuides: Bool {
        get { guidesOn && !extrasHideGuides }
        set { guidesOn = newValue; extrasHideGuides = false }
    }
    private var guidesOn = ToolDefaults.bool("guides", true) { didSet { ToolDefaults.set(guidesOn, "guides") } }
    /// ⌘H's hold on the guides, for the session only, so ⌘; keeps its own setting underneath.
    var extrasHideGuides = false
    /// F: the canvas alone on black, filling the screen, with every panel and bar put away. F again brings them back.
    var canvasOnly = false
    /// Nothing in progress for Escape to cancel (a transform, crop, lasso, shape, gradient, stroke or text), so in
    /// fullscreen it leaves fullscreen instead.
    var escapeHasNothingToCancel: Bool {
        textDraft == nil && levels == nil && brushStroke == nil && warpStroke == nil && lassoDraft == nil
            && shapeDraft == nil && gradientEdit == nil && cropRect == nil && guideDrag == nil && transformEdit == nil
            && pixelMove == nil
    }
    /// Canvas Only can be switched: there's a canvas, and no text layer being typed or dialog open (Hue/Saturation,
    /// Curves, the color picker…) for an F to belong to.
    var canToggleCanvasOnly: Bool {
        document != nil && textDraft == nil && filterEdit == nil && hueSaturation == nil && levels == nil
            && colorPicker == nil && adjustmentEditingID == nil && effectsEditing == nil && colorRange == nil
            && selectionAmountOperation == nil
    }
    var showsRulers = ToolDefaults.bool("rulers", false) { didSet { ToolDefaults.set(showsRulers, "rulers") } }
    /// View › Show › Distances: the Move tool's pixel gaps, while dragging and with Command held.
    var showsDistances = ToolDefaults.bool("distances", false) {
        didSet {
            ToolDefaults.set(showsDistances, "distances")
            if !showsDistances { distanceLines = [] }
        }
    }
    /// Master snap switch (View > Snap). On so today's layer/canvas snap keeps working.
    var snapEnabled = ToolDefaults.bool("snap", true) {
        didSet {
            ToolDefaults.set(snapEnabled, "snap")
            if !snapEnabled { snapGuides = ([], []) }
            refreshCanvasPreview?()
        }
    }
    var snapToGuides = ToolDefaults.bool("snapGuides", true) { didSet { ToolDefaults.set(snapToGuides, "snapGuides") } }
    var snapToGrid = ToolDefaults.bool("snapGrid", false) { didSet { ToolDefaults.set(snapToGrid, "snapGrid") } }
    var snapToLayers = ToolDefaults.bool("snapLayers", true) { didSet { ToolDefaults.set(snapToLayers, "snapLayers") } }
    var snapToDocumentBounds = ToolDefaults.bool("snapBounds", true) { didSet { ToolDefaults.set(snapToDocumentBounds, "snapBounds") } }
    var locksGuides = ToolDefaults.bool("lockGuides", false) { didSet { ToolDefaults.set(locksGuides, "lockGuides") } }
    var guideDrag: GuideDrag?
    /// Pixels the Expand, Contract and Feather buttons and commands change the selection by.
    var selectionModifyAmount = 5
    @ObservationIgnored var pendingOpacityDigit: (digit: Int, time: TimeInterval)?
    var colorPicker: ColorPickerState?
    var brushError: String?
    var brushRevision = 0
    /// Not observed by the UI, so controls don't dim for the length of every stroke;
    /// a stroke keeps the settings it started with, so edits made mid-stroke are harmless.
    @ObservationIgnored var brushStroke: BrushStroke? { didSet { resumeFileRequests() } }
    /// A Smudge or Liquify stroke in progress.
    @ObservationIgnored var warpStroke: WarpStroke? { didSet { resumeFileRequests() } }
    /// ReShape mesh edit in progress.
    var meshWarpEdit: MeshWarpEdit?
    /// Session-only resident Metal textures for correction-stack mesh stages. Never persisted.
    @ObservationIgnored let correctionGPUContext = LayerCorrectionGPUContext()

    var canTransform: Bool {
        guard canEditLayers else { return false }
        // Several selected layers, or a folder's contents, transform together.
        if transformsAsGroup { return !groupTransformMembers.isEmpty }
        return activeLayer?.asset != nil && activeLayer?.isGroup == false && activeLayerID.map { document?.effectiveVisibleIDs.contains($0) == true } == true
    }
    /// Several layers selected, or a folder: the transform moves them (a folder, everything in it) together in one box.
    var transformsAsGroup: Bool { selectedLayerIDs.count > 1 || (selectedLayerIDs.count == 1 && activeLayer?.isGroup == true) }
    /// What a group transform moves: the visible pixel layers selected and inside selected folders.
    var groupTransformMembers: [ImageLayer] {
        guard transformsAsGroup, let document else { return [] }
        let parents = Dictionary(uniqueKeysWithValues: document.layers.map { ($0.id, $0.parentID) })
        let visible = document.effectiveVisibleIDs
        return document.layers.filter { layer in
            guard layer.asset != nil, !layer.isGroup, visible.contains(layer.id) else { return false }
            var current: UUID? = layer.id
            for _ in 0..<64 {
                guard let id = current else { return false }
                if selectedLayerIDs.contains(id) { return true }
                current = parents[id] ?? nil
            }
            return false
        }
    }
    /// The upright box around `groupTransformMembers`.
    var groupTransformBox: LayerTransform? {
        let points = groupTransformMembers.flatMap { DistortWarp.corners(of: $0.transform) }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return nil }
        return LayerTransform(origin: CGPoint(x: minX, y: minY), size: CGSize(width: max(1, maxX - minX), height: max(1, maxY - minY)))
    }
    func selectLayer(_ id: UUID?) {
        effectSelection = nil
        if id != activeLayerID, !finishText() { return }
        guard brushStroke == nil, warpStroke == nil, levels == nil else { return }
        if id != activeLayerID { commitTransform(); resolveGradient() }
        activeLayerID = id
        revealActiveLayer()
        if tool == .shape { adoptShapeKindFromSelection() }
    }
    func selectTool(_ value: NavigationTool) {
        if tool != value, !finishText() { return }
        guard !isProjectBusy, brushStroke == nil, warpStroke == nil, levels == nil else { return }
        if tool != value {
            commitTransform(); cancelCrop(); resolveGradient(); cancelLasso(); cancelShape()
            if value != .reshape { cancelMeshWarp() }
        }
        let from = Self.tipFamily(tool), to = Self.tipFamily(value)
        if from != to, let parked = parkedBrushTips[to] {
            parkedBrushTips[from] = (brushSettings.diameter, brushSettings.hardness, brushSettings.opacity)
            var settings = brushSettings
            settings.diameter = parked.diameter
            settings.hardness = parked.hardness
            settings.opacity = parked.opacity
            brushSettings = settings
        }
        tool = value
        if value == .shape { adoptShapeKindFromSelection() }
        if value.isBrushTool { _ = MetalBrushCoverage.shared }
        if value == .reshape, meshWarpEdit == nil { beginMeshWarp() }
        if value == .crop, cropRect == nil, let document {
            cropRatioChoice = "Free"
            let canvas = CGRect(origin: .zero, size: document.size)
            // With a selection, the crop starts at its bounds, as Photoshop's does: C, then Return, crops to it.
            if let selection, !selection.isEmpty {
                let bounds = selection.path.boundingBoxOfPath.integral.intersection(canvas)
                cropRect = CropGeometry.valid(bounds) ? bounds : canvas
            } else {
                cropRect = canvas
            }
        }
    }
    /// Tab steps the current tool through its own modes — the setting sitting at the left of its tool bar. Tools
    /// without modes (Move, Crop, Type, Eyedropper, Hand, Zoom) ignore it.
    func cycleToolMode() {
        guard !isProjectBusy, brushStroke == nil, warpStroke == nil else { return }
        func next<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases.Index == Int {
            let all = Array(T.allCases)
            let index = all.firstIndex(of: value) ?? 0
            return all[(index + 1) % all.count]
        }
        switch tool {
        case .marquee: toggleMarqueeKind()
        case .wand: wandMode = next(wandMode)
        case .lasso: toggleLassoKind()
        case .shape: toggleShapeKind()
        case .brush: brushMode = next(brushMode)
        case .blur: blurMode = next(blurMode)
        case .spotHealing: spotHealingMode = next(spotHealingMode)
        case .cloneStamp: cloneSettings.sampleAllLayers.toggle()
        case .gradient: gradientSettings.shape = next(gradientSettings.shape)
        default: break
        }
    }

    func beginTransform(persistent: Bool = true) {
        cancelCrop()
        guard transformEdit == nil, canTransform, let layer = activeLayer else { return }
        tool = .move
        if transformsAsGroup {
            let members = groupTransformMembers
            guard let box = groupTransformBox else { return }
            transformEdit = TransformEdit(layerID: layer.id, draft: box, persistent: persistent,
                group: TransformGroup(box: box, originals: Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.transform) })))
            return
        }
        // An unlinked mask, when selected, transforms on its own; linked, layer and mask move together.
        let maskAlone = isMaskSelected && selectedMask(for: layer)?.isLinked == false
        transformEdit = TransformEdit(layerID: layer.id, draft: maskAlone ? layer.maskTransform : layer.transform,
                                      persistent: persistent, mask: maskAlone)
    }
    func previewTransform(_ value: LayerTransform) {
        guard value.isValid, transformEdit != nil else { return }
        transformEdit?.draft = value
    }
    /// Option-drag duplicates selected roots with their descendants and drags the copies.
    func beginDuplicateTransform() {
        guard transformDuplicate == nil, let primary = activeLayerID else { return }
        commitTransform()
        guard canTransform else { return }
        let selection = selectedLayerIDs
        // Bottom to top, so the copies keep the order they had.
        let carried = selection.reduce(into: Set<UUID>()) { $0.formUnion(descendantIDs(of: $1)) }
        let targets = (document?.layers ?? []).filter { selection.contains($0.id) && !carried.contains($0.id) }.map(\.id)
        guard !targets.isEmpty else { return }
        beginEdit(targets.count > 1 ? "Duplicate Layers" : "Duplicate Layer")
        // Stacked as Duplicate Layer stacks them: several together above the topmost original.
        duplicateLayers(targets)
        let copies = selectedLayerIDs.subtracting(selection)
        guard !copies.isEmpty else { endEdit(); selectLayers(selection, primary: primary); return }
        transformDuplicate = (Array(copies), selection, primary)
        selectLayers(copies, primary: activeLayerID)
        beginTransform(persistent: false)
    }
    func commitTransform() {
        snapGuides = ([], [])
        blendPreview = nil
        finishOpacityEdit()
        guard let edit = transformEdit else { return }
        defer {
            if transformDuplicate != nil { transformDuplicate = nil; endEdit() }
        }
        transformEdit = nil
        if let floating = edit.floating {
            // Unchanged: restore exactly, so soft selection edges never pick up a seam.
            if edit.draft == floating.original && edit.corners == nil { cancelFloatingTransform(floating) }
            else { mergeFloatingTransform(edit, floating) }
            return
        }
        if edit.mask { commitMaskTransform(edit); return }
        if let corners = edit.corners { commitDistort(edit, corners: corners); return }
        if let group = edit.group {
            guard edit.draft.isValid else { return }
            beginEdit("Transform Layers")
            for (id, original) in group.originals {
                guard let index = document?.layers.firstIndex(where: { $0.id == id }) else { continue }
                let moved = original.following(from: group.box, to: edit.draft)
                guard moved.isValid else { continue }
                if let mask = document?.layers[index].mask {
                    document?.layers[index].mask?.placement = mask.placement(movingLayer: original, to: moved)
                }
                document?.layers[index].transform = moved
                redrawShape(at: index)
            }
            endEdit()
            return
        }
        guard edit.draft.isValid, let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }) else { return }
        beginEdit("Transform Layer")
        if let mask = document?.layers[index].mask, let old = document?.layers[index].transform {
            document?.layers[index].mask?.placement = mask.placement(movingLayer: old, to: edit.draft)
        }
        document?.layers[index].transform = edit.draft
        redrawShape(at: index)
        endEdit()
    }
    func cancelTransform() {
        snapGuides = ([], [])
        guard let edit = transformEdit else { return }
        transformEdit = nil
        if let duplicate = transformDuplicate {
            let removed = duplicate.copies.reduce(into: Set(duplicate.copies)) { $0.formUnion(descendantIDs(of: $1)) }
            document?.layers.removeAll { removed.contains($0.id) }
            collapsedGroupIDs.subtract(removed)
            selectLayers(duplicate.source, primary: duplicate.primary)
            transformDuplicate = nil
            endEdit()
        }
        if let floating = edit.floating { cancelFloatingTransform(floating) }
    }
    /// Pixels the transform places — what 100% scale draws 1:1. Nil for a layer without pixels.
    var transformPixelSize: CGSize? {
        if let group = transformEdit?.group { return group.box.size }
        if transformEdit == nil, transformsAsGroup { return groupTransformBox?.size }
        if transformTargetsMask { return nil }
        if let floating = transformEdit?.floating { return floating.pixelSize }
        guard let image = activeLayer?.asset?.image else { return nil }
        return CGSize(width: image.width, height: image.height)
    }
    func displayedTransform(for layer: ImageLayer) -> LayerTransform {
        if let pending = pendingTransform(for: layer) { return pending }
        // Content-Aware Fill past the layer's edge previews on the grown layer.
        if let edit = filterEdit, let grown = edit.preparedTransform, edit.previewImage(for: layer.id) != nil { return grown }
        return layer.transform
    }
    /// Whether transforming places only the active layer's mask (an unlinked mask selected in the Layers panel).
    var transformTargetsMask: Bool { transformEdit.map(\.mask) ?? (isMaskSelected && activeLayer.flatMap { selectedMask(for: $0)?.isLinked } == false) }
    /// Where `layer`'s transform handles sit: the pending edit's draft — the layer's or its mask's — else the layer.
    func editedTransform(for layer: ImageLayer) -> LayerTransform {
        if transformEdit?.layerID == layer.id { return transformEdit!.draft }
        if transformEdit == nil, layer.id == activeLayerID, transformsAsGroup, let box = groupTransformBox { return box }
        return layer.id == activeLayerID && transformTargetsMask ? (selectedMask(for: layer)?.placement ?? layer.transform) : layer.transform
    }
    /// A layer's transform under the pending edit: the draft for the edited layer, carried along with the box for
    /// each layer of a group; nil when the edit doesn't move it.
    func pendingTransform(for layer: ImageLayer) -> LayerTransform? {
        guard let edit = transformEdit, !edit.mask else { return nil }
        if let group = edit.group { return group.originals[layer.id].map { $0.following(from: group.box, to: edit.draft) } }
        return edit.layerID == layer.id ? edit.draft : nil
    }
    /// Option-arrow with the Move tool: a copy of the selected layers, moved by the arrow's step, as an Option-drag
    /// makes, in one undo step.
    func duplicateAndNudgeLayer(dx: CGFloat, dy: CGFloat) {
        beginDuplicateTransform()
        guard transformDuplicate != nil else { return }
        nudgeLayer(dx: dx, dy: dy)
        commitTransform()
    }
    func nudgeLayer(dx: CGFloat, dy: CGFloat) {
        let alreadyEditing = transformEdit != nil
        if !alreadyEditing { beginTransform(persistent: false) }
        guard var value = transformEdit?.draft else { return }
        value.origin.x += dx
        value.origin.y += dy
        previewTransform(value)
        if let corners = transformEdit?.corners { previewCorners(corners.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }) }
        if !alreadyEditing { commitTransform() }
    }
    var showsNewDocument = false { didSet { resumeFileRequests() } }
    var showsImporter = false { didSet { resumeFileRequests() } }
    var isImporting = false { didSet { resumeFileRequests() } }
    var importError: String? { didSet { resumeFileRequests() } }
    var showsConversionSheet = false { didSet { resumeFileRequests() } }
    var conversionRequest: PSDConversionRequest?
    /// Tests assign this to skip the conversion sheet.
    @ObservationIgnored var confirmConversions: (([PSDConversion]) async -> Bool)?
/// The RAW file being developed, and the settings the sheet is editing (see RawImporter).
var rawDevelop: (url: URL, settings: RawDevelopSettings)?
var showsRawDevelop = false { didSet { resumeFileRequests() } }
/// Import was pressed and the full frame is developing: the sheet stays up, showing that, until the layer is in.
var rawImporting = false
/// Camera Raw… was pressed: once the import is done, the Camera Raw Filter opens on the RAW's layer.
@ObservationIgnored private var rawOpensCameraRaw = false
@ObservationIgnored private var cameraRawAfterImport: UUID?
@ObservationIgnored private var rawContinuation: CheckedContinuation<RawDevelopSettings?, Never>?
/// Draft RAW development state captured at the start of an edit, so cancel restores the
    /// exact pre-edit state rather than resetting to As Shot. Keyed by layer ID.
    @ObservationIgnored var rawDrafts: [UUID: RawDevelopmentPersistentState] = [:]
/// Tests assign this to develop without a sheet.
@ObservationIgnored var confirmRawDevelop: ((URL, RawDevelopSettings) async -> RawDevelopSettings?)?

/// RAW development re-edit sheet for existing RAW-backed layers.
var showRawDevelopEditor = false { didSet { resumeFileRequests() } }
/// The layer ID being edited in the RAW development re-edit sheet.
var rawDevelopEditorLayerID: UUID?

    /// Puts the develop sheet up and waits for the choice; nil means the import was cancelled.
    func developRaw(_ url: URL) async -> RawDevelopSettings? {
        let asShot = RawImporter.asShot(url) ?? RawDevelopSettings()
        if let confirmRawDevelop { return await confirmRawDevelop(url, asShot) }
        return await withCheckedContinuation { continuation in
            rawContinuation = continuation
            rawDevelop = (url, asShot)
            showsRawDevelop = true
        }
    }
    func finishRawDevelop(_ settings: RawDevelopSettings?, openingCameraRaw: Bool = false) {
        rawOpensCameraRaw = settings != nil && openingCameraRaw
        // Importing, the sheet waits for the develop to finish (see `endRawDevelop`); cancelling closes it now.
        if settings != nil, rawContinuation != nil { rawImporting = true } else { endRawDevelop() }
        let continuation = rawContinuation
        rawContinuation = nil
        continuation?.resume(returning: settings)
    }
    /// Closes the develop sheet once the RAW is in, or when it was cancelled.
    func endRawDevelop() {
        showsRawDevelop = false
        rawImporting = false
        rawDevelop = nil
        Task { await RawImporter.Queue.shared.release() }
    }

    // MARK: - RAW Development Re-edit API

    /// Begins a RAW development edit session on the given layer, pinning the
    /// current settings as a draft so later `updateRawDevelopmentSettings`
    /// changes can be applied or cancelled. Returns the persistent state if the
    /// layer is RAW-backed, or nil otherwise. Capture happens only once per
    /// layer per edit session; subsequent calls return the already-captured
    /// draft so cancel can restore the exact pre-edit state.
    func beginRawDevelopmentEdit(layerID: UUID) -> RawDevelopmentPersistentState? {
        guard let layer = document?.layers.first(where: { $0.id == layerID }),
              let existing = layer.rawDevelopment else { return nil }
        if rawDrafts[layerID] == nil {
            rawDrafts[layerID] = existing
        }
        return existing
    }

    /// Updates the draft RAW development settings for the given layer. Does not
    /// re-render; use `applyRawDevelopmentEdit` to commit. Returns false if the
    /// layer is not RAW-backed, the edit was not begun, or values are invalid.
    /// Validates the *completed* draft, not only the previous state, so NaN,
    /// infinity, out-of-range values, and unsupported feature combinations are
    /// rejected before the draft is accepted.
    @discardableResult
    func updateRawDevelopmentSettings(layerID: UUID, exposure: Float? = nil, temperature: Float? = nil,
                                      tint: Float? = nil, boost: Float? = nil, noiseReduction: Float? = nil,
                                      colorNoiseReduction: Float? = nil,
                                      lensCorrection: Bool? = nil, highlightRecovery: Bool? = nil,
                                      whiteBalanceMode: RawWhiteBalanceMode? = nil,
                                      colorProfile: RawColorProfile? = nil,
                                      rawDetail: RawDetailSettings? = nil,
                                      decoder: RawDecoderChoice? = nil,
                                      extendedDynamicRange: Bool? = nil) -> Bool {
        guard let index = document?.layers.firstIndex(where: { $0.id == layerID }),
              var draft = rawDrafts[layerID] ?? document?.layers[index].rawDevelopment else { return false }
        if let exposure { draft.settings.exposure = exposure }
        if let temperature { draft.settings.temperature = temperature }
        if let tint { draft.settings.tint = tint }
        if let boost { draft.settings.boost = boost }
        if let noiseReduction { draft.settings.noiseReduction = noiseReduction }
        if let colorNoiseReduction { draft.settings.colorNoiseReduction = colorNoiseReduction }
        if let lensCorrection { draft.settings.lensCorrection = lensCorrection }
        if let highlightRecovery { draft.settings.highlightRecovery = highlightRecovery }
        if let whiteBalanceMode {
            draft.settings.whiteBalanceMode = whiteBalanceMode.rawValue
            // Back to the camera's own reading: the sliders show it, and the decoder develops at it.
            if whiteBalanceMode == .asShot {
                draft.settings.temperature = draft.settings.asShotTemperatureAbsolute
                draft.settings.tint = draft.settings.asShotTintAbsolute
            }
        }
        if let colorProfile {
            let normalized = colorProfile.normalized
            draft.settings.colorProfile = RawDevelopmentSettingsPersistentState.ColorProfile(
                kind: normalized.kind.rawValue, name: normalized.name, strength: normalized.strength,
                iccData: normalized.iccData)
        }
        if let rawDetail {
            let normalized = rawDetail.normalized
            draft.settings.rawDetail = RawDevelopmentSettingsPersistentState.RawDetail(
                enabled: normalized.enabled, detail: normalized.detail, sharpness: normalized.sharpness,
                contrast: normalized.contrast, moire: normalized.moire)
        }
        if let decoder { draft.settings.decoder = decoder.rawValue }
        if let extendedDynamicRange { draft.settings.extendedDynamicRange = extendedDynamicRange }
        // Validate the completed draft, not only the previous state.
        guard draft.settings.isValid() else { return false }
        rawDrafts[layerID] = draft
        return true
    }

    /// Switches the draft's decoder, re-reading that version's capabilities from the original RAW bytes rather than
    /// carrying the previous decoder's flags across. Refuses a version the file did not honour, and returns the reason
    /// so the sheet can show it instead of displaying RAW 9 over another decoder's pixels (M12.5).
    ///
    /// The adjustments themselves are untouched: a Color Noise amount set under the system decoder stays in the draft
    /// while RAW 9 cannot apply it, and is applied again when the system decoder is chosen back.
    func switchRawDevelopmentDecoder(layerID: UUID, to choice: RawDecoderChoice) -> String? {
        guard let index = document?.layers.firstIndex(where: { $0.id == layerID }),
              var draft = rawDrafts[layerID] ?? document?.layers[index].rawDevelopment else {
            return "This layer has no RAW development to change."
        }
        let source = draft.source
        let reason: String? = {
            guard let url = try? RawImporter.temporaryFile(for: source) else {
                return "The original RAW bytes could not be read back."
            }
            defer { try? FileManager.default.removeItem(at: url) }
            guard let capabilities = RawImporter.capabilities(at: url, decoder: choice) else {
                if case let .notOffered(message) = RawImporter.availability(of: choice, at: url) { return message }
                return "\(choice.label) could not be applied to this file."
            }
            draft.settings.decoder = choice.rawValue
            draft.settings.supportsColorNoiseReduction = capabilities.supportsColorNoiseReduction
            draft.settings.supportsNoiseReduction = capabilities.supportsLuminanceNoiseReduction
            draft.settings.supportsLensCorrection = capabilities.supportsLensCorrection
            draft.settings.supportsHighlightRecovery = capabilities.supportsHighlightRecovery
            draft.settings.supportsRawDetail = capabilities.offersAnyRawDetail
            draft.settings.supportsDetail = capabilities.supportsDetail
            draft.settings.supportsSharpness = capabilities.supportsSharpness
            draft.settings.supportsContrast = capabilities.supportsContrast
            draft.settings.supportsMoire = capabilities.supportsMoireReduction
            // The baseline is this decoder's own, not the other version's: offsets are measured from what the
            // decoder already does, so carrying one version's numbers across would shift the other version's render.
            draft.settings.rawDetailDefaults = RawDevelopmentSettingsPersistentState.RawDetailDefaults(
                detail: capabilities.detailAmount, sharpness: capabilities.sharpnessAmount,
                contrast: capabilities.contrastAmount, moire: capabilities.moireAmount)
            draft.settings.effectiveDecoderVersion = capabilities.effectiveVersion
            return nil
        }()
        guard reason == nil, draft.settings.isValid() else { return reason ?? "That decoder could not be applied." }
        rawDrafts[layerID] = draft
        return nil
    }

    /// Solves the white balance the developed frame itself calls for: a small preview is decoded at each candidate
    /// balance until the frame's mean color is as close to gray as the decoder's sensor model allows. Written to the
    /// draft as Custom with absolute Kelvin and tint, so the sliders show what was solved and Reset returns to As Shot.
    /// Nil when the layer is not RAW-backed, cannot be developed, or the draft changed while solving.
    @discardableResult
    func solveRawDevelopmentWhiteBalance(layerID: UUID) async -> RawWhiteBalanceSolution? {
        guard let index = document?.layers.firstIndex(where: { $0.id == layerID }),
              let draft = rawDrafts[layerID] ?? document?.layers[index].rawDevelopment else { return nil }
        let source = draft.source
        let beginning = (temperature: draft.settings.temperature, tint: draft.settings.tint)
        let solution: RawWhiteBalanceSolution? = await Task.detached(priority: .userInitiated) {
            guard let url = try? RawImporter.temporaryFile(for: source) else { return nil }
            defer { try? FileManager.default.removeItem(at: url) }
            return RawImporter.solveWhiteBalance(url, startingAt: beginning)
        }.value
        guard let solution,
              var current = rawDrafts[layerID],
              current.source.sourceID == source.sourceID else { return nil }
        current.settings.whiteBalanceMode = RawWhiteBalanceMode.custom.rawValue
        current.settings.temperature = solution.temperature
        current.settings.tint = solution.tint
        guard current.settings.isValid() else { return nil }
        rawDrafts[layerID] = current
        return solution
    }

    /// Resets RAW development draft settings on the given layer to As Shot
    /// defaults. This is a distinct explicit action, not what Cancel does.
    /// Returns false if the layer is not RAW-backed or the edit was not begun.
    @discardableResult
    func resetRawDevelopmentToAsShot(layerID: UUID) -> Bool {
        guard var draft = rawDrafts[layerID] ?? document?.layers.first(where: { $0.id == layerID })?.rawDevelopment else { return false }
        draft.settings.reset()
        rawDrafts[layerID] = draft
        return true
    }

    /// Applies pending RAW development settings to the given layer: re-reads
    /// the original RAW source, develops at 16-bit via `RawDevelopmentRenderer`,
    /// updates the displayed layer while preserving identity, masks, and transforms.
    /// Commits one document Undo action containing both settings and rendered output.
    /// Returns false if the layer is not RAW-backed, the edit was not begun,
    /// or development fails (leaving prior state untouched).
    @discardableResult
    func applyRawDevelopmentEdit(layerID: UUID) async -> Bool {
        guard let index = document?.layers.firstIndex(where: { $0.id == layerID }),
              let draft = rawDrafts[layerID] else { return false }

        let source = draft.source
        let settings = draft.settings.makeSettings()

        // Read original RAW bytes from the retained source asset.
        let rawData = source.rawData
        guard !rawData.isEmpty else { return false }

        // Capture the current document revision and layer identity for the guard check.
        let documentID = document?.id
        let layerIDAtStart = layerID
        let layerSourceID = source.sourceID

        // Develop through the RawDevelopmentRenderer actor (CIRAWFilter, 16-bit,
        // revision-based cancellation, temp file cleanup).
        let revision = await RawDevelopmentRenderer.shared.beginDevelop(
            source: source,
            settings: settings,
            sixteenBit: true
        )

        // Wait for the develop to complete on the renderer actor.
        let result = await RawDevelopmentRenderer.shared.waitForDevelop(revision: revision)
        guard case let .success(developedImage) = result else { return false }
        guard await RawDevelopmentRenderer.shared.isLatestDevelopRevision(revision) else { return false }

        // DOCUMENT-REVISION GUARD: Verify the project, layer, and source haven't changed
        // while we were awaiting the render.
        guard let document = self.document,
              document.id == documentID,
              let layerIndex = document.layers.firstIndex(where: { $0.id == layerIDAtStart }),
              document.layers[layerIndex].rawDevelopment?.source.sourceID == layerSourceID else {
            // Document or layer changed - discard the stale render to avoid
            // installing it into the wrong/outdated document state.
            return false
        }

        // The photographic profile that is not the decoder's own: an ICC look is applied to the developed pixels
        // once, here, so a project reopens with exactly the rendering it was saved with. The decoder's profiles
        // were already applied while developing, above.
        var rendered = developedImage
        if settings.colorProfile.adjusts, settings.colorProfile.kind == .icc {
            do { rendered = try settings.colorProfile.applying(to: developedImage) }
            catch { return false }
        }

        // Build the developed asset; do not report success if the asset can't be made.
        var asset: ImportedImage
        do {
            asset = settings.extendedDynamicRange
                ? try DeepLayer.wideAsset(rendered, name: source.fileName())
                : try DeepLayer.asset(rendered, name: source.fileName())
        } catch { return false }

        // Preserve lens geometry from the source metadata (EXIF focal length, inferred sensor width).
        var focalLengthMm: Double = 0
        var sensorWidthMm: Double = 0
        if let exif = draft.source.cameraMetadata["Exif"] as? [CFString: Any] {
            if let focal = exif[kCGImagePropertyExifFocalLength] as? Double {
                focalLengthMm = focal
            } else if let focal = exif[kCGImagePropertyExifFocalLength] as? Float {
                focalLengthMm = Double(focal)
            } else if let focal = exif[kCGImagePropertyExifFocalLength] as? Int {
                focalLengthMm = Double(focal)
            }
            if let focal35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double,
               focal35 > 0, focalLengthMm > 0 {
                sensorWidthMm = 36 * focalLengthMm / focal35
            }
        }
        asset.focalLengthMm = focalLengthMm
        asset.sensorWidthMm = sensorWidthMm
        // The redeveloped pixels keep the lens identity, so Camera Raw's Lens Profile panel keeps
        // describing and correcting the same lens after a redevelop.
        asset.lensMetadata = LensMetadata(cameraMetadata: source.cameraMetadata)

        // Begin undo step, preserving layer identity/masks/transforms.
        beginEdit("Apply RAW Development")
        defer { endEdit() }

        guard var layer = self.document?.layers[layerIndex] else { return false }
        if var stack = layer.correctionStack {
            do {
                try stack.replaceDevelopedSource(with: asset)
                try commitCorrectionStack(stack, on: &layer, index: layerIndex, expandPlacement: false)
            } catch {
                brushError = error.localizedDescription
                return false
            }
        } else {
            layer.asset = asset
        }

        rawDrafts.removeValue(forKey: layerID)
        layer.rawDevelopment = RawDevelopmentPersistentState(
            source: source,
            settings: draft.settings,
            developedWidth: rendered.width,
            developedHeight: rendered.height,
            developedColorSpace: draft.developedColorSpace,
            developedBitsPerComponent: 16 // Output is always 16-bit via RawDevelopmentRenderer
        )
        self.document?.layers[layerIndex] = layer
        return true
    }

    /// Cancels any pending RAW development draft on the given layer without
    /// mutating persisted state. Restores the exact pre-edit settings captured
    /// at `beginRawDevelopmentEdit` time — not a reset to As Shot. Returns
    /// false if the layer is not RAW-backed or the edit was not begun.
    @discardableResult
    func cancelRawDevelopmentEdit(layerID: UUID) -> Bool {
        guard document?.layers.contains(where: { $0.id == layerID }) == true else { return false }
        rawDrafts.removeValue(forKey: layerID)
        return true
    }

    /// Bakes RAW development into the layer's rendered pixels, discarding
    /// editable RAW ownership. The operation is undoable. Returns false if the
    /// layer is not RAW-backed.
    @discardableResult
    func bakeRawDevelopment(layerID: UUID) -> Bool {
        guard let index = document?.layers.firstIndex(where: { $0.id == layerID }),
              document?.layers[index].rawDevelopment != nil else { return false }

        // The current asset already holds the developed pixels; just drop
        // editable RAW ownership so the layer becomes a regular 16-bit layer.
        beginEdit("Bake RAW Development")
        defer { endEdit() }
        document?.layers[index].rawDevelopment = nil
        return true
    }

    /// Starts a Camera Raw node edit for the correction-stack node at `nodeID`
    /// on the active layer. Pins the node's `CameraRawSettings` as the live
    /// filter edit source, sets `cameraRawTargetNodeID` so the filter panel
    /// commits back to the exact node, and opens the Camera Raw filter sheet.
    /// Returns false if the node is not a `.cameraRawFull` node or the layer
    /// cannot be edited.
    @discardableResult
    func beginCameraRawNodeEdit(layerID: UUID, nodeID: UUID) -> Bool {
        guard canEditLayers,
              let layerIndex = document?.layers.firstIndex(where: { $0.id == layerID }),
              var layer = document?.layers[layerIndex],
              var stack = layer.correctionStack,
              let nodeIndex = stack.nodes.firstIndex(where: { $0.id == nodeID }),
              case .cameraRawFull = stack.nodes[nodeIndex].kind else {
            return false
        }

        // Seed the filter edit from the node's persisted settings so the
        // panel opens showing exactly what the node holds.
        var settings = FilterSettings()
        settings.cameraRaw = stack.nodes[nodeIndex].cameraRawFull

        // The panel's Lens Profile section reads the installed database through the edit; a node edit
        // renders the stack's baked pixels, where the policy refuses a Lensfun pass regardless, but it
        // must still report the database that is actually installed rather than "none".
        lensfunDatabase.ensureLoadedForEdit()
        do {
            let policy = layer.correctionStackLensPolicy
            let upstream = try LayerCorrectionRenderer.imageBeforeNode(
                stack, nodeID: nodeID,
                options: LayerCorrectionRenderer.Options(
                    lensMetadata: stack.source.lensMetadata,
                    lensfunDatabase: lensfunDatabase.database,
                    policySource: policy.0,
                    appleCorrectionActive: policy.1,
                    requireLensBlurDepth: true))
            var previewAsset: ImportedImage
            if upstream.bitsPerComponent > 8, !DeepLayer.isHDR(upstream) {
                previewAsset = try DeepLayer.asset(upstream, name: layer.name)
            } else {
                previewAsset = ImportedImage(image: upstream, thumbnail: try PixelAdjust.thumbnail(of: upstream),
                                             name: layer.name)
            }
            previewAsset.lensMetadata = stack.source.lensMetadata
            previewAsset.focalLengthMm = stack.source.focalLengthMm
            previewAsset.sensorWidthMm = stack.source.sensorWidthMm
            var previewLayer = layer
            previewLayer.asset = previewAsset
            let edit = try FilterEdit(kind: .cameraRaw, layer: previewLayer, selection: nil, settings: settings,
                                      lensfunDatabase: lensfunDatabase.database)
            edit.cameraRawTargetNodeID = nodeID
            edit.seed = stack.nodes[nodeIndex].grainSeed ?? 0
            if let depth = stack.nodes[nodeIndex].lensBlurDepth, depth.isValidForLensBlur {
                edit.adoptPersistedLensBlurDepth(depth)
            }
            filterEdit = edit
        } catch {
            brushError = error.localizedDescription
            return false
        }

        // Keep the filter edit in place until the panel closes; commit
        // routes through `commitFilter` which now writes back to the node.
        return true
    }

    /// Commits an in-flight Camera Raw node edit back to its target correction
    /// stack node (via `cameraRawTargetNodeID`), producing one undo entry.
    /// Returns false if there is no Camera Raw node edit in progress or the
    /// target node is missing.
    @discardableResult
    func commitCameraRawNodeEdit() -> Bool {
        guard let edit = filterEdit, edit.kind == .cameraRaw, let nodeID = edit.cameraRawTargetNodeID,
              let layerID = filterEdit?.layerID,
              let layerIndex = document?.layers.firstIndex(where: { $0.id == layerID }),
              var layer = document?.layers[layerIndex],
              var stack = layer.correctionStack,
              let nodeIndex = stack.nodes.firstIndex(where: { $0.id == nodeID }) else {
            return false
        }

        let rendered = edit.renderSettings()
        beginEdit("Edit Camera Raw Correction")
        stack.nodes[nodeIndex].cameraRawFull = rendered.cameraRaw
        stack.nodes[nodeIndex].grainSeed = edit.seed
        let blur = rendered.cameraRaw.optics.lensBlur
        if blur.needsDepth, let depth = edit.lensBlurDepth, depth.isValidForLensBlur {
            stack.nodes[nodeIndex].lensBlurDepth = depth
        } else if !blur.needsDepth {
            stack.nodes[nodeIndex].lensBlurDepth = nil
        }
        stack.invalidateFromIndex(nodeIndex)
        do {
            try commitCorrectionStack(stack, on: &layer, index: layerIndex, expandPlacement: false)
        } catch {
            endEdit()
            brushError = error.localizedDescription
            return false
        }
        endEdit()
        filterEdit = nil
        return true
    }

    /// Cancels an in-flight Camera Raw node edit without touching the node or
    /// the document. Returns false if there is no Camera Raw node edit in
    /// progress.
    @discardableResult
    func cancelCameraRawNodeEdit() -> Bool {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.cameraRawTargetNodeID != nil else {
            return false
        }
        filterEdit = nil
        return true
    }

    @ObservationIgnored private var conversionContinuation: CheckedContinuation<Bool, Never>?
    /// Cancel pressed while a Photoshop file was still being read.
    @ObservationIgnored private var conversionCancelled = false
    var opacityEditLayerID: UUID?
    var blendPreview: (layerID: UUID, mode: LayerBlendMode)?
    @ObservationIgnored var refreshCanvasPreview: (() -> Void)?
    var isMaskSelected = false {
        didSet {
            if !isMaskSelected {
                viewsMaskAlone = false
            }
        }
    }
    /// Option-click on a mask thumbnail: the canvas shows the targeted mask by itself, in grayscale, so it can be
    /// painted with nothing else in the way, as in Photoshop. Targeting the layer's pixels, or another layer, ends it.
    var viewsMaskAlone = false
    /// The layer whose mask the canvas is showing by itself; nil for the ordinary composite.
    var maskAloneLayer: ImageLayer? {
        guard viewsMaskAlone, isMaskSelected, let layer = activeLayer, let mask = selectedMask(for: layer) else { return nil }
        var displayed = displayedLayer(for: layer)
        displayed.mask = mask
        return displayed
    }
    var selectedLayerIDs: Set<UUID> = []
    var activeLayerID: UUID? {
        didSet {
            if activeLayerID != oldValue { isMaskSelected = false }
            selectedLayerIDs = activeLayerID.map { [$0] } ?? []
        }
    }
    var renamingLayerID: UUID? { didSet { resumeFileRequests() } }
    let history = DocumentHistory()
    var isModified: Bool { history.isModified }
    var canUseHistory: Bool {
        _ = showsBusy
        return selectionAmountOperation == nil && colorRange == nil && textDraft == nil && !isProjectBusy && !isImporting && brushStroke == nil && warpStroke == nil && levels == nil && !showsNewDocument && !showsImporter && renamingLayerID == nil && importError == nil && transformEdit == nil && !showsConversionSheet
    }
    var canUndo: Bool { canUseHistory && (history.canUndo || gradientEdit != nil) }
    var canRedo: Bool { canUseHistory && history.canRedo }

    func undo() {
        // A shape color that was only being previewed is not an edit, so it gets out of the way first.
        cancelShapeColorPreview()
        // Like Photoshop, the first Undo discards a pending gradient.
        if gradientEdit != nil { cancelGradient(); return }
        guard canUndo, let snapshot = history.undo() else { return }
        restore(snapshot)
    }

    func redo() {
        cancelShapeColorPreview()
        guard canRedo, let snapshot = history.redo() else { return }
        restore(snapshot)
    }

    private func restore(_ snapshot: DocumentHistory.Snapshot) {
        cancelCrop()
        cancelGradient()
        // A different canvas, or this one at another size (a rotation), is fitted to the window again.
        let changedCanvas = document?.id != snapshot.document?.id || document?.size != snapshot.document?.size
        let keepMaskTarget = isMaskSelected && activeLayerID == snapshot.activeLayerID
        document = snapshot.document
        activeLayerID = snapshot.activeLayerID
        isMaskSelected = keepMaskTarget && activeLayer?.mask != nil
        if changedCanvas, let document { viewport.fit(documentSize: document.size) }
        // Clear stale RAW drafts when history is restored; drafts don't survive undo/redo.
        rawDrafts.removeAll()
    }

    /// Nestable transaction boundary; future tools can group a complete gesture.
    func beginEdit(_ name: String) {
        history.begin(name, document: document, selection: activeLayerID)
    }

    func endEdit() {
        if let before = history.endingEditBefore { keepLayerDepths(since: before) }
        history.end(document: document, selection: activeLayerID)
        gifTimelinesByLayerID = gifTimelinesByLayerID.filter { $0.value.source != nil }
    }
    var activeLayer: ImageLayer? { document?.layers.first { $0.id == activeLayerID } }
    func selectedMask(for layer: ImageLayer) -> LayerMask? {
        layer.mask
    }
    /// How the Layers panel looks: grayed for what lasts (a dialog, a pending transform, crop or gradient, a long
    /// operation), but not for what only lasts while the mouse is down (a stroke, a move or Auto Select drag, moving
    /// pixels) or for a moment's work, which flashed the whole panel gray for a frame. `canEditLayers` still blocks
    /// layer changes through all of them; the panel's actions check it themselves.
    var layersLookEditable: Bool {
        selectionAmountOperation == nil && colorRange == nil && textDraft == nil && document != nil && !showsBusy
            && !isImporting && !showsNewDocument && !showsImporter && renamingLayerID == nil
            && transformEdit?.persistent != true && cropRect == nil && gradientEdit == nil
            && hueSaturation == nil && levels == nil && filterEdit == nil && adjustmentEditingID == nil
    }
    var canEditLayers: Bool { transformEdit == nil && canEditLayersOnceTransformCommitted }
    /// As `canEditLayers`, but for a command that commits a pending transform first, so a move in progress doesn't
    /// stop it.
    var canEditLayersOnceTransformCommitted: Bool {
        _ = showsBusy
        return selectionAmountOperation == nil && colorRange == nil && textDraft == nil && document != nil && brushStroke == nil && warpStroke == nil && !isProjectBusy && !isImporting && !showsNewDocument && !showsImporter && renamingLayerID == nil && cropRect == nil && gradientEdit == nil && pixelMove == nil && hueSaturation == nil && levels == nil && filterEdit == nil && adjustmentEditingID == nil
    }

    /// Where a new layer goes in `layers`: just above the active layer, or with a folder selected, at the top of the
    /// folder — just above its last (topmost) contents. With nothing active, on top.
    func newLayerIndex(in layers: [ImageLayer]) -> Int {
        var insertion = layers.firstIndex { $0.id == activeLayerID }.map { $0 + 1 } ?? layers.count
        if activeLayer?.isGroup == true, let folder = activeLayerID {
            let parents = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0.parentID) })
            func isInside(_ id: UUID) -> Bool {
                var parent = parents[id] ?? nil
                var steps = 0
                while let current = parent, steps < 64 {
                    if current == folder { return true }
                    parent = parents[current] ?? nil
                    steps += 1
                }
                return false
            }
            if let topmost = layers.lastIndex(where: { isInside($0.id) }) { insertion = max(insertion, topmost + 1) }
        }
        return insertion
    }

    func addBlankLayer() {
        guard canEditLayers, let document else { return }
        let names = Set(document.layers.map(\.name))
        var number = 1
        while names.contains("Layer \(number)") { number += 1 }
        var layer = ImageLayer(name: "Layer \(number)", blankSize: document.size)
        layer.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
        if let parent = layer.parentID { collapsedGroupIDs.remove(parent) }
        let insertion = newLayerIndex(in: document.layers)
        var layers = document.layers
        layers.insert(layer, at: insertion)
        // Added in the middle of a clipping group, it joins the group.
        Self.adoptClipping(layer.id, in: &layers)
        beginEdit("New Blank Layer")
        defer { endEdit() }
        self.document?.layers = layers
        activeLayerID = layer.id
    }

    func deleteLayer(_ id: UUID) {
        guard canEditLayers, document?.layers.contains(where: { $0.id == id }) == true else { return }
        guard !deleteWithLiveMaskChoice(id) else { return }
        // Clear any pending RAW draft for the deleted layer.
        rawDrafts.removeValue(forKey: id)
        finishDeletingLayer(id, baked: [:])
    }

    func deleteActiveLayer() {
        if let activeLayerID { deleteLayer(activeLayerID) }
    }

    /// Deletes every selected layer as one undo step (a selected folder takes its contents); with one
    /// layer selected, just that one.
    func deleteSelectedLayers() {
        guard canEditLayers, let document else { return }
        // Captured first: deleting moves the active layer, which resets the selection.
        let ids = document.layers.map(\.id).filter(selectedLayerIDs.contains)
        guard ids.count > 1 else { deleteActiveLayer(); return }
        guard !deleteWithLiveMaskChoice(ids) else { return }
        finishDeletingLayers(ids, baked: [:])
    }

    func renameLayer(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isProjectBusy, !isImporting, !name.isEmpty, let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        beginEdit("Rename Layer")
        defer { endEdit() }
        document?.layers[index].name = name
    }

    func toggleLayerVisibility(_ id: UUID) {
        guard canEditLayers, let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        if let stack = hiddenClippingStack(of: id) {
            beginEdit("Show Layers")
            defer { endEdit() }
            for layer in stack { setVisibilityInSwipe(layer, visible: true) }
            return
        }
        beginEdit(document?.layers[index].isVisible == true ? "Hide Layer" : "Show Layer")
        defer { endEdit() }
        document?.layers[index].isVisible.toggle()
    }

    /// A clipped layer whose base is hidden doesn't show, whatever its own eye says; its eye shows the whole stack
    /// again, as in Photoshop: the base and every layer clipped to it. Nil when `id` isn't such a layer.
    func hiddenClippingStack(of id: UUID) -> [UUID]? {
        guard let layers = document?.layers, let layer = layers.first(where: { $0.id == id }),
              let base = layer.maskSourceID, let baseLayer = layers.first(where: { $0.id == base }),
              baseLayer.parentID == layer.parentID, !baseLayer.isVisible else { return nil }
        return [base] + layers.filter { $0.maskSourceID == base && $0.parentID == baseLayer.parentID }.map(\.id)
    }

    /// Hide Layer / Show Layer, from the menus: the selected layers all hidden, or with the active one hidden, all
    /// shown, as one undo step.
    func toggleSelectedLayersVisibility() {
        guard canEditLayers, let active = activeLayer else { return }
        let ids = selectedLayerIDs.union([active.id])
        let visible = !active.isVisible
        beginEdit(visibilityTitle)
        defer { endEdit() }
        guard let layers = document?.layers else { return }
        document?.layers = layers.map { layer in
            var layer = layer
            if ids.contains(layer.id) { layer.isVisible = visible }
            return layer
        }
    }
    /// The menus' name for `toggleSelectedLayersVisibility`.
    var visibilityTitle: String {
        (activeLayer?.isVisible == false ? "Show " : "Hide ") + (selectedLayerIDs.count > 1 ? "Layers" : "Layer")
    }

    /// Photoshop's eye swipe: pressing an eye shows or hides that layer, and dragging over other eyes gives them the
    /// same state, all as one undo step (`beginEdit` at the press, `endEdit` when the button comes up).
    func beginVisibilitySwipe(_ id: UUID) -> Bool? {
        guard canEditLayers, let layer = document?.layers.first(where: { $0.id == id }) else { return nil }
        if let stack = hiddenClippingStack(of: id) {
            beginEdit("Show Layers")
            for layer in stack { setVisibilityInSwipe(layer, visible: true) }
            return true
        }
        let visible = !layer.isVisible
        beginEdit(visible ? "Show Layer" : "Hide Layer")
        setVisibilityInSwipe(id, visible: visible)
        return visible
    }
    func setVisibilityInSwipe(_ id: UUID, visible: Bool) {
        guard let index = document?.layers.firstIndex(where: { $0.id == id }),
              document?.layers[index].isVisible != visible else { return }
        document?.layers[index].isVisible = visible
    }
    func endVisibilitySwipe() { endEdit() }

    func reorderLayers(from offsets: IndexSet, to destination: Int) {
        guard canEditLayers, var layers = document?.layers.reversed().map({ $0 }),
              offsets.allSatisfy({ layers.indices.contains($0) }), (0...layers.count).contains(destination) else { return }
        // List order is top-to-bottom; the compositor stores bottom-to-top.
        layers.move(fromOffsets: offsets, toOffset: destination)
        beginEdit("Reorder Layers")
        defer { endEdit() }
        document?.layers = layers.reversed()
    }

    func canMoveActiveLayer(by offset: Int) -> Bool {
        guard canEditLayers, let activeLayer else { return false }
        let siblings = document?.layers.filter { $0.parentID == activeLayer.parentID } ?? []
        guard let index = siblings.firstIndex(where: { $0.id == activeLayer.id }) else { return false }
        return siblings.indices.contains(index + offset)
    }
    func moveActiveLayer(by offset: Int) {
        guard canMoveActiveLayer(by: offset), let activeLayer, let layers = document?.layers else { return }
        let siblings = layers.filter { $0.parentID == activeLayer.parentID }
        guard let index = siblings.firstIndex(where: { $0.id == activeLayer.id }),
              let a = layers.firstIndex(where: { $0.id == activeLayer.id }),
              let b = layers.firstIndex(where: { $0.id == siblings[index + offset].id }) else { return }
        beginEdit("Reorder Layers")
        document?.layers.swapAt(a, b)
        endEdit()
    }
    var moviePlayback: (id: UUID, player: AVPlayer)?
    var moviePreview: (id: UUID, frame: ImportedImage)?

    private struct ImportRequest {
        let files: [(url: URL, scoped: Bool)]
        let point: CGPoint?
        let completion: CheckedContinuation<Void, Never>
    }
    private var pendingImports: [ImportRequest] = []

    func importImages(_ urls: [URL], at point: CGPoint? = nil) async {
        // A folder brings in the images directly inside it, in name order. Its sandbox grant covers them, so it's
        // held until they're all in.
        var folders: [URL] = []
        var empty: [String] = []
        let urls = urls.flatMap { url -> [URL] in
            guard ImageFolder.matches(url) else { return [url] }
            if url.startAccessingSecurityScopedResource() { folders.append(url) }
            let images = ImageFolder.images(in: url)
            if images.isEmpty { empty.append(url.lastPathComponent) }
            return images
        }
        defer { for folder in folders { folder.stopAccessingSecurityScopedResource() } }
        if !empty.isEmpty {
            let message = empty.map { "“\($0)” has no images to import." }.joined(separator: "\n")
            importError = [importError, message].compactMap { $0 }.joined(separator: "\n\n")
        }
        guard !urls.isEmpty else { return }
        if brushStroke != nil { await finishBrush() }
        cancelCrop()
        commitTransform()
        // Hold sandbox grants while requests wait behind an in-progress decode.
        let files = urls.map { (url: $0, scoped: $0.startAccessingSecurityScopedResource()) }
        await waitForProjectAccess()
        await withCheckedContinuation { completion in
            pendingImports.append(ImportRequest(files: files, point: point, completion: completion))
            if !isImporting {
                isImporting = true
                Task { await drainImports() }
            }
        }
    }

    private func drainImports() async {
        var failures: [String] = []
        while !pendingImports.isEmpty {
          let request = pendingImports.removeFirst()
          let psdOnly = request.files.allSatisfy { PSDReader.matches($0.0) }
          beginEdit(psdOnly ? "Import Photoshop File" : "Import")
          // No document: the first successful image determines the canvas, regardless of drop point.
          let point = document == nil ? nil : request.point
          for (url, scoped) in request.files {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // A CMYK file making a new document: its profile is kept and chosen, for proofing and for CMYK export when
            // it's asked for.
            let type = UTType(filenameExtension: url.pathExtension)
            let isMovie = type?.conforms(to: .quickTimeMovie) == true || type?.conforms(to: .mpeg4Movie) == true
            let startsDocument = document == nil
            var psdProfile: CMYKProfile?
            defer {
                if startsDocument, document != nil {
                    if projectURL == nil { sourceImageURL = url }
                    if !isMovie, let profile = psdProfile ?? CMYK.profile(ofImageAt: url) { proofProfile = CMYK.adopt(profile) }
                }
            }
            do {
                guard url.isFileURL else { throw ImageImportError.unsupported }
                let usedPixels = document?.layers.reduce(0) { total, layer in
                    total + (layer.asset.map { $0.image.width * $0.image.height } ?? 0)
                        + (layer.gifAnimation?.framePixels.values.reduce(0) { $0 + $1.image.width * $1.image.height } ?? 0)
                } ?? 0
                if isMovie {
                    let (movie, frame) = try await MovieFramePicker.open(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    insert(frame, centeredAt: point, movie: movie)
                } else if RawImporter.matches(url) {
                    guard let size = RawImporter.pixelSize(url) else { throw ImageImportError.unreadable }
                    guard size.width <= DocumentLimits.maxSide, size.height <= DocumentLimits.maxSide,
                          size.width * size.height <= DocumentLimits.documentPixelBudget - usedPixels
                    else { throw ImageImportError.tooLarge }
                    guard let settings = await developRaw(url) else { continue }
                    defer { if rawImporting { endRawDevelop() } }
                    // Seconds of work: off the main actor, or pressing Import freezes the window.
                    // A 16-bit layer: a RAW's latitude stays for later Levels, Curves and Camera Raw (`DeepLayer`).
                    guard let developed = try? await RawImporter.Queue.shared.develop(url, settings: settings, limit: nil, sixteenBit: true)
                    else { throw ImageImportError.unreadable }
                    // Read RAW source bytes once while the security-scoped URL is still valid.
                    // The enclosing import loop already holds a grant, so this re-grant is
                    // defensive; either way the bytes must be validated before we commit.
                    guard let rawBytes = try? Data(contentsOf: url), !rawBytes.isEmpty else {
                        throw ImageImportError.unreadable
                    }
                    // Read camera metadata (EXIF/TIFF) from the original RAW file.
                    var cameraMetadata: [String: Any] = [:]
                    var detectedColorSpace: String? = nil
                    var detectedBitsPerComponent = 14
                    if let cgSource = CGImageSourceCreateWithData(rawBytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                       let props = CGImageSourceCopyPropertiesAtIndex(cgSource, 0, nil) as? [CFString: Any] {
                        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                            cameraMetadata["Exif"] = exif
                        }
                        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                            cameraMetadata["TIFF"] = tiff
                        }
                        if let depth = props[kCGImagePropertyDepth] as? Int {
                            detectedBitsPerComponent = depth
                        }
                        detectedColorSpace = "extendedLinearSRGB"
                    }
                    // A photographic profile that is not the decoder's own is applied once, to the developed pixels,
                    // exactly as the re-edit path does, so a project reopens with the rendering it was saved with.
                    var rendered = developed
                    if settings.colorProfile.adjusts, settings.colorProfile.kind == .icc {
                        guard let applied = try? settings.colorProfile.applying(to: developed) else {
                            throw ImageImportError.unreadable
                        }
                        rendered = applied
                    }
                    var asset = settings.extendedDynamicRange
                        ? try DeepLayer.wideAsset(rendered, name: url.deletingPathExtension().lastPathComponent)
                        : try DeepLayer.asset(rendered, name: url.deletingPathExtension().lastPathComponent)
                    let lens = RawImporter.lensGeometry(url)
                    asset.focalLengthMm = lens.focalLengthMm
                    asset.sensorWidthMm = lens.sensorWidthMm
                    asset.lensMetadata = LensMetadata(cameraMetadata: cameraMetadata)
                    insert(asset, centeredAt: point)
                    // Attach RAW source ownership and development settings to the new layer.
                    // Must mutate the layer in-place in the document's array; a local copy would be discarded.
                    if let index = document?.layers.firstIndex(where: { $0.id == activeLayerID }) {
                        let source = RawSourceAsset(
                            sourceID: UUID(),
                            rawData: rawBytes,
                            fileExtension: url.pathExtension,
                            utType: "com.adobe.raw-image",
                            pixelWidth: size.width,
                            pixelHeight: size.height,
                            cameraMetadata: cameraMetadata,
                            colorSpace: detectedColorSpace,
                            bitsPerComponent: detectedBitsPerComponent,
                            asShotSettings: settings,
                            supportsNoiseReduction: settings.supportsNoiseReduction,
                            supportsLensCorrection: settings.supportsLensCorrection,
                            supportsHighlightRecovery: settings.supportsHighlightRecovery
                        )
                        document?.layers[index].rawDevelopment = RawDevelopmentPersistentState(
                            source: source,
                            settings: RawDevelopmentSettingsPersistentState(settings),
                            developedWidth: size.width,
                            developedHeight: size.height,
                            developedColorSpace: detectedColorSpace ?? "extendedLinearSRGB",
                            developedBitsPerComponent: 16 // Output is always 16-bit via RawDevelopmentRenderer
                        )
                    }
                    if rawOpensCameraRaw { cameraRawAfterImport = activeLayerID }
                    rawOpensCameraRaw = false
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .svg) == true {
                    let asset = try await ImageImporter.shared.decodeSVG(url, fitting: document?.size,
                                                                         remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    insert(asset, centeredAt: point)
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .gif) == true {
                    let imported = try await ImageImporter.shared.importGIF(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    var candidate = ImageLayer(asset: imported.asset, origin: .zero)
                    candidate.gifAnimation = imported.animation
                    guard canRetainGIFSources(in: (document?.layers ?? []) + [candidate]) else { throw ImageImportError.tooLarge }
                    insert(imported.asset, centeredAt: point, gifAnimation: imported.animation)
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                    // Every page, each its own layer with page 1 on top, fitted to the canvas. A new canvas is the
                    // first page at 300 DPI, so it keeps the page's print size.
                    let pages = try await ImageImporter.shared.decodePDF(url, fitting: document?.size,
                                                                         remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    if document == nil, let first = pages.first {
                        document = CanvasDocument(width: first.image.width, height: first.image.height,
                                                  resolution: ImageImporter.pdfResolution)
                        viewport.fit(documentSize: document!.size)
                    }
                    for page in pages.reversed() { insert(page, centeredAt: point) }
                } else if PSDReader.matches(url) {
                    beginPSDReading(title: "Open “\(url.lastPathComponent)”?", confirmTitle: "Import")
                    let imported: PSDImport
                    do {
                        let parsed = try await ImageImporter.shared.loadPhotoshop(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                        // Artboards each open as a document of their own, in tabs the workspace makes.
                        if let boards = parsed.artboards(), !boards.isEmpty, let opensArtboard {
                            endPSDReading()
                            for board in boards { await opensArtboard(board.document, board.name) }
                            continue
                        }
                        psdProfile = parsed.cmykProfile
                        // Only a background: Photoshop writes no layer records, just the merged image, so that is
                        // what comes in, as one layer.
                        if parsed.layers.isEmpty {
                            endPSDReading()
                            let asset = try await ImageImporter.shared.decode(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels,
                                                                              flattenedPhotoshop: true)
                            insert(asset, centeredAt: point)
                            continue
                        }
                        let assets = try await ImageImporter.shared.photoshopAssets(parsed)
                        imported = try PSDDocumentBuilder.makeImport(parsed, assets: assets)
                    } catch {
                        endPSDReading()
                        throw error
                    }
                    if !(await finishPSDReading(imported.conversions)) { continue }
                    try insertPhotoshop(imported, named: url.deletingPathExtension().lastPathComponent, centeredAt: point)
                } else {
                    let asset = try await ImageImporter.shared.decode(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    insert(asset, centeredAt: point)
                }
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
          }
          endEdit()
          request.completion.resume()
        }
        isImporting = false
        if !failures.isEmpty { importError = failures.joined(separator: "\n\n") }
        if let layer = cameraRawAfterImport {
            cameraRawAfterImport = nil
            if document?.layers.contains(where: { $0.id == layer }) == true {
                selectLayer(layer)
                beginFilter(.cameraRaw)
            }
        }
    }

    func insert(_ asset: ImportedImage, centeredAt point: CGPoint? = nil, gifAnimation: GIFAnimation? = nil, movie: MovieLink? = nil) {
        beginEdit("Import")
        defer { endEdit() }
        if document == nil {
            document = CanvasDocument(width: asset.image.width, height: asset.image.height)
            viewport.fit(documentSize: document!.size)
        }
        guard let document else { return }
        let center = point ?? CGPoint(x: CGFloat(document.width) / 2, y: CGFloat(document.height) / 2)
        var layer = ImageLayer(asset: asset, origin: CGPoint(
            x: floor(center.x - CGFloat(asset.image.width) / 2),
            y: floor(center.y - CGFloat(asset.image.height) / 2)))
        layer.gifAnimation = gifAnimation
        layer.movie = movie
        layer.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
        if let parent = layer.parentID { collapsedGroupIDs.remove(parent) }
        self.document?.layers.append(layer)
        activeLayerID = layer.id
    }

    func clearGIFTimeline() {
        gifTimelinesByLayerID.removeAll()
        isLoadingGIFFrame = false
        gifFrameSelectionRequestID = nil
    }

    func toggleGIFPlayback(for layerID: UUID) {
        guard activeLayerID == layerID,
              let layer = activeLayer,
              var timeline = gifTimeline(for: layer), gifTimelineCanPlay || timeline.isPlaying else { return }
        timeline.isPlaying.toggle()
        gifTimelinesByLayerID[layerID] = timeline
    }

    func stopGIFPlayback(for layerID: UUID) {
        guard var timeline = gifTimelinesByLayerID[layerID], timeline.isPlaying else { return }
        timeline.isPlaying = false
        gifTimelinesByLayerID[layerID] = timeline
    }

    func pauseGIFForEditing(for layerID: UUID) {
        stopGIFPlayback(for: layerID)
        guard activeLayerID == layerID, activeLayer?.gifAnimation != nil else { return }
        // An in-flight playback decode must not change the target underneath a new stroke.
        gifFrameSelectionRequestID = nil
        isLoadingGIFFrame = false
    }

    func selectGIFTimelineFrame(_ index: Int) async {
        guard let layerID = gifTimelineLayerID,
              let layer = activeLayer, let animation = layer.gifAnimation, let timeline = gifTimeline(for: layer),
              animation.containsFrame(index),
              document?.layers.contains(where: { $0.id == layerID }) == true,
              canEditLayers || isLoadingGIFFrame else { return }
        guard index != timeline.selectedFrameIndex || isLoadingGIFFrame else { return }

        let requestID = UUID()
        gifFrameSelectionRequestID = requestID
        isLoadingGIFFrame = true
        defer {
            if gifFrameSelectionRequestID == requestID {
                isLoadingGIFFrame = false
                gifFrameSelectionRequestID = nil
            }
        }

        do {
            // Cache the source pixels separately so undoing an edit can reveal the original frame.
            var sourceAnimation = animation
            sourceAnimation.framePixels = [:]
            let asset = try await ImageImporter.shared.decodeGIFFrame(sourceAnimation, index: index, name: layer.name)
            guard !Task.isCancelled, gifFrameSelectionRequestID == requestID,
                  let currentLayer = document?.layers.first(where: { $0.id == layerID }),
                  var currentTimeline = gifTimeline(for: currentLayer),
                  currentLayer.gifAnimation?.sourceFrameIndex(for: index) == animation.sourceFrameIndex(for: index),
                  currentTimeline.source === animation.source, currentTimeline.geometry == animation.geometry else { return }
            currentTimeline.selectedFrameIndex = index
            currentTimeline.sourceFrameIndex = animation.sourceFrameIndex(for: index) ?? index
            currentTimeline.displayedAsset = asset
            gifTimelinesByLayerID[layerID] = currentTimeline
            refreshCanvasPreview?()
        } catch {
            guard gifFrameSelectionRequestID == requestID else { return }
            importError = "Couldn’t read GIF frame \(index + 1): \(error.localizedDescription)"
        }
    }

    /// The UI task owns playback's lifetime. Only per-layer runtime previews change, together after decoding.
    /// Puts the sheet up before the file is read, so a big PSD doesn't leave the click unanswered.
    /// `finishPSDReading` fills it in, or takes it away when there is nothing to report.
    func beginPSDReading(title: String, confirmTitle: String) {
        guard confirmConversions == nil else { return }
        conversionCancelled = false
        conversionRequest = PSDConversionRequest(title: title, confirmTitle: confirmTitle, conversions: [], isReading: true)
        showsConversionSheet = true
    }
    func finishPSDReading(_ conversions: [PSDConversion]) async -> Bool {
        if let confirmConversions {
            if conversions.isEmpty { return true }
            return await confirmConversions(conversions)
        }
        if conversionCancelled { endPSDReading(); return false }
        guard !conversions.isEmpty else { endPSDReading(); return true }
        return await withCheckedContinuation { continuation in
            conversionContinuation = continuation
            conversionRequest?.conversions = conversions
            conversionRequest?.isReading = false
        }
    }
    /// Takes the sheet away without an answer: nothing to report, or the read failed.
    func endPSDReading() {
        guard conversionContinuation == nil else { return }
        showsConversionSheet = false
        conversionRequest = nil
    }
    func confirmPSDConversions(_ conversions: [PSDConversion], title: String, confirmTitle: String) async -> Bool {
        if let confirmConversions { return await confirmConversions(conversions) }
        return await withCheckedContinuation { continuation in
            conversionContinuation = continuation
            conversionRequest = PSDConversionRequest(title: title, confirmTitle: confirmTitle, conversions: conversions)
            showsConversionSheet = true
        }
    }

    func finishConversion(_ confirmed: Bool) {
        if !confirmed, conversionRequest?.isReading == true { conversionCancelled = true }
        showsConversionSheet = false
        conversionRequest = nil
        let continuation = conversionContinuation
        conversionContinuation = nil
        continuation?.resume(returning: confirmed)
    }

    /// Opens each artboard of a Photoshop file as a document of its own; set by the workspace, which makes the tabs.
    /// Without it (no workspace), a file with artboards imports as one canvas, as one without them does.
    @ObservationIgnored var opensArtboard: ((PSDDocument, String) async -> Void)?
    /// The layer list's Export Layers as PNGs…; set by the project controller, which shows the panels.
    @ObservationIgnored var exportsLayers: (() async -> Void)?
    /// While Volumetric Light's depth model is downloading or loading, the first time it's used (`DepthModel`).
    var preparingDepth = false
    /// Set while Convert to 8-Bit ends its edit, so `keepLayerDepths` lets it make 16-bit layers 8-bit.
    @ObservationIgnored var convertsToEightBit = false

    /// One Photoshop artboard's layers as this tab's document, after the conversion report when there's anything in it.
    func importArtboard(_ parsed: PSDDocument, named name: String) async {
        do {
            beginPSDReading(title: "Open “\(name)”?", confirmTitle: "Import")
            let imported: PSDImport
            do {
                let assets = try await ImageImporter.shared.photoshopAssets(parsed)
                imported = try PSDDocumentBuilder.makeImport(parsed, assets: assets)
            } catch {
                endPSDReading()
                throw error
            }
            guard await finishPSDReading(imported.conversions) else { return }
            let startsDocument = document == nil
            try insertPhotoshop(imported, named: name)
            if startsDocument, let profile = parsed.cmykProfile { proofProfile = CMYK.adopt(profile) }
        } catch {
            importError = [importError, "\(name): \(error.localizedDescription)"].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    func insertPhotoshop(_ imported: PSDImport, named: String, centeredAt point: CGPoint? = nil) throws {
        beginEdit("Import Photoshop File")
        defer { endEdit() }
        var incoming = imported.layers
        let wrapping = document != nil
        let added = incoming.count + (wrapping ? 1 : 0)
        if (document?.layers.count ?? 0) + added > 10_000 { throw ImageImportError.tooLarge }
        if document == nil {
            document = CanvasDocument(width: imported.width, height: imported.height, layers: incoming, resolution: imported.resolution)
            viewport.fit(documentSize: document!.size)
            activeLayerID = incoming.last(where: { $0.parentID == nil })?.id ?? incoming.last?.id
            return
        }
        guard document != nil else { return }
        var group = ImageLayer(name: named, blankSize: document!.size)
        group.isGroup = true
        group.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
        if let point {
            let box = incoming.filter { !$0.isGroup }.reduce(CGRect.null) { $0.union(CGRect(origin: $1.origin, size: $1.size)) }
            if !box.isNull, !box.isInfinite, !box.isEmpty, box.origin.x.isFinite, box.origin.y.isFinite {
                let dx = point.x - box.midX, dy = point.y - box.midY
                for index in incoming.indices {
                    incoming[index].transform.origin.x += dx
                    incoming[index].transform.origin.y += dy
                }
            }
        }
        for index in incoming.indices where incoming[index].parentID == nil {
            incoming[index].parentID = group.id
        }
        self.document?.layers.append(group)
        self.document?.layers.append(contentsOf: incoming)
        if let parent = group.parentID { collapsedGroupIDs.remove(parent) }
        collapsedGroupIDs.remove(group.id)
        activeLayerID = group.id
    }

    /// `emptyLayer` starts the canvas with a selected blank "Layer 1", as File > New does.
    /// `background`: white or black fills the first layer, named Background as in Photoshop; nil leaves it transparent.
    func createDocument(width: Int, height: Int, emptyLayer: Bool = false, resolution: Double = 72, background: CGColor? = nil) {
        guard !isProjectBusy, !isImporting, (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height) else { return }
        commitTransform()
        beginEdit("New Canvas")
        defer { endEdit() }
        var document = CanvasDocument(width: width, height: height, resolution: (1...9600).contains(resolution) ? resolution : 72)
        let layer = emptyLayer ? Self.firstLayer(size: document.size, background: background) : nil
        if let layer { document.layers = [layer] }
        clearGIFTimeline()
        self.document = document
        activeLayerID = layer?.id
        renamingLayerID = nil
        viewport.fit(documentSize: document.size)
        showsNewDocument = false
    }

    /// A new canvas's layer: empty, or filled with the background color in full-size pixels, so painting on it keeps
    /// every pixel's detail.
    private static func firstLayer(size: CGSize, background: CGColor?) -> ImageLayer {
        guard let background, let context = try? BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
        else { return ImageLayer(name: "Layer 1", blankSize: size) }
        context.setFillColor(background)
        context.fill(CGRect(origin: .zero, size: size))
        guard let image = context.makeImage(), let thumbnail = try? PixelAdjust.thumbnail(of: image)
        else { return ImageLayer(name: "Layer 1", blankSize: size) }
        var layer = ImageLayer(name: "Background", blankSize: size)
        layer.asset = ImportedImage(image: image, thumbnail: thumbnail, name: "Background")
        return layer
    }

    func fit() {
        guard let document else { return }
        viewport.fit(documentSize: document.size, enlarging: true)
    }

    func zoom(to value: CGFloat, anchor: CGPoint? = nil) {
        guard let document else { return }
        viewport.setZoom(value, anchoredAt: anchor ?? viewport.center, documentSize: document.size)
        refreshCameraRawAdaptivePreview()
    }

    /// Step through stable keyboard zoom levels while keeping the viewport center fixed.
    enum PreviewZoomCommand { case zoomIn, zoomOut, fit, actual }

    func zoomKeyboard(by step: Int) {
        guard let document, step != 0 else { return }
        let target = viewport.keyboardZoomTarget(by: step)
        guard target != viewport.zoom else { return }
        viewport.setZoom(target, anchoredAt: viewport.center, documentSize: document.size)
        refreshCameraRawAdaptivePreview()
    }

    /// Keeps Camera Raw's native grade resolution tied to how large the picture is on screen.
    private func refreshCameraRawAdaptivePreview() {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return }
        do {
            try edit.applyCameraRawPreviewResolution(viewportZoom: viewport.zoom)
            updateFilter(edit.settings, preview: edit.preview)
        } catch { brushError = error.localizedDescription }
    }
}
