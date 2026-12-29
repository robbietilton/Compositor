import CoreImage
import Metal

/// A Light layer stores brush colors and coverage. Where it overlaps the backdrop, apply the same exposure curve as
/// the direct brush. Where the backdrop is transparent the paint itself shows, as for other layer modes.
nonisolated enum LightBlend {
    static func blend(_ paint: CIImage, over base: CIImage) -> CIImage? {
        if base.extent.isEmpty { return paint }
        if paint.extent.isEmpty { return base }
        let extent = paint.extent.union(base.extent)
        if let output = kernel?.apply(extent: extent, arguments: [paint, base]) { return output }
        return try? Software.apply(withExtent: extent.integral, inputs: [paint, base], arguments: nil)
    }

    // litChannel in extended sRGB, with source-over coverage. A highlight already above white stays above white.
    private static let kernel: CIColorKernel? = {
        guard MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true else { return nil }
        let source = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 lightBrush(coreimage::sample_t paint, coreimage::sample_t base) {
            if (paint.a <= 0.0f) return base;
            if (base.a <= 0.0f) return paint;
            float3 color = saturate(paint.rgb / paint.a);
            float3 value = base.rgb / base.a;
            float brightest = max(max(color.r, color.g), color.b);
            float amount = abs(2.0f * brightest - 1.0f);
            float3 lit;
            if (brightest >= 0.5f) {
                float3 strength = amount * color / brightest;
                lit = 1.0f - pow(max(1.0f - value, 0.0f), 1.0f + 2.0f * strength) * (1.0f - 0.1f * strength);
                lit = max(lit, value);
            } else {
                float darkest = min(min(color.r, color.g), color.b);
                lit = value * min(1.0f, 1.0f - 0.8f * amount + 0.8f * (color - darkest));
            }
            return base * (1.0f - paint.a) + paint * (1.0f - base.a) + float4(lit, 1.0f) * (base.a * paint.a);
        }
        """
        return try? CIKernel.kernels(withMetalString: source).first as? CIColorKernel
    }()

    /// Macs without stitchable Metal kernels use the direct brush's curve in the region Core Image requests.
    final class Software: CIImageProcessorKernel {
        override class var outputFormat: CIFormat { .RGBAf }
        override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

        override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                    output: CIImageProcessorOutput) throws {
            guard let inputs, inputs.count == 2, inputs.allSatisfy({ $0.region.contains(output.region) }) else {
                throw ExportError.render
            }
            typealias Pixel = SIMD4<Float>
            func row(_ input: CIImageProcessorInput, _ y: Int) -> UnsafePointer<Pixel> {
                let offset = Int(output.region.minX - input.region.minX)
                let line = y + Int(input.region.maxY - output.region.maxY)
                return (input.baseAddress + line * input.bytesPerRow).assumingMemoryBound(to: Pixel.self) + offset
            }
            for y in 0..<Int(output.region.height) {
                let top = row(inputs[0], y), bottom = row(inputs[1], y)
                let target = (output.baseAddress + y * output.bytesPerRow).assumingMemoryBound(to: Pixel.self)
                for x in 0..<Int(output.region.width) {
                    let paint = top[x], base = bottom[x]
                    if paint.w <= 0 { target[x] = base; continue }
                    if base.w <= 0 { target[x] = paint; continue }
                    let color = (paint / paint.w).clamped(lowerBound: .zero, upperBound: .one)
                    let brightest = Double(max(color.x, color.y, color.z)), darkest = Double(min(color.x, color.y, color.z))
                    var lit = Pixel.one
                    for c in 0..<3 {
                        let value = Double(base[c] / base.w)
                        lit[c] = Float(litChannel(value, tint: Double(color[c]), brightest: brightest, darkest: darkest))
                    }
                    target[x] = base * (1 - paint.w) + paint * (1 - base.w) + lit * (base.w * paint.w)
                }
            }
        }
    }
}
