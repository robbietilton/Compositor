import AppKit
import CoreGraphics
import CoreImage

/// A line drawn around what the layer shows, outside its edge or inside it.
nonisolated struct StrokeEffect: Codable, Equatable, Sendable {
    /// Supported document-pixel width; preview work is bounded independently of this value.
    static let maxSize: CGFloat = 500
    var enabled: Bool? = nil // Missing in older projects means visible.
    var isEnabled: Bool { enabled ?? true }
    var size: CGFloat = 4
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var opacity: Double = 1
    var inside = false
    var color: PaletteColor { PaletteColor(red: red, green: green, blue: blue) }
    var isValid: Bool {
        size.isFinite && (0...StrokeEffect.maxSize).contains(size) && opacity.isFinite && (0...1).contains(opacity)
            && [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// The layer's shape repeated behind it, offset and softened.
nonisolated struct ShadowEffect: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled ?? true }
    /// Where the light comes from, in degrees counterclockwise from the right, as Photoshop's dial is: 90 is from
    /// straight above, which drops the shadow straight down.
    var angle: CGFloat = 90
    var distance: CGFloat = 20
    var blur: CGFloat = 20
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var opacity: Double = 0.5
    var color: PaletteColor { PaletteColor(red: red, green: green, blue: blue) }
    /// Where the shadow sits, in layer pixels (y grows downward, as the layer's own pixels do).
    var offset: CGSize {
        let radians = angle * .pi / 180
        // The shadow falls away from the light, and a layer's pixels count y downward.
        return CGSize(width: -cos(radians) * distance, height: sin(radians) * distance)
    }
    var isValid: Bool {
        [angle, distance, blur].allSatisfy(\.isFinite) && (-360...360).contains(angle)
            && (0...5000).contains(distance) && (0...500).contains(blur)
            && opacity.isFinite && (0...1).contains(opacity)
            && [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// A flat color over everything the layer shows.
nonisolated struct ColorOverlayEffect: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled ?? true }
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var opacity: Double = 1
    var color: PaletteColor { PaletteColor(red: red, green: green, blue: blue) }
    var isValid: Bool {
        opacity.isFinite && (0...1).contains(opacity) && [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// A shadow cast inside the layer's own edges, as though it were cut out of what is behind it.
nonisolated struct InnerShadowEffect: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled ?? true }
    var angle: CGFloat = 90
    var distance: CGFloat = 10
    var blur: CGFloat = 10
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var opacity: Double = 0.5
    var color: PaletteColor { PaletteColor(red: red, green: green, blue: blue) }
    /// Where the shadow falls, in layer pixels (y grows downward).
    var offset: CGSize {
        let radians = angle * .pi / 180
        return CGSize(width: -cos(radians) * distance, height: sin(radians) * distance)
    }
    var isValid: Bool {
        [angle, distance, blur].allSatisfy(\.isFinite) && (-360...360).contains(angle)
            && (0...5000).contains(distance) && (0...500).contains(blur)
            && opacity.isFinite && (0...1).contains(opacity)
            && [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// A soft glow drawn omnidirectionally around the outside of what the layer shows.
nonisolated struct OuterGlowEffect: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled ?? true }
    var size: CGFloat = 20
    var red: CGFloat = 1
    var green: CGFloat = 1
    var blue: CGFloat = 1
    var opacity: Double = 0.75
    var color: PaletteColor { PaletteColor(red: red, green: green, blue: blue) }
    var isValid: Bool {
        size.isFinite && (0...500).contains(size)
            && opacity.isFinite && (0...1).contains(opacity)
            && [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// A glow cast inside the layer's own edges, emanating inward from its boundary.
nonisolated struct InnerGlowEffect: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled ?? true }
    var size: CGFloat = 10
    var red: CGFloat = 1
    var green: CGFloat = 1
    var blue: CGFloat = 1
    var opacity: Double = 0.75
    var color: PaletteColor { PaletteColor(red: red, green: green, blue: blue) }
    var isValid: Bool {
        size.isFinite && (0...500).contains(size)
            && opacity.isFinite && (0...1).contains(opacity)
            && [red, green, blue].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// How much of the layer's own pixels show, leaving its other effects as they are: at 0% only a stroke, a shadow,
/// a glow or an overlay is left, as Photoshop's Fill opacity does.
nonisolated struct FillEffect: Codable, Equatable, Sendable {
    var enabled: Bool? = nil
    var isEnabled: Bool { enabled ?? true }
    /// Added to fade the pixels, so it starts with them gone.
    var opacity: Double = 0
    var isValid: Bool { opacity.isFinite && (0...1).contains(opacity) }
}

/// What a layer draws around itself. Kept with the layer, so it follows every edit and can be changed or removed
/// at any time; the pixels themselves are never touched.
nonisolated struct LayerEffects: Codable, Equatable, Sendable {
    var stroke: StrokeEffect? = nil
    var shadow: ShadowEffect? = nil
    var colorOverlay: ColorOverlayEffect? = nil
    var innerShadow: InnerShadowEffect? = nil
    var outerGlow: OuterGlowEffect? = nil
    var innerGlow: InnerGlowEffect? = nil
    var fill: FillEffect? = nil
    var isEmpty: Bool {
        stroke == nil && shadow == nil && colorOverlay == nil && innerShadow == nil && outerGlow == nil && innerGlow == nil && fill == nil
    }
    var isValid: Bool {
        (stroke?.isValid ?? true) && (shadow?.isValid ?? true)
            && (colorOverlay?.isValid ?? true) && (innerShadow?.isValid ?? true)
            && (outerGlow?.isValid ?? true) && (innerGlow?.isValid ?? true) && (fill?.isValid ?? true)
    }
    /// How much of the layer's own pixels show: 1 unless a visible Fill fades them.
    var fillOpacity: Double { fill.flatMap { $0.isEnabled ? $0.opacity : nil } ?? 1 }
    /// The effects for an image resampled by `factor`: every size, distance and blur in pixels scaled with it, held to
    /// the ranges `isValid` accepts.
    func scaled(by factor: CGFloat) -> LayerEffects {
        func scale(_ value: CGFloat?, upTo limit: CGFloat) -> CGFloat { min(limit, (value ?? 0) * factor) }
        var result = self
        result.stroke?.size = scale(stroke?.size, upTo: 500)
        result.shadow?.distance = scale(shadow?.distance, upTo: 5000)
        result.shadow?.blur = scale(shadow?.blur, upTo: 500)
        result.innerShadow?.distance = scale(innerShadow?.distance, upTo: 5000)
        result.innerShadow?.blur = scale(innerShadow?.blur, upTo: 500)
        result.outerGlow?.size = scale(outerGlow?.size, upTo: 500)
        result.innerGlow?.size = scale(innerGlow?.size, upTo: 500)
        return result
    }
    var kinds: [LayerEffectKind] { LayerEffectKind.allCases.filter { contains($0) } }
    func contains(_ kind: LayerEffectKind) -> Bool {
        switch kind {
        case .stroke: return stroke != nil
        case .shadow: return shadow != nil
        case .colorOverlay: return colorOverlay != nil
        case .innerShadow: return innerShadow != nil
        case .outerGlow: return outerGlow != nil
        case .innerGlow: return innerGlow != nil
        case .fill: return fill != nil
        }
    }
    func isEnabled(_ kind: LayerEffectKind) -> Bool {
        switch kind {
        case .stroke: return stroke?.isEnabled == true
        case .shadow: return shadow?.isEnabled == true
        case .colorOverlay: return colorOverlay?.isEnabled == true
        case .innerShadow: return innerShadow?.isEnabled == true
        case .outerGlow: return outerGlow?.isEnabled == true
        case .innerGlow: return innerGlow?.isEnabled == true
        case .fill: return fill?.isEnabled == true
        }
    }
    /// The effect's own color, and a way to put a new one back.
    func color(_ kind: LayerEffectKind) -> PaletteColor? {
        switch kind {
        case .stroke: return stroke?.color
        case .shadow: return shadow?.color
        case .colorOverlay: return colorOverlay?.color
        case .innerShadow: return innerShadow?.color
        case .outerGlow: return outerGlow?.color
        case .innerGlow: return innerGlow?.color
        case .fill: return nil
        }
    }
    mutating func setColor(_ color: PaletteColor, for kind: LayerEffectKind) {
        switch kind {
        case .stroke: stroke?.red = color.red; stroke?.green = color.green; stroke?.blue = color.blue
        case .shadow: shadow?.red = color.red; shadow?.green = color.green; shadow?.blue = color.blue
        case .colorOverlay: colorOverlay?.red = color.red; colorOverlay?.green = color.green; colorOverlay?.blue = color.blue
        case .innerShadow: innerShadow?.red = color.red; innerShadow?.green = color.green; innerShadow?.blue = color.blue
        case .outerGlow: outerGlow?.red = color.red; outerGlow?.green = color.green; outerGlow?.blue = color.blue
        case .innerGlow: innerGlow?.red = color.red; innerGlow?.green = color.green; innerGlow?.blue = color.blue
        case .fill: break
        }
    }
    /// `other`'s effect of `kind` in place of this one's, or none when it has none.
    mutating func take(_ kind: LayerEffectKind, from other: LayerEffects) {
        switch kind {
        case .stroke: stroke = other.stroke
        case .shadow: shadow = other.shadow
        case .colorOverlay: colorOverlay = other.colorOverlay
        case .innerShadow: innerShadow = other.innerShadow
        case .outerGlow: outerGlow = other.outerGlow
        case .innerGlow: innerGlow = other.innerGlow
        case .fill: fill = other.fill
        }
    }
    mutating func remove(_ kind: LayerEffectKind) {
        switch kind {
        case .stroke: stroke = nil
        case .shadow: shadow = nil
        case .colorOverlay: colorOverlay = nil
        case .innerShadow: innerShadow = nil
        case .outerGlow: outerGlow = nil
        case .innerGlow: innerGlow = nil
        case .fill: fill = nil
        }
    }
    mutating func setEnabled(_ enabled: Bool, for kind: LayerEffectKind) {
        switch kind {
        case .stroke: stroke?.enabled = enabled
        case .shadow: shadow?.enabled = enabled
        case .colorOverlay: colorOverlay?.enabled = enabled
        case .innerShadow: innerShadow?.enabled = enabled
        case .outerGlow: outerGlow?.enabled = enabled
        case .innerGlow: innerGlow?.enabled = enabled
        case .fill: fill?.enabled = enabled
        }
    }
    var visible: LayerEffects {
        LayerEffects(stroke: stroke?.isEnabled == true ? stroke : nil,
                     shadow: shadow?.isEnabled == true ? shadow : nil,
                     colorOverlay: colorOverlay?.isEnabled == true ? colorOverlay : nil,
                     innerShadow: innerShadow?.isEnabled == true ? innerShadow : nil,
                     outerGlow: outerGlow?.isEnabled == true ? outerGlow : nil,
                     innerGlow: innerGlow?.isEnabled == true ? innerGlow : nil,
                     fill: fill?.isEnabled == true ? fill : nil)
    }
}

nonisolated enum LayerEffectKind: String, CaseIterable, Sendable {
    case colorOverlay = "Color Overlay"
    case shadow = "Drop Shadow"
    case innerShadow = "Inner Shadow"
    case outerGlow = "Outer Glow"
    case innerGlow = "Inner Glow"
    case stroke = "Stroke"
    case fill = "Fill"
}

struct LayerEffectSelection: Equatable {
    let layerID: UUID
    let kind: LayerEffectKind
}

extension EditorSession {
    var canEditEffects: Bool { canEditLayers && activeLayer?.isGroup == false && activeLayer?.asset != nil }
    var activeEffects: LayerEffects { activeLayer?.effects ?? LayerEffects() }
    var editingEffects: LayerEffects {
        document?.layers.first(where: { $0.id == effectsEditing?.layerID })?.effects ?? LayerEffects()
    }
    var selectedEffect: LayerEffectSelection? {
        guard let effectSelection, effectSelection.layerID == activeLayerID,
              activeEffects.contains(effectSelection.kind) else { return nil }
        return effectSelection
    }

    func addEffect(_ kind: LayerEffectKind) {
        guard canEditEffects, let id = activeLayerID else { return }
        if effectsEditing == LayerEffectSelection(layerID: id, kind: kind) { return }
        finishEffectsEditing(commit: false)
        let original = activeEffects
        var effects = original
        // A new stroke or overlay takes the background color: the foreground is usually what the layer is painted in.
        switch kind {
        case .stroke where effects.stroke == nil:
            var new = StrokeEffect()
            new.red = backgroundColor.red; new.green = backgroundColor.green; new.blue = backgroundColor.blue
            effects.stroke = new
        case .shadow where effects.shadow == nil:
            effects.shadow = ShadowEffect()
        case .colorOverlay where effects.colorOverlay == nil:
            var new = ColorOverlayEffect()
            new.red = backgroundColor.red; new.green = backgroundColor.green; new.blue = backgroundColor.blue
            effects.colorOverlay = new
        case .innerShadow where effects.innerShadow == nil:
            effects.innerShadow = InnerShadowEffect()
        case .outerGlow where effects.outerGlow == nil:
            effects.outerGlow = OuterGlowEffect()
        case .innerGlow where effects.innerGlow == nil:
            effects.innerGlow = InnerGlowEffect()
        case .fill where effects.fill == nil:
            effects.fill = FillEffect()
        default: break
        }
        // Shown at once, but kept out of the history until OK, which makes the whole panel one step.
        showEffects(effects, on: id)
        selectEffect(kind, on: id, editing: true)
        effectsEditingOriginal = original
    }

    func selectEffect(_ kind: LayerEffectKind, on id: UUID, editing: Bool = false) {
        guard canEditLayers, document?.layers.first(where: { $0.id == id })?.effects?.contains(kind) == true else { return }
        let selection = LayerEffectSelection(layerID: id, kind: kind)
        if editing, effectsEditing != selection { finishEffectsEditing(commit: false) }
        selectLayer(id)
        selectedLayerIDs = [id]
        isMaskSelected = false
        effectSelection = selection
        if editing, effectsEditing != selection {
            if let picker = colorPicker, case .effect = picker.target { closeColorPicker(commit: false) }
            effectsEditingOriginal = document?.layers.first(where: { $0.id == id })?.effects ?? LayerEffects()
            effectsEditing = selection
        }
    }

    /// The panel's changes are shown as they're made but kept out of the history: OK records them as one step, from
    /// the effect as the panel found it (Add for one it added), and Cancel puts it back with nothing recorded. A step
    /// per change took a dragged slider back one pixel per undo. Only this panel's effect is touched, preserving
    /// edits to other effects or layers made meanwhile.
    func finishEffectsEditing(commit: Bool) {
        guard let editing = effectsEditing else { return }
        if let picker = colorPicker, case .effect = picker.target { closeColorPicker(commit: commit) }
        if let original = effectsEditingOriginal,
           let edited = document?.layers.first(where: { $0.id == editing.layerID })?.effects {
            var before = edited
            before.take(editing.kind, from: original)
            showEffects(before, on: editing.layerID)
            if commit {
                setEffects(edited, on: editing.layerID,
                           name: (original.contains(editing.kind) ? "Edit " : "Add ") + editing.kind.rawValue)
            }
        }
        effectsEditing = nil
        effectsEditingOriginal = nil
        if selectedEffect == nil { effectSelection = nil }
    }

    /// Puts effects on a layer without recording a step: the panel's changes while it is open (see
    /// `finishEffectsEditing`).
    private func showEffects(_ effects: LayerEffects, on id: UUID) {
        guard effects.isValid, let index = document?.layers.firstIndex(where: { $0.id == id }),
              document?.layers[index].isGroup == false, document?.layers[index].asset != nil,
              document?.layers[index].effects != (effects.isEmpty ? nil : effects) else { return }
        document?.layers[index].effects = effects.isEmpty ? nil : effects
    }

    func setEffects(_ effects: LayerEffects, on id: UUID? = nil, name: String = "Layer Effects") {
        guard canEditLayers, effects.isValid,
              let index = document?.layers.firstIndex(where: { $0.id == (id ?? activeLayerID) }),
              document?.layers[index].isGroup == false, document?.layers[index].asset != nil,
              document?.layers[index].effects != (effects.isEmpty ? nil : effects) else { return }
        finishOpacityEdit()
        beginEdit(name)
        document?.layers[index].effects = effects.isEmpty ? nil : effects
        endEdit()
    }

    /// Panel edits stay bound to the layer that opened the panel, even if selection changes.
    func changeEffects(_ change: (inout LayerEffects) -> Void) {
        guard let editing = effectsEditing,
              let layer = document?.layers.first(where: { $0.id == editing.layerID }),
              layer.effects?.contains(editing.kind) == true else { return }
        var effects = layer.effects ?? LayerEffects()
        change(&effects)
        showEffects(effects, on: layer.id)
    }

    func canCopyEffect(_ kind: LayerEffectKind, from source: UUID, to target: UUID) -> Bool {
        guard canEditLayers, source != target,
              document?.layers.first(where: { $0.id == source })?.effects?.contains(kind) == true,
              let layer = document?.layers.first(where: { $0.id == target }),
              !layer.isGroup, layer.asset != nil else { return false }
        return true
    }

    func copyEffect(_ kind: LayerEffectKind, from source: UUID, to target: UUID) {
        guard canCopyEffect(kind, from: source, to: target),
              let original = document?.layers.first(where: { $0.id == source })?.effects else { return }
        // Close the destination's editor before replacing its effect so a later Cancel cannot undo the copy.
        if effectsEditing == LayerEffectSelection(layerID: target, kind: kind) {
            finishEffectsEditing(commit: true)
        }
        var effects = document?.layers.first(where: { $0.id == target })?.effects ?? LayerEffects()
        effects.take(kind, from: original)
        setEffects(effects, on: target, name: "Copy " + kind.rawValue)
        selectEffect(kind, on: target)
    }

    func toggleEffect(_ kind: LayerEffectKind, on id: UUID) {
        guard var effects = document?.layers.first(where: { $0.id == id })?.effects else { return }
        let enabled = effects.isEnabled(kind)
        effects.setEnabled(!enabled, for: kind)
        setEffects(effects, on: id, name: (enabled ? "Hide " : "Show ") + kind.rawValue)
    }

    func removeSelectedEffect() {
        guard let selectedEffect, canEditLayers else { return }
        // Its panel's unrecorded changes go first, so undoing the removal brings back the effect as it last was.
        if effectsEditing == selectedEffect { finishEffectsEditing(commit: false) }
        guard var effects = document?.layers.first(where: { $0.id == selectedEffect.layerID })?.effects,
              effects.contains(selectedEffect.kind) else { effectSelection = nil; return }
        effects.remove(selectedEffect.kind)
        setEffects(effects, on: selectedEffect.layerID, name: "Remove " + selectedEffect.kind.rawValue)
        effectSelection = nil
    }
}

/// Draws a layer's effects around its pixels. The result is the layer as it should appear — shadow behind, stroke
/// around, pixels on top — on a canvas grown by `inset` pixels on every side, so the caller places it by growing
/// the layer's transform in the same proportion.
nonisolated enum LayerEffectsRenderer {
    /// The last few layers drawn with effects, so the canvas doesn't rebuild them on every redraw.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(image: CGImage, mask: CGImage?, effects: LayerEffects, result: CGImage, inset: CGFloat)] = []
        func result(image: CGImage, mask: CGImage?, effects: LayerEffects,
                    make: () throws -> (image: CGImage, inset: CGFloat)) throws -> (image: CGImage, inset: CGFloat) {
            lock.lock()
            let hit = entries.first { $0.image === image && $0.mask === mask && $0.effects == effects }
            lock.unlock()
            if let hit { return (hit.result, hit.inset) }
            let made = try make()
            lock.lock()
            let budget = 64 * 1024 * 1024
            let cost = made.image.bytesPerRow * made.image.height + image.bytesPerRow * image.height + (mask.map { $0.bytesPerRow * $0.height } ?? 0)
            if cost <= budget {
                entries.append((image, mask, effects, made.image, made.inset))
                while entries.count > 8 || entries.reduce(0, { $0 + $1.result.bytesPerRow * $1.result.height + $1.image.bytesPerRow * $1.image.height + ($1.mask.map { $0.bytesPerRow * $0.height } ?? 0) }) > budget {
                    entries.removeFirst()
                }
            }
            lock.unlock()
            return made
        }
    }
    private static let cache = Cache()

    /// `image` with `effects` around it, reusing the last result for the same pixels, mask and settings. Nil when
    /// there is nothing to draw or the effects can't be made, so the caller draws the layer as it is.
    static func cached(_ image: CGImage, mask: CGImage?, effects: LayerEffects?) -> (image: CGImage, inset: CGFloat)? {
        guard let effects = effects?.visible, !effects.isEmpty, effects.isValid else { return nil }
        return try? cache.result(image: image, mask: mask, effects: effects) {
            try render(image, mask: mask, effects: effects)
        }
    }

    /// The layer's transform grown by the margin its effects need, so the bigger image lands in the same place.
    static func placed(_ transform: LayerTransform, image: CGImage, inset: CGFloat) -> LayerTransform {
        var grown = transform
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > inset * 2, height > inset * 2 else { return transform }
        grown.size = CGSize(width: transform.size.width * width / (width - inset * 2),
                            height: transform.size.height * height / (height - inset * 2))
        grown.origin = CGPoint(x: transform.center.x - grown.size.width / 2, y: transform.center.y - grown.size.height / 2)
        return grown
    }

    static func margin(for effects: LayerEffects) -> CGFloat {
        let effects = effects.visible
        var margin: CGFloat = 0
        if let stroke = effects.stroke, !stroke.inside { margin = max(margin, stroke.size) }
        if let shadow = effects.shadow {
            margin = max(margin, shadow.distance + shadow.blur * 3)
        }
        if let glow = effects.outerGlow {
            margin = max(margin, glow.size * 3)
        }
        return ceil(margin) + 2
    }

    /// `image` with `effects` around it. `mask` (the layer's own mask, in its pixel grid) hides part of the layer
    /// before the effects are made, so they follow the shape that is actually shown, as in Photoshop.
    static func render(_ image: CGImage, mask: CGImage?, effects: LayerEffects) throws -> (image: CGImage, inset: CGFloat) {
        let effects = effects.visible
        guard effects.isValid else { throw ProjectError.invalid }
        let inset = margin(for: effects)
        let width = image.width + Int(inset) * 2, height = image.height + Int(inset) * 2
        guard width > 0, height > 0, width * height <= DocumentLimits.maxSurfacePixels else { throw ProjectError.tooLarge }
        let placed = CGRect(x: inset, y: inset, width: CGFloat(image.width), height: CGFloat(image.height))
        let full = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        // The layer as it is shown: its pixels through its mask.
        let shown = try masked(image, mask: mask)
        if let metal = MetalLayerEffects.shared {
            // The pixels with room around them, then the stroke and shadow drawn on the GPU.
            let padded = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(shown, in: placed, mask: false, context: padded)
            if let room = padded.makeImage(), let built = try? metal.render(room, effects: effects) {
                return (built, inset)
            }
        }
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        if let shadow = effects.shadow, shadow.opacity > 0 {
            let alpha = try coverage(shown, in: placed.offsetBy(dx: shadow.offset.width, dy: shadow.offset.height),
                                     size: CGSize(width: width, height: height), blur: shadow.blur)
            fill(shadow.color, alpha: shadow.opacity, coverage: alpha, in: full, context: context)
        }
        if let glow = effects.outerGlow, glow.opacity > 0 {
            let alpha = try outerGlowCoverage(shown, placed: placed, size: CGSize(width: width, height: height), glow: glow)
            fill(glow.color, alpha: glow.opacity, coverage: alpha, in: full, context: context)
        }
        // An outside stroke sits behind the layer's own pixels; an inside one is drawn over them, or the pixels
        // would simply cover it.
        let stroke = effects.stroke.flatMap { $0.size > 0 && $0.opacity > 0 ? $0 : nil }
        func drawStroke(_ stroke: StrokeEffect) throws {
            let alpha = try strokeCoverage(shown, placed: placed, size: CGSize(width: width, height: height), stroke: stroke)
            fill(stroke.color, alpha: stroke.opacity, coverage: alpha, in: full, context: context)
        }
        if let stroke, !stroke.inside { try drawStroke(stroke) }
        // Source-over preserves effects beneath transparent pixels. BrushRaster.draw uses .copy,
        // which would erase the stroke/shadow everywhere inside the source's rectangular bounds.
        // The layer's own pixels, recolored by a color overlay, then an inner glow and an inner shadow, each keeping
        // the pixels' alpha as Photoshop's do, so a translucent pixel takes them fully and the effects beneath stay
        // untinted.
        let layer = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(shown, in: placed, mask: false, context: layer)
        if let overlay = effects.colorOverlay, overlay.isEnabled, overlay.opacity > 0 {
            recolor(layer, overlay.color, alpha: overlay.opacity, amount: nil, in: full)
        }
        if let innerGlow = effects.innerGlow, innerGlow.isEnabled, innerGlow.opacity > 0,
           let insideGlow = try? innerGlowCoverage(shown, placed: placed, size: CGSize(width: width, height: height), glow: innerGlow) {
            recolor(layer, innerGlow.color, alpha: innerGlow.opacity, amount: insideGlow, in: full)
        }
        if let inner = effects.innerShadow, inner.isEnabled, inner.opacity > 0,
           let inside = try? innerCoverage(shown, placed: placed, size: CGSize(width: width, height: height), shadow: inner) {
            recolor(layer, inner.color, alpha: inner.opacity, amount: inside, in: full)
        }
        guard var styled = layer.makeImage() else { throw ExportError.render }
        if effects.fillOpacity < 1 {
            styled = try faded(styled, shown: shown, in: placed, size: full.size, by: effects.fillOpacity, interior: effects)
        }
        draw(styled, in: full, context: context)
        if let stroke, stroke.inside { try drawStroke(stroke) }
        guard let result = context.makeImage() else { throw ExportError.render }
        return (result, inset)
    }

    /// `styled` — the layer's pixels with its interior effects (color overlay, inner glow, inner shadow) laid on —
    /// with the pixels faded to `amount` and those effects left as they are, as Photoshop's Fill opacity does. The
    /// effects alone, kept to the pixels' shape, are what `styled` is with nothing beneath them, so the result is
    /// the two mixed by `amount`: it is `styled` at 1, and only the effects at 0. `shown` is the pixels, at `placed`
    /// in an image of `size`, which `styled` is too.
    static func faded(_ styled: CGImage, shown: CGImage, in placed: CGRect, size: CGSize, by amount: Double,
                      interior: LayerEffects) throws -> CGImage {
        let full = CGRect(origin: .zero, size: size)
        let result = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
        let overlay = interior.colorOverlay.flatMap { $0.isEnabled && $0.opacity > 0 ? $0 : nil }
        let innerGlow = interior.innerGlow.flatMap { $0.isEnabled && $0.size > 0 && $0.opacity > 0 ? $0 : nil }
        let innerShadow = interior.innerShadow.flatMap { $0.isEnabled && $0.opacity > 0 ? $0 : nil }
        if overlay != nil || innerGlow != nil || innerShadow != nil {
            // The effects on their own, each over the one before, as they are laid on the pixels.
            let alone = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
            if let overlay {
                alone.setFillColor(CGColor(srgbRed: overlay.color.red, green: overlay.color.green, blue: overlay.color.blue,
                                           alpha: CGFloat(overlay.opacity)))
                alone.fill(full)
            }
            if let innerGlow {
                fill(innerGlow.color, alpha: innerGlow.opacity,
                     coverage: try innerGlowCoverage(shown, placed: placed, size: size, glow: innerGlow), in: full, context: alone)
            }
            if let innerShadow {
                fill(innerShadow.color, alpha: innerShadow.opacity,
                     coverage: try innerCoverage(shown, placed: placed, size: size, shadow: innerShadow), in: full, context: alone)
            }
            // Kept to the pixels' shape, so a half-transparent edge takes them as the pixels do.
            let shaped = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
            BrushRaster.draw(shown, in: placed, mask: false, context: shaped)
            guard let effects = alone.makeImage() else { throw ExportError.render }
            draw(effects, in: full, alpha: 1, blend: .sourceIn, context: shaped)
            guard let shapedEffects = shaped.makeImage() else { throw ExportError.render }
            draw(shapedEffects, in: full, alpha: 1 - amount, context: result)
        }
        // Added rather than laid over, which would let the effects show through `styled` a second time.
        draw(styled, in: full, alpha: amount, blend: .plusLighter, context: result)
        guard let image = result.makeImage() else { throw ExportError.render }
        return image
    }

    /// Draws `image` over what the context holds, the right way up in its top-left coordinates. Unlike
    /// `BrushRaster.draw`, which replaces what is there, it keeps whatever lies beneath transparent pixels.
    static func draw(_ image: CGImage, in rect: CGRect, alpha: Double = 1, blend: CGBlendMode = .normal, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.setBlendMode(blend)
        context.setAlpha(CGFloat(alpha))
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    /// How strongly an inner glow falls on each pixel: strongest at the layer's edges, fading inward. It's the
    /// strength before the layer's own alpha, which the glow keeps as it recolors the pixels (see `recolor`).
    static func innerGlowCoverage(_ image: CGImage, placed: CGRect, size: CGSize, glow: InnerGlowEffect) throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        let blurred = try coverage(image, in: placed, size: size, blur: glow.size)
        let inside = try GuidedMatte.levels(of: blurred, width: width, height: height).map { max(0, min(1, 1 - $0)) }
        return try GuidedMatte.image(inside, width: width, height: height)
    }

    /// The layer's pixels with its mask applied, or the pixels as they are when it has none.
    private static func masked(_ image: CGImage, mask: CGImage?) throws -> CGImage {
        guard let mask else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        // Draw the source and its grayscale mask in the same image coordinate system.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: bounds, mask: mask)
        context.draw(image, in: bounds)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }

    /// Moves the pixels' color toward `color` by `alpha`, scaled by `amount` where given, keeping their alpha:
    /// source-atop, so a half-transparent pixel takes the color fully.
    static func recolor(_ context: CGContext, _ color: PaletteColor, alpha: Double, amount: CGImage?, in rect: CGRect) {
        context.saveGState()
        context.setBlendMode(.sourceAtop)
        if let amount { fill(color, alpha: alpha, coverage: amount, in: rect, context: context) }
        else {
            context.setFillColor(CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: CGFloat(alpha)))
            context.fill(rect)
        }
        context.restoreGState()
    }

    /// A shadow's coverage for one piece of a layer: its shape, moved and softened.
    static func shadowCoverage(_ pixels: CGImage, in size: CGSize, offset: CGSize, blur: CGFloat) throws -> CGImage {
        let placed = CGRect(origin: .zero, size: CGSize(width: pixels.width, height: pixels.height))
        return try coverage(pixels, in: placed.offsetBy(dx: offset.width, dy: offset.height), size: size, blur: blur)
    }

    /// How strongly an inner shadow falls on each pixel: what lies outside the layer, moved and softened. Like
    /// `innerGlowCoverage`, it's the strength before the layer's own alpha.
    static func innerCoverage(_ image: CGImage, placed: CGRect, size: CGSize, shadow: InnerShadowEffect) throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        let moved = try coverage(image, in: placed.offsetBy(dx: shadow.offset.width, dy: shadow.offset.height),
                                 size: size, blur: shadow.blur)
        let inside = try GuidedMatte.levels(of: moved, width: width, height: height).map { max(0, min(1, 1 - $0)) }
        return try GuidedMatte.image(inside, width: width, height: height)
    }

    /// An outer glow's coverage: the layer's shape softened omnidirectionally, with the shape interior excluded.
    static func outerGlowCoverage(_ image: CGImage, placed: CGRect, size: CGSize, glow: OuterGlowEffect) throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        let shape = try coverage(image, in: placed, size: size, blur: 0)
        let soft = try coverage(image, in: placed, size: size, blur: glow.size)
        var levels = try GuidedMatte.levels(of: soft, width: width, height: height)
        let mask = try GuidedMatte.levels(of: shape, width: width, height: height)
        for i in levels.indices {
            levels[i] = max(0, min(1, levels[i] * (1 - mask[i])))
        }
        return try GuidedMatte.image(levels, width: width, height: height)
    }

    /// A stroke's ring for one piece of a layer.
    static func ringCoverage(_ pixels: CGImage, in size: CGSize, stroke: StrokeEffect) throws -> CGImage {
        try strokeCoverage(pixels, placed: CGRect(origin: .zero, size: CGSize(width: pixels.width, height: pixels.height)),
                           size: size, stroke: stroke)
    }

    /// The shape's own alpha, placed in a bigger canvas and optionally softened: gray, white where the layer is.
    static func coverage(_ image: CGImage, in rect: CGRect, size: CGSize, blur: CGFloat) throws -> CGImage {
        let context = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: true)
        BrushRaster.draw(image, in: rect, mask: true, context: context)
        guard let sharp = context.makeImage() else { throw ExportError.render }
        guard blur > 0 else { return sharp }
        let extent = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let soft = CIImage(cgImage: sharp).clampedToExtent().applyingGaussianBlur(sigma: blur / 2).cropped(to: extent)
        return try PixelAdjust.render(soft, width: Int(size.width), height: Int(size.height), isMask: true)
    }

    /// Where a stroke lands: the shape grown (or shrunk) by its size, less the shape itself. The reach is round, measured
    /// as the true distance from the shape's edge, so a circle's stroke is as thick on the diagonals as at the sides and
    /// an outside stroke rounds a rectangle's corners, as Photoshop's does.
    static func strokeCoverage(_ image: CGImage, placed: CGRect, size: CGSize, stroke: StrokeEffect) throws -> CGImage {
        let width = Int(size.width), height = Int(size.height)
        let shape = try coverage(image, in: placed, size: size, blur: 0)
        var levels = try GuidedMatte.levels(of: shape, width: width, height: height)
        let reach = Float(stroke.size)
        let distances = edgeDistances(levels, width: width, height: height, inside: stroke.inside,
                                      limit: Int(reach.rounded(.up)) + 2)
        for i in levels.indices {
            // How much of this pixel the grown (or shrunk) shape covers. A pixel's center sits half a pixel past the
            // edge of the nearest one counted as the shape, so the edge is at `distance - 0.5` and the reach blends
            // across the pixel that straddles it.
            let reached = min(1, max(0, reach + 1 - distances[i]))
            levels[i] = stroke.inside ? max(0, levels[i] - (1 - reached)) : max(0, reached - levels[i])
        }
        return try GuidedMatte.image(levels, width: width, height: height)
    }

    /// For each pixel, how far it is from the nearest pixel on the other side of the shape's edge: from the shape for
    /// an outside stroke, from what's around it for an inside one, where past the image's edge also counts as around
    /// it. Pixels at least half covered are the shape. Distances beyond `limit` come back as `limit + 1` or more.
    /// A row pass then a column pass (Felzenszwalb and Huttenlocher's), so the cost doesn't grow with the reach.
    static func edgeDistances(_ levels: [Float], width: Int, height: Int, inside: Bool, limit: Int) -> [Float] {
        guard width > 0, height > 0, levels.count == width * height else { return [] }
        let cap = limit + 1
        let far = Float(cap * cap)
        var squared = [Float](repeating: far, count: levels.count)
        // Along each row: the distance to the nearest pixel on the other side, kept squared for the column pass.
        levels.withUnsafeBufferPointer { levels in
            squared.withUnsafeMutableBufferPointer { squared in
                for row in 0..<height {
                    let base = row * width
                    func isTarget(_ x: Int) -> Bool { (levels[base + x] >= 0.5) != inside }
                    var last = inside ? -1 : Int.min / 2
                    for x in 0..<width {
                        if isTarget(x) { last = x }
                        let gap = min(cap, x - last)
                        squared[base + x] = Float(gap * gap)
                    }
                    last = inside ? width : Int.max / 2
                    for x in stride(from: width - 1, through: 0, by: -1) {
                        if isTarget(x) { last = x }
                        let gap = min(cap, last - x)
                        squared[base + x] = min(squared[base + x], Float(gap * gap))
                    }
                }
            }
        }
        // Down each column: the lowest of the parabolas the row distances make, which is the distance in two dimensions.
        var column = [Float](repeating: 0, count: height)
        var lowest = [Int](repeating: 0, count: height)
        var bounds = [Float](repeating: 0, count: height + 1)
        var result = [Float](repeating: 0, count: levels.count)
        for x in 0..<width {
            for y in 0..<height { column[y] = squared[y * width + x] }
            var count = 0
            lowest[0] = 0
            bounds[0] = -.infinity
            bounds[1] = .infinity
            // Where the parabolas from rows q and p cross, written without squaring the row numbers, which would
            // lose precision in Float on a tall image.
            func crossing(_ q: Int, _ p: Int) -> Float {
                ((column[q] - column[p]) / Float(q - p) + Float(q + p)) / 2
            }
            for q in 1..<max(1, height) {
                var crossesAt = crossing(q, lowest[count])
                while crossesAt <= bounds[count] {
                    count -= 1
                    crossesAt = crossing(q, lowest[count])
                }
                count += 1
                lowest[count] = q
                bounds[count] = crossesAt
                bounds[count + 1] = .infinity
            }
            count = 0
            for y in 0..<height {
                while bounds[count + 1] < Float(y) { count += 1 }
                let p = lowest[count]
                var distance = Float((y - p) * (y - p)) + column[p]
                // Past the top and bottom edges counts as around the shape.
                if inside { distance = min(distance, Float((y + 1) * (y + 1)), Float((height - y) * (height - y))) }
                result[y * width + x] = distance.squareRoot()
            }
        }
        return result
    }

    static func fill(_ color: PaletteColor, alpha: Double, coverage: CGImage, in rect: CGRect, context: CGContext) {
        // Coverage is a CGImage: use the same local image flip as the source, so asymmetric marks
        // and their effects line up instead of mirroring the coverage vertically.
        BrushRaster.fill(CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1),
                         coverage: coverage, in: rect, alpha: CGFloat(alpha), context: context)
    }
}
