import Compression
import CoreGraphics
import Foundation

nonisolated struct PSDCrop: Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

/// Unpacks Photoshop layer channels from Adobe’s 2019 Photoshop File Formats
/// Specification (Image Data, compression 0 raw, 1 PackBits, 2 ZIP and 3 ZIP with prediction).
nonisolated enum PSDChannelCoder {
    /// A channel's bytes, `bytesPerSample` to a pixel: 2 in a 16-bit file, each sample big-endian as stored. Raw and
    /// PackBits work on bytes, so a 16-bit row is just twice as many of them.
    static func decode(compression: Int, width: Int, height: Int, data: Data, largeDocument: Bool = false,
                       crop: PSDCrop? = nil, bytesPerSample: Int = 1) throws -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        if compression == 2 || compression == 3 {
            let plane = try inflate(data, width: width, height: height, bytesPerSample: bytesPerSample, predicted: compression == 3)
            guard let crop else { return plane }
            return try decode(compression: 0, width: width, height: height, data: Data(plane),
                              crop: crop, bytesPerSample: bytesPerSample)
        }
        if bytesPerSample > 1 {
            let scaled = crop.map { PSDCrop(x: $0.x * bytesPerSample, y: $0.y, width: $0.width * bytesPerSample, height: $0.height) }
            return try decode(compression: compression, width: width * bytesPerSample, height: height, data: data,
                              largeDocument: largeDocument, crop: scaled)
        }
        guard let crop else {
            return try decodeFull(compression: compression, width: width, height: height, data: data, largeDocument: largeDocument)
        }
        guard crop.x >= 0, crop.y >= 0, crop.width >= 0, crop.height >= 0,
              crop.x + crop.width <= width, crop.y + crop.height <= height else { throw PSDError.truncated }
        guard crop.width > 0, crop.height > 0 else { return [] }
        switch compression {
        case 0:
            return try cropRaw(width: width, height: height, data: data, crop: crop)
        case 1:
            return try unpackRLE(width: width, height: height, data: data, largeDocument: largeDocument, crop: crop)
        default:
            throw PSDError.unsupportedCompression
        }
    }

    private static func decodeFull(compression: Int, width: Int, height: Int, data: Data, largeDocument: Bool) throws -> [UInt8] {
        let expected = width * height
        switch compression {
        case 0:
            guard data.count >= expected else { throw PSDError.truncated }
            return Array(data.prefix(expected))
        case 1:
            return try unpackRLE(width: width, height: height, data: data, largeDocument: largeDocument)
        default:
            throw PSDError.unsupportedCompression
        }
    }

    /// ZIP: a zlib stream, and with prediction each sample stored as its difference from the one before it in the row.
    private static func inflate(_ data: Data, width: Int, height: Int, bytesPerSample: Int, predicted: Bool) throws -> [UInt8] {
        let rowBytes = width * bytesPerSample, expected = rowBytes * height
        // The Compression framework takes bare deflate: past zlib's two-byte header.
        guard data.count > 2 else { throw PSDError.truncated }
        var plane = [UInt8](repeating: 0, count: expected)
        let written = data.withUnsafeBytes { source in
            plane.withUnsafeMutableBufferPointer { target in
                compression_decode_buffer(target.baseAddress!, expected,
                                          source.baseAddress!.assumingMemoryBound(to: UInt8.self) + 2, data.count - 2,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { throw PSDError.truncated }
        guard predicted else { return plane }
        for row in 0..<height {
            let start = row * rowBytes
            if bytesPerSample == 2 {
                var previous: UInt16 = 0
                for x in 0..<width {
                    let i = start + x * 2
                    previous &+= UInt16(plane[i]) << 8 | UInt16(plane[i + 1])
                    plane[i] = UInt8(previous >> 8); plane[i + 1] = UInt8(previous & 0xFF)
                }
            } else {
                for x in 1..<max(1, width) { plane[start + x] &+= plane[start + x - 1] }
            }
        }
        return plane
    }

    /// The high byte of each big-endian 16-bit sample: for a mask, and for CMYK, which come in at 8 bits.
    static func eightBit(_ plane: [UInt8]) -> [UInt8] {
        (0..<(plane.count / 2)).map { plane[$0 * 2] }
    }

    /// A 16-bit layer from big-endian 16-bit planes, colors as they are (not premultiplied), as Photoshop stores them.
    static func rgbaImage16(width: Int, height: Int, red: [UInt8], green: [UInt8], blue: [UInt8], alpha: [UInt8]) throws -> CGImage {
        let count = width * height
        var pixels = [UInt8](repeating: 0, count: count * 8)
        for i in 0..<count {
            let o = i * 8, s = i * 2
            pixels[o] = red[s]; pixels[o + 1] = red[s + 1]
            pixels[o + 2] = green[s]; pixels[o + 3] = green[s + 1]
            pixels[o + 4] = blue[s]; pixels[o + 5] = blue[s + 1]
            pixels[o + 6] = alpha[s]; pixels[o + 7] = alpha[s + 1]
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw PSDError.truncated }
        return image
    }

    private static func cropRaw(width: Int, height: Int, data: Data, crop: PSDCrop) throws -> [UInt8] {
        let expected = width * height
        guard data.count >= expected else { throw PSDError.truncated }
        var plane = [UInt8](repeating: 0, count: crop.width * crop.height)
        for row in 0..<crop.height {
            let sourceStart = (crop.y + row) * width + crop.x
            let targetStart = row * crop.width
            plane.replaceSubrange(targetStart..<(targetStart + crop.width), with: data[sourceStart..<(sourceStart + crop.width)])
        }
        return plane
    }

    /// A CMYK layer's ink channels as RGB ones, through the document's profile. Photoshop stores CMYK channels inverted
    /// (255 is no ink), and colors as they are, not premultiplied.
    static func rgbPlanes(width: Int, height: Int, cyan: [UInt8], magenta: [UInt8], yellow: [UInt8], black: [UInt8],
                          profile: CMYKProfile) throws -> (red: [UInt8], green: [UInt8], blue: [UInt8]) {
        let count = width * height
        var inks = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count {
            inks[i * 4] = 255 - cyan[i]; inks[i * 4 + 1] = 255 - magenta[i]
            inks[i * 4 + 2] = 255 - yellow[i]; inks[i * 4 + 3] = 255 - black[i]
        }
        guard let provider = CGDataProvider(data: Data(inks) as CFData),
              let printed = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                    space: profile.space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw PSDError.truncated }
        context.setRenderingIntent(.relativeColorimetric)
        context.draw(printed, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw PSDError.truncated }
        var red = [UInt8](repeating: 0, count: count), green = red, blue = red
        // A bitmap context's first row in memory is the top of what's drawn, as the planes are laid out.
        for y in 0..<height {
            let row = data + y * context.bytesPerRow
            for x in 0..<width {
                let i = y * width + x
                red[i] = row[x * 4]; green[i] = row[x * 4 + 1]; blue[i] = row[x * 4 + 2]
            }
        }
        return (red, green, blue)
    }

    static func rgbaImage(width: Int, height: Int, red: [UInt8], green: [UInt8], blue: [UInt8], alpha: [UInt8]) throws -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let count = width * height
        for i in 0..<count {
            let a = alpha[i]
            pixels[i * 4] = UInt8((UInt16(red[i]) * UInt16(a) + 127) / 255)
            pixels[i * 4 + 1] = UInt8((UInt16(green[i]) * UInt16(a) + 127) / 255)
            pixels[i * 4 + 2] = UInt8((UInt16(blue[i]) * UInt16(a) + 127) / 255)
            pixels[i * 4 + 3] = a
        }
        return try image(width: width, height: height, rgba: pixels)
    }

    static func image(width: Int, height: Int, rgba: [UInt8]) throws -> CGImage {
        let bytesPerRow = width * 4
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw PSDError.truncated }
        return image
    }

    static func maskImage(width: Int, height: Int, gray: [UInt8]) throws -> CGImage {
        let data = Data(gray)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw PSDError.truncated }
        return image
    }

    private static func unpackRLE(width: Int, height: Int, data: Data, largeDocument: Bool) throws -> [UInt8] {
        var offset = 0
        func next() throws -> UInt8 {
            guard offset < data.count else { throw PSDError.truncated }
            defer { offset += 1 }
            return data[offset]
        }
        var counts = [Int](repeating: 0, count: height)
        for row in 0..<height {
            if largeDocument {
                let a = try next(), b = try next(), c = try next(), d = try next()
                counts[row] = Int(UInt32(a) << 24 | UInt32(b) << 16 | UInt32(c) << 8 | UInt32(d))
            } else {
                let hi = try next(), lo = try next()
                counts[row] = Int(hi) << 8 | Int(lo)
            }
        }
        var plane = [UInt8](repeating: 0, count: width * height)
        for row in 0..<height {
            let end = offset + counts[row]
            guard end <= data.count else { throw PSDError.truncated }
            var written = 0
            while written < width {
                guard offset < end else { throw PSDError.truncated }
                let n = Int8(bitPattern: data[offset])
                offset += 1
                if n >= 0 {
                    let count = Int(n) + 1
                    guard written + count <= width, offset + count <= end else { throw PSDError.truncated }
                    for i in 0..<count { plane[row * width + written + i] = data[offset + i] }
                    offset += count
                    written += count
                } else if n != -128 {
                    let count = 1 - Int(n)
                    guard written + count <= width, offset < end else { throw PSDError.truncated }
                    let value = data[offset]
                    offset += 1
                    for i in 0..<count { plane[row * width + written + i] = value }
                    written += count
                }
            }
            offset = end
        }
        return plane
    }

    private static func unpackRLE(width: Int, height: Int, data: Data, largeDocument: Bool, crop: PSDCrop) throws -> [UInt8] {
        var offset = 0
        func next() throws -> UInt8 {
            guard offset < data.count else { throw PSDError.truncated }
            defer { offset += 1 }
            return data[offset]
        }
        var counts = [Int](repeating: 0, count: height)
        for row in 0..<height {
            if largeDocument {
                let a = try next(), b = try next(), c = try next(), d = try next()
                counts[row] = Int(UInt32(a) << 24 | UInt32(b) << 16 | UInt32(c) << 8 | UInt32(d))
            } else {
                let hi = try next(), lo = try next()
                counts[row] = Int(hi) << 8 | Int(lo)
            }
        }
        var plane = [UInt8](repeating: 0, count: crop.width * crop.height)
        var rowBuffer = [UInt8](repeating: 0, count: width)
        for row in 0..<height {
            let end = offset + counts[row]
            guard end <= data.count else { throw PSDError.truncated }
            guard row >= crop.y, row < crop.y + crop.height else {
                offset = end
                continue
            }
            var written = 0
            while written < width {
                guard offset < end else { throw PSDError.truncated }
                let n = Int8(bitPattern: data[offset])
                offset += 1
                if n >= 0 {
                    let count = Int(n) + 1
                    guard written + count <= width, offset + count <= end else { throw PSDError.truncated }
                    for index in 0..<count { rowBuffer[written + index] = data[offset + index] }
                    offset += count
                    written += count
                } else if n != -128 {
                    let count = 1 - Int(n)
                    guard written + count <= width, offset < end else { throw PSDError.truncated }
                    let value = data[offset]
                    offset += 1
                    for index in 0..<count { rowBuffer[written + index] = value }
                    written += count
                }
            }
            let targetStart = (row - crop.y) * crop.width
            plane.replaceSubrange(targetStart..<(targetStart + crop.width), with: rowBuffer[crop.x..<(crop.x + crop.width)])
            offset = end
        }
        return plane
    }
}
