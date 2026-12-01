import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// CC0 Nikon Z8 NEF fixtures under `work/camera-raw-parity/fixtures/hdr-photographic/`.
/// Set `TEST_RUNNER_COMPOSITOR_HDR_PHOTOGRAPHIC_PRIMARY` to the primary `.NEF` (IMAGE_021 recommended).
nonisolated enum HDRPhotographicFixture {
    static var primaryURL: URL? {
        guard let path = ProcessInfo.processInfo.environment["COMPOSITOR_HDR_PHOTOGRAPHIC_PRIMARY"],
              !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static var isAvailable: Bool { primaryURL != nil }
}

struct CameraRawPhotographicHDRAcceptanceTests {
  @Test(.enabled(if: HDRPhotographicFixture.isAvailable, "COMPOSITOR_HDR_PHOTOGRAPHIC_PRIMARY"))
  func photographicHDRHeadroomAndDecoderSurvey() throws {
    let url = try #require(HDRPhotographicFixture.primaryURL)
    let asShot = try #require(RawImporter.asShot(url))
    var develop = asShot
    develop.extendedDynamicRange = true
    let image = try RawImporter.develop(url, settings: develop)
    #expect(DeepLayer.isHDR(image))
    let stats = try luminanceStats(image)
    print("[HDR-PHOTO] \(url.lastPathComponent) decoder=\(develop.decoder.label) requested=\(asShot.effectiveDecoderVersion) effective=\(develop.effectiveDecoderVersion) EDR=\(develop.extendedDynamicRange)")
    print(String(format: "[HDR-PHOTO] headroom max=%.4f p99=%.4f p999=%.4f above1=%.6f count=%d",
                 stats.max, stats.p99, stats.p999, stats.fractionAbove1, stats.count))
    fputs(String(format: "[HDR-PHOTO] highlight_headroom max=%.4f p99=%.4f above1=%.6f samples=%d\n",
                 stats.max, stats.p99, stats.fractionAbove1, stats.count), stderr)
    // Genuine photographic headroom: sustained samples above reference white, not isolated spikes.
    #expect(stats.max > 1.25, "max linear luminance above reference white")
    #expect(stats.fractionAbove1 > 0.001, "sustained highlight headroom")
    #expect(stats.p99 > 0.5, "scene uses upper tone range")
    let aboveOne = Int(Double(stats.count) * stats.fractionAbove1)
    #expect(aboveOne > 10_000, "highlight headroom spans many pixels (\(aboveOne))")
    #expect(!develop.effectiveDecoderVersion.isEmpty)
  }

  @Test(.enabled(if: HDRPhotographicFixture.isAvailable, "COMPOSITOR_HDR_PHOTOGRAPHIC_PRIMARY"))
  @MainActor
  func photographicHDRM16A4Workflow() async throws {
    let fixtureURL = try #require(HDRPhotographicFixture.primaryURL)
    let session = EditorSession()
    session.createDocument(width: 3000, height: 2000)
    session.confirmRawDevelop = { _, settings in
      var s = settings
      s.extendedDynamicRange = true
      return s
    }
    await session.importImages([fixtureURL])
    let layer = try #require(session.document?.layers.first { $0.rawDevelopment != nil })
    let asset = try #require(layer.asset)
    #expect(asset.isHDR)
    let initialDeep = try #require(asset.deep)
    #expect(DeepLayer.isHDR(initialDeep))
    #expect(try peakHDR(initialDeep) > 1.2)

    var full = CameraRawSettings()
    full.exposure = 0.15
    full.highlights = -25
    full.shadows = 18
    full.texture = 12
    full.dehaze = 8
    var mask = CameraRawLocalMask(kind: .colorRange)
    mask.enabled = true
    mask.adjustments.exposure = 0.2
    full.localMasks = [mask]
    let plan = CameraRawGradePlan.make(settings: full, sourceIsHDR: true)
    #expect(plan.route == .nativeHDR, "legacy: \(plan.legacyReason ?? "none")")
    try session.addCorrection(kind: .cameraRawFull, layerID: layer.id, cameraRawFull: full)
    let graded = try #require(session.document?.layers.first { $0.id == layer.id }?.asset)
    #expect(graded.isHDR)
    #expect(try peakHDR(try #require(graded.deep)) > 1.05)
    let nodeID = try #require(session.document?.layers.first { $0.id == layer.id }?.correctionStack?
      .nodes.first { $0.kind == .cameraRawFull }?.id)

    let peakGraded = try peakHDR(try #require(graded.deep))
    try session.editCameraRawFull(nodeID: nodeID) { $0.exposure = 0.45 }
    let peakEdited = try peakHDR(try #require(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
    #expect(abs(peakEdited - peakGraded) > 0.01)
    session.undo()
    let peakUndone = try peakHDR(try #require(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
    #expect(abs(peakUndone - peakGraded) < 0.05)
    session.redo()
    let peakRedone = try peakHDR(try #require(session.document?.layers.first { $0.id == layer.id }?.asset?.deep))
    #expect(abs(peakRedone - peakEdited) < 0.05)

    #expect(session.beginRawDevelopmentEdit(layerID: layer.id) != nil)
    #expect(session.updateRawDevelopmentSettings(layerID: layer.id, exposure: 0.05) == true)
    #expect(await session.applyRawDevelopmentEdit(layerID: layer.id))

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("HDRPhoto-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let projectURL = root.appendingPathComponent("Photo.comp")
    try await ProjectStore.shared.save(try #require(try session.projectSnapshot()), to: projectURL)
    let loaded = try await ProjectStore.shared.load(from: projectURL)
    let reopened = EditorSession()
    reopened.installProject(loaded, from: projectURL)
    let reopenedAsset = try #require(reopened.document?.layers.first { $0.id == layer.id }?.asset)
    #expect(reopenedAsset.isHDR)

    let snapshot = try #require(try reopened.projectSnapshot())
    let hdrExport = try await ImageExporter.shared.render(snapshot, sixteenBit: true, hdr: true)
    #expect(DeepLayer.isHDR(hdrExport.image))
    #expect(try peakHDR(hdrExport.image) > 1.1)
    let exrBytes = try await ImageExporter.shared.exrData(hdrExport)
    let exrType = CGImageSourceGetType(try #require(CGImageSourceCreateWithData(exrBytes as CFData, nil))) as String?
    #expect(exrType == UTType.openEXR.identifier)
    let packageEXR = try #require(try FileManager.default.contentsOfDirectory(at: projectURL.appendingPathComponent("images"), includingPropertiesForKeys: nil)
      .first { $0.lastPathComponent.hasSuffix(".corrections-source.exr") })
    let decoded = try decodeEXR(at: packageEXR)
    #expect(DeepLayer.isHDR(decoded))
    #expect(try peakHDR(decoded) > 1.0)

    let eight = try await ImageExporter.shared.render(snapshot)
    let sixteen = try await ImageExporter.shared.render(snapshot, sixteenBit: true)
    #expect(eight.image.bitsPerComponent == 8 && !DeepLayer.isHDR(eight.image))
    #expect(sixteen.image.bitsPerComponent == 16 && !DeepLayer.isHDR(sixteen.image))
    let toneMapped = try DeepLayer.toneMappedSDR(hdrExport.image)
    #expect(!DeepLayer.isHDR(toneMapped))
    let toneLumaPeak = try maxUnormLuma(toneMapped)
    #expect(toneLumaPeak > 0.4 && toneLumaPeak < 1.0)
    #expect(try peakHDR(hdrExport.image) > 1.1, "HDR master unchanged after SDR exports")
  }

  @Test(.enabled(if: HDRPhotographicFixture.isAvailable && ProcessInfo.processInfo.environment["COMPOSITOR_M16A_HDR_CROPS"] == "1",
                 "Set COMPOSITOR_M16A_HDR_CROPS=1"))
  func photographicHDRComparisonCrops() throws {
    let fixtureURL = try #require(HDRPhotographicFixture.primaryURL)
    let root: URL
    if let override = ProcessInfo.processInfo.environment["COMPOSITOR_M16_HDR_CROP_OUTPUT"], !override.isEmpty {
      root = URL(fileURLWithPath: override, isDirectory: true)
    } else {
      root = FileManager.default.temporaryDirectory.appendingPathComponent("M16A_hdr_crops", isDirectory: true)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    print("[HDR-PHOTO] crop_output=\(root.path)")
    var develop = try #require(RawImporter.asShot(fixtureURL))
    develop.extendedDynamicRange = true
    let deep = try RawImporter.develop(fixtureURL, settings: develop, limit: 2500, sixteenBit: false)
    #expect(DeepLayer.isHDR(deep))
    var settings = CameraRawSettings()
    settings.highlights = -20
    settings.shadows = 15
    let graded = try settings.applyNativeHDRGrade(deep)
    let w = CGFloat(graded.width), h = CGFloat(graded.height)
    let highlight = CGRect(x: w * 0.55, y: h * 0.05, width: min(640, w * 0.35), height: h * 0.25)
    let shadow = CGRect(x: w * 0.05, y: h * 0.55, width: w * 0.35, height: h * 0.35)
    let highlightGraded = try crop(graded, rect: highlight)
    let highlightDevelop = try crop(deep, rect: highlight)
    let shadowGraded = try crop(graded, rect: shadow)
    #expect(highlightGraded.width > 64 && shadowGraded.height > 64)
    #expect(try peakHDR(highlightDevelop) > 1.0)
    do {
      try writeTIFF(highlightGraded, to: root.appendingPathComponent("highlight_grade.tiff"))
      try writeTIFF(highlightDevelop, to: root.appendingPathComponent("highlight_develop.tiff"))
      try writeTIFF(shadowGraded, to: root.appendingPathComponent("shadow_grade.tiff"))
      print("[HDR-PHOTO] wrote highlight+shadow crops for \(fixtureURL.lastPathComponent)")
    } catch {
      print("[HDR-PHOTO] crop TIFF encode blocked (\(error)); in-memory photographic validation only")
    }
  }

  private struct LumStats {
    var max: Float
    var p99: Float
    var p999: Float
    var fractionAbove1: Double
    var count: Int
  }

  private func luminanceStats(_ image: CGImage) throws -> LumStats {
    let ctx = try DeepLayer.hdr(image)
    let data = try #require(ctx.data?.assumingMemoryBound(to: UInt16.self))
    let w = image.width, h = image.height, stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
    var lums: [Float] = []
    lums.reserveCapacity(w * h)
    var above = 0
    var maxL: Float = 0
    for y in 0..<h {
      for x in 0..<w {
        let o = y * stride + x * 4
        let a = deep_half_float(data[o + 3])
        guard a > 1e-5 else { continue }
        let r = deep_half_float(data[o]) / a, g = deep_half_float(data[o + 1]) / a, b = deep_half_float(data[o + 2]) / a
        let y = max(0, 0.2126 * r + 0.7152 * g + 0.0722 * b)
        lums.append(y)
        if y > 1 { above += 1 }
        maxL = max(maxL, y)
      }
    }
    let sorted = lums.sorted()
    let p99 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 99 / 100)]
    let p999 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 999 / 1000)]
    return LumStats(max: maxL, p99: p99, p999: p999,
                    fractionAbove1: Double(above) / Double(max(1, lums.count)), count: lums.count)
  }

  private func peakHDR(_ image: CGImage) throws -> Float {
    let ctx = try DeepLayer.hdr(image)
    let data = try #require(ctx.data)
    return withExtendedLifetime(ctx) {
      deep_half_peak(data.assumingMemoryBound(to: UInt16.self), ctx.bytesPerRow, image.width, image.height)
    }
  }

  private func maxUnormLuma(_ image: CGImage) throws -> Float {
    let ctx = try DeepLayer.canonical(image)
    let data = try #require(ctx.data?.assumingMemoryBound(to: UInt16.self))
    let w = image.width, h = image.height, stride = ctx.bytesPerRow / MemoryLayout<UInt16>.size
    var peak: Float = 0
    for y in 0..<h {
      for x in 0..<w {
        let o = y * stride + x * 4
        let r = Float(data[o]) / 65535, g = Float(data[o + 1]) / 65535, b = Float(data[o + 2]) / 65535
        peak = max(peak, 0.2126 * r + 0.7152 * g + 0.0722 * b)
      }
    }
    return peak
  }

  private func decodeEXR(at url: URL) throws -> CGImage {
    let bytes = try Data(contentsOf: url)
    let source = try #require(CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
    let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
    return try #require(try DeepLayer.hdr(decoded).makeImage())
  }

  private func crop(_ image: CGImage, rect: CGRect) throws -> CGImage {
    let r = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let cropped = image.cropping(to: r) else { throw ExportError.render }
    return cropped
  }

  private func writeTIFF(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
      throw ExportError.render
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw ExportError.render }
  }
}