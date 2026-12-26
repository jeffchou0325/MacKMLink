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
        try encodePixels(Data(rgba),channels:4,type:type)
    }

    // Preserve every color sample. A non-opaque alpha channel must never be dropped.
    func opaqueTIFF() throws -> [UInt8] {
        var rgb = Data(count:width*height*3)
        try rgb.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            for i in 0..<(width*height) {
                guard rgba[i*4+3] == 255 else { throw ImageProblem.size }
                out[i*3] = rgba[i*4]
                out[i*3+1] = rgba[i*4+1]
                out[i*3+2] = rgba[i*4+2]
            }
        }
        return try encodePixels(rgb,channels:3,type:"public.tiff")
    }

    private func encodePixels(_ pixels: Data, channels: Int, type: String) throws -> [UInt8] {
        let alpha: CGImageAlphaInfo = channels == 3 ? .none : .last
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let source = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                 bitsPerPixel: channels*8, bytesPerRow: width*channels, space: space,
                 bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                 provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let sink = CGImageDestinationCreateWithData(data, type as CFString, 1, nil)
        else { throw ImageProblem.converter }
        CGImageDestinationAddImage(sink, image, nil)
        guard CGImageDestinationFinalize(sink) else { throw ImageProblem.converter }
        return Array(data as Data)
    }

    // Decode generated fixtures or size-checked PNG/TIFF input from MacScreenshot.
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

    static func decode(_ bytes: [UInt8], allowWindowsScreenshotTail: Bool = false, report: (String)->Void = { _ in }) throws -> Raster {
        let base = bytes.starts(with:[0x42,0x4d]) ? 14 : 0
        let start = base+40
        let kind = base == 0 ? "DIB" : "BMP"
        guard bytes.count >= start else {
            report("bitmap reason=shortHeader kind=\(kind) bytes=\(bytes.count)")
            throw ImageProblem.truncated
        }
        func get(_ offset: Int, count: Int = 4) -> Int {
            var n = 0
            for j in 0..<count { n |= Int(bytes[offset+j]) << (8*j) }
            return n
        }
        let dib = get(base), offset = base == 0 ? start : get(10)
        let width = get(base+4)
        let signedHeight = Int(Int32(truncatingIfNeeded: get(base+8)))
        let h = abs(signedHeight)
        let planes = get(base+12,count:2), bits = get(base+14,count:2)
        let compression = get(base+16), imageSize = get(base+20), colors = get(base+32)

        // Summarize only known header fields. Never dump a palette, profile or sample pixels.
        func diagnose(_ reason: StaticString, detail: String = "") {
            var line = "bitmap reason=\(reason) kind=\(kind) bytes=\(bytes.count)"
            if base != 0 { line += " fileSize=\(get(2)) offset=\(offset)" }
            guard [40,52,56,108,124].contains(dib) else {
                report(line + " dib=other")
                return
            }
            line += " dib=\(dib) width=\(width) height=\(signedHeight) planes=\(planes) bpp=\(bits)"
            line += " compression=\(compression) imageSize=\(imageSize) colors=\(colors)"
            if base != 0 && offset >= base+dib && offset <= bytes.count &&
                (1...8192).contains(width) && (1...8192).contains(h) && [16,24,32].contains(bits) {
                let stride = ((width*bits+31)/32)*4
                line += " stride=\(stride) rowsFit=\(bytes.count-offset == stride*h)"
            }
            if base != 0 && (compression == 3 || compression == 6) &&
                offset >= base+52 && offset <= bytes.count {
                let rgb = get(base+40) == 0xff0000 && get(base+44) == 0xff00 && get(base+48) == 0xff
                line += " rgb888=\(rgb)"
                if offset >= base+56 && (dib >= 56 || compression == 6) {
                    let alpha = get(base+52)
                    line += " alpha=\(alpha == 0 ? "none" : (alpha == 0xff000000 ? "highByte" : "other"))"
                }
            }
            report(line + detail)
        }
        if base != 0 && get(2) != bytes.count { diagnose("fileSize"); throw ImageProblem.header }
        guard offset == start else { diagnose("pixelOffset"); throw ImageProblem.header }
        do { try Raster.validate(width,h) }
        catch { diagnose("dimensions"); throw error }
        guard dib == 40 else { diagnose("dibSize"); throw ImageProblem.format }
        guard planes == 1 else { diagnose("planes"); throw ImageProblem.format }
        guard bits == 24 || bits == 32 else { diagnose("bitDepth"); throw ImageProblem.format }
        guard compression == 0 else { diagnose("compression"); throw ImageProblem.format }
        guard colors == 0 else { diagnose("palette"); throw ImageProblem.format }
        let step = bits/8, row = (width*step + 3) & ~3
        let pixelEnd = start + row*h
        // Only the reverse Windows screenshot path opts in. The row loop below
        // reads exactly the declared raster and never interprets the trailing bytes.
        let ignoreTail = allowWindowsScreenshotTail && base == 14 && bits == 32 &&
            signedHeight > 0 && imageSize == row*h && bytes.count == pixelEnd+4
        guard bytes.count == pixelEnd || ignoreTail else {
            let delta = bytes.count - pixelEnd
            var detail = " pixelEnd=\(pixelEnd) delta=\(delta)"
            // Only classify the four bytes outside a corroborated BMP pixel range.
            if base != 0 && bits == 32 && imageSize == row*h && delta == 4 {
                detail += " tail4Zero=\(bytes[pixelEnd...].allSatisfy { $0 == 0 })"
            }
            diagnose("pixelLength",detail:detail)
            throw ImageProblem.truncated
        }
        guard [0,row*h].contains(imageSize) else { diagnose("imageSize"); throw ImageProblem.truncated }
        diagnose("accepted",detail:ignoreTail ? " ignoredTailBytes=4" : "")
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
