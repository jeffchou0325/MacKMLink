import AppKit

// Only generated pixels. Never open a pasteboard, a USB device or an input file.
guard CommandLine.arguments.count == 1 else { exit(2) }

func readLE(_ data: [UInt8], _ offset: Int, _ size: Int) -> UInt64 {
    data[offset..<(offset + size)].reversed().reduce(0) { ($0 << 8) | UInt64($1) }
}

func describe(_ data: [UInt8]) -> String {
    let h = Int32(bitPattern: UInt32(readLE(data,22,4)))
    return "height=\(h) planes=\(readLE(data,26,2)) bpp=\(readLE(data,28,2))"
}

func valid24(_ data: [UInt8]) -> Bool {
    readLE(data,26,2) == 1 && readLE(data,28,2) == 24
}

func check(width: Int, height: Int) throws {
    let fixture = try screenshot(width,height)
    let tiff = try fixture.encoded(as:"public.tiff")
    guard let image = NSImage(data: Data(tiff)), let representation = image.tiffRepresentation,
          let source = NSBitmapImageRep(data: representation),
          source.pixelsWide == width, source.pixelsHigh == height,
          !source.isPlanar, source.bitsPerSample == 8, source.samplesPerPixel >= 3,
          let rgb = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:width, pixelsHigh:height,
              bitsPerSample:8, samplesPerPixel:3, hasAlpha:false, isPlanar:false,
              colorSpaceName:.deviceRGB, bytesPerRow:3*width, bitsPerPixel:24),
          let input = source.bitmapData, let output = rgb.bitmapData else { throw ImageProblem.converter }
    for y in 0..<height {
        for x in 0..<width {
            let i = (height - y - 1)*source.bytesPerRow + x*source.samplesPerPixel
            let j = (y*width+x)*3
            for c in 0..<3 { output[j+c] = input[i+c] }
        }
    }
    guard let bmp = rgb.representation(using:.bmp, properties:[:]) else { throw ImageProblem.converter }
    let original = Array(bmp)
    guard original.count >= 54, original.starts(with:[66,77]), readLE(original,14,4) >= 40,
          abs(Int(Int32(bitPattern: UInt32(readLE(original,22,4))))) == height, valid24(original) else { throw ImageProblem.header }
    // Reproduce the width of the arithmetic at 0xa27c in memory only.
    // Do not send or decode the invalid result.
    func negate(_ count: Int) -> [UInt8] {
        var bytes = original
        let value = UInt64(0) &- readLE(original,22,count)
        for i in 0..<count { bytes[22+i] = UInt8(truncatingIfNeeded:value >> (8*i)) }
        return bytes
    }
    let wide = negate(8)
    let narrow = negate(4)
    let previous = try Bitmap.encode(fixture,topDown:true)
    let bottomUp = try Bitmap.encode(fixture,topDown:false)
    let frames = try Transfer.encode(bottomUp,key:.macBitmap)
    let assembled = try Transfer.assemble(frames,key:.macBitmap)
    let stride = (width*3+3) & ~3
    guard frames.count == 2, assembled == bottomUp,
          assembled.count == 54 + stride*height,
          readLE(assembled,22,4) == height, valid24(assembled),
          previous[..<22] == bottomUp[..<22], previous[26..<54] == bottomUp[26..<54],
          try Bitmap.decode(assembled) == fixture,
          try Raster.imageIO(assembled) == fixture else { throw ImageProblem.header }
    for y in 0..<height {
        let a = 54 + y*stride, b = 54 + (height-1-y)*stride
        guard previous[a..<(a+stride)] == bottomUp[b..<(b+stride)] else { throw ImageProblem.converter }
    }
    print("Bottom-up round trip: \(describe(assembled)) stride=\(stride) bytes=\(assembled.count) frames=\(frames.count)")
    guard wide[22..<26] == narrow[22..<26], !valid24(wide), valid24(narrow),
          readLE(wide,26,2) == 65534, readLE(wide,28,2) == 65511,
          narrow[26..<30] == previous[26..<30],
          try Raster.imageIO(previous) == fixture else { throw ImageProblem.header }
    guard try Raster.imageIO(narrow) == fixture else { throw ImageProblem.converter }
    print("4-byte model pixel match: true")
    print("\(width)x\(height) AppKit: \(describe(original))")
    print("8-byte model: \(describe(wide))")
    print("4-byte model: \(describe(narrow)) Previous NativeKM: \(describe(previous))")
}
// The bitmap locator uses NSMutableData.description, unlike the original TIFF locator.
// Compare only synthetic bytes and log lengths, never the string.
func checkReference() throws {
    let name = #"/\KM-00000000000000000000000000000000\CBBitmapContent.tmp"#
    let utf16 = name.precomposedStringWithCanonicalMapping.data(using:.utf16)!
    guard utf16.starts(with:[255,254]) else { throw ImageProblem.reference }
    let bytes = NSMutableData(data:Data(utf16.dropFirst(2)))
    bytes.length += 2
    let expected = (bytes as Data).map { String(format:"%02X",$0) }.joined()
    let modeled = bytes.description.dropFirst().dropLast().filter { $0 != " " }.uppercased()
    guard bytes.length == 116, expected.count == 232,
          try PlainText.content(name) == expected else { throw ImageProblem.reference }
    print("Synthetic bitmap reference: expected=\(expected.count) modeled=\(modeled.count) matches=\(modeled == expected)")
}

do {
    try checkReference()
    // The vendor XML builder stores its values with setValue:forKey:.
    let fields = NSMutableDictionary()
    let textKey = "CP_Content_Text"
    fields.setValue("0000", forKey:textKey)
    guard fields[textKey] as? String == "0000" else { throw ImageProblem.notice }
    fields.setValue(nil, forKey:textKey)
    guard fields[textKey] == nil else { throw ImageProblem.notice }
    print("Synthetic dictionary: nil omits text; 0000 retains text")
    try check(width:517,height:257)
    try check(width:512,height:256)
} catch { print("FAIL",error); exit(1) }
