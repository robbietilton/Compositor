import CoreGraphics
import Foundation

/// Result of Camera Raw geometry when the output footprint may differ from the input.
/// Authoritative native 16-bit grade output, including optional Expand to Fit placement metadata.
nonisolated struct CameraRawNativeGradeResult: Sendable {
    var image: CGImage
    var expansion: CameraRawGeometryExpansion?
}

nonisolated struct CameraRawGeometryResult: Sendable {
    let image: CGImage
    /// Non-nil when Expand to Fit (possibly after Constrain Crop) changed the layer pixel grid.
    let expansion: CameraRawGeometryExpansion?
}

/// Maps an expanded (or cropped-expanded) geometry result back onto the document without moving siblings.
///
/// `coverageInInput` is the axis-aligned rectangle in the *input* layer's CG pixel space (origin top-left, y down)
/// that the output image covers 1:1. It may extend outside the original 0…width × 0…height bounds.
nonisolated struct CameraRawGeometryExpansion: Equatable, Sendable {
    let inputWidth: Int
    let inputHeight: Int
    let coverageInInput: CGRect

    var outputWidth: Int { max(1, Int(coverageInInput.width.rounded())) }
    var outputHeight: Int { max(1, Int(coverageInInput.height.rounded())) }

    var isIdentityFootprint: Bool {
        abs(coverageInInput.minX) < 0.5 && abs(coverageInInput.minY) < 0.5
            && abs(coverageInInput.width - CGFloat(inputWidth)) < 0.5
            && abs(coverageInInput.height - CGFloat(inputHeight)) < 0.5
    }

    /// Document placement for the output bitmap. Uses `coverageInInput` alone (not unioned with the original bounds)
    /// so Constrain Crop / manual crop of an expanded canvas stays aligned with the kept pixels.
    func layerTransform(from base: LayerTransform) -> LayerTransform {
        let bounds = CGRect(x: 0, y: 0, width: inputWidth, height: inputHeight)
        let target = coverageInInput
        guard bounds.width > 0, bounds.height > 0, target.width > 0, target.height > 0 else { return base }
        var expanded = base
        expanded.size = CGSize(width: target.width * base.size.width / bounds.width,
                               height: target.height * base.size.height / bounds.height)
        let toDocument = BrushRaster.pixelToDocument(base, width: inputWidth, height: inputHeight)
        let middle = CGPoint(x: target.midX, y: target.midY).applying(toDocument)
        expanded.origin = CGPoint(x: middle.x - expanded.size.width / 2, y: middle.y - expanded.size.height / 2)
        return expanded
    }

    /// After Constrain Crop removes empty margins inside an expanded canvas, shrink coverage to the kept rectangle.
    func cropping(to rect: CGRect) -> CameraRawGeometryExpansion? {
        let kept = CGRect(x: coverageInInput.minX + rect.minX,
                          y: coverageInInput.minY + rect.minY,
                          width: rect.width,
                          height: rect.height)
        guard kept.width >= 1, kept.height >= 1,
              kept.width.isFinite, kept.height.isFinite else { return nil }
        return CameraRawGeometryExpansion(inputWidth: inputWidth, inputHeight: inputHeight, coverageInInput: kept)
    }

    /// Folds a later geometry stage's placement onto this one. `later` is measured on this stage's *output*
    /// grid (its `inputWidth`/`inputHeight` must match this coverage, which is what inconsistent metadata means);
    /// because both coverages map 1:1 onto their own grids, composing them is a pure offset in input space.
    func composing(_ later: CameraRawGeometryExpansion?) -> CameraRawGeometryExpansion? {
        guard let later else { return self }
        guard later.inputWidth == outputWidth, later.inputHeight == outputHeight else { return nil }
        return cropping(to: later.coverageInInput)
    }

    /// True when bitmap size, coverage, and transform describe the same document rectangle (within a pixel).
    func footprintMatches(image: CGImage, base: LayerTransform, placed: LayerTransform, tolerance: CGFloat = 1.0) -> Bool {
        guard image.width == outputWidth, image.height == outputHeight else { return false }
        let expected = layerTransform(from: base)
        return abs(expected.origin.x - placed.origin.x) <= tolerance
            && abs(expected.origin.y - placed.origin.y) <= tolerance
            && abs(expected.size.width - placed.size.width) <= tolerance
            && abs(expected.size.height - placed.size.height) <= tolerance
            && expected.rotation == placed.rotation
            && expected.flipX == placed.flipX
            && expected.flipY == placed.flipY
    }
}

