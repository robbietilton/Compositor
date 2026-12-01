import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// Manifest v23 carries both upstream movie links and photographic correction stacks.
@MainActor
struct M16C5FormatCompatibilityTests {
  private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("M16C5Format-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  private func checker(width: Int, height: Int) throws -> CGImage {
    let context = try BrushRaster.context(width: width, height: height, mask: false)
    context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
  }

  private func sampleMovieLink() -> MovieLink {
    MovieLink(bookmark: Data("test-bookmark".utf8), duration: 2.0, seconds: 0.5)
  }

  private func writePlainProject(at url: URL, version: Int, mutate: (inout ProjectManifest) -> Void) throws {
    let layerID = UUID()
    var manifest = ProjectManifest(
      resolution: 72,
      documentID: UUID(),
      width: 8,
      height: 8,
      activeLayerID: layerID,
      layers: [
        ProjectLayerRecord(
          id: layerID,
          name: "Layer",
          isVisible: true,
          transform: LayerTransform(origin: .zero, size: CGSize(width: 8, height: 8)),
          imageFile: "\(layerID.uuidString).png")
      ])
    manifest.version = version
    mutate(&manifest)
    let images = try #require(NSBitmapImageRep(cgImage: try checker(width: 8, height: 8)))
    let png = try #require(images.representation(using: .png, properties: [:]))
    try FileManager.default.createDirectory(at: url.appendingPathComponent("images"), withIntermediateDirectories: true)
    try png.write(to: url.appendingPathComponent("images/\(layerID.uuidString).png"))
    let data = try JSONEncoder().encode(manifest)
    try data.write(to: url.appendingPathComponent("manifest.json"))
  }

