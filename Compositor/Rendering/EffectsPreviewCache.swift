import AppKit

/// Canvas-only previews. Full-resolution export continues to use LayerEffectsRenderer.render on its worker.
/// A single worker and a fixed pixel budget keep slider drags off the UI thread. A preview superseded before it
/// starts is skipped; one already rendering finishes and is shown, so a drag keeps the canvas moving.
@MainActor
final class EffectsPreviewCache {
    nonisolated private final class Request: @unchecked Sendable {
        let id = UUID()
        let image: CGImage
        let mask: CGImage?
        let maskSource: CGImage?
        let placement: LayerTransform?
        let transform: LayerTransform
        let effects: LayerEffects
        let sideLimit: Int
        /// Made from a color or filter preview's pixels (see `preview`).
        var followsPreview = false
        private let lock = NSLock()
        private var cancelled = false
        private var started = false
        init(image: CGImage, mask: CGImage?, maskSource: CGImage?, placement: LayerTransform?, transform: LayerTransform, effects: LayerEffects, sideLimit: Int) {
            self.image = image; self.mask = mask; self.maskSource = maskSource
            self.placement = placement; self.transform = transform; self.effects = effects; self.sideLimit = sideLimit
        }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        /// Marks the request as rendering, unless it was cancelled first.
        func begin() -> Bool { lock.lock(); defer { lock.unlock() }; started = !cancelled; return started }
        /// Cancels the request if it hasn't started rendering, and says whether it was stopped.
        func cancelIfWaiting() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if !started { cancelled = true }
            return cancelled
        }
        /// Whether this request's result can stand in for `other`'s while that one renders: the same pixels and mask,
        /// so only the settings differ.
        func standsIn(for other: Request) -> Bool {
            image === other.image && maskSource === other.maskSource && placement == other.placement
                && (maskSource == nil || transform == other.transform) && sideLimit == other.sideLimit
        }
        func matches(_ other: Request) -> Bool {
            // Effects are rendered in layer pixels; moving, scaling or rotating the layer
            // only changes where the cached image is drawn. An independently placed mask
            // is the exception: its coverage must be resampled when either transform changes.
            let sameMaskGeometry = maskSource == nil && other.maskSource == nil
                || (placement == nil && other.placement == nil)
                || (placement == other.placement && transform == other.transform)
            return image === other.image && maskSource === other.maskSource && sameMaskGeometry
                && effects == other.effects && sideLimit == other.sideLimit
        }
    }
    nonisolated private struct Result: @unchecked Sendable {
        let image: CGImage
        let inset: CGFloat
        /// Set only on a seeded result: where that image belongs on the document, which an inset can't express
        /// when the layer's own box was cropped as well as warped.
        var placement: LayerTransform? = nil
    }
    private struct Entry {
        let request: Request
        var result: Result?
        /// Whether `result` is this request's own, rather than an earlier one standing in for it.
        var settled = false
    }
    nonisolated private static let worker = DispatchQueue(label: "com.compositor.effects-preview", qos: .userInitiated)
    private var entries: [UUID: Entry] = [:]
    /// A few recent finished previews per layer, newest last. Undo and redo put a layer's earlier pixels back, and
    /// the effects for them are taken from here instead of blinking off while they're rendered again.
    private var recent: [UUID: [Entry]] = [:]
    private static let recentPerLayer = 3
    /// A result handed in from elsewhere — the effects warped with a distortion as it is applied — shown until the
    /// worker has rendered the layer's new pixels, so the effects don't blink off for a frame.
    private var seeds: [UUID: Result] = [:]
    private var sideLimit = 1536

    /// Shows `image` at `placement` for a layer until a fresh preview is ready.
    func seed(_ id: UUID, image: CGImage, placement: LayerTransform) {
        // Whatever is being rendered is for the pixels this replaces, and landing later would drop the seed.
        entries.removeValue(forKey: id)?.request.cancel()
        seeds[id] = Result(image: image, inset: 0, placement: placement)
    }

    /// Effects for a layer being painted, from the pixels the stroke has so far. Keyed by the stroke's revision:
    /// the last result stays on screen while the next one renders, so the effects never blink off mid-stroke.
    /// What is already rendered for a layer, without asking for anything new.
    func rendered(_ id: UUID) -> (image: CGImage, inset: CGFloat, placement: LayerTransform?)? {
        (entries[id]?.result ?? seeds[id]).map { ($0.image, $0.inset, $0.placement) }
    }

    func prepare(layers: [ImageLayer]) {
        let ids = Set(layers.filter { $0.effects?.visible.isEmpty == false }.map(\.id))
        for id in Array(entries.keys) where !ids.contains(id) { entries.removeValue(forKey: id)?.request.cancel() }
        for id in Array(seeds.keys) where !ids.contains(id) { seeds.removeValue(forKey: id) }
        for id in Array(recent.keys) where !ids.contains(id) { recent.removeValue(forKey: id) }
        // Share a ~64 MiB output budget across all effect layers. Do not evict visible layers in a
        // redraw cycle: that would repeatedly rebuild evicted previews when more layers are visible.
        sideLimit = min(1536, max(32, Int(sqrt(Double(16_777_216) / Double(max(1, ids.count))))))
    }

    /// `followsPreview`: the pixels are a color or filter preview changing as a slider moves, and the last effects
    /// made from them stand in for the next ones rather than blinking off.
    func preview(for layer: ImageLayer, mask: CGImage?, transform: LayerTransform, maskPlacement: LayerTransform?,
                 followsPreview: Bool = false,
                 completion: @escaping @MainActor @Sendable () -> Void) -> (image: CGImage, inset: CGFloat, placement: LayerTransform?)? {
        guard let image = layer.asset?.image, let effects = layer.effects?.visible, !effects.isEmpty, effects.isValid else {
            entries.removeValue(forKey: layer.id)?.request.cancel()
            return nil
        }
        let request = Request(image: image, mask: mask, maskSource: layer.mask?.enabledImage,
                              placement: maskPlacement, transform: transform, effects: effects, sideLimit: sideLimit)
        request.followsPreview = followsPreview
        if let entry = entries[layer.id], entry.request.matches(request) {
            return entry.result.map { ($0.image, $0.inset, $0.placement) }
        }
        let old = entries[layer.id]
        // One already rendering is left to finish: during a drag it is newer than what is on screen. Cancelling it
        // and waiting again on every change kept the canvas still until the slider stopped.
        _ = old?.request.cancelIfWaiting()
        if let known = recent[layer.id]?.last(where: { $0.request.matches(request) }), let result = known.result {
            entries[layer.id] = known
            seeds.removeValue(forKey: layer.id)
            return (result.image, result.inset, result.placement)
        }
        // Keep effects visible during transforms and setting changes on the same pixels.
        // For an independently placed mask, retain the last preview until its updated
        // coverage finishes rendering on the worker. Hiding one of several effects changes
        // which kinds are visible but not the pixels underneath, and the effects still shown
        // shouldn't blink off while the rest of them are rebuilt — so the last preview stands
        // in for those few frames, one effect too many rather than none at all. The same goes for a mask added,
        // removed or replaced on the same pixels: the effects as they were stand in until the new ones are ready.
        // Effects made from a preview stand in for the next ones, and for those of the pixels OK leaves, which flashed
        // the layer without them for a frame. Pinned where they were drawn: a filter that reaches past the layer's
        // edge grows it as it previews and trims it again on OK.
        let previous = old.flatMap { entry -> Result? in
            guard let result = entry.result else { return nil }
            if entry.request.image === image { return result }
            guard followsPreview || entry.request.followsPreview else { return nil }
            var held = result
            if held.placement == nil {
                held.placement = LayerEffectsRenderer.placed(entry.request.transform, image: result.image, inset: result.inset)
            }
            return held
        } ?? seeds[layer.id]
        entries[layer.id] = Entry(request: request, result: previous)
        let layerID = layer.id
        Self.worker.async { [weak self] in
            guard request.begin() else { return }
            let result = autoreleasepool { try? Self.render(request) }
            guard !request.isCancelled else { return }
            Task { @MainActor [weak self] in
                guard let self, let entry = self.entries[layerID] else { return }
                guard entry.request.id == request.id else {
                    // Superseded while it rendered: shown until the newer settings are ready, if it is for the same
                    // pixels and nothing newer has landed.
                    if let result, !entry.settled, request.standsIn(for: entry.request) {
                        self.entries[layerID]?.result = result
                        completion()
                    }
                    return
                }
                self.entries[layerID]?.result = result
                self.entries[layerID]?.settled = true
                if let result {
                    self.seeds.removeValue(forKey: layerID)
                    var kept = (self.recent[layerID] ?? []).filter { !$0.request.matches(request) }
                    kept.append(Entry(request: request, result: result, settled: true))
                    self.recent[layerID] = Array(kept.suffix(Self.recentPerLayer))
                }
                completion()
            }
        }
        return previous.map { ($0.image, $0.inset, $0.placement) }
    }

    /// Renders effects straight away, at the preview size: text being typed is small, and its effects shouldn't lag
    /// a keystroke behind it.
    func renderNow(image: CGImage, mask: CGImage?, effects: LayerEffects) -> (image: CGImage, inset: CGFloat)? {
        let request = Request(image: image, mask: mask, maskSource: nil, placement: nil, transform: LayerTransform(origin: .zero, size: .zero),
                              effects: effects, sideLimit: sideLimit)
        return (try? Self.render(request)).map { ($0.image, $0.inset) }
    }

    nonisolated private static func render(_ request: Request) throws -> Result {
        let image = request.image
        let margin = LayerEffectsRenderer.margin(for: request.effects)
        // Include stroke/shadow margins in the budget; even a 500px stroke stays bounded.
        let factor = min(1, CGFloat(request.sideLimit - 8) / (CGFloat(max(image.width, image.height)) + 2 * margin))
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        func resized(_ source: CGImage, mask: Bool) throws -> CGImage {
            let context = try BrushRaster.context(width: width, height: height, mask: mask)
            context.interpolationQuality = .high
            // For a grayscale mask, draw its stored coverage values directly.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let result = context.makeImage() else { throw ExportError.render }
            return result
        }
        let pixels = factor == 1 ? image : try resized(image, mask: false)
        let mask = try request.mask.map { factor == 1 ? $0 : try resized($0, mask: true) }
        var effects = request.effects
        effects.stroke?.size *= factor
        effects.shadow?.distance *= factor
        effects.shadow?.blur *= factor
        let rendered = try LayerEffectsRenderer.render(pixels, mask: mask, effects: effects)
        return Result(image: rendered.image, inset: rendered.inset)
    }
}
