import Foundation
import CoreGraphics
import ImageIO

enum ImageProblem: Error {
    case size, header, format, truncated, converter, notice, reference, session, chunk, sequence
}

struct Raster: Equatable {
    let width, height: Int
    // Top-left origin, straight RGBA, sRGB.
    let rgba: [UInt8]

    static func validate(_ w: Int, _ h: Int) throws {
        guard (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_777_216 else {
            throw ImageProblem.size
        }
    }

    init(_ w: Int, _ h: Int, _ bytes: [UInt8]) throws {
        try Self.validate(w,h)
        guard bytes.count == w*h*4 else { throw ImageProblem.size }
        width = w
        height = h
        rgba = bytes
    }

    func encoded(as type: String) throws -> [UInt8] {
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let source = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                 bitsPerPixel: 32, bytesPerRow: width*4, space: space,
                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                 provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let sink = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)
        else { throw ImageProblem.converter }
        CGImageDestinationAddImage(sink, image, nil)
        guard CGImageDestinationFinalize(sink) else { throw ImageProblem.converter }
        return Array(data as Data)
    }

    // Independent decoder for generated PNG, TIFF and BMP fixtures only.
    static func imageIO(_ bytes: [UInt8]) throws -> Raster {
        guard let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ImageProblem.converter }
        let w = image.width, h = image.height
        try validate(w,h)
        var pixels = [UInt8](repeating: 0, count: w*h*4)
        try pixels.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w*4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { throw ImageProblem.converter }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i+3])
            if a > 0 && a < 255 {
                for j in i..<(i+3) { pixels[j] = UInt8(clamping: (Int(pixels[j])*255 + a/2)/a) }
            }
        }
        return try Raster(w,h,pixels)
    }
}

// Explicit BITMAPINFOHEADER subset. No compression, palettes, masks or arbitrary offsets.
enum Bitmap {
    static func encode(_ image: Raster, topDown: Bool, dib: Bool = false, bits: Int = 24) throws -> [UInt8] {
        guard bits == 24 || bits == 32 else { throw ImageProblem.format }
        let w = image.width, h = image.height, step = bits/8
        let row = (w*step + 3) & ~3
        let base = dib ? 0 : 14
        let start = base + 40
        var result = [UInt8](repeating: 0, count: start + row*h)
        func put(_ n: Int, at i: Int, count: Int = 4) {
            for j in 0..<count { result[i+j] = UInt8(truncatingIfNeeded: n >> (8*j)) }
        }
        if !dib {
            put(0x4d42, at: 0, count: 2)
            let size = result.count
            put(size, at: 2)
            put(start, at: 10)
        }
        put(40, at: base)
        put(w, at: base+4)
        put(topDown ? -h : h, at: base+8)
        put(1, at: base+12, count: 2)
        put(bits, at: base+14, count: 2)
        put(row*h, at: base+20)
        for y in 0..<h {
            let dest = start + (topDown ? y : h-1-y)*row
            for x in 0..<w {
                let s = (y*w+x)*4, d = dest+x*step
                let a = Int(image.rgba[s+3])
                for c in 0..<3 {
                    // BI_RGB has no reliable alpha. Composite on white before BGR conversion.
                    result[d+c] = UInt8((Int(image.rgba[s+2-c])*a + 127)/255 + 255-a)
                }
            }
        }
        return result
    }

    static func decode(_ bytes: [UInt8]) throws -> Raster {
        let base = bytes.starts(with:[0x42,0x4d]) ? 14 : 0
        let start = base+40
        guard bytes.count >= start else { throw ImageProblem.truncated }
        func get(_ offset: Int, count: Int = 4) -> Int {
            var n = 0
            for j in 0..<count { n |= Int(bytes[offset+j]) << (8*j) }
            return n
        }
        if base != 0 {
            guard get(2) == bytes.count, get(10) == start else { throw ImageProblem.header }
        }
        let width = get(base+4)
        let signedHeight = Int(Int32(truncatingIfNeeded: get(base+8)))
        let h = abs(signedHeight)
        try Raster.validate(width,h)
        let bits = get(base+14, count: 2)
        guard get(base) == 40, get(base+12, count: 2) == 1, bits == 24 || bits == 32,
              get(base+16) == 0, get(base+32) == 0 else { throw ImageProblem.format }
        let step = bits/8, row = (width*step + 3) & ~3
        guard bytes.count == start+row*h, [0,row*h].contains(get(base+20)) else { throw ImageProblem.truncated }
        var pixels = [UInt8](repeating: 255, count: width*h*4)
        for y in 0..<h {
            let src = start + (signedHeight < 0 ? y : h-1-y)*row
            for x in 0..<width {
                let s = src+x*step, d = (y*width+x)*4
                pixels[d] = bytes[s+2]
                pixels[d+1] = bytes[s+1]
                pixels[d+2] = bytes[s]
            }
        }
        return try Raster(width,h,pixels)
    }
}
