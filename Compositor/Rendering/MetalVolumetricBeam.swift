import CoreGraphics
import CoreImage
import Metal
import os
import simd

/// Volumetric Beam on the GPU (see `VolumetricBeamSettings`), in three dimensions: a point light behind the canvas sends
/// a ray through each of the layer's pixels, on through the air toward the viewer. Each pixel of the picture looks out
/// from the viewer through the canvas and gathers the light the haze scatters toward it along its line of sight: every
/// point on that line is lit by just one of those rays, the one through the layer where the line from the light to the
/// point crosses it, colored by the layer there.
///
/// Diffusion is traced, as light bouncing between the haze's particles: as a ray goes on, the haze diverts more and
/// more of its light off its path, in step with how far it's gone, so the ray keeps less of it. Each point on a line of sight also follows a few random
/// paths back through the haze (mostly along the way the rays there run, as haze scatters light mostly onward, and as
/// far as light goes between particles) to the light the rays diverted where each began, and gathers it. The glow that
/// makes comes from the beams themselves, and grows where they've lost the most. Run inside a Core Image graph, as
/// `MetalVolumetricLight` is.
nonisolated final class MetalVolumetricBeam: @unchecked Sendable {
    static let shared: MetalVolumetricBeam? = try? MetalVolumetricBeam()

    /// Renders started before this count are abandoned: what of them is still to draw is skipped, so a full quality
    /// preview no one will see doesn't hold up the rough ones a drag needs.
    /// The GPU reads the count too, as it goes (`cancel`), so a render already running stops partway.
    private static let renders = OSAllocatedUnfairLock(initialState: (started: UInt32(0), abandonedBefore: UInt32(0)))
    static func abandonRenders() {
        renders.withLock { state in
            state.abandonedBefore = state.started
            shared?.cancel.contents().storeBytes(of: state.started, as: UInt32.self)
        }
    }
    fileprivate static func startRender() -> UInt32 { renders.withLock { $0.started += 1; return $0.started } }
    fileprivate static func isAbandoned(_ render: UInt32) -> Bool { renders.withLock { render <= $0.abandonedBefore } }
    /// `abandonedBefore`, where the GPU reads it.
    let cancel: MTLBuffer
    let beams: MTLComputePipelineState
    let bloomSource: MTLComputePipelineState

    struct Parameters {
        /// The light over the layer, and the canvas's middle (where the viewer looks), in the image's pixels, rows down.
        var light: SIMD2<Float> = .zero
        var center: SIMD2<Float> = .zero
        /// Where the output's first pixel, and the layer's, sit in the image's pixels, rows down.
        var origin: SIMD2<Float> = .zero
        var inputOrigin: SIMD2<Float> = .zero
        /// An infinitely far light (`depth` 0): how far over the canvas a ray moves back toward the layer for each pixel
        /// in front of it.
        var slope: SIMD2<Float> = .zero
        /// Where the light is seen over the layer, from the viewer, and where Bloom's glow's first pixel sits.
        var seen: SIMD2<Float> = .zero
        var glowOrigin: SIMD2<Float> = .zero
        /// How far behind the layer the light is, and in front of it the viewer, in pixels.
        var depth: Float = 1
        var viewer: Float = 1
        /// The share of a beam's light the haze scatters toward the viewer per pixel of it, and how far the rays carry, in
        /// pixels.
        var strength: Float = 1
        var reach: Float = 1
        var samples: Float = 96
        /// Diffusion: the share of a ray's light the haze diverts off its path per pixel it goes, all of it at most, and
        /// how far diverted light goes between particles on average, in pixels.
        var divert: Float = 0
        var hop: Float = 1
        /// How many random paths Diffusion's light is traced along at each step.
        var paths: Float = 4
        /// 1: bright light turns toward white (`VolumetricBeamSettings.keepsColor` off).
        var whitens: Float = 0
        /// The light's radius, in pixels: a disk facing the canvas. 0, a point. Infinitely far, a sun's: how far its rays
        /// lean from its middle's, per pixel they go in depth.
        var radius: Float = 0
        /// How many points on the light each step's rays come from.
        var lightSamples: Float = 1
        /// The tone curve: its shoulder, and how slowly it nears full past it (`VolumetricBeamSettings.tail`).
        var shoulder: Float = 1
        var tail: Float = 1
        /// Bloom: how much of its glow is added, and how much brighter the layer is where the light is seen behind it,
        /// over how far around (in pixels).
        var bloom: Float = 0
        var spill: Float = 0
        var spillRadius: Float = 1
        /// Which render this is, to stop it once it's abandoned.
        var render: UInt32 = 0
        /// Beam Tint, the light's color, in linear light: each channel's share of the light that comes through.
        var tintRed: Float = 1
        var tintGreen: Float = 1
        var tintBlue: Float = 1
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.render }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let function = library.makeFunction(name: "volumetricBeam"),
              let source = library.makeFunction(name: "bloomSource") else { throw ExportError.render }
        beams = try device.makeComputePipelineState(function: function)
        bloomSource = try device.makeComputePipelineState(function: source)
        guard let cancel = device.makeBuffer(length: 4, options: .storageModeShared) else { throw ExportError.render }
        cancel.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        self.cancel = cancel
    }

    /// `image` lit from behind, with the beams in front of it, premultiplied: each pixel of the layer glows with its own
    /// color as it's painted, and the beams add their light; clear pixels the beams pass in front of are
    /// as opaque as the beams' brightest channel (up to white), so they light what's behind them and veil it by as much.
    /// Every length in `settings` is in document pixels, `scale` of the image's to each.
    static func beams(_ image: CIImage, center: CGPoint, scale: CGFloat,
                      settings: VolumetricBeamSettings) throws -> CIImage {
        let scale = Double(scale)
        guard shared != nil else { throw ExportError.render }
        var parameters = Parameters()
        parameters.center = SIMD2(Float(center.x), Float(center.y))
        parameters.viewer = Float(scale * VolumetricBeamSettings.viewerDistance)
        if let position = settings.position(center: center, scale: scale) {
            parameters.light = SIMD2(Float(position.over.x), Float(position.over.y))
            parameters.depth = Float(max(1, position.depth))
        } else {
            // Infinitely far, the rays all run the light's way: back toward the layer, they lean out as far as it does.
            let way = settings.direction
            parameters.depth = 0
            parameters.slope = SIMD2(Float(way.x / way.z), Float(-way.y / way.z))
        }
        // The rays lose nothing on their way to the layer: the light's distance doesn't change how bright they are there.
        // How much light the haze scatters toward the viewer for each pixel of beam it looks through: Reach doesn't
        // change it, only how far along the beams it goes on.
        parameters.strength = Float(settings.haze / 100 * settings.intensity / 100 * VolumetricBeamSettings.fullStrength
            / (scale * VolumetricBeamSettings.strengthLength))
        parameters.reach = Float(max(1, scale * settings.reach))
        // How many steps a line of sight takes at least, and the number Light Smoothness and Diffusion Smoothness count
        // per: more steps, where the rays cross a lot of the layer, each take fewer.
        parameters.samples = 96
        // Diffusion's share of a ray's light is diverted by the time it's gone Reach, evenly along the way: at 100% all
        // of it. With more Diffusion the light bounces more, so it goes farther before it's seen.
        let diffusion = settings.diffusion / 100
        let hop = VolumetricBeamSettings.diffusionHop
        parameters.divert = Float(diffusion) / parameters.reach
        parameters.hop = Float(scale * (hop.lowerBound + diffusion * (hop.upperBound - hop.lowerBound)))
        parameters.paths = Float(settings.paths)
        parameters.whitens = settings.keepsColor ? 0 : 1
        // Infinitely far, a light is a sun, as big in the sky as Light Size is from the farthest Light Distance.
        parameters.radius = settings.isInfinitelyFar ? Float(settings.sunRadius) : Float(scale * settings.lightSize / 2)
        parameters.lightSamples = Float(settings.lightSamples)
        parameters.shoulder = Float(settings.shoulder)
        parameters.tail = Float(settings.tail)
        let seen = settings.seen(center: center, scale: scale)
        parameters.seen = SIMD2(Float(seen.x), Float(seen.y))
        parameters.bloom = Float(settings.bloom / 100)
        // The tint's chosen as it's shown, encoded; light mixes linear.
        func linear(_ c: Double) -> Float { Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) }
        parameters.tintRed = linear(settings.tint.red)
        parameters.tintGreen = linear(settings.tint.green)
        parameters.tintBlue = linear(settings.tint.blue)
        // The light spills out from behind the layer over the disk it's seen as, or a little way for a point, more the
        // brighter it is.
        parameters.spillRadius = Float(scale * max(VolumetricBeamSettings.smallestSpill, settings.seenRadius))
        parameters.spill = Float(settings.intensity / 100 * VolumetricBeamSettings.fullSpill)
        let render = startRender()
        parameters.render = render
        let data = withUnsafeBytes(of: parameters) { Data($0) }
        var glow = image
        if settings.bloom > 0 {
            // The layer's own light, brighter where the light is behind it, spread at a few sizes: a tight glow, a
            // wider one and a faint wide haze, as a lens blooms.
            let source = try VolumetricBeamKernel.apply(withExtent: image.extent, inputs: [image],
                                                        arguments: ["parameters": data, "extent": image.extent, "bloomSource": true,
                                                                    "render": render])
            glow = VolumetricBeamSettings.bloomSpreads.map { spread, weight in
                source.clampedToExtent()
                    .applyingGaussianBlur(sigma: Double(scale) * spread)
                    .applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: weight, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: weight, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: weight, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: weight)])
            }
            .reduce(CIImage.empty()) { $1.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) }
            .cropped(to: image.extent)
        }
        return try VolumetricBeamKernel.apply(withExtent: image.extent, inputs: [image, glow],
                                              arguments: ["parameters": data, "extent": image.extent, "render": render])
    }

    // Compiled at launch by the system's Metal compiler, as the brush's is.
    private static let source = """
#include <metal_stdlib>
using namespace metal;

struct Parameters {
    float2 light;
    float2 center;
    float2 origin;
    float2 inputOrigin;
    float2 slope;
    float2 seen;
    float2 glowOrigin;
    float depth;
    float viewer;
    float strength;
    float reach;
    float samples;
    float divert;
    float hop;
    float paths;
    float whitens;
    float radius;
    float lightSamples;
    float shoulder;
    float tail;
    float bloom;
    float spill;
    float spillRadius;
    uint render;
    float tintRed;
    float tintGreen;
    float tintBlue;
};

// Whether this render has been abandoned, read as it goes: a drag no longer wants it.
bool abandoned(constant Parameters &p, device atomic_uint *cancel) {
    return p.render <= atomic_load_explicit(cancel, memory_order_relaxed);
}

// How strongly the haze scatters light onward rather than every way (Henyey–Greenstein's g).
constant float onward = 0.6;

float hash(float2 at) { return fract(sin(dot(at, float2(12.9898, 78.233))) * 43758.5453); }

// A random number in [0, 1) for each pixel, step and path: PCG's.
float random(uint2 pixel, uint step, uint path) {
    uint v = pixel.x * 1973u + pixel.y * 9277u + step * 26699u + path * 7919u;
    v = v * 747796405u + 2891336453u;
    v = ((v >> ((v >> 28u) + 4u)) ^ v) * 277803737u;
    v = (v >> 22u) ^ v;
    return float(v) / 4294967296.0;
}

float3 toLinear(float3 c) {
    return select(pow((max(c, 0.0) + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}
float3 toEncoded(float3 c) {
    return select(1.055 * pow(max(c, 0.0), 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}
// How brightly light `brightness` times full is shown, as a share of full: as it is up to the tone curve's shoulder,
// compressed more and more past it, never quite full (see `VolumetricBeamSettings`). A shoulder of 1 is a hard clip.
float toned(float brightness, constant Parameters &p) {
    if (p.shoulder >= 1.0) return min(brightness, 1.0);
    if (brightness <= p.shoulder) return brightness;
    float s = (brightness - p.shoulder) / (1.0 - p.shoulder);
    return p.shoulder + (1.0 - p.shoulder) * (1.0 - pow(1.0 + s / p.tail, -p.tail));
}

// Light as it's shown: its brightest channel through the tone curve, keeping its color; or, unless it keeps its color
// in highlights, turned toward white by as much as the curve took off it, so the brightest light fades to white as
// gradually as the curve bends.
float3 shown(float3 light, constant Parameters &p) {
    float brightest = max(light.r, max(light.g, light.b));
    if (brightest <= 0.0) return float3(0);
    float shown = toned(brightest, p);
    float3 hue = light / brightest;
    if (p.whitens > 0.0) hue = mix(hue, float3(1), 1.0 - shown / brightest);
    return hue * shown;
}
// The layer's painted light with `added` light over it, as it's shown: the painted color as it is, and the added light
// through the tone curve into the room left above it, toward full. So the layer keeps its colors until light's added,
// and a channel painted full has no room left: light added there only turns it toward white (unless it keeps its color
// in highlights). With nothing painted, it's `shown`.
float3 shownOver(float3 painted, float3 added, constant Parameters &p) {
    float3 light = painted + added;
    float brightest = max(light.r, max(light.g, light.b));
    if (brightest <= 0.0) return float3(0);
    float base = min(max(painted.r, max(painted.g, painted.b)), 1.0);
    float room = 1.0 - base;
    float extra = max(0.0, brightest - base);
    float shown = base + (room > 1e-5 ? room * toned(extra / room, p) : 0.0);
    float3 hue = light / brightest;
    if (p.whitens > 0.0) hue = mix(hue, float3(1), clamp(1.0 - shown / brightest, 0.0, 1.0));
    return hue * shown;
}
// The share of a ray's light the haze has diverted off its path once it's gone `gone` past the layer, in step with how
// far: Diffusion's share of it by Reach, and all of it by Reach over Diffusion. Or, with `off` false, the share it keeps.
float diverted(float gone, constant Parameters &p, bool off) {
    float share = min(1.0, gone * p.divert);
    return off ? share : 1.0 - share;
}
// The light's color: the light through the layer's glass is the two multiplied, channel by channel, as real light
// through colored glass is, so glass passes only what the light has of its color. The beams, the lit layer and Bloom
// all take it from there.
float3 tint(constant Parameters &p) { return float3(p.tintRed, p.tintGreen, p.tintBlue); }
float3 linearLight(float4 c, constant Parameters &p) { return c.a > 0.002 ? toLinear(c.rgb / c.a) * c.a * tint(p) : float3(0); }

// The light of the ray through `point` (over the canvas, rows down, and `d` in front of it), before the haze takes any
// off its path: the layer's color where the ray crossed it, dimmed as the ray spreads (by the square of its distance
// from the light, against its distance at the layer) and by the haze it has crossed since. Every pixel of the layer gets
// the same light, however far it is from the light. `gone` is how far along its way the ray has come past the layer.
// From an infinitely far light (`depth` 0), the rays run parallel and don't spread: `lamp` is then how far from the
// light's middle, as a sun, the ray comes from, as a lean per pixel in depth.
float3 rayLight(texture2d<float, access::sample> layer, constant Parameters &p, float2 lamp, float2 point, float d,
                thread float &gone) {
    constexpr sampler linear(coord::pixel, filter::linear, address::clamp_to_zero);
    if (p.depth <= 0.0) {
        float2 slope = p.slope + lamp;
        float2 through = point + d * slope;
        float3 light = linearLight(layer.sample(linear, through - p.inputOrigin), p);
        gone = d * length(float3(slope, 1.0));
        return light * exp(-gone / p.reach);
    }
    float t = d / p.depth;
    float2 through = (point + t * lamp) / (1.0 + t);
    float3 light = linearLight(layer.sample(linear, through - p.inputOrigin), p);
    gone = t * length(float3(through - lamp, p.depth));
    if (all(light <= 0.0)) return float3(0);
    float falloff = 1.0 / (1.0 + t);
    return light * falloff * falloff * exp(-gone / p.reach);
}

// The canvas is the plane z = 0, the light `depth` behind it over `light`, the viewer `viewer` in front of it over
// `center`, z toward the viewer. The point `d` in front of the canvas on the line of sight through `here` is over
// `seen`. There the haze scatters toward the viewer the light of the ray through it, less what the haze has diverted
// off its path by now, and the diverted light that reaches it from elsewhere.
//
// Diffusion's light reaching a point is followed back along a few random paths: each runs back the way light reaching
// it travels, at an angle to the rays there drawn as the haze scatters (mostly onward), for as far as light goes between
// particles (random, `hop` on average). Where it begins, the ray there has had the share of its light diverted that its
// way so far took off it, and that's what the path brings.
// The `index`th point on a Light Size light, of an even spread over it (the R2 sequence, shifted by `shift`), or the
// light itself for a point. Infinitely far, a lean from the sun's middle, as `rayLight` takes it: none for a point.
float2 onLight(constant Parameters &p, int index, float2 shift) {
    if (p.radius <= 0.0) return p.light;
    float2 spot = fract(float(index) * float2(0.7548777, 0.5698403) + shift);
    float turn = spot.y * 6.283185;
    return p.light + p.radius * sqrt(spot.x) * float2(cos(turn), sin(turn));
}

// Bloom's source: the layer's own light, linear and premultiplied, brighter where the light is seen behind it, as if it
// spilled out through it, over the disk it's seen as.
kernel void bloomSource(texture2d<float, access::sample> layer [[texture(0)]],
                        texture2d<float, access::write> result [[texture(1)]],
                        constant Parameters &p [[buffer(0)]],
                        device atomic_uint *cancel [[buffer(1)]],
                        uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height() || abandoned(p, cancel)) return;
    constexpr sampler exact(coord::pixel, filter::linear, address::clamp_to_zero);
    float2 here = float2(pixel) + 0.5 + p.origin;
    float4 painted = layer.sample(exact, here - p.inputOrigin);
    float off = length(here - p.seen) / p.spillRadius;
    float spill = 1.0 + p.spill * exp(-0.5 * off * off);
    result.write(float4(linearLight(painted, p) * spill, painted.a), pixel);
}

kernel void volumetricBeam(texture2d<float, access::sample> layer [[texture(0)]],
                           texture2d<float, access::write> result [[texture(1)]],
                           texture2d<float, access::sample> glow [[texture(2)]],
                           constant Parameters &p [[buffer(0)]],
                           device atomic_uint *cancel [[buffer(1)]],
                           uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height() || abandoned(p, cancel)) return;
    float2 here = float2(pixel) + 0.5 + p.origin;
    // Out to just short of the viewer, or to where the rays have long faded. The steps are spread evenly in `u`, from 0
    // at the canvas toward 1 far out, rather than evenly in depth: a ray from a light close behind runs nearly flat
    // along the canvas and crosses the line of sight within a sliver of depth, which even steps in depth would skip.
    // From an infinitely far light the rays run parallel, at a steady slant, so even steps in depth do.
    bool parallel = p.depth <= 0.0;
    float dFar = min(p.viewer * 0.95, p.reach * 4.0);
    float tFar = parallel ? 0.0 : dFar / p.depth;
    float uFar = tFar / (1.0 + tFar);
    // As many steps as it takes for each to move the ray's crossing on the layer about a pixel on from the last, so
    // neighboring pixels read the same of it rather than different scatterings: a far light's long, slanting beams
    // take many, a near light's, whose light is mostly close to the layer, few. Measured over a few stretches, spread
    // as the steps are.
    float crossed = 0.0;
    float2 last = here;
    for (int k = 1; k <= 16; k++) {
        float uk = uFar * float(k) / 16.0;
        float d = parallel ? dFar * float(k) / 16.0 : uk / (1.0 - uk) * p.depth;
        float2 seen = p.center + (here - p.center) * (p.viewer - d) / p.viewer;
        float t = parallel ? 0.0 : d / p.depth;
        float2 through = parallel ? seen + d * p.slope : (seen + t * p.light) / (1.0 + t);
        crossed += length(through - last);
        last = through;
    }
    int samples = int(clamp(crossed, p.samples, 1024.0));
    float du = parallel ? 0.0 : uFar / float(samples);
    // Light Smoothness and Diffusion Smoothness count per `p.samples` steps: with more, each takes fewer, as many in all.
    float fewer = min(1.0, p.samples / float(samples));
    int lightSamples = p.radius > 0.0 ? max(1, int(round(p.lightSamples * fewer))) : 1;
    float jitter = hash(here);
    float2 shift = float2(jitter, hash(here + 17.0));
    float2 diffusionShift = float2(hash(here + 31.0), hash(here + 47.0));
    float3 sum = float3(0);
    for (int i = 0; i < samples && p.strength > 0.0; i++) {
        // Abandoned partway, the rest isn't worth drawing.
        if ((i & 31) == 31 && abandoned(p, cancel)) return;
        float u = (float(i) + jitter) * du;
        float t = u / (1.0 - u);
        // The depth this step covers along the line of sight.
        float dd = parallel ? dFar / float(samples) : p.depth * du / ((1.0 - u) * (1.0 - u));
        float d = parallel ? (float(i) + jitter) * dd : t * p.depth;
        float2 seen = p.center + (here - p.center) * (p.viewer - d) / p.viewer;
        // A Light Size light is a disk: each step's rays come from their own points on it (Light Smoothness of them),
        // spread over it evenly (the R2 sequence, shifted for each pixel), so the steps near the layer and far from it
        // each see all of it, and a beam's edge softens where only part of the light gets through. Each keeps what the
        // haze hasn't diverted off its path by now.
        float3 light = float3(0);
        for (int j = 0; j < lightSamples; j++) {
            float pointGone;
            float3 pointLight = rayLight(layer, p, onLight(p, i * lightSamples + j, shift), seen, d, pointGone);
            light += pointLight * diverted(pointGone, p, false);
        }
        light /= float(lightSamples);
        if (p.divert > 0.0) {
            // Diffusion's light comes from one point on the light a step, from a sequence of its own: every so many of
            // the rays' points would bunch on one side of it for some counts, and as the count changes with the distance
            // from the light, the bunching would show in rings around it.
            float2 lamp = onLight(p, i, diffusionShift);
            // The rays here run away from the light; light reaching here travels at an angle to them.
            float3 at = float3(seen, d);
            float3 along = parallel ? normalize(float3(-(p.slope + lamp), 1.0)) : normalize(at - float3(lamp, -p.depth));
            float3 side = normalize(abs(along.z) < 0.9 ? cross(along, float3(0, 0, 1)) : cross(along, float3(1, 0, 0)));
            float3 other = cross(along, side);
            float3 gathered = float3(0);
            int paths = max(1, int(round(p.paths * fewer)));
            for (int k = 0; k < paths; k++) {
                float a = random(uint2(here), uint(i), uint(k * 3));
                float b = random(uint2(here), uint(i), uint(k * 3 + 1));
                float c = random(uint2(here), uint(i), uint(k * 3 + 2));
                // The angle, drawn as the haze scatters (Henyey–Greenstein), and the way around it.
                float g = onward;
                float s = (1.0 - g * g) / (1.0 - g + 2.0 * g * a);
                float cosine = clamp((1.0 + g * g - s * s) / (2.0 * g), -1.0, 1.0);
                float sine = sqrt(max(0.0, 1.0 - cosine * cosine));
                float turn = 6.283185 * b;
                float3 travel = cosine * along + sine * (cos(turn) * side + sin(turn) * other);
                // Back along it, as far as light goes between particles.
                float3 from = at - travel * (-log(max(c, 1e-6)) * p.hop);
                if (from.z <= 0.0) continue;
                float fromGone;
                float3 fromLight = rayLight(layer, p, lamp, from.xy, from.z, fromGone);
                gathered += fromLight * diverted(fromGone, p, true);
            }
            light += gathered / float(paths);
        }
        sum += light * dd;
    }
    // The layer itself, lit from behind like stained glass: its own color as it's painted, with the light of the beams
    // in front of it added, so it's never dimmer than they are, and turns white with them. A pixel partly clear is that much of each: the lit layer, and the
    // beams alone over what's behind it.
    constexpr sampler exact(coord::pixel, filter::linear, address::clamp_to_zero);
    float4 painted = layer.sample(exact, here - p.inputOrigin);
    float3 beams = sum * p.strength;
    float3 glass = painted.a > 0.002 ? toLinear(painted.rgb / painted.a) * tint(p) : float3(0);
    // Bloom's glow adds its light to the beams', over the layer's, before the tone curve; it's none of the beams'.
    float3 bloomed = p.bloom > 0.0 ? glow.sample(exact, here - p.glowOrigin).rgb * p.bloom : float3(0);
    float3 lit = toEncoded(shownOver(glass, beams + bloomed, p));
    float3 air = toEncoded(shown(beams + bloomed, p));
    // Over clear pixels the beams are as opaque as their brightest channel, so they light what's behind them and
    // veil it by as much.
    float veil = clamp(max(air.r, max(air.g, air.b)), 0.0, 1.0);
    float cover = painted.a + veil * (1.0 - painted.a);
    float3 color = lit * painted.a + air * (1.0 - painted.a);
    result.write(float4(color, cover), pixel);
}
"""
}

