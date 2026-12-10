import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Filter › Volumetric Beam: a light on a hemisphere behind the layer, shining through it as through stained glass.
struct VolumetricBeamTests {
    private let width = 400, height = 300

    /// A clear layer with one colored square on it, rows top-down.
    private func glass(_ square: CGRect, red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(square)
        return try #require(context.makeImage())
    }

    /// A pixel's channels, 0–255 and premultiplied, rows top-down.
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let at = y * context.bytesPerRow + x * 4
        return (0..<4).map { Int(bytes[at + $0]) }
    }
    private func brightness(_ image: CGImage, _ x: Int, _ y: Int) throws -> Int {
        let channels = try pixel(image, x, y)
        return channels[0] + channels[1] + channels[2]
    }

    private func beams(_ image: CGImage, _ change: (inout VolumetricBeamSettings) -> Void) throws -> CGImage {
        var settings = FilterSettings()
        var beam = VolumetricBeamSettings()
        beam.haze = 100; beam.intensity = 200; beam.reach = 400; beam.diffusion = 0; beam.bloom = 0; beam.lightSize = 0
        change(&beam)
        settings.volumetricBeam = beam
        return try PixelFilter.run(FilterJob(kind: .volumetricBeam, image: image, settings: settings, scale: 1, selection: nil,
                                             mapping: .identity))
    }

    // MARK: Settings

    @Test func settingsAreKeptInRange() {
        var settings = VolumetricBeamSettings()
        settings.angleAroundX = 120; settings.angleAroundY = -.nan
        settings.distance = 50_000; settings.haze = 900; settings.diffusion = -3; settings.paths = 3.6
        settings.tint = AdjustmentColor(red: 2, green: 0, blue: 0)
        settings.shoulder = 0.9; settings.whitePoint = 1
        let normalized = settings.normalized
        #expect(normalized.angleAroundX == VolumetricBeamSettings.angleRange.upperBound)
        #expect(normalized.angleAroundY.isFinite)
        #expect(normalized.distance == VolumetricBeamSettings.distanceRange.upperBound)
        #expect(normalized.haze == 500 && normalized.diffusion == 0 && normalized.paths == 4)
        #expect(normalized.tint == AdjustmentColor(red: 1, green: 1, blue: 1), "an impossible tint goes back to white")
        #expect(normalized.whitePoint >= VolumetricBeamSettings.lowestWhitePoint(shoulder: 0.9),
                "the white point stays far enough past the shoulder for the curve to bend: \(normalized.whitePoint)")
    }

    @Test func infinitelyFarStaysInfinitelyFar() {
        var settings = VolumetricBeamSettings()
        settings.distance = .infinity
        #expect(settings.normalized.isInfinitelyFar)
        #expect(settings.position(center: .zero) == nil, "an infinitely far light has no place")
    }

    @Test func nothingToDrawWithoutHazeIntensityOrBloom() {
        var settings = VolumetricBeamSettings()
        settings.intensity = 0
        #expect(settings.isIdentity)
        settings.bloom = 20
        #expect(!settings.isIdentity, "Bloom draws without the beams")
        settings.bloom = 0; settings.intensity = 100; settings.haze = 0
        #expect(settings.isIdentity)
    }

    // MARK: Where the light is

    /// Clicking the canvas turns the light so the viewer sees it there: the angles found for where it's seen are the
    /// angles it had, near or far.
    @Test func whereTheLightIsSeenGivesBackItsAngles() {
        let center = CGPoint(x: 300, y: 200)
        for (x, y, distance) in [(15.0, 0.0, 400.0), (30, -40, 1_000), (-60, 70, .infinity), (10, 20, 50), (-5, 3, 10_000)] {
            var settings = VolumetricBeamSettings()
            settings.angleAroundX = x; settings.angleAroundY = y; settings.distance = distance
            let angles = settings.angles(seeing: settings.seen(center: center), center: center)
            #expect(abs(angles.x - x) < 0.01 && abs(angles.y - y) < 0.01, "\(x), \(y) at \(distance): \(angles)")
        }
    }

    /// Up is up and right is right: positive angles put the light above and to the right of the middle, rows down.
    @Test func positiveAnglesTurnTheLightUpAndRight() throws {
        var settings = VolumetricBeamSettings()
        settings.angleAroundX = 30; settings.angleAroundY = 20
        let center = CGPoint(x: 300, y: 200)
        let position = try #require(settings.position(center: center))
        #expect(position.over.x > center.x && position.over.y < center.y && position.depth > 0, "\(position)")
        let seen = settings.seen(center: center)
        #expect(seen.x > center.x && seen.y < center.y)
    }

    /// Going on from the farthest Light Distance to infinity, the light keeps about the size it's seen at: a sun as big
    /// in the sky as it was there.
    @Test func theSunIsAsBigAsTheFarthestLight() {
        var settings = VolumetricBeamSettings()
        settings.angleAroundX = 0; settings.angleAroundY = 0; settings.lightSize = 200
        settings.distance = VolumetricBeamSettings.distanceRange.upperBound
        let farthest = settings.seenRadius
        settings.distance = .infinity
        let sun = settings.seenRadius
        #expect(sun > 0 && abs(sun - farthest) / sun < 0.25, "farthest \(farthest), sun \(sun)")
        settings.lightSize = 0
        #expect(settings.sunRadius == 0, "a point stays a point")
    }

    // MARK: The tone curve

    @Test func theToneCurveLeavesLightBelowTheShoulderAndBendsAbove() {
        var settings = VolumetricBeamSettings()
        settings.shoulder = 0.5; settings.whitePoint = 6
        let tail = settings.tail
        #expect(settings.toned(0.3, tail: tail) == 0.3)
        #expect(abs(settings.toned(6, tail: tail) - (0.5 + 0.5 * 0.95)) < 0.001, "the white point is shown 95% of the way from the shoulder to full")
        var last = 0.0
        for step in 1...200 {
            let shown = settings.toned(Double(step) / 10, tail: tail)
            #expect(shown > last && shown < 1, "rises, never reaching full: \(shown) at \(Double(step) / 10)")
            last = shown
        }
        settings.shoulder = 1
        #expect(settings.toned(3, tail: settings.tail) == 1, "a shoulder at full clips")
    }

    @Test func highlightsTurnWhiteUnlessTheyKeepTheirColor() {
        var settings = VolumetricBeamSettings()
        let blue = SIMD3(0.1, 0.2, 4.0)
        let white = settings.shown(blue, tail: settings.tail)
        #expect(white.x > 0.3, "toward white: \(white)")
        settings.keepsColor = true
        let kept = settings.shown(blue, tail: settings.tail)
        #expect(abs(kept.x / kept.z - 0.1 / 4) < 0.001, "the same color, dimmer: \(kept)")
    }

    // MARK: Rendering

    @Test func noIntensityLeavesTheLayerAsPainted() throws {
        let square = CGRect(x: 180, y: 130, width: 40, height: 40)
        let layer = try glass(square, red: 0.2, green: 0.8, blue: 0.4)
        let lit = try beams(layer) { $0.intensity = 0 }
        #expect(try pixel(lit, 200, 150) == pixel(layer, 200, 150))
        #expect(try pixel(lit, 40, 40)[3] == 0, "clear stays clear")
    }

    /// The layer keeps its painted colors until light's added to it: a little Intensity barely changes them. (A channel
    /// painted full has no room left, so light added there turns it toward white at once: none is, here.)
    @Test func aLittleIntensityKeepsThePaintedColors() throws {
        let square = CGRect(x: 180, y: 130, width: 40, height: 40)
        let layer = try glass(square, red: 0.1, green: 0.3, blue: 0.7)
        let lit = try beams(layer) { $0.intensity = 1 }
        let before = try pixel(layer, 200, 150), after = try pixel(lit, 200, 150)
        #expect(zip(before, after).allSatisfy { abs($0 - $1) <= 3 }, "\(before) → \(after)")
    }

    /// From a near light straight behind the middle, the beams leave a square off to one side spreading away from the
    /// middle, as the rays from the light do.
    @Test func nearBeamsSpreadAwayFromTheLight() throws {
        let square = CGRect(x: 100, y: 140, width: 20, height: 20)
        let lit = try beams(try glass(square)) { $0.angleAroundX = 0; $0.angleAroundY = 0; $0.distance = 300 }
        let outward = try brightness(lit, 85, 150), inward = try brightness(lit, 140, 150)
        #expect(outward > 30, "beams outward of the square: \(outward)")
        #expect(outward > inward * 2, "outward \(outward), toward the light \(inward)")
    }

    /// Infinitely far to the right, the rays run parallel from the right, so the beams leave the square to the left,
    /// wherever it is.
    @Test func infinitelyFarBeamsRunParallel() throws {
        for x in [60, 190, 320] {
            let square = CGRect(x: x, y: 140, width: 20, height: 20)
            let lit = try beams(try glass(square)) { $0.angleAroundX = 0; $0.angleAroundY = 45; $0.distance = .infinity }
            let left = try brightness(lit, x - 15, 150), right = try brightness(lit, x + 35, 150)
            #expect(left > 30 && left > right * 2, "square at \(x): left \(left), right \(right)")
        }
    }

    /// The tint is the light's color, as through real glass: red light through green glass leaves almost nothing, and
    /// through red glass, plenty.
    @Test func tintedLightFiltersThroughTheGlass() throws {
        let square = CGRect(x: 180, y: 130, width: 40, height: 40)
        func lit(red: CGFloat, green: CGFloat) throws -> Int {
            let image = try beams(try glass(square, red: red, green: green, blue: 0)) {
                $0.tint = AdjustmentColor(red: 1, green: 0, blue: 0)
            }
            return try brightness(image, 200, 150)
        }
        let throughGreen = try lit(red: 0, green: 1), throughRed = try lit(red: 1, green: 0)
        #expect(throughGreen < 15, "red through green: \(throughGreen)")
        #expect(throughRed > 150, "red through red: \(throughRed)")
    }
}