  @Test func movieMetadataRejectedBelowVersion23() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("MovieV22.comp")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try writePlainProject(at: url, version: 22) { manifest in
      manifest.layers[0].movie = sampleMovieLink()
    }
    do {
      _ = try await ProjectStore.shared.load(from: url)
      Issue.record("movie at v22 should be rejected")
    } catch {}
  }

  @Test func movieMetadataAcceptedAtVersion23AndAbove() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    for version in [23, 25, 26] {
      let url = root.appendingPathComponent("MovieV\(version).comp")
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      try writePlainProject(at: url, version: version) { manifest in
        manifest.layers[0].movie = sampleMovieLink()
      }
      _ = try await ProjectStore.shared.load(from: url)
    }
  }

  /// Ordinary, movie, and geometry-stack layers in one package. Version 23 has to keep every one of them.
  @Test func mixedMovieAndGeometryStackRoundTripAtFormat23() async throws {
    let session = EditorSession()
    session.createDocument(width: 48, height: 48)
    let plain = ImportedImage(image: try checker(width: 48, height: 48), thumbnail: try checker(width: 48, height: 48), name: "Ordinary")
    session.insert(plain)
    session.insert(plain, movie: sampleMovieLink())
    let movieID = try #require(session.activeLayerID)
    session.insert(plain)
    let stackID = try #require(session.activeLayerID)
    var geometry = CameraRawGeometryBackendSettings()
    geometry.geometry.upright = .off
    geometry.geometry.vertical = 12
    geometry.geometry.framingMode = .keepOriginalSize
    try session.addCorrection(kind: .cameraRawGeometry, layerID: stackID, cameraRaw: geometry)
    try session.addCorrection(kind: .reshape, layerID: stackID, meshPreset: .points4)
    let snapshot = try #require(try session.projectSnapshot())
    #expect(snapshot.manifest.version == 23)
    #expect(snapshot.manifest.layers.contains { $0.movie != nil && $0.correctionStack == nil })
    #expect(snapshot.manifest.layers.contains { $0.correctionStack != nil && $0.movie == nil })
    #expect(snapshot.manifest.layers.contains { $0.id != movieID && $0.id != stackID && $0.movie == nil && $0.correctionStack == nil })
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("Mixed23.comp")
    try await ProjectStore.shared.save(snapshot, to: url)
    let loaded = try await ProjectStore.shared.load(from: url)
    #expect(loaded.manifest.version == 23)
    #expect(loaded.documentLayers.count == 3)
    let movie = try #require(loaded.documentLayers.first { $0.id == movieID })
    #expect(movie.movie?.duration == 2)
    #expect(movie.movie?.seconds == 0.5)
    let stack = try #require(loaded.documentLayers.first { $0.id == stackID })
    #expect(stack.correctionStack?.nodes.map(\.kind) == [.cameraRawGeometry, .reshape])
    #expect(stack.reshape != nil)
    #expect(loaded.documentLayers.contains { $0.movie == nil && $0.correctionStack == nil && $0.asset != nil })
  }

  /// HDR correction sources outrank a movie link: the package is 26, and the movie layer is still there.
  @Test func hdrStackWithMovieSavesAtFormat26() async throws {
    let session = EditorSession()
    let ramp = try hdrRamp()
    session.createDocument(width: ramp.width, height: ramp.height)
    let plain = ImportedImage(image: try checker(width: ramp.width, height: ramp.height), thumbnail: try checker(width: ramp.width, height: ramp.height), name: "Ordinary")
    session.insert(plain, movie: sampleMovieLink())
    let movieID = try #require(session.activeLayerID)
    session.insert(try DeepLayer.wideAsset(ramp, name: "HDR"))
    let hdrID = try #require(session.activeLayerID)
    try session.addCorrection(kind: .cameraRawFull, layerID: hdrID, cameraRawFull: CameraRawSettings())
    let snapshot = try #require(try session.projectSnapshot())
    #expect(snapshot.manifest.version == 26)
    #expect(snapshot.manifest.layers.contains { $0.id == movieID && $0.movie != nil })
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("Mixed26.comp")
    try await ProjectStore.shared.save(snapshot, to: url)
    let loaded = try await ProjectStore.shared.load(from: url)
    #expect(loaded.manifest.version == 26)
    #expect(loaded.documentLayers.first { $0.id == movieID }?.movie?.seconds == 0.5)
    let hdr = try #require(loaded.documentLayers.first { $0.id == hdrID })
    #expect(hdr.asset?.isHDR == true)
    #expect(hdr.correctionStack?.nodes.map(\.kind) == [.cameraRawFull])
    let exr = try #require(try FileManager.default.contentsOfDirectory(at: url.appendingPathComponent("images"), includingPropertiesForKeys: nil)
      .first { $0.lastPathComponent.hasSuffix(".corrections-source.exr") })
    let source = try #require(CGImageSourceCreateWithURL(exr as CFURL, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.openEXR.identifier)
  }

  /// Synthetic RAW bytes plus an ordinary layer. Version 25, and the bytes survive reopen.
  @Test func rawAndOrdinaryLayersRoundTripAtFormat25() async throws {
    let session = EditorSession()
    session.createDocument(width: 32, height: 32)
    let display = try checker(width: 32, height: 32)
    session.insert(ImportedImage(image: display, thumbnail: display, name: "Ordinary"))
    let bytes = Data((0..<4096).map { UInt8($0 % 251) })
    let source = RawSourceAsset(
      rawData: bytes, fileExtension: "dng", utType: "com.adobe.raw-image",
      pixelWidth: 32, pixelHeight: 32, asShotSettings: RawDevelopSettings())
    var rawLayer = ImageLayer(name: "RAW", blankSize: CGSize(width: 32, height: 32))
    rawLayer.asset = ImportedImage(image: display, thumbnail: display, name: "developed")
    rawLayer.rawDevelopment = RawDevelopmentPersistentState(
      source: source, settings: RawDevelopmentSettingsPersistentState(),
      developedWidth: 32, developedHeight: 32, developedColorSpace: "sRGB", developedBitsPerComponent: 16)
    session.document?.layers.append(rawLayer)
    let snapshot = try #require(try session.projectSnapshot())
    #expect(snapshot.manifest.version == 25)
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("Mixed25.comp")
    try await ProjectStore.shared.save(snapshot, to: url)
    let loaded = try await ProjectStore.shared.load(from: url)
    #expect(loaded.manifest.version == 25)
    #expect(loaded.documentLayers.count == 2)
    #expect(loaded.rawSources.values.contains { $0.rawData == bytes })
    #expect(loaded.documentLayers.contains { $0.rawDevelopment == nil })
  }

  /// Format 27 is the GIF-branch exception, outside 1…26, and current loads still accept it.
  @Test func legacyGIFFormat27StillOpens() async throws {
    let gif = FileManager.default.temporaryDirectory.appendingPathComponent("m16d-\(UUID().uuidString).gif")
    defer { try? FileManager.default.removeItem(at: gif) }
    let destination = try #require(CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 2, nil))
    for color in [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)] {
      let context = try BrushRaster.context(width: 16, height: 16, mask: false)
      context.setFillColor(color)
      context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
      CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    }
    #expect(CGImageDestinationFinalize(destination))
    let session = EditorSession()
    await session.importImages([gif])
    let snapshot = try #require(try session.projectSnapshot())
    #expect(snapshot.manifest.layers.contains { $0.gif != nil })
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("GIF27.comp")
    try await ProjectStore.shared.save(snapshot, to: url)
    let manifestURL = url.appendingPathComponent("manifest.json")
    var manifest = try JSONDecoder().decode(ProjectManifest.self, from: Data(contentsOf: manifestURL))
    manifest.version = 27
    try JSONEncoder().encode(manifest).write(to: manifestURL)
    let loaded = try await ProjectStore.shared.load(from: url)
    #expect(loaded.manifest.version == 27)
    #expect(loaded.documentLayers.first?.gifAnimation != nil)
  }

  private func hdrRamp() throws -> CGImage {
    let context = try DeepLayer.context(width: 8, height: 4, hdr: true)
    let data = try #require(context.data?.assumingMemoryBound(to: UInt16.self))
    for index in 0..<(8 * 4) {
      let pixel = data.advanced(by: index * 4)
      pixel[0] = deep_float_half(2.5)
      pixel[1] = deep_float_half(1.5)
      pixel[2] = deep_float_half(0.5)
      pixel[3] = deep_float_half(1)
    }
    return try #require(context.makeImage())
  }
}