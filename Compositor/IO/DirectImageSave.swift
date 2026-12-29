import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only an image opened on its own with direct saving enabled can become a Save destination.
nonisolated enum DirectImageSave {
    static let defaultsKey = "directImageSave"
    static let qualityKey = "directImageJPEGQuality"
    static let defaultQuality = 95.0

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    struct Target: Equatable, Sendable {
        let url: URL
        let format: ExportFormat
    }

    /// The exact bytes the importer decoded, or that the previous save wrote.
    struct Source: Sendable {
        let target: Target
        let depth: Int
        var digest: SHA256.Digest
        var displayP3 = false
        var layerOrigin: CGPoint = .zero
    }

    /// Selection changes, for example, advance undo history without changing anything in a JPEG.
    /// Don't recompress it or keep an old raster alive just to remember what was saved.
    @MainActor final class Original {
        let source: Source
        private weak var pixels: CGImage?
        private let transform: LayerTransform
        private let size: CGSize
        private let resolution: Double

        init(source: Source, image: CGImage, transform: LayerTransform, size: CGSize, resolution: Double) {
            self.source = source
            pixels = image
            self.transform = transform
            self.size = size
            self.resolution = resolution
        }

        func matches(_ snapshot: ProjectSnapshot) -> Bool {
            let m = snapshot.manifest
            guard let layer = m.layers.first, let pixels else { return false }
            return snapshot.images[layer.id]?.image === pixels && transform == layer.transform
                && size == CGSize(width: m.width, height: m.height) && resolution == m.resolution
        }
    }

    static func format(for url: URL) -> ExportFormat? {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type == .png { return .png }
        if type == .jpeg { return .jpeg }
        return nil
    }

    /// The editor works in sRGB. Display P3 screenshots have a separate path to preserve wide colors.
    static func source(_ data: Data, reader: CGImageSource, url: URL) -> Source? {
        guard let format = format(for: url), CGImageSourceGetCount(reader) == 1,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              CGImageSourceGetType(reader) as String? == (format == .png ? UTType.png : .jpeg).identifier,
              let image = CGImageSourceCreateImageAtIndex(reader, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              !image.bitmapInfo.contains(.floatComponents),
              image.bitsPerComponent == 8 || (format == .png && image.bitsPerComponent == 16) else { return nil }
        let displayP3 = image.colorSpace?.name == CGColorSpace.displayP3
        guard image.colorSpace?.name == CGColorSpace.sRGB || (displayP3 && format == .png && image.bitsPerComponent == 8)
        else { return nil }
        if format == .png {
            // The PNG header also distinguishes palette images and grayscale from RGB and RGBA.
            guard data.count > 25, data[24] == image.bitsPerComponent, data[25] == 2 || data[25] == 6 else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any]
            if displayP3, (properties?[kCGImagePropertyOrientation] as? Int ?? 1) != 1 { return nil }
            let png = properties?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            guard png?[kCGImagePropertyAPNGLoopCount] == nil else { return nil }
        } else {
            for kind in [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeDepth,
                         kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypePortraitEffectsMatte] {
                if CGImageSourceCopyAuxiliaryDataInfoAtIndex(reader, 0, kind) != nil { return nil }
            }
        }
        return Source(target: Target(url: url, format: format), depth: image.bitsPerComponent,
                      digest: SHA256.hash(data: data), displayP3: displayP3)
    }

    static func target(for snapshot: ProjectSnapshot, source: URL?, projectURL: URL?, asNew: Bool = false,
                       enabled: Bool = isEnabled) -> Target? {
        guard enabled, !asNew, projectURL == nil, let source, let format = format(for: source),
              isCompatible(snapshot, with: format) else { return nil }
        return Target(url: source, format: format)
    }

    static func isCompatible(_ snapshot: ProjectSnapshot, with format: ExportFormat) -> Bool {
        let m = snapshot.manifest
        guard m.layers.count == 1, let layer = m.layers.first, (m.guides ?? []).isEmpty,
              layer.isVisible, layer.isGroup != true, layer.parentID == nil, layer.imageFile != nil,
              let asset = snapshot.images[layer.id], !asset.isHDR, layer.adjustment == nil,
              layer.maskFile == nil, layer.maskSourceID == nil, layer.shape == nil, layer.text == nil,
              layer.gif == nil, layer.movie == nil, layer.effects?.isEmpty ?? true,
              (layer.opacity ?? 1) == 1, (layer.blendMode ?? .normal) == .normal else { return false }

        // A crop leaves the original pixels extending past the canvas. Allow a contained crop, but never
        // flatten a shifted, rotated or scaled layer that would lose its placement or leave a blank file.
        let t = layer.transform
        let canvas = CGRect(x: 0, y: 0, width: m.width, height: m.height)
        guard t.size == CGSize(width: asset.image.width, height: asset.image.height),
              t.rotation == 0, !t.flipX, !t.flipY, t.origin.x.rounded() == t.origin.x, t.origin.y.rounded() == t.origin.y,
              CGRect(origin: t.origin, size: t.size).contains(canvas) else { return false }
        switch format {
        case .png: return true
        case .jpeg: return asset.deep == nil && isOpaque(asset.image)
        default: return false
        }
    }

    /// Runs off the main thread. Check alpha in strips, without allocating a second full-size RGBA image.
    private static func isOpaque(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        default: break
        }
        let rows = min(128, image.height)
        guard let context = CGContext(data: nil, width: image.width, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        context.setBlendMode(.copy)
        for y in stride(from: 0, to: image.height, by: rows) {
            context.draw(image, in: CGRect(x: 0, y: -y, width: image.width, height: image.height))
            let count = image.width * min(rows, image.height - y)
            for i in stride(from: 3, to: count * 4, by: 4) where bytes[i] != 255 { return false }
        }
        return true
    }
}
