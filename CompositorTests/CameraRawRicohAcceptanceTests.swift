import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Full-resolution Ricoh grades A–E and Dehaze preview-vs-full metrics. Requires `COMPOSITOR_RAW_FIXTURE_PATH`.
struct CameraRawRicohAcceptanceTests {
  private static var fixture: String? {
    ProcessInfo.processInfo.environment["COMPOSITOR_RAW_FIXTURE_PATH"].flatMap { $0.isEmpty ? nil : $0 }
  }

  @Test(.enabled(if: Self.fixture != nil, "COMPOSITOR_RAW_FIXTURE_PATH is not set"))
  func ricohGradesMatchDirectNative() async throws {
    let path = try #require(Self.fixture)
    let url = URL(fileURLWithPath: path)
    let developed = try RawImporter.develop(url, settings: RawImporter.asShot(url) ?? RawDevelopSettings(), sixteenBit: true)
    let source = try DeepLayer.image(developed)
    #expect(source.width == 6000 && source.height == 4000)
    let sourceChecksum = try #require(CameraRawRenderTrace.checksum(source))
    print("[RICOH] source checksum \(sourceChecksum) \(source.width)x\(source.height)")

    func tone() -> CameraRawSettings {
      var s = CameraRawSettings()
      s.exposure = 0.3
      s.contrast = 12
      s.shadows = 20
      s.temperature = 8
      s.vibrance = 10
      return s
    }
    let toneChecksum = try #require(CameraRawRenderTrace.checksum(try tone().applyNativeSixteenBitGrade(source)))

    let cases: [(String, CameraRawSettings, (CameraRawRenderTrace) -> Void)] = [
      ("A", tone(), { _ in }),
      ("B", {
        var s = tone()
        s.texture = 15
        s.clarity = 10
        var point = CameraRawPointColor()
        point.hue = 30
        point.saturation = 0.45
        point.luminance = 0.4
        point.hueShift = 12
        point.hueRange = 35
        point.saturationRange = 0.45
        point.luminanceRange = 0.45
        s.mixer.points = [point]
        return s
      }(), { trace in #expect(trace.stages.textureClarity >= 1); #expect(trace.stages.pointColor >= 1) }),
      ("C", { var s = tone(); s.dehaze = 40; return s }(), { trace in #expect(trace.stages.dehaze >= 1) }),
      ("D", { var s = tone(); s.dehaze = -40; return s }(), { trace in #expect(trace.stages.dehaze >= 1) }),
      ("E", {
        var s = tone()
        s.dehaze = 20
        s.detail.sharpenAmount = 25
        s.detail.noiseLuminance = 15
        s.detail.noiseColor = 15
        return s
      }(), { trace in
        #expect(trace.stages.dehaze >= 1)
        #expect(trace.stages.detail >= 1)
      }),
      ("F", {
        var s = tone()
        s.glow = 30
        s.glowStyle = .bloom
        s.vignetteAmount = -25
        s.grainAmount = 40
        s.grainSize = 35
        return s
      }(), { trace in
        #expect(trace.stages.glow >= 1)
        #expect(trace.stages.vignette >= 1)
        #expect(trace.stages.grain >= 1)
      }),
      ("G", {
        var s = tone()
        s.optics.lensBlur.amount = 50
        s.optics.lensBlur.focusRange = 30
        s.optics.lensBlur.falloff = 35
        return s
      }(), { trace in #expect(trace.stages.lensBlur >= 1) }),
    ]

    for (name, settings, check) in cases {
      let session = EditorSession()
      session.createDocument(width: source.width, height: source.height)
      session.insert(try DeepLayer.asset(source, name: "Ricoh"))
      session.beginFilter(.cameraRaw)
      var edit = try #require(session.filterEdit).settings
      edit.cameraRaw = settings
      session.updateFilter(edit, preview: false)
      let panelSeed = try #require(session.filterEdit).seed
      let commitStart = CFAbsoluteTimeGetCurrent()
      await session.commitFilter()
      let commitSeconds = CFAbsoluteTimeGetCurrent() - commitStart
      let trace = try #require(session.lastCameraRawCommitTrace)
      #expect(trace.route == "native16", "\(name) \(trace.legacyReason ?? "")")
      check(trace)
      let committed = try #require(session.activeLayer?.asset?.deep)
      let direct = try settings.applyNativeSixteenBitGrade(source, seed: settings.grainAmount > 0 ? panelSeed : 0)
      let committedChecksum = try #require(CameraRawRenderTrace.checksum(committed))
      let directChecksum = try #require(CameraRawRenderTrace.checksum(direct))
      #expect(committedChecksum == directChecksum)
      if name == "A" {
        #expect(committedChecksum != sourceChecksum)
      } else {
        #expect(committedChecksum != toneChecksum)
      }
      print("[RICOH] grade \(name) commit \(String(format: "%.3f", commitSeconds))s checksum \(committedChecksum) dehaze \(settings.dehaze)")
      session.undo()
      let undoneDeep = try #require(session.activeLayer?.asset?.deep)
      let undone = try #require(CameraRawRenderTrace.checksum(undoneDeep))
      #expect(undone == sourceChecksum)
      session.redo()
      let redoneDeep = try #require(session.activeLayer?.asset?.deep)
      #expect(CameraRawRenderTrace.checksum(redoneDeep) == committedChecksum)
    }
  }

  @Test(.enabled(if: Self.fixture != nil, "COMPOSITOR_RAW_FIXTURE_PATH is not set"))
  func ricohDehazePreviewVersusFullMetrics() throws {
    let path = try #require(Self.fixture)
    let url = URL(fileURLWithPath: path)
    let developed = try RawImporter.develop(url, settings: RawImporter.asShot(url) ?? RawDevelopSettings(), sixteenBit: true)
    let source = try DeepLayer.image(developed)
    let previewW = 1500
    let previewH = 1000
    let previewSource = try DeepLayer.scaled(source, width: previewW, height: previewH)

    func diffStats(_ a: CGImage, _ b: CGImage) throws -> (mean: Double, p99: Double, max: Int) {
      let ac = try DeepLayer.canonical(a)
      let bc = try DeepLayer.canonical(b)
      let ap = try #require(ac.data).assumingMemoryBound(to: UInt16.self)
      let bp = try #require(bc.data).assumingMemoryBound(to: UInt16.self)
      let count = min(ac.height * ac.bytesPerRow, bc.height * bc.bytesPerRow) / MemoryLayout<UInt16>.size
      var deltas: [Int] = []
      deltas.reserveCapacity(count / 4)
      for i in 0..<(count / 4) {
        let base = i * 4
        guard ap[base + 3] > 0, bp[base + 3] > 0 else { continue }
        for ch in 0..<3 {
          deltas.append(abs(Int(ap[base + ch]) - Int(bp[base + ch])))
        }
      }
      let sorted = deltas.sorted()
      let mean = Double(deltas.reduce(0, +)) / Double(max(deltas.count, 1))
      let p99 = Double(sorted[Int(Double(sorted.count) * 0.99)])
      let maxVal = sorted.last ?? 0
      return (mean, p99, maxVal)
    }

    for (label, amount) in [("+40", 40.0), ("-40", -40.0)] {
      var settings = CameraRawSettings()
      settings.exposure = 0.2
      settings.dehaze = amount
      let full = try settings.applyNativeSixteenBitGrade(source)
      let onPreview = try settings.applyNativeSixteenBitGrade(previewSource)
      let downscaledFull = try DeepLayer.scaled(full, width: previewW, height: previewH)
      let stats = try diffStats(downscaledFull, onPreview)
      print("[DEHAZE-RICOH] \(label) preview \(previewW)x\(previewH) mean \(stats.mean) p99 \(stats.p99) max \(stats.max)")
      #expect(stats.max < 20000)
    }
  }
}