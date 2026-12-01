import CoreGraphics
import Foundation

/// Whether a finished preview may replace what the canvas is showing.
/// A serial queue is not enough: the render that finishes still has to be the one the user is waiting for.
nonisolated struct CameraRawPreviewDecision: Equatable, Sendable {
    var requestID: UInt64
    var latestRequestID: UInt64
    var layerID: UUID
    var activeLayerID: UUID
    var sourceRevision: UInt64
    var activeSourceRevision: UInt64
    var previewEnabled: Bool
    var committing: Bool
    var cancelled: Bool
    var editStillOpen: Bool
    var newerPending: Bool
    var gradePixelWidth: Int
    var gradePixelHeight: Int
    var activeGradePixelWidth: Int
    var activeGradePixelHeight: Int

    var shouldPresent: Bool {
        editStillOpen
            && !cancelled
            && !committing
            && previewEnabled
            && !newerPending
            && requestID == latestRequestID
            && layerID == activeLayerID
            && sourceRevision == activeSourceRevision
            && gradePixelWidth == activeGradePixelWidth
            && gradePixelHeight == activeGradePixelHeight
    }
}

/// Logical stages a native grade asked to run. Kernel counters in `stages` are the evidence they ran.
nonisolated struct CameraRawRequestedStages: OptionSet, Sendable {
    let rawValue: Int
    static let calibration = Self(rawValue: 1 << 0)
    static let beforeShadows = Self(rawValue: 1 << 1)
    static let shadows = Self(rawValue: 1 << 2)
    static let foldedColor = Self(rawValue: 1 << 3)
    static let pointColor = Self(rawValue: 1 << 4)
    static let grading = Self(rawValue: 1 << 5)
    static let textureClarity = Self(rawValue: 1 << 6)
    static let dehaze = Self(rawValue: 1 << 7)
    static let detail = Self(rawValue: 1 << 8)
    static let glow = Self(rawValue: 1 << 9)
    static let vignette = Self(rawValue: 1 << 10)
    static let grain = Self(rawValue: 1 << 11)
    static let lensBlur = Self(rawValue: 1 << 12)
}

