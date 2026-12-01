import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Learned 4× enlargement through VideoToolbox. Opaque 8-bit sRGB inputs only.
enum AppleSuperResolutionError: LocalizedError {
    case unsupported, modelUnavailable, dimensionLimit, notFourTimes, cancelled
    var errorDescription: String? {
        switch self {
        case .unsupported: return "Apple Super Resolution is not available on this Mac."
        case .modelUnavailable: return "The Apple Super Resolution model is not ready yet."
        case .dimensionLimit: return "Apple Super Resolution supports up to 480×480 px inputs at 4× (1920 px output)."
        case .notFourTimes: return "Apple Super Resolution requires exactly 4× enlargement on both axes."
        case .cancelled: return "Apple Super Resolution was cancelled."
        }
    }
}

actor AppleSuperResolutionScaler {
    static let shared = AppleSuperResolutionScaler()
  private let ciContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    /// Validated observation: input width and height must not exceed 480 px for 4× to 1920 px output.
    static let maxInputSide = 480

    func isAvailable() -> Bool {
        guard let cfg = makeConfiguration(width: 64, height: 64) else { return false }
        return cfg.configurationModelStatus == .ready
    }

    func upscaleFourTimes(_ image: CGImage) throws -> CGImage {
        let width = image.width, height = image.height
        guard width >= 2, height >= 2,
              width <= Self.maxInputSide, height <= Self.maxInputSide else { throw AppleSuperResolutionError.dimensionLimit }
        guard image.bitsPerComponent == 8, image.alphaInfo != .none,
              !(image.colorSpace?.name == CGColorSpace.linearGray) else { throw AppleSuperResolutionError.unsupported }
        guard let cfg = makeConfiguration(width: width, height: height) else { throw AppleSuperResolutionError.unsupported }
        guard cfg.configurationModelStatus == .ready else { throw AppleSuperResolutionError.modelUnavailable }
        try Task.checkCancellation()
        let targetW = width * 4, targetH = height * 4
        guard let sourcePB = halfPixelBuffer(from: image, width: width, height: height),
              let dstPB = destinationBuffer(configuration: cfg, width: targetW, height: targetH),
              let srcFrame = VTFrameProcessorFrame(buffer: sourcePB, presentationTimeStamp: .zero),
              let dstFrame = VTFrameProcessorFrame(buffer: dstPB, presentationTimeStamp: .zero),
              let params = VTSuperResolutionScalerParameters(sourceFrame: srcFrame, previousFrame: nil,
                                                             previousOutputFrame: nil, opticalFlow: nil,
                                                             submissionMode: .random, destinationFrame: dstFrame)
        else { throw AppleSuperResolutionError.unsupported }
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: cfg)
        defer { processor.endSession() }
        var processError: Error?
        let gate = DispatchSemaphore(value: 0)
        processor.process(parameters: params) { _, error in
            processError = error
            gate.signal()
        }
        gate.wait()
        if let processError { throw processError }
        try Task.checkCancellation()
        guard let result = cgImage(fromHalf: dstPB) else { throw AppleSuperResolutionError.unsupported }
        return result
    }

    private func makeConfiguration(width: Int, height: Int) -> VTSuperResolutionScalerConfiguration? {
        VTSuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: 4, inputType: .image,
                                           usePrecomputedFlow: false,
                                           qualityPrioritization: .normal,
                                           revision: .revision1)
    }

    private func halfPixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_64RGBAHalf,
                                  attrs as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let ci = CIImage(cgImage: image)
        ciContext.render(ci, toBitmap: base, rowBytes: CVPixelBufferGetBytesPerRow(pb),
                         bounds: CGRect(x: 0, y: 0, width: width, height: height),
                         format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return pb
    }

    private func destinationBuffer(configuration: VTSuperResolutionScalerConfiguration, width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs = configuration.destinationPixelBufferAttributes
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_64RGBAHalf,
                                  attrs as CFDictionary, &pb) == kCVReturnSuccess else { return nil }
        return pb
    }

    private func cgImage(fromHalf pb: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let width = CVPixelBufferGetWidth(pb), height = CVPixelBufferGetHeight(pb)
        let ci = CIImage(cvPixelBuffer: pb)
        return ciContext.createCGImage(ci, from: CGRect(x: 0, y: 0, width: width, height: height))
    }
}