import CoreGraphics
import Foundation

/// A Photoshop layer's effects (its `lfx2` descriptor, or `lmfx` when it has several of one kind), as the layer
/// effects Compositor has, with a line for each part that couldn't come across.
nonisolated enum PSDEffects {
    struct Result {
        var effects: LayerEffects
        var notes: [String]
    }

    /// `fill` is the layer's Fill opacity (0–255) and `globalAngle` the document's light angle, which effects set to
    /// use it follow instead of their own. Nil when the layer has no effects Compositor can show.
    static func parse(extra: [String: Data], fill: UInt8, globalAngle: Double) -> Result? {
        guard let data = extra["lfx2"] ?? extra["lmfx"] else { return nil }
        var reader = PSDDescriptorReader(data: data)
        guard reader.u32() == 0, let root = reader.descriptor(versioned: true) else { return nil }
        // Effects turned off all at once stay listed, hidden, as one turned off by itself does.
        let allShown = flag(root["masterFXSwitch"]) ?? true
        var effects = LayerEffects()
        var notes: [String] = []

        /// The effect of one kind: the single record, or the first present one of a list when there are several,
        /// with a note that the rest were left out.
        func record(_ key: String, multi: String?, name: String) -> (items: [String: PSDDescriptorValue], shown: Bool)? {
            var found: [[String: PSDDescriptorValue]] = []
            if let multi, case .list(let list)? = root[multi] {
                for case .descriptor(let item) in list where flag(item["present"]) ?? true { found.append(item) }
            }
            if found.isEmpty, case .descriptor(let item)? = root[key], flag(item["present"]) ?? true { found.append(item) }
            guard let first = found.first else { return nil }
            if found.count > 1 { notes.append("Only the first \(name) of \(found.count) was kept.") }
            return (first, allShown && (flag(first["enab"]) ?? true))
        }
        func color(_ items: [String: PSDDescriptorValue]) -> (CGFloat, CGFloat, CGFloat)? {
            guard case .descriptor(let color)? = items["Clr "] else { return nil }
            if let red = number(color["Rd  "]), let green = number(color["Grn "]), let blue = number(color["Bl  "]) {
                return (clamp(red / 255), clamp(green / 255), clamp(blue / 255))
            }
            if let red = number(color["redFloat"]), let green = number(color["greenFloat"]), let blue = number(color["blueFloat"]) {
                return (clamp(red), clamp(green), clamp(blue))
            }
            return nil
        }
        func opacity(_ items: [String: PSDDescriptorValue]) -> Double { Double(clamp((number(items["Opct"]) ?? 100) / 100)) }
        func angle(_ items: [String: PSDDescriptorValue]) -> CGFloat {
            let angle = flag(items["uglg"]) == true ? globalAngle : (number(items["lagl"]) ?? globalAngle)
            return CGFloat(min(360, max(-360, angle)))
        }
        func pixels(_ items: [String: PSDDescriptorValue], _ key: String, upTo limit: CGFloat) -> CGFloat {
            CGFloat(min(Double(limit), max(0, number(items[key]) ?? 0)))
        }

        if let (items, shown) = record("FrFX", multi: "frameFXMulti", name: "stroke") {
            if enumeration(items["PntT"]).map({ $0 != "SClr" }) == true {
                notes.append("A gradient or pattern stroke isn’t supported and was left out.")
            } else if let (red, green, blue) = color(items) {
                var size = pixels(items, "Sz  ", upTo: StrokeEffect.maxSize)
                let position = enumeration(items["Styl"])
                if position == "CtrF" {
                    // Half of it lies outside the edge; the half inside is covered by the layer anyway unless its
                    // fill is down.
                    size = (size / 2).rounded(.up)
                    notes.append("A center stroke became an outside stroke half as wide.")
                }
                effects.stroke = StrokeEffect(enabled: shown, size: size, red: red, green: green, blue: blue,
                                              opacity: opacity(items), inside: position == "InsF")
            }
        }
        if let (items, shown) = record("DrSh", multi: "dropShadowMulti", name: "drop shadow"), let (red, green, blue) = color(items) {
            effects.shadow = ShadowEffect(enabled: shown, angle: angle(items), distance: pixels(items, "Dstn", upTo: 5000),
                                          blur: pixels(items, "blur", upTo: 500), red: red, green: green, blue: blue,
                                          opacity: opacity(items))
        }
        if let (items, shown) = record("IrSh", multi: "innerShadowMulti", name: "inner shadow"), let (red, green, blue) = color(items) {
            effects.innerShadow = InnerShadowEffect(enabled: shown, angle: angle(items), distance: pixels(items, "Dstn", upTo: 5000),
                                                    blur: pixels(items, "blur", upTo: 500), red: red, green: green, blue: blue,
                                                    opacity: opacity(items))
        }
        if let (items, shown) = record("OrGl", multi: nil, name: "outer glow") {
            if let (red, green, blue) = color(items) {
                effects.outerGlow = OuterGlowEffect(enabled: shown, size: pixels(items, "blur", upTo: 500),
                                                    red: red, green: green, blue: blue, opacity: opacity(items))
            } else {
                notes.append("A gradient outer glow isn’t supported and was left out.")
            }
        }
        if let (items, shown) = record("IrGl", multi: nil, name: "inner glow") {
            if let (red, green, blue) = color(items) {
                effects.innerGlow = InnerGlowEffect(enabled: shown, size: pixels(items, "blur", upTo: 500),
                                                    red: red, green: green, blue: blue, opacity: opacity(items))
                if enumeration(items["glwS"]) == "SrcC" { notes.append("An inner glow from the center now glows from the edge.") }
            } else {
                notes.append("A gradient inner glow isn’t supported and was left out.")
            }
        }
        if let (items, shown) = record("SoFi", multi: "solidFillMulti", name: "color overlay"), let (red, green, blue) = color(items) {
            effects.colorOverlay = ColorOverlayEffect(enabled: shown, red: red, green: green, blue: blue, opacity: opacity(items))
        }
        let unsupported = [("ebbl", nil, "Bevel & Emboss"), ("ChFX", nil, "Satin"),
                           ("GrFl", "gradientFillMulti", "Gradient Overlay"), ("patternFill", nil, "Pattern Overlay")]
            .compactMap { key, multi, name in record(key, multi: multi, name: name).map { _ in name } }
        if !unsupported.isEmpty {
            notes.append(unsupported.joined(separator: ", ") + (unsupported.count == 1 ? " isn’t" : " aren’t")
                         + " supported and " + (unsupported.count == 1 ? "was" : "were") + " left out.")
        }
        // Fill fades the pixels and keeps the effects; with no effects it is no different from the layer's opacity.
        if fill < 255, !effects.isEmpty { effects.fill = FillEffect(opacity: Double(fill) / 255) }
        guard !effects.isEmpty || !notes.isEmpty else { return nil }
        return Result(effects: effects, notes: notes)
    }

    private static func number(_ value: PSDDescriptorValue?) -> Double? {
        if case .number(let number)? = value, number.isFinite { return number }
        return nil
    }
    private static func flag(_ value: PSDDescriptorValue?) -> Bool? { number(value).map { $0 != 0 } }
    private static func enumeration(_ value: PSDDescriptorValue?) -> String? {
        if case .enumeration(let name)? = value { return name }
        return nil
    }
    private static func clamp(_ value: Double) -> CGFloat { CGFloat(min(1, max(0, value))) }
}