/// Runs `MetalVolumetricBeam` inside a Core Image graph: every output pixel may read anywhere on the layer.
final class VolumetricBeamKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        (arguments?["extent"] as? CGRect) ?? outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first, let texture = input.metalTexture, let destination = output.metalTexture,
              let command = output.metalCommandBuffer, let gpu = MetalVolumetricBeam.shared,
              let extent = arguments?["extent"] as? CGRect,
              let data = arguments?["parameters"] as? Data, data.count >= MemoryLayout<MetalVolumetricBeam.Parameters>.size,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        // Abandoned: nothing more of it is drawn; it's thrown away.
        if let render = arguments?["render"] as? UInt32, MetalVolumetricBeam.isAbandoned(render) { encoder.endEncoding(); return }
        var parameters = data.withUnsafeBytes { $0.loadUnaligned(as: MetalVolumetricBeam.Parameters.self) }
        // Core Image hands over textures with their first row at the top of their region; the image's rows run down
        // from its extent's top.
        parameters.origin = SIMD2(Float(output.region.minX - extent.minX), Float(extent.maxY - output.region.maxY))
        parameters.inputOrigin = SIMD2(Float(input.region.minX - extent.minX), Float(extent.maxY - input.region.maxY))
        // Bloom's source, from the layer alone; or the beams, with Bloom's glow as the second input.
        let bloomSource = arguments?["bloomSource"] as? Bool ?? false
        encoder.setComputePipelineState(bloomSource ? gpu.bloomSource : gpu.beams)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(destination, index: 1)
        if !bloomSource {
            guard let glow = inputs?.dropFirst().first, let glowTexture = glow.metalTexture else { throw ExportError.render }
            parameters.glowOrigin = SIMD2(Float(glow.region.minX - extent.minX), Float(extent.maxY - glow.region.maxY))
            encoder.setTexture(glowTexture, index: 2)
        }
        encoder.setBytes(&parameters, length: MemoryLayout<MetalVolumetricBeam.Parameters>.stride, index: 0)
        encoder.setBuffer(gpu.cancel, offset: 0, index: 1)
        encoder.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }
}
