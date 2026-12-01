import CoreImage
import Observation
import UIKit

/// The canvas on iPad: the document drawn on the GPU, painted with Apple Pencil or a finger, and moved and zoomed with
/// two fingers. The tools themselves are the editor's own (`EditorSession`); this view turns touches into their
/// document coordinates, as the Mac's `CanvasView` does with the mouse.
final class PadCanvasView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate, UIPointerInteractionDelegate {
    let session: EditorSession
    /// Whether a finger paints, as `DrawingInput` says: once Apple Pencil turns up, fingers can move the canvas instead.
    var fingerPaints = true
    /// Whether Apple Pencil's pressure reaches the brush, as `DrawingInput` says: only in Pressure Sensitivity.
    var followsPressure = false
    /// Apple Pencil touched the canvas, hovered over it, or was tapped or squeezed; true when it touched reporting its
    /// force.
    var pencilSeen: (Bool) -> Void = { _ in }
    /// The modifier keys a touch or the pointer came with, which the window holds.
    var keysSeen: (UIKeyModifierFlags) -> Void = { _ in }
    /// The pressure under the stroke going on, handed on once a frame for the Brush bar to show.
    let strokePressure = StrokePressure()
    /// Whether an editor's drag on the canvas is moving, for the editor to make way.
    let editDrag = EditDrag()
    private let surface = MetalCanvasView(frame: .zero)
    private(set) lazy var overlayView = PadOverlayView(session: session)
    /// What touches do with the tools, all but the Hand, and with Clone Stamp's source.
    private(set) lazy var input: PadCanvasInput = {
        let input = PadCanvasInput(session: session)
        input.overlayChanged = { [weak self] in
            guard let self else { return }
            self.overlayView.textBox = self.input.textBox
            self.overlayView.setNeedsDisplay()
        }
        input.textOpened = { [weak self] point in self?.openedText(at: point) }
        input.sampleChanged = { [weak self] sample in
            guard let self else { return }
            guard let sample else { sampleRing.isHidden = true; return }
            // The ring shows the color under the touch against the one it replaces, as the finger hides the pixel.
            sampleRing.original = sample.original
            sampleRing.sampled = sample.color
            if session.showsSampleRing { sampleRing.show(at: sample.point) }
        }
        return input
    }()
    /// The text being typed, while there is some, over the canvas and its overlays.
    private(set) var textEditor: PadTextEditor?
    private let sampleRing = SampleRingView()
    private lazy var compositor = PadCanvasCompositor(session: session)
    private var displayLink: CADisplayLink?
    private var needsRender = true
    /// What waits for the next frame to be drawn.
    private var nextFrame: [@Sendable () -> Void] = []
    /// What waits for the next frame to go on screen, and how many frames in a row found no drawable for it.
    private var nextFrameShown: [() -> Void] = []
    private var unshownFrames = 0

    /// The touch drawing or dragging with the current tool, and what it's doing.
    private var activeTouch: UITouch?
    private enum Drag {
        /// A tool, or Clone Stamp's source, which `input` follows.
        case tool
        case pan(CGPoint)
        /// Hue/Saturation's eyedropper or targeted adjustment.
        case hue
        /// One of Levels' eyedroppers.
        case levels
        /// Color Range's eyedroppers.
        case colorRange
        /// An end of Progressive Blur's line: its end, or its start.
        case progressive(end: Bool)
    }
    /// Where a targeted adjustment's drag began, in the view.
    private var hueTargetStart: CGPoint?
    private var drag: Drag?
    private var pinchStart: (zoom: CGFloat, anchor: CGPoint)?
    private var panLast: CGPoint?
    /// Where the brush is over the canvas, for the brush cursor: Apple Pencil or a finger touching with a brush, and
    /// the pointer or Apple Pencil hovering; with the keys held as they do.
    private var touchPointer: CGPoint?
    private var touchKeys: UIKeyModifierFlags = []
    private var hoverPointer: CGPoint?
    private var hoverKeys: UIKeyModifierFlags = []
    private lazy var clonePreview = ClonePreview(session: session)
    private lazy var pointerInteraction = UIPointerInteraction(delegate: self)
    private var pointerHidden = false
    /// Whether Space is held down, so a touch moves the canvas whatever the tool, as on the Mac. The window sets it from
    /// the keyboard.
    var spaceHeld = false {
        didSet {
            guard spaceHeld != oldValue else { return }
            synchronizeBrushCursor()
            spaceChanged(spaceHeld)
        }
    }
    /// Space held down or let go, which the tool rail shows.
    var spaceChanged: (Bool) -> Void = { _ in }

