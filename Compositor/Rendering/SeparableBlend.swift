import CoreGraphics
import CoreImage

/// The blend modes Core Graphics can't draw, computed by Core Image instead.
///
/// Two kinds end up here. Core Graphics gets Color Burn and Color Dodge wrong: its versions ignore how transparent
/// the source is, so a soft brush comes out with a hard edge. And it has no equivalent at all for Linear Burn,
/// Linear Dodge, Vivid Light, Linear Light, Pin Light, Hard Mix, Subtract or Divide. Either way the layer is drawn
/// into a copy of the canvas, blended there, and the result put back.
nonisolated enum SeparableBlend {
    /// Whether this mode has to be composited through a surface rather than drawn straight on.
    static func needsSurface(_ mode: LayerBlendMode) -> Bool { mode == .light || mode.coreImageFilter != nil }

    private static func composite(_ source: CGImage, over backdrop: CGImage, mode: LayerBlendMode) -> CIImage? {
        let top = CIImage(cgImage: source), bottom = CIImage(cgImage: backdrop)
        if mode == .light { return LightBlend.blend(top, over: bottom) }
        guard let name = mode.coreImageFilter, let filter = CIFilter(name: name) else { return nil }
        filter.setValue(top, forKey: kCIInputImageKey)
        filter.setValue(bottom, forKey: kCIInputBackgroundImageKey)
        return filter.outputImage
    }
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // Core Image works in a linear space unless told otherwise, and these two modes are not separable from
    // the gamma they are computed in: over 40% grey, an 80% grey layer dodges to 62% instead of Photoshop's
    // 100%, and burns to 0% instead of 25%. The blend has to happen in the same sRGB the canvas is in.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: space])

    /// Draws one layer into `context` in `mode`. `body` draws it as it would be drawn normally, into a context laid
    /// out exactly like `context`. Only a bitmap-backed context can be read back, so anywhere else this reports
    /// false and the caller draws with Core Graphics as before.
    static func draw(_ mode: LayerBlendMode, in context: CGContext, body: (CGContext) -> Void) -> Bool {
        guard needsSurface(mode), context.data != nil, context.width > 0, context.height > 0,
              let backdrop = context.makeImage(),
              let surface = CGContext(data: nil, width: context.width, height: context.height, bitsPerComponent: 8,
                                      bytesPerRow: context.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return false }
        // The same placement as the canvas it will be blended into.
        surface.concatenate(context.ctm)
        body(surface)
        guard let source = surface.makeImage(), let output = composite(source, over: backdrop, mode: mode) else { return false }
        let frame = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        let blended: CGImage?
        if mode == .light, context.bitsPerComponent == 16 {
            blended = try? DeepLayer.render(output, width: context.width, height: context.height, hdr: DeepLayer.isHDR(backdrop))
        } else {
            blended = ciContext.createCGImage(output, from: frame, format: .RGBA8, colorSpace: space)
        }
        guard let blended else { return false }
        context.saveGState()
        context.concatenate(context.ctm.inverted())
        context.setBlendMode(.copy)
        context.setAlpha(1)
        context.draw(blended, in: frame)
        context.restoreGState()
        return true
    }

    /// `top` blended over what `bottom` holds (the same size), written back into `bottom`, for the modes Core Graphics
    /// can't draw. False for the rest, which the caller draws with Core Graphics.
    static func blend(_ top: CGImage, over bottom: CGContext, mode: LayerBlendMode) -> Bool {
        guard needsSurface(mode), let data = bottom.data, let under = bottom.makeImage(),
              let output = composite(top, over: under, mode: mode) else { return false }
        ciContext.render(output, toBitmap: data, rowBytes: bottom.bytesPerRow,
                         bounds: CGRect(x: 0, y: 0, width: bottom.width, height: bottom.height), format: .RGBA8, colorSpace: space)
        return true
    }
}
