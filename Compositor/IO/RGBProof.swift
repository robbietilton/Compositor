import AppKit
import CoreGraphics

/// Non-destructive RGB soft proofing through the actual display color space.
nonisolated enum RGBProofTarget: String, CaseIterable, Identifiable, Sendable {
    case sRGB
    case displayP3

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sRGB: return "sRGB"
        case .displayP3: return "Display P3"
        }
    }

    var colorSpace: CGColorSpace {
        switch self {
        case .sRGB: return CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: return CGColorSpace(name: CGColorSpace.displayP3)!
        }
    }
}

nonisolated enum RGBProof {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lookups: [String: Data] = [:]

    /// Maps canvas sRGB colors to how they appear when exported to `target` and viewed on `display`.
    @MainActor
    static func proofLookup(target: RGBProofTarget, display: CGColorSpace) -> Data? {
        let displayName = (display.name as String?) ?? "sRGB"
        let key = "\(target.rawValue)|\(displayName)"
        if let known = lock.withLock({ lookups[key] }) { return known }
        return buildLookup(target: target, display: display, key: key)
    }

  private static func buildLookup(target: RGBProofTarget, display: CGColorSpace, key: String) -> Data? {
        let n = CMYK.dimension, count = n * n * n
        var lattice = [UInt8](repeating: 255, count: count * 4)
        func level(_ i: Int) -> UInt8 { UInt8((Double(i) * 255 / Double(n - 1)).rounded()) }
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let i = ((b * n + g) * n + r) * 4
            lattice[i] = level(r); lattice[i + 1] = level(g); lattice[i + 2] = level(b)
        } } }
        guard let provider = CGDataProvider(data: Data(lattice) as CFData),
              let colors = CGImage(width: count, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: count * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                                   decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        guard let export = CGContext(data: nil, width: count, height: 1, bitsPerComponent: 8, bytesPerRow: count * 4,
                                     space: target.colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let onDisplay = CGContext(data: nil, width: count, height: 1, bitsPerComponent: 8, bytesPerRow: count * 4,
                                        space: display, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let canvas = CGContext(data: nil, width: count, height: 1, bitsPerComponent: 8, bytesPerRow: count * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        export.setRenderingIntent(.relativeColorimetric)
        export.draw(colors, in: CGRect(x: 0, y: 0, width: count, height: 1))
        guard let exportImage = export.makeImage() else { return nil }
        onDisplay.setRenderingIntent(.relativeColorimetric)
        onDisplay.draw(exportImage, in: CGRect(x: 0, y: 0, width: count, height: 1))
        guard let shown = onDisplay.makeImage(), let data = canvas.data else { return nil }
        canvas.setRenderingIntent(.relativeColorimetric)
        canvas.draw(shown, in: CGRect(x: 0, y: 0, width: count, height: 1))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var proof = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            for c in 0..<3 { proof[i * 4 + c] = Float(bytes[i * 4 + c]) / 255 }
        }
        let packed = proof.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.withLock { lookups[key] = packed }
        return packed
    }
}