    /// The gray around the canvas, black when the canvas is shown alone (View › Toggle Fullscreen), as on the Mac.
    static func surround(_ session: EditorSession) -> CGFloat { session.canvasOnly ? 0 : 0.105 }
    /// Follows whether the canvas is shown alone.
    func showSurround() { backgroundColor = UIColor(white: Self.surround(session), alpha: 1) }

    init(session: EditorSession) {
        self.session = session
        super.init(frame: .zero)
        backgroundColor = UIColor(white: Self.surround(session), alpha: 1)
        isMultipleTouchEnabled = true
        addSubview(surface)
        addSubview(overlayView)
        addSubview(sampleRing)
        compositor.needsRedraw = { [weak self] in self?.setNeedsRender() }
        compositor.textShownTransform = { [weak self] in self?.textEditor?.shownTransform }
        session.refreshCanvasPreview = { [weak self] in self?.setNeedsRender() }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.minimumNumberOfTouches = 2
        // Three fingers are iPadOS's own: they undo and redo, through the window's undo manager.
        pan.maximumNumberOfTouches = 2
        // A trackpad's two-finger scroll moves the canvas too.
        pan.allowedScrollTypesMask = .continuous
        for gesture in [pinch, pan] as [UIGestureRecognizer] {
            // Fingers and a trackpad move the canvas; Apple Pencil only paints.
            gesture.allowedTouchTypes = [UITouch.TouchType.direct.rawValue, UITouch.TouchType.indirectPointer.rawValue].map { NSNumber(value: $0) }
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        addInteraction(UIPencilInteraction(delegate: self))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        addInteraction(pointerInteraction)
        isAccessibilityElement = true
        accessibilityLabel = "Canvas"
        accessibilityIdentifier = "editorCanvas"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        setNeedsRender()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.frame = bounds
        overlayView.frame = bounds
        let scale = traitCollection.displayScale
        // After the layout pass, as the Mac canvas does: the viewport is observed, and the window is mid-layout here.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.session.viewport.viewSize != self.bounds.size || self.session.viewport.backingScale != scale else { return }
            self.session.viewport.resize(to: self.bounds.size, backingScale: scale, documentSize: self.session.document?.size)
            self.setNeedsRender()
        }
    }

    func setNeedsRender() {
        needsRender = true
        displayLink?.isPaused = false
    }

    /// Runs `action` once the canvas's next frame is drawn, on a thread of Metal's.
    func afterNextFrame(_ action: @escaping @Sendable () -> Void) {
        nextFrame.append(action)
        setNeedsRender()
    }

    /// Runs `action` on the main thread as the canvas's next frame is handed to Core Animation, in the transaction that
    /// puts it on screen (the canvas presents with the transaction), so what `action` changes in the interface lands
    /// with the frame. A canvas that finds no drawable three frames running goes on without one, so nothing waits for
    /// good.
    func whenNextFrameShows(_ action: @escaping () -> Void) {
        nextFrameShown.append(action)
        setNeedsRender()
    }

    deinit { displayLink?.invalidate() }

    /// What the display link calls, which holds the canvas weakly: a link keeps its target until it's invalidated, and a
    /// window let go of with the canvas in it never takes it out, so the canvas, its project and its textures stayed for
    /// good.
    private final class DisplayLinkTarget: NSObject {
        weak var canvas: PadCanvasView?
        init(_ canvas: PadCanvasView) { self.canvas = canvas }
        @objc func tick() { canvas?.tick() }
    }

    private func tick() {
        guard needsRender else { displayLink?.isPaused = true; return }
        needsRender = false
        render()
    }

    /// Whether the frame is dithered on its way to the screen: a 16-bit or HDR layer has tones between the screen's
    /// 8-bit levels, rounded with a fine noise rather than into bands (`GPUCanvasRenderer.present`), whichever pixels
    /// the canvas draws it from.
    var dithersFrame: Bool { session.document?.layers.contains { $0.asset?.deep != nil } ?? false }