/// One Camera Raw render. Counts belong to this object, not to the process-global counters.
nonisolated final class CameraRawRenderTrace: @unchecked Sendable {
    enum Purpose: String, Sendable { case preview, commit, direct }
    enum Disposition: String, Sendable { case pending, presented, committed, cancelled, discarded }

    let id: UInt64
    let purpose: Purpose
    var documentID: UUID?
    var layerID: UUID?
    var sourceRevision: UInt64 = 0
    var width = 0
    var height = 0
    var bitsPerComponent = 0
    var settingsRevision: UInt64 = 0
    var settings = CameraRawSettings()
    var route = ""
    var legacyReason: String?
    var requested = CameraRawRequestedStages()
    var stages = CameraRawNativeStageCounts()
    var disposition: Disposition = .pending
    /// Set only when `wantsChecksums` is true. Interactive renders leave these nil.
    var inputChecksum: UInt64?
    var outputChecksum: UInt64?
    var outputIdentity: String?
    /// True when the image is a mask, clipping, or other visualization rather than the photograph.
    var diagnosticOverlay = false
    var wantsChecksums = false

    init(id: UInt64, purpose: Purpose) {
        self.id = id
        self.purpose = purpose
    }

    func note(_ stage: CameraRawRequestedStages) {
        requested.insert(stage)
    }

    /// FNV-1a over logical pixels only, excluding canonical row padding bytes.
    static func checksumLogical(_ image: CGImage) -> UInt64? {
        guard image.bitsPerComponent == 16,
              let context = try? DeepLayer.canonical(image), let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt16.self)
        let width = image.width, height = image.height
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        var hash: UInt64 = 1469598103934665603
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                for c in 0..<4 {
                    let value = pixels[o + c]
                    hash ^= UInt64(value & 0xff); hash &*= 1099511628211
                    hash ^= UInt64(value >> 8); hash &*= 1099511628211
                }
            }
        }
        return hash
    }

    static func checksum(_ image: CGImage) -> UInt64? {
        guard let context = try? DeepLayer.canonical(image), let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt16.self)
        let count = context.height * context.bytesPerRow / MemoryLayout<UInt16>.size
        var hash: UInt64 = 1469598103934665603
        for index in 0..<count {
            let value = pixels[index]
            hash ^= UInt64(value & 0xff)
            hash &*= 1099511628211
            hash ^= UInt64(value >> 8)
            hash &*= 1099511628211
        }
        return hash
    }

    /// FNV-1a over half-float logical pixels (not canonical UInt16).
    static func checksumHDRLogical(_ image: CGImage) -> UInt64? {
        guard DeepLayer.isHDR(image), let context = try? DeepLayer.hdr(image), let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt16.self)
        let width = image.width, height = image.height
        let stride = context.bytesPerRow / MemoryLayout<UInt16>.size
        var hash: UInt64 = 1469598103934665603
        for y in 0..<height {
            for x in 0..<width {
                let o = y * stride + x * 4
                for c in 0..<4 {
                    let value = pixels[o + c]
                    hash ^= UInt64(value & 0xff); hash &*= 1099511628211
                    hash ^= UInt64(value >> 8); hash &*= 1099511628211
                }
            }
        }
        return hash
    }

    func recordHDRChecksums(input: CGImage, output: CGImage) {
        guard wantsChecksums else { return }
        if inputChecksum == nil { inputChecksum = Self.checksumHDRLogical(input) }
        outputChecksum = Self.checksumHDRLogical(output)
    }

    func recordChecksums(input: CGImage, output: CGImage) {
        guard wantsChecksums else { return }
        if DeepLayer.isHDR(input) || DeepLayer.isHDR(output) {
            recordHDRChecksums(input: input, output: output)
            return
        }
        if inputChecksum == nil { inputChecksum = Self.checksum(input) }
        outputChecksum = Self.checksum(output)
        outputIdentity = "\(ObjectIdentifier(output))"
    }

    /// One stderr line when `CAMERA_RAW_TRACE_CHECKSUM=1`, for GUI acceptance without reading in-memory traces.
    func logAcceptedFields() {
        guard wantsChecksums else { return }
        let dehaze = settings.dehaze
        let exposure = settings.exposure
        let s = stages
        fputs(String(format: "[CameraRawTrace] id=%llu purpose=%@ disposition=%@ %dx%d dehaze=%.3f exposure=%.3f detail=%d sharpen=%d luma=%d color=%d texture=%d dehazeStages=%d glow=%d vignette=%d grain=%d lensBlur=%d in=%@ out=%@\n",
                     id, purpose.rawValue, disposition.rawValue, width, height, dehaze, exposure,
                     s.detail, s.sharpen, s.noiseLuminance, s.noiseColor, s.textureClarity, s.dehaze,
                     s.glow, s.vignette, s.grain, s.lensBlur,
                     inputChecksum.map { String($0) } ?? "-",
                     outputChecksum.map { String($0) } ?? "-"), stderr)
        fflush(stderr)
    }
}

/// Test seam. Nil in the app. A held request stays in flight so a newer one can be queued behind it.
nonisolated enum FilterPreviewTesting {
    nonisolated(unsafe) static var hold: (@Sendable (UInt64) async -> Void)?
    /// Called once a preview request has either presented, discarded, or found the edit gone.
    nonisolated(unsafe) static var didSettle: (@Sendable (UInt64) -> Void)?
}

/// Parses a Camera Raw numeric field. Invalid text reverts; a finite number is stepped and clamped.
nonisolated enum CameraRawNumberDraft {
    enum Resolution: Equatable {
        case unchanged
        case apply(Double)
        case revert
    }

    static func format(_ value: Double, decimals: Int) -> String {
        if decimals <= 0 { return String(Int(value.rounded())) }
        return String(format: "%.*f", decimals, value)
    }

    static func resolve(text: String, current: Double, range: ClosedRange<Double>, decimals: Int) -> Resolution {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "-" || trimmed == "." || trimmed == "," || trimmed == "-." || trimmed == "-," {
            return .revert
        }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let number = Double(normalized), number.isFinite else { return .revert }
        let places = max(0, decimals)
        let factor = pow(10, Double(places))
        let stepped = (number * factor).rounded() / factor
        let clamped = min(range.upperBound, max(range.lowerBound, stepped))
        if abs(clamped - current) <= (0.5 / factor) * 1e-6 || clamped == current { return .unchanged }
        return .apply(clamped)
    }
}

/// Fields register here so OK can commit whatever is still typed, before it reads the model.
final class CameraRawNumericInputs {
    private var flushers: [UUID: () -> Void] = [:]

    func register(_ id: UUID, _ flush: @escaping () -> Void) {
        flushers[id] = flush
    }

    func unregister(_ id: UUID) {
        flushers.removeValue(forKey: id)
    }

    func flush() {
        for flush in Array(flushers.values) { flush() }
    }
}
