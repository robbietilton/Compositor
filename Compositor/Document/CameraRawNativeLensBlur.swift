import CoreGraphics
import CoreImage
import Foundation

/// Lens Blur on canonical 16-bit premultiplied sRGB before the native grade. Uses the same masks and
/// `MetalBokeh` gather as the legacy path, then lands in `DeepLayer`'s 16-bit layout — not `PixelAdjust`'s 8-bit render.
nonisolated enum CameraRawNativeLensBlur {
    static func apply(_ deep: CGImage, settings: CameraRawLensBlurSettings, scale: CGFloat = 1,
                      depth: DepthMap? = nil) throws -> CGImage {
        let settings = settings.normalized
        guard !settings.isIdentity, deep.bitsPerComponent == 16 else { return deep }
        let width = deep.width, height = deep.height
        guard width > 0, height > 0 else { return deep }
        if settings.focusMode == .depthFocus, depth == nil { return deep }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let mask: CIImage
        if settings.focusMode == .depthFocus, let depth {
            guard let built = CameraRawLensBlur.depthBlurMask(settings: settings, depth: depth, extent: extent) else { return deep }
            mask = built
        } else {
            guard let built = CameraRawLensBlur.blurMask(settings: settings, width: width, height: height) else { return deep }
            mask = built
        }
        let source = CIImage(cgImage: deep)
        let radius = max(0.5, settings.radius(scale: Double(scale > 0 ? scale : 1)))
        let blurred: CIImage
        if let gpu = MetalBokeh.shared, let discs = try? gpu.blur(source, extent: extent, radius: radius,
                                                                  shape: settings.aperture,
                                                                  ring: settings.highlights / 100) {
            blurred = discs
        } else {
            blurred = source.clampedToExtent().applyingGaussianBlur(sigma: radius * 0.5).cropped(to: extent)
        }
        let mixed = blurred.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: source, kCIInputMaskImageKey: mask,
        ]).cropped(to: extent)
        let rendered = try DeepLayer.render(mixed, width: width, height: height, hdr: DeepLayer.isHDR(deep))
        if settings.focusMode == .focusRegion {
            return try preserveIdenticalSharpPixels(source: deep, rendered: rendered, mask: mask, width: width, height: height)
        }
        return rendered
    }

    /// Where the focus mask is black, put the original canonical samples back so focused pixels never round-trip through half floats.
    private static func preserveIdenticalSharpPixels(source: CGImage, rendered: CGImage, mask: CIImage,
                                                     width: Int, height: Int) throws -> CGImage {
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let maskRaster = try PixelAdjust.render(mask.cropped(to: extent), width: width, height: height, isMask: true)
        guard let maskCopy = try? BrushRaster.copy(maskRaster), let maskBytes = maskCopy.data else { return rendered }
        let hdr = DeepLayer.isHDR(source)
        let srcCtx = hdr ? try DeepLayer.hdr(source) : try DeepLayer.canonical(source)
        let outCtx = try DeepLayer.context(width: width, height: height, hdr: hdr)
        BrushRaster.draw(rendered, in: extent, mask: false, context: outCtx)
        guard let src = srcCtx.data, let out = outCtx.data else { return rendered }
        let srcPixels = src.assumingMemoryBound(to: UInt16.self)
        let outPixels = out.assumingMemoryBound(to: UInt16.self)
        let srcStride = srcCtx.bytesPerRow / MemoryLayout<UInt16>.size
        let outStride = outCtx.bytesPerRow / MemoryLayout<UInt16>.size
        let maskStride = maskCopy.bytesPerRow
        let gray = maskBytes.assumingMemoryBound(to: UInt8.self)
        let sharpMask: UInt8 = 0
        for y in 0..<height {
            for x in 0..<width {
                guard gray[y * maskStride + x] <= sharpMask else { continue }
                let s = y * srcStride + x * 4, d = y * outStride + x * 4
                outPixels[d] = srcPixels[s]
                outPixels[d + 1] = srcPixels[s + 1]
                outPixels[d + 2] = srcPixels[s + 2]
                outPixels[d + 3] = srcPixels[s + 3]
            }
        }
        guard let image = outCtx.makeImage() else { throw ExportError.render }
        return image
    }
}