    /// Draws the frame, and asks for the next one when anything it read from the session changes. The display link
    /// calls it; tests call it to draw a frame without one.
    func render() {
        // Once a frame, as the stroke is drawn: none while there's no stroke, and none again once it lifts.
        strokePressure.value = session.brushStroke == nil ? nil : session.brushPressure
        guard let renderer = GPUCanvasRenderer.shared else { return }
        surface.fit(scale: session.viewport.backingScale)
        let size = surface.metalLayer.drawableSize
        let frame = withObservationTracking {
            // Painting changes tiles inside the stroke; the revision is what says so.
            _ = session.brushRevision
            // The text editor first: the canvas draws the text being typed where the editor shows it.
            synchronizeTextEditor()
            synchronizeBrushCursor()
            return session.document.flatMap { compositor.frame($0, renderer: renderer, size: size) }
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.setNeedsRender() }
        }
        let white = Self.surround(session)
        let backdrop = CIImage(color: CIColor(red: white, green: white, blue: white)).cropped(to: CGRect(origin: .zero, size: size))
        let presented = renderer.present(frame ?? backdrop, in: surface.metalLayer, dither: dithersFrame, drawn: nextFrame)
        nextFrame = []
        guard !nextFrameShown.isEmpty else { return }
        if presented || unshownFrames >= 2 {
            let shown = nextFrameShown
            nextFrameShown = []
            unshownFrames = 0
            shown.forEach { $0() }
        } else {
            unshownFrames += 1
            setNeedsRender()
        }
    }

    // MARK: The keyboard

    /// The editor's last request for the keyboard, and whether it had a project when it last looked.
    private var focusRequest = 0
    private var hadDocument = false

    /// Takes the keyboard when the editor asks for it, as a field of a tool's bar is done with it, and when a project
    /// appears, as the Mac's canvas does: text being typed takes it instead, so typing and ⌘Return still reach it.
    /// Not while a dialog or sheet is over the window, which keeps it; an editor's popover, which the canvas works
    /// beside, doesn't count.
    func consumeFocusRequest(_ request: Int, hasDocument: Bool) {
        let appeared = hasDocument && !hadDocument
        hadDocument = hasDocument
        guard request != focusRequest || appeared else { return }
        focusRequest = request
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            let presented = window.rootViewController?.presentedViewController
            guard presented == nil || presented is AdjustmentEditorController || presented?.isBeingDismissed == true else { return }
            if let text = textEditor?.textView, session.textDraft != nil { text.becomeFirstResponder() } else { becomeFirstResponder() }
        }
    }

    // MARK: Text

    /// Lays the editor over the text being typed, making it when typing starts and taking it away when it ends.
    func synchronizeTextEditor() {
        guard let draft = session.textDraft else {
            guard let editor = textEditor else { return }
            let hadFocus = editor.textView.isFirstResponder
            editor.removeFromSuperview()
            textEditor = nil
            if hadFocus { becomeFirstResponder() }
            return
        }
        let editor = textEditor ?? {
            let editor = PadTextEditor(session: session)
            editor.changed = { [weak self] in self?.setNeedsRender() }
            addSubview(editor)
            textEditor = editor
            return editor
        }()
        editor.synchronize(draft)
    }

    /// Text opened by a touch at `point`: the editor laid over it now, the caret where the touch came down.
    private func openedText(at point: CGPoint) {
        synchronizeTextEditor()
        guard let editor = textEditor else { return }
        editor.placeCaret(at: editor.textView.convert(point, from: self))
        setNeedsRender()
    }

    // MARK: Brush cursor

    /// The brush cursor, as the Mac's canvas shows it with a brush in hand: the brush's circle where Apple Pencil or a
    /// finger touches, or the pointer hovers, around a crosshair. Clone Stamp, once it has a source, shows no crosshair
    /// in its circle: its crosshair stays on the source, and between strokes the circle shows what a stroke there would
    /// stamp. Holding Option, or setting the source, brings the crosshair back.
    func synchronizeBrushCursor() {
        let tool = session.tool
        let brushes = showsBrush
        if pointerHidden != brushes {
            pointerHidden = brushes
            pointerInteraction.invalidate()
        }
        guard brushes, let document = session.document else {
            overlayView.brushCursor = nil
            return
        }
        let pointer = touchPointer ?? hoverPointer
        let brush = pointer.map { session.viewport.documentPoint(from: $0, documentSize: document.size) }
        let diameter = session.brushStroke?.settings.diameter ?? session.brushSettings.diameter
        let picking = heldKeys.contains(.alternate) || input.isDraggingSource
        let cloning = tool == .cloneStamp && session.cloneSource != nil && !picking
        var preview: CGImage?
        if cloning, session.brushStroke == nil, let brush, let offset = session.cloneStrokeOffset(at: brush) {
            preview = clonePreview.image(center: CGPoint(x: brush.x + offset.width, y: brush.y + offset.height),
                                         diameter: diameter, document: document)
        }
        overlayView.brushCursor = PadOverlayView.BrushCursor(
            point: pointer, diameter: max(1, diameter * session.viewport.pointsPerPixel), crosshair: !cloning,
            sample: input.cloneSourceMark(brush: brush).map { session.viewport.viewPoint(from: $0, documentSize: document.size) },
            preview: preview, previewOpacity: session.brushSettings.opacity,
            tip: preview == nil ? nil : clonePreview.tip(diameter: diameter, hardness: session.brushSettings.hardness))
    }

    /// The modifier keys held changing to `keys` with nothing moving: the brush cursor and a drag follow them at once,
    /// as on the Mac.
    func keysChanged(_ keys: UIKeyModifierFlags) {
        if touchPointer != nil { touchKeys = keys } else { hoverKeys = keys }
        // Color Range's eyedropper a touch will use lights up while Shift or Option is held, as on the Mac.
        session.colorRange?.held = keys.contains(.alternate) ? .remove : keys.contains(.shift) ? .add : nil
        synchronizeBrushCursor()
        input.keysChanged(keys)
        setNeedsRender()
    }
    /// The pointer, or Apple Pencil, hovering at `point` with `keys` held, or gone from over the canvas.
    func hover(at point: CGPoint?, keys: UIKeyModifierFlags = []) {
        if point != nil { keysSeen(keys) }
        hoverPointer = point
        hoverKeys = keys
        synchronizeBrushCursor()
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        // Only Apple Pencil hovers above the screen; a pointer is on it.
        if gesture.zOffset > 0 { pencilSeen(false) }
        switch gesture.state {
        case .began, .changed: hover(at: gesture.location(in: self), keys: gesture.modifierFlags)
        default: hover(at: nil)
        }
    }

    /// With a brush in hand the pointer hides over the canvas: the brush cursor's crosshair stands in for it, as the
    /// Mac's crosshair pointer does in the brush's circle.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        showsBrush ? .hidden() : nil
    }

    /// The keys held with the touch, or with the pointer.
    private var heldKeys: UIKeyModifierFlags { touchPointer == nil ? hoverKeys : touchKeys }
    /// Whether the brush's circle shows rather than the pointer: with a brush in hand, unless Space is held, which moves
    /// the canvas, or Option, with which the Brush, Spot Healing and the Gradient sample a color, as on the Mac.
    private var showsBrush: Bool {
        let tool = session.tool
        return tool.isBrushTool && !spaceHeld
            && !(heldKeys.contains(.alternate) && tool.samplesColorWithOption && session.brushStroke == nil)
    }

    // MARK: Touches

    /// Whether a one-finger touch moves the canvas rather than using the tool: always with the Hand or with Space held,
    /// as on the Mac, and, once Apple Pencil has painted, with the tools that paint or draw, as in other iPad painting
    /// apps. A finger still moves layers, selects, crops, picks colors and zooms, and samples a color with `option`
    /// held, as it sets Clone Stamp's source.
    static func touchMovesCanvas(tool: NavigationTool, pencil: Bool, fingerPaints: Bool, spaceHeld: Bool = false,
                                 option: Bool = false) -> Bool {
        if tool == .hand || spaceHeld { return true }
        if option, tool.samplesColorWithOption { return false }
        return !pencil && !fingerPaints && (tool.isBrushTool || tool == .gradient || tool == .shape)
    }

    /// Touched, the canvas takes the keyboard and the edit menu's commands from a field that had them, as the Mac's
    /// canvas takes the focus back; undo and redo, the system's three-finger gestures among them, reach the window's
    /// undo manager through it.
    override var canBecomeFirstResponder: Bool { true }
    /// A field or the text being typed taking the keyboard takes Space's coming up with it, so Space is let go, as the
    /// Mac's canvas lets it go.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { spaceHeld = false }
        return resigned
    }

    /// The force Apple Pencil came down with, and when: while a sample still reports it, estimated, it's UIKit's
    /// placeholder, not a real force (`PadCanvasInput.placeholderPressure`).
    private var touchDown: (force: CGFloat, time: TimeInterval)?
    /// The stroke's estimates waiting for UIKit to refine them, until the first refinement comes (`refined`): before it,
    /// an estimate under the placeholder is still settling down from it.
    private var awaitingRefinement: Set<NSNumber> = []
    private var refined = false
    /// Begins a stroke held for a real force once it has waited `PadCanvasInput.longestHold` with the tip still.
    private var holdEnd: Task<Void, Never>?

    /// Whether an editor is open, an effect's panel as any other, so the canvas only moves and zooms: the edit holds the
    /// layers, as an adjustment's does on the Mac.
    var editHoldsTheLayers: Bool {
        session.levels != nil || session.hueSaturation != nil || session.filterEdit != nil || session.effectsEditing != nil
            || session.colorRange != nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Any touch lets go of a selected effect, as a click on the Mac's canvas does.
        session.effectSelection = nil
        if !isFirstResponder { becomeFirstResponder() }
        guard activeTouch == nil, let touch = touches.first, event?.allTouches?.count == 1,
              session.document != nil, !session.isProjectBusy, !session.isImporting else { return }
        if touch.type == .pencil { pencilSeen(touch.maximumPossibleForce > 0) }
        let tool = session.tool
        let point = touch.location(in: self)
        let keys = event?.modifierFlags ?? []
        keysSeen(keys)
        let adjusting = editHoldsTheLayers
        let paints = !Self.touchMovesCanvas(tool: tool, pencil: touch.type == .pencil, fingerPaints: fingerPaints, spaceHeld: spaceHeld,
                                            option: keys.contains(.alternate))
        if tool == .cloneStamp, !spaceHeld, !adjusting, input.beginSourceDrag(at: point, keys: keys, paints: paints) {
            // Clone Stamp's source, set where the touch lands or moved by its crosshair, by a finger as by Apple Pencil.
            activeTouch = touch
            drag = .tool
            (touchPointer, touchKeys) = (point, keys)
        } else if progressiveDragBegan(at: point) {
            activeTouch = touch
            drag = .progressive(end: progressiveEnd)
        } else if levelsSamplingBegan(at: point) {
            activeTouch = touch
            drag = .levels
        } else if colorRangeSamplingBegan(at: point, keys: keys) {
            activeTouch = touch
            drag = .colorRange
        } else if hueSamplingBegan(at: point) {
            activeTouch = touch
            drag = .hue
        } else if !paints {
            activeTouch = touch
            drag = .pan(point)
        } else if adjusting, tool != .zoom {
            return
        } else if PadCanvasInput.handles(tool) {
            touchDown = touch.type == .pencil ? (touch.force, touch.timestamp) : nil
            (awaitingRefinement, refined) = ([], false)
            noteEstimate(touch)
            guard input.began(at: point, keys: keys, tapCount: touch.tapCount, pressure: pressure(of: touch),
                              placeholder: followsPressure && isPlaceholder(touch)) else { return }
            activeTouch = touch
            drag = .tool
            if input.isHoldingStroke {
                holdEnd = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(PadCanvasInput.longestHold))
                    guard !Task.isCancelled, let self else { return }
                    input.beginHeldStroke()
                    setNeedsRender()
                }
            }
            if input.isPainting { (touchPointer, touchKeys) = (point, keys) }
        }
        setNeedsRender()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch), let drag else { return }
        keysSeen(event?.modifierFlags ?? [])
        if touchPointer != nil { (touchPointer, touchKeys) = (touch.location(in: self), event?.modifierFlags ?? []) }
        switch drag {
        case .tool:
            // Apple Pencil reports up to 240 points a second; the display shows every fourth. All of them go into a
            // stroke.
            let samples = input.isPainting ? event?.coalescedTouches(for: touch) ?? [touch] : [touch]
            for sample in samples {
                noteEstimate(sample)
                if input.isHoldingStroke, let touchDown, sample.timestamp - touchDown.time >= PadCanvasInput.longestHold {
                    input.beginHeldStroke()
                }
                input.moved(to: sample.location(in: self), keys: event?.modifierFlags ?? [], pressure: pressure(of: sample),
                            placeholder: followsPressure && isPlaceholder(sample))
            }
        case .pan(let last):
            let point = touch.location(in: self)
            session.viewport.translate(by: CGSize(width: point.x - last.x, height: point.y - last.y))
            self.drag = .pan(point)
        case .hue:
            hueTargetMoved(to: touch.location(in: self), keys: event?.modifierFlags ?? [])
        case .progressive:
            progressiveDragMoved(to: touch.location(in: self), keys: event?.modifierFlags ?? [])
        case .levels, .colorRange:
            break
        }
        setNeedsRender()
    }

    /// What `touch` presses with. Its force is the first estimate UIKit gives: the engine appends sample by sample, so a
    /// refined force, a few samples later, would mean painting over what's already down.
    private func pressure(of touch: UITouch) -> CGFloat? {
        Self.pressure(type: touch.type, force: touch.force, maximumPossibleForce: touch.maximumPossibleForce,
                      followsPressure: followsPressure, placeholder: isPlaceholder(touch))
    }

    /// Whether `touch`'s force is UIKit's placeholder, or an estimate still settling down from it.
    private func isPlaceholder(_ touch: UITouch) -> Bool {
        guard touch.type == .pencil, let touchDown else { return false }
        return Self.isPlaceholder(force: touch.force, estimated: touch.estimatedPropertiesExpectingUpdates.contains(.force),
                                  touchDownForce: touchDown.force, refined: refined)
    }

    /// Keeps `touch`'s estimate, if UIKit will refine it, to know when the first refinement comes.
    private func noteEstimate(_ touch: UITouch) {
        guard touch.type == .pencil, !refined, touch.estimatedPropertiesExpectingUpdates.contains(.force),
              let index = touch.estimationUpdateIndex else { return }
        awaitingRefinement.insert(index)
    }

    /// Whether a force is UIKit's placeholder for a Pencil that came down with `touchDownForce`: still estimated, and
    /// just that force; or, until UIKit's first refinement of the stroke (`refined`), an estimate under it. Those
    /// settle down from the placeholder toward the real force over the next 50–80 ms, so a light stroke's first
    /// estimates, 0.2–0.33 where it refines to 0.06–0.16, would still paint its head heavier than its line.
    static func isPlaceholder(force: CGFloat, estimated: Bool, touchDownForce: CGFloat, refined: Bool = false) -> Bool {
        estimated && (force == touchDownForce || (!refined && force < touchDownForce))
    }

    /// What a touch of `type` pressing with `force` hands the brush: Apple Pencil's pressure only in Pressure
    /// Sensitivity (`followsPressure`), and no more than `PadCanvasInput.placeholderPressure` while the force is UIKit's
    /// placeholder; in the other modes nothing, so it paints at full pressure, as a finger does.
    static func pressure(type: UITouch.TouchType, force: CGFloat, maximumPossibleForce: CGFloat, followsPressure: Bool,
                         placeholder: Bool = false) -> CGFloat? {
        guard followsPressure,
              let pressure = PadCanvasInput.pressure(type: type, force: force, maximumPossibleForce: maximumPossibleForce)
        else { return nil }
        return placeholder ? min(pressure, PadCanvasInput.placeholderPressure) : pressure
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        if !refined, touches.contains(where: { $0.estimationUpdateIndex.map(awaitingRefinement.contains) == true }) {
            (awaitingRefinement, refined) = ([], true)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        keysSeen(event?.modifierFlags ?? [])
        finishDrag(at: touch, cancelled: false, keys: event?.modifierFlags ?? [])
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finishDrag(at: touch, cancelled: true, keys: event?.modifierFlags ?? [])
    }

    private func finishDrag(at touch: UITouch, cancelled: Bool, keys: UIKeyModifierFlags) {
        defer {
            activeTouch = nil
            drag = nil
            holdEnd?.cancel()
            holdEnd = nil
            touchDown = nil
            (awaitingRefinement, refined) = ([], false)
            (touchPointer, touchKeys) = (nil, [])
            setNeedsRender()
        }
        switch drag {
        case .tool:
            // A second finger coming down to zoom takes the canvas back, and what the touch was doing with it.
            if cancelled { input.cancelled() }
            else { input.ended(at: touch.location(in: self), keys: keys, tapCount: touch.tapCount) }
        case .hue:
            hueTargetEnded(cancelled: cancelled)
        case .levels:
            levelsSamplingEnded(cancelled: cancelled)
        case .colorRange:
            colorRangeSamplingEnded(cancelled: cancelled)
        case .progressive:
            progressiveDragEnded(cancelled: cancelled)
        case .pan, nil:
            break
        }
    }

    // MARK: Progressive Blur's line

    /// The overlay's reading of Progressive Blur's line, in the view.
    private lazy var lineOverlay = CanvasOverlay(session: session)
    /// Which end of Progressive Blur's line a drag moves: its end, or its start.
    private var progressiveEnd = true
    /// The line as it was before the drag going on, its start and end, to put back if a pinch takes the drag.
    private var lineBefore: (start: CGPoint?, end: CGPoint?)?

    /// Progressive Blur's line takes a touch on the canvas while its editor is open, as a click on the Mac's does, unless
    /// Space is held to move the canvas: a touch near an end grabs it, its end first, and anywhere else starts a new line
    /// there, sharp where it starts. Whether this one, at `point`, was taken.
    func progressiveDragBegan(at point: CGPoint) -> Bool {
        guard let edit = session.filterEdit, edit.kind == .progressiveBlur, !spaceHeld, let document = session.document else { return false }
        lineBefore = (edit.settings.progressiveStart, edit.settings.progressiveEnd)
        if let line = lineOverlay.progressiveLine {
            if hypot(point.x - line.end.x, point.y - line.end.y) <= PadCanvasInput.reach {
                progressiveEnd = true
                return true
            }
            if hypot(point.x - line.start.x, point.y - line.start.y) <= PadCanvasInput.reach {
                progressiveEnd = false
                return true
            }
        }
        let pixel = session.viewport.documentPoint(from: point, documentSize: document.size)
        session.moveProgressiveBlur(start: pixel, end: pixel)
        progressiveEnd = true
        return true
    }

    /// The end grabbed follows the touch, held to 45° steps about the other with Shift, as on the Mac.
    func progressiveDragMoved(to point: CGPoint, keys: UIKeyModifierFlags) {
        guard let settings = session.filterEdit?.settings, let document = session.document else { return }
        var pixel = session.viewport.documentPoint(from: point, documentSize: document.size)
        if keys.contains(.shift), let anchor = progressiveEnd ? settings.progressiveStart : settings.progressiveEnd {
            pixel = GradientEdit.constrained(pixel, around: anchor)
        }
        session.moveProgressiveBlur(start: progressiveEnd ? nil : pixel, end: progressiveEnd ? pixel : nil)
        editDrag.moving = true
        setNeedsRender()
    }

    /// The drag is over: let go, the line stays as it's been dragged; taken by a second finger, to zoom or move the
    /// canvas, it's put back as it was, since the first finger of a pinch landing away from the ends began a new line.
    func progressiveDragEnded(cancelled: Bool) {
        editDrag.moving = false
        defer { lineBefore = nil }
        guard cancelled, let before = lineBefore, let edit = session.filterEdit, edit.kind == .progressiveBlur else { return }
        var settings = edit.settings
        settings.progressiveStart = before.start
        settings.progressiveEnd = before.end
        session.updateFilter(settings, preview: edit.preview)
        setNeedsRender()
    }

    // MARK: Color Range's and Hue/Saturation's eyedroppers

    /// Color Range's eyedroppers take a touch on the canvas, as a click on the Mac's does, unless Space is held to move
    /// the canvas: whether this one, at `point`, was taken. Shift adds the color and Option takes it away, whichever
    /// eyedropper is chosen.
    func colorRangeSamplingBegan(at point: CGPoint, keys: UIKeyModifierFlags) -> Bool {
        guard let edit = session.colorRange, !spaceHeld, let document = session.document else { return false }
        colorRangeBefore = (edit.include, edit.exclude)
        let pixel = session.viewport.documentPoint(from: point, documentSize: document.size)
        session.sampleColorRange(at: pixel, shift: keys.contains(.shift), option: keys.contains(.alternate))
        return true
    }

    /// The colors Color Range had picked before the touch going on, to put back if a pinch takes it.
    private var colorRangeBefore: (include: [UInt8], exclude: [UInt8])?

    /// The touch is over: let go, the color stays picked; taken by a second finger, to zoom or move the canvas, the colors
    /// picked before are put back, and the selection they make, or the one there was if none were.
    func colorRangeSamplingEnded(cancelled: Bool) {
        defer { colorRangeBefore = nil }
        guard cancelled, let before = colorRangeBefore, let edit = session.colorRange else { return }
        (edit.include, edit.exclude) = before
        session.updateColorRange()
    }

    /// Hue/Saturation's eyedroppers and targeted adjustment take a touch on the canvas, as a click on the Mac's does,
    /// unless Space is held to move the canvas: whether this one, at `point`, was taken.
    func hueSamplingBegan(at point: CGPoint) -> Bool {
        guard let edit = session.hueSaturation, !spaceHeld, session.hueSampleMode != nil || session.hueTargeting,
              let document = session.document else { return false }
        hueBefore = edit.settings
        let pixel = session.viewport.documentPoint(from: point, documentSize: document.size)
        if session.hueSampleMode != nil {
            session.sampleHueRange(at: pixel)
        } else if session.beginHueTargeting(at: pixel) {
            hueTargetStart = point
        }
        return true
    }

    /// A targeted adjustment's drag: right raises its color's saturation and left lowers it, or its hue with ⌘ held.
    func hueTargetMoved(to point: CGPoint, keys: UIKeyModifierFlags) {
        guard let start = hueTargetStart else { return }
        session.dragHueTargeting(byViewDelta: point.x - start.x, adjustsHue: keys.contains(.command))
        editDrag.moving = true
    }

    /// The touch is over: let go, Hue/Saturation keeps what it did; taken by a second finger, to zoom or move the canvas,
    /// it's put back as it was, since a pinch's first finger picked a range, or set one's band, where it landed.
    func hueTargetEnded(cancelled: Bool = false) {
        editDrag.moving = false
        defer { hueBefore = nil }
        if hueTargetStart != nil {
            hueTargetStart = nil
            session.endHueTargeting()
        }
        guard cancelled, let before = hueBefore, let edit = session.hueSaturation else { return }
        session.updateHueSaturation(before, preview: edit.preview)
    }

    /// Hue/Saturation's settings before the touch going on, to put back if a pinch takes it.
    private var hueBefore: HueSaturationSettings?
    /// Levels' settings before the touch going on, to put back if a pinch takes it.
    private var levelsBefore: LevelsSettings?

    /// Levels' armed eyedropper takes a touch on the image, as a click on the Mac's does, unless Space is held to move the
    /// canvas: whether this one, at `point`, was taken. The level is set from the color there as the touch lands.
    func levelsSamplingBegan(at point: CGPoint) -> Bool {
        guard let edit = session.levels, edit.sampleMode != nil, !spaceHeld, let document = session.document else { return false }
        levelsBefore = edit.settings
        session.sampleLevels(at: session.viewport.documentPoint(from: point, documentSize: document.size))
        return true
    }

    /// The touch is over: let go, the level stays as sampled; taken by a second finger, to zoom or move the canvas, the
    /// levels are put back as they were.
    func levelsSamplingEnded(cancelled: Bool) {
        defer { levelsBefore = nil }
        guard cancelled, let before = levelsBefore, let edit = session.levels else { return }
        session.updateLevels(before, preview: edit.preview)
    }

    // MARK: Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// A hand resting on the screen while Apple Pencil paints doesn't take the canvas away from the stroke, and three
    /// fingers are left to iPadOS's undo and redo.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if input.isPainting, activeTouch?.type == .pencil { return false }
        return gestureRecognizer.numberOfTouches <= 2
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        let anchor = gesture.location(in: self)
        switch gesture.state {
        case .began:
            pinchStart = (session.viewport.zoom, anchor)
        case .changed:
            guard let start = pinchStart else { return }
            session.zoom(to: start.zoom * gesture.scale, anchor: anchor)
        default:
            pinchStart = nil
        }
        setNeedsRender()
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.translation(in: self)
        switch gesture.state {
        case .began:
            panLast = point
        case .changed:
            guard let last = panLast else { return }
            session.viewport.translate(by: CGSize(width: point.x - last.x, height: point.y - last.y))
            panLast = point
        default:
            panLast = nil
        }
        setNeedsRender()
    }

    // MARK: Apple Pencil

    /// A double tap (or squeeze) on Apple Pencil switches between painting and erasing, as the system setting suggests.
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        pencilSeen(false)
        guard UIPencilInteraction.preferredTapAction == .switchEraser || UIPencilInteraction.preferredTapAction == .switchPrevious
        else { return }
        if session.tool != .brush { session.selectTool(.brush) }
        session.brushMode = session.brushMode == .paint ? .erase : .paint
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        pencilSeen(false)
    }
}
