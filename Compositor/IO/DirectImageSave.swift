import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Decides when Save (⌘S) can overwrite an opened image in place instead of prompting for a `.comp` project.
/// Opt-in via Settings › General so existing `.comp` workflows stay unchanged unless enabled.
nonisolated enum DirectImageSave {
    static let defaultsKey = "directImageSave"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    struct Target: Equatable, Sendable {
        let url: URL
        let format: ExportFormat
    }

    /// The flat still-image format Compositor can write back directly for `url`, or nil for formats that aren't
    /// directly round-tripped (such as RAW, HEIC, PSD, or animated GIF).
    static func format(for url: URL) -> ExportFormat? {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .tiff) { return .tiff }
        if type.conforms(to: .webP) { return .webp }
        return nil
    }

    /// Returns the source image URL and format when `snapshot` can be written straight back to `source` without
    /// discarding editable layers, masks, adjustments, effects, guides, or transparency.
    static func target(
        for snapshot: ProjectSnapshot,
        source: URL?,
        projectURL: URL?,
        asNew: Bool = false,
        enabled: Bool = isEnabled
    ) -> Target? {
        guard enabled, !asNew, projectURL == nil, let source, let format = format(for: source) else { return nil }
        guard isCompatible(snapshot, with: format) else { return nil }
        return Target(url: source, format: format)
    }

    /// True when `snapshot` is a single visible flat pixel layer with no non-destructive features that `format`
    /// would lose on flatten.
    static func isCompatible(_ snapshot: ProjectSnapshot, with format: ExportFormat) -> Bool {
        guard snapshot.manifest.layers.count == 1, let layer = snapshot.manifest.layers.first else { return false }
        guard (snapshot.manifest.guides ?? []).isEmpty else { return false }
        guard layer.isVisible, layer.isGroup != true, layer.parentID == nil else { return false }
        guard layer.imageFile != nil, let asset = snapshot.images[layer.id], !asset.isHDR else { return false }
        guard layer.adjustment == nil,
              layer.maskFile == nil,
              layer.maskSourceID == nil,
              layer.shape == nil,
              layer.text == nil,
              layer.gif == nil,
              layer.movie == nil,
              layer.effects?.isEmpty ?? true,
              (layer.opacity ?? 1) >= 1,
              (layer.blendMode ?? .normal) == .normal else {
            return false
        }
        switch format {
        case .png, .tiff:
            return true
        case .webp:
            return snapshot.manifest.width <= Int(WEBP_MAX_DIMENSION)
                && snapshot.manifest.height <= Int(WEBP_MAX_DIMENSION)
        case .jpeg:
            return coversCanvas(layer.transform, width: snapshot.manifest.width, height: snapshot.manifest.height)
                && isOpaque(asset.image)
        default:
            return false
        }
    }

    private static func coversCanvas(_ transform: LayerTransform, width: Int, height: Int) -> Bool {
        let w = CGFloat(width), h = CGFloat(height)
        let cosR = cos(transform.radians), sinR = sin(transform.radians)
        let halfW = transform.size.width / 2 + 1e-4
        let halfH = transform.size.height / 2 + 1e-4
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: w, y: 0),
            CGPoint(x: 0, y: h),
            CGPoint(x: w, y: h),
        ]
        return corners.allSatisfy { corner in
            let x = corner.x - transform.center.x
            let y = corner.y - transform.center.y
            return abs(x * cosR + y * sinR) <= halfW && abs(-x * sinR + y * cosR) <= halfH
        }
    }

    private static func isOpaque(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return true
        default:
            break
        }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return false }
        let rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: bytes.baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: rowBytes,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let ptr = bytes.bindMemory(to: UInt8.self)
            var index = 3
            while index < ptr.count {
                if ptr[index] < 255 { return false }
                index += 4
            }
            return true
        }
    }
}
