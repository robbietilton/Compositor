import CoreGraphics
import CoreImage
import Foundation
import simd
import Testing
@testable import Compositor

/// Discrete float32 reference for masked Lens Blur regression — not a production renderer.
enum CameraRawLensBlurReference {
    struct ErrorStats: Sendable {
        var mean: Double
        var p95: Double
        var max: Int
        var count: Int
    }

    static func errorStats(between a: CGImage, and b: CGImage, maskSharp: ((Int, Int) -> Bool)? = nil) throws -> ErrorStats {
        let ac = try DeepLayer.canonical(a)
        let bc = try DeepLayer.canonical(b)
        let ap = ac.data!.assumingMemoryBound(to: UInt16.self)
        let bp = bc.data!.assumingMemoryBound(to: UInt16.self)
        let w = a.width, h = a.height
        let strideA = ac.bytesPerRow / MemoryLayout<UInt16>.size
        let strideB = bc.bytesPerRow / MemoryLayout<UInt16>.size
        var deltas: [Int] = []
        deltas.reserveCapacity(w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                if let maskSharp, maskSharp(x, y) { continue }
                let oa = y * strideA + x * 4, ob = y * strideB + x * 4
                for c in 0..<3 {
                    deltas.append(abs(Int(ap[oa + c]) - Int(bp[ob + c])))
                }
            }
        }
        guard !deltas.isEmpty else { return ErrorStats(mean: 0, p95: 0, max: 0, count: 0) }
        let sorted = deltas.sorted()
        let sum = deltas.reduce(0, +)
        let p95Index = min(sorted.count - 1, Int(Double(sorted.count) * 0.95))
        return ErrorStats(mean: Double(sum) / Double(deltas.count), p95: Double(sorted[p95Index]),
                          max: sorted.last ?? 0, count: deltas.count)
    }

    /// Round-aperture gather matching `MetalBokeh` shrink, integer taps, linear sampling, and premultiplied accumulation.
    static func applyMetalStyle(_ deep: CGImage, settings: CameraRawLensBlurSettings, scale: CGFloat = 1,
                                depth: DepthMap? = nil, forceGaussian: Bool = false) throws -> CGImage {
        let settings = settings.normalized
        guard !settings.isIdentity, deep.bitsPerComponent == 16 else { return deep }
        let width = deep.width, height = deep.height
        let ctx = try DeepLayer.canonical(deep)
        let px = ctx.data!.assumingMemoryBound(to: UInt16.self)
        let stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
        let radius = max(0.5, settings.radius(scale: Double(scale > 0 ? scale : 1)))
        let mask = try maskSamples(settings: settings, depth: depth, width: width, height: height)
        var blurred = [UInt16](repeating: 0, count: width * height * 4)
        if forceGaussian || MetalBokeh.shared == nil {
            try gaussianReference(px, stride: stride, width: width, height: height, radius: radius, into: &blurred)
        } else {
            try discReference(px, stride: stride, width: width, height: height, radius: radius, ring: settings.highlights / 100, into: &blurred)
        }
        return try blend(source: px, sourceStride: stride, blurred: blurred, mask: mask, width: width, height: height)
    }

    private static func maskSamples(settings: CameraRawLensBlurSettings, depth: DepthMap?, width: Int, height: Int) throws -> [Float] {
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let maskImage: CIImage
        if settings.focusMode == .depthFocus, let depth {
            guard let built = CameraRawLensBlur.depthBlurMask(settings: settings, depth: depth, extent: extent) else {
                return [Float](repeating: 0, count: width * height)
            }
            maskImage = built
        } else {
            guard let built = CameraRawLensBlur.blurMask(settings: settings, width: width, height: height) else {
                return [Float](repeating: 1, count: width * height)
            }
            maskImage = built
        }
        let raster = try PixelAdjust.render(maskImage.cropped(to: extent), width: width, height: height, isMask: true)
        guard let copy = try? BrushRaster.copy(raster), let data = copy.data else {
            return [Float](repeating: 1, count: width * height)
        }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width { out[y * width + x] = Float(bytes[y * copy.bytesPerRow + x]) / 255 }
        }
        return out
    }

    private static func blend(source: UnsafePointer<UInt16>, sourceStride: Int, blurred: [UInt16], mask: [Float],
                              width: Int, height: Int) throws -> CGImage {
        let outCtx = try DeepLayer.context(width: width, height: height)
        let out = outCtx.data!.assumingMemoryBound(to: UInt16.self)
        let outStride = outCtx.bytesPerRow / MemoryLayout<UInt16>.size
        for y in 0..<height {
            for x in 0..<width {
                let m = max(0, min(1, mask[y * width + x]))
                let si = y * sourceStride + x * 4, bi = (y * width + x) * 4, di = y * outStride + x * 4
                if m <= 1 / 255 {
                    for c in 0..<4 { out[di + c] = source[si + c] }
                    continue
                }
                for c in 0..<4 {
                    let s = Float(source[si + c])
                    let b = Float(blurred[bi + c])
                    out[di + c] = UInt16(max(0, min(65535, Int((b * m + s * (1 - m)).rounded()))))
                }
            }
        }
        guard let image = outCtx.makeImage() else { throw ExportError.render }
        return image
    }

    private static func sampleLinear(_ px: UnsafePointer<UInt16>, stride: Int, width: Int, height: Int,
                                     x: Float, y: Float) -> (Float, Float, Float, Float) {
        let fx = max(0, min(Float(width - 1), x)) - 0.5
        let fy = max(0, min(Float(height - 1), y)) - 0.5
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        func at(_ xx: Int, _ yy: Int) -> (Float, Float, Float, Float) {
            let o = yy * stride + xx * 4
            return (Float(px[o]), Float(px[o + 1]), Float(px[o + 2]), Float(px[o + 3]))
        }
        let a = at(x0, y0), b = at(x1, y0), c = at(x0, y1), d = at(x1, y1)
        func lerp(_ u: (Float, Float, Float, Float), _ v: (Float, Float, Float, Float), _ t: Float) -> (Float, Float, Float, Float) {
            (u.0 + (v.0 - u.0) * t, u.1 + (v.1 - u.1) * t, u.2 + (v.2 - u.2) * t, u.3 + (v.3 - u.3) * t)
        }
        let top = lerp(a, b, tx), bottom = lerp(c, d, tx)
        return lerp(top, bottom, ty)
    }

    private static func discWeight(dx: Int, dy: Int, radius: Float, ring: Float) -> Float {
        let o = SIMD2(Float(dx), Float(dy)) / radius
        let d = length(o)
        let inside = 1 - smoothstep(1 - 1 / radius, 1, d)
        if inside <= 0 { return 0 }
        return inside * (1 + Float(ring) * 2.5 * smoothstep(0.6, 0.97, d))
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    private static func code(_ channel: Float) -> UInt16 {
        UInt16(max(0, min(65535, Int(channel.rounded()))))
    }

    private static func discReference(_ px: UnsafePointer<UInt16>, stride: Int, width: Int, height: Int, radius: CGFloat,
                                      ring: Double, into: inout [UInt16]) throws {
        let shrink = min(1, MetalBokeh.largestRadius / max(radius, 0.5))
        let small = Float(radius * shrink)
        let reachX = Int(ceil(Double(small))), reachY = Int(ceil(Double(small)))
        let sw = max(1, Int((Double(width) * Double(shrink)).rounded()))
        let sh = max(1, Int((Double(height) * Double(shrink)).rounded()))
        for y in 0..<height {
            for x in 0..<width {
                let atX = (Float(x) + 0.5) * Float(shrink)
                let atY = (Float(y) + 0.5) * Float(shrink)
                var sum = SIMD4<Float>(repeating: 0)
                var total: Float = 0
                for dy in -reachY...reachY {
                    for dx in -reachX...reachX {
                        let w = discWeight(dx: dx, dy: dy, radius: small, ring: Float(ring))
                        if w <= 0 { continue }
                        let sample = sampleLinear(px, stride: stride, width: width, height: height,
                                                  x: atX + Float(dx), y: atY + Float(dy))
                        sum += SIMD4<Float>(sample.0, sample.1, sample.2, sample.3) * w
                        total += w
                    }
                }
                let norm = sum / max(total, 1e-5)
                let o = (y * width + x) * 4
                into[o] = code(norm.x)
                into[o + 1] = code(norm.y)
                into[o + 2] = code(norm.z)
                into[o + 3] = code(norm.w)
            }
        }
    }

    private static func gaussianReference(_ px: UnsafePointer<UInt16>, stride: Int, width: Int, height: Int,
                                          radius: CGFloat, into: inout [UInt16]) throws {
        let sigma = Float(radius * 0.5)
        let reach = Int(ceil(Double(sigma * 3)))
        for y in 0..<height {
            for x in 0..<width {
                var sum = SIMD4<Float>(repeating: 0)
                var total: Float = 0
                for dy in -reach...reach {
                    for dx in -reach...reach {
                        let d2 = Float(dx * dx + dy * dy)
                        let w = exp(-d2 / (2 * sigma * sigma))
                        let sample = sampleLinear(px, stride: stride, width: width, height: height,
                                                  x: Float(x) + Float(dx), y: Float(y) + Float(dy))
                        sum += SIMD4<Float>(sample.0, sample.1, sample.2, sample.3) * w
                        total += w
                    }
                }
                let norm = sum / max(total, 1e-5)
                let o = (y * width + x) * 4
                into[o] = code(norm.x)
                into[o + 1] = code(norm.y)
                into[o + 2] = code(norm.z)
                into[o + 3] = code(norm.w)
            }
        }
    }
}