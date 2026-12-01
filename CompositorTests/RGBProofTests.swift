import AppKit
import CoreGraphics
import Testing
@testable import Compositor

@MainActor
struct RGBProofTests {
    @Test func proofLookupMapsThroughDisplay() {
        let display = CGColorSpace(name: CGColorSpace.sRGB)!
        let sRGB = RGBProof.proofLookup(target: .sRGB, display: display)
        let p3 = RGBProof.proofLookup(target: .displayP3, display: display)
        #expect(sRGB != nil)
        #expect(p3 != nil)
        #expect(sRGB != p3)
    }

    @Test func proofLeavesDocumentAuthoritativePixelsUntouched() async throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try #require(ctx.makeImage())
        let before = CameraRawRenderTrace.checksum(image)
        let session = EditorSession()
        session.createDocument(width: 4, height: 4)
        var layer = ImageLayer(name: "C", blankSize: CGSize(width: 4, height: 4))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "C")
        session.document?.layers.append(layer)
        session.rgbProofTarget = .displayP3
        session.rgbProofTarget = nil
        let after = CameraRawRenderTrace.checksum(image)
        #expect(before == after)
    }
}