extension CameraRawPerspective {
    /// CIPerspectiveTransform corners (y up from the bottom of the *input*) → coverage in layer CG pixels (y down).
    static func coverageInLayerPixels(corners: [CGPoint], width: Int, height: Int) -> CGRect? {
        guard width > 0, height > 0, corners.count == 4,
              corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let h = Double(height)
        let cg = corners.map { CGPoint(x: $0.x, y: h - $0.y) }
        let minX = cg.map(\.x).min()!, maxX = cg.map(\.x).max()!
        let minY = cg.map(\.y).min()!, maxY = cg.map(\.y).max()!
        let w = maxX - minX, ht = maxY - minY
        guard w.isFinite, ht.isFinite, w > 0.5, ht > 0.5 else { return nil }
        let outW = CGFloat(Int(w.rounded(.up)))
        let outH = CGFloat(Int(ht.rounded(.up)))
        guard (1...DocumentLimits.maxSide).contains(Int(outW)),
              (1...DocumentLimits.maxSide).contains(Int(outH)),
              Int(outW) * Int(outH) <= DocumentLimits.maxSurfacePixels else { return nil }
        return CGRect(x: minX, y: minY, width: outW, height: outH)
    }
}

extension CameraRawGeometrySettings {
    /// Expand to Fit needs a variable-size Camera Raw commit. 16-bit/HDR layers cannot change footprint through
    /// `DeepLayer.run` without an 8-bit surface; Expand is refused rather than silently reducing precision.
    static func supportsExpandToFit(on asset: ImportedImage, settings: CameraRawSettings? = nil) -> Bool {
        if asset.deep == nil { return true }
        guard let settings else { return false }
        return CameraRawGradePlan.make(settings: settings).route == .native16
    }

    static let expandUnsupportedOnDeepLayersMessage =
        "Expand to Fit is unavailable on 16-bit and HDR layers. Keep Original Size preserves full precision."

    static let anamorphicUnsupportedOnDeepLayersMessage =
        "Anamorphic De-squeeze is unavailable on 16-bit and HDR layers. It resamples to a new size, which the "
            + "16-bit pipeline refuses rather than downconvert; the source keeps its full precision."

    static let cropAfterTransformUnsupportedOnDeepLayersMessage =
        "Crop After Transform is unavailable on 16-bit and HDR layers. It changes the layer's pixel size, which "
            + "the 16-bit pipeline refuses rather than downconvert; the source keeps its full precision."

    /// The refusal the first variable-size geometry feature in these settings earns on a 16-bit/HDR layer, if any.
    /// One message at a time: the coercions in `FilterEdit.renderSettings` take the features away in this order.
    static func deepLayerRefusalMessage(_ settings: CameraRawSettings) -> String? {
        if settings.geometry.framingMode == .expandToFit { return expandUnsupportedOnDeepLayersMessage }
        if settings.geometry.usesDeSqueeze { return anamorphicUnsupportedOnDeepLayersMessage }
        if !settings.crop.isNoCrop { return cropAfterTransformUnsupportedOnDeepLayersMessage }
        return nil
    }

    /// Whether any variable-size geometry feature is switched on: the features a selection-bound render
    /// cannot carry (the blend needs a matching footprint) and the ones a 16-bit/HDR layer refuses.
    static func hasVariableSizeFeatures(_ settings: CameraRawSettings) -> Bool {
        settings.geometry.framingMode == .expandToFit || settings.geometry.usesDeSqueeze || !settings.crop.isNoCrop
    }

    /// Planned Expand to Fit coverage for the current corners, or nil when Keep Original Size / unchanged / unsafe.
    func plannedExpansion(width: Int, height: Int, horizonDegrees: Double? = nil) -> CameraRawGeometryExpansion? {
        guard framingMode == .expandToFit, width > 0, height > 0 else { return nil }
        let corners = outputCorners(width: width, height: height, horizonDegrees: horizonDegrees)
        let identity = CameraRawPerspective.identityCorners(width: Double(width), height: Double(height))
        let unchanged = zip(corners, identity).allSatisfy {
            hypot($0.x - $1.x, $0.y - $1.y) < 0.05
        }
        if unchanged { return nil }
        guard let coverage = CameraRawPerspective.coverageInLayerPixels(corners: corners, width: width, height: height) else {
            return nil
        }
        let expansion = CameraRawGeometryExpansion(inputWidth: width, inputHeight: height, coverageInInput: coverage)
        return expansion.isIdentityFootprint ? nil : expansion
    }
}
