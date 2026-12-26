import Foundation

// The paths below are protocol test constants only. This target has no file service.
enum ImageKey: UInt32, CaseIterable {
    case macOriginal = 11, macBitmap = 12, windowsBitmap = 13
    func locator(_ scope: UUID?) -> String {
        guard let scope else { return token }
        return token.replacingOccurrences(of: "NativeKM-Test", with: "KM-" + scope.uuidString.replacingOccurrences(of: "-", with: ""))
    }

    var token: String {
        switch self {
        case .macOriginal: return #"\NativeKM-Test\CBContent.tmp"#
        case .macBitmap: return #"/\NativeKM-Test\CBBitmapContent.tmp"#
        case .windowsBitmap: return #"C:\NativeKM-Test\CBBitmapContent.tmp"#
        }
    }
}

private func big(_ number: UInt32) -> [UInt8] {
    [24,16,8,0].map { UInt8(truncatingIfNeeded: number >> $0) }
}

private func readBig(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    bytes[offset..<(offset+4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
}

enum ImageNotice: Equatable {
    case mac, windows
    var keys: [ImageKey] { self == .mac ? [.macOriginal,.macBitmap] : [.windowsBitmap] }

    func command(scope: UUID? = nil) throws -> [UInt8] {
        let type = self == .mac ? "Apple TIFF Format" : "CB_Format_DIB"
        let bitmap = try PlainText.content(keys.last!.locator(scope))
        var fields = "<CB_Format_Type>\(type)</CB_Format_Type>"
        if self == .mac {
            let original = try PlainText.content(ImageKey.macOriginal.locator(scope))
            fields += "<CP_Content_Text>0000</CP_Content_Text><CP_Content_ImageFile>\(original)</CP_Content_ImageFile>"
        }
        fields += "<CP_Content_Bitmap_ImageFile>\(bitmap)</CP_Content_Bitmap_ImageFile>"
        let xml = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>"
            + "<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>"
            + "<NP_Up_Notice_NamePipe_Name>\(PlainText.pipeName)</NP_Up_Notice_NamePipe_Name>"
            + "<Param_Clipboard_Info_2><OTIMSG>\(fields)</OTIMSG></Param_Clipboard_Info_2>"
            + "</OTIMSG></ExtraXmlParam>"
        return [0x39] + big(UInt32(xml.utf8.count)) + xml.utf8
    }

    static func parse(_ frame: [UInt8], scope: UUID? = nil) throws -> Self {
        let part = try Fragment.parse(frame)
        guard part.count == 1 else { throw ImageProblem.notice }
        let values = try fields(part.payload)
        return try validate(values, scope:scope)
    }

    static func fields(_ bytes: [UInt8], limit: Int = 256) throws -> [String:String] {
        guard bytes.count > 5, bytes[0] == 0x39,
              let body = String(validating: bytes.dropFirst(5), as: UTF8.self) else { throw ImageProblem.notice }
        let length = readBig(bytes,1)
        guard length == bytes.count-5 || length.byteSwapped == bytes.count-5 else { throw ImageProblem.notice }
        var rest = body[...]
        func take(_ s: String) throws {
            guard rest.hasPrefix(s) else { throw ImageProblem.notice }
            rest = rest.dropFirst(s.count)
        }
        try take("<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>")
        var seen = Set<String>(), values = [String:String]()
        for _ in 0..<3 {
            if rest.hasPrefix("<NP_Cmd>") {
                guard seen.insert("cmd").inserted else { throw ImageProblem.notice }
                try take("<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>")
            } else if rest.hasPrefix("<NP_Up_Notice_NamePipe_Name>") {
                guard seen.insert("pipe").inserted else { throw ImageProblem.notice }
                try take("<NP_Up_Notice_NamePipe_Name>\(PlainText.pipeName)</NP_Up_Notice_NamePipe_Name>")
            } else {
                guard seen.insert("info").inserted else { throw ImageProblem.notice }
                try take("<Param_Clipboard_Info_2><OTIMSG>")
                let names = ["CB_Format_Type","CP_Content_Text","CP_Content_ImageFile","CP_Content_Bitmap_ImageFile"]
                while !rest.hasPrefix("</OTIMSG>") {
                    guard let key = names.first(where: { rest.hasPrefix("<\($0)>") }), values[key] == nil
                    else { throw ImageProblem.notice }
                    try take("<\(key)>")
                    let value = rest.prefix { $0 != "<" }
                    guard value.utf8.count <= limit else { throw ImageProblem.notice }
                    values[key] = String(value)
                    rest = rest.dropFirst(value.count)
                    try take("</\(key)>")
                }
                try take("</OTIMSG></Param_Clipboard_Info_2>")
            }
        }
        try take("</OTIMSG></ExtraXmlParam>")
        guard rest.isEmpty else { throw ImageProblem.notice }
        return values
    }

    private static func validate(_ values: [String:String], scope: UUID?) throws -> Self {
        let source: Self
        switch values["CB_Format_Type"] {
        case "Apple TIFF Format":
            guard values.count == 4, values["CP_Content_Text"] == "0000",
                  values["CP_Content_ImageFile"] == (try PlainText.content(ImageKey.macOriginal.locator(scope)))
            else { throw ImageProblem.reference }
            source = .mac
        case "CB_Format_DIB":
            guard values.count == 2 else { throw ImageProblem.reference }
            source = .windows
        default: throw ImageProblem.format
        }
        guard values["CP_Content_Bitmap_ImageFile"] == (try PlainText.content(source.keys.last!.locator(scope)))
        else { throw ImageProblem.reference }
        return source
    }
}

// A simulated one-file download per reference. Neither side opens a path.
// Fixed request envelope is a candidate based on DownloadMultipleFile.encodeData.
enum Transfer {
    static let chunkSize = 0x800000
    static let limit = 32 * 1024 * 1024

    static func request(_ key: ImageKey) -> [UInt8] {
        // stringToOTiUnicodeData uses UTF-16BE, unlike the LE hex in the XML notice.
        var path = key.token.utf16.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded:$0)] }
        path += [0,0]
        var bytes = [UInt8(0x10)] + big(1) + [0,1]
        bytes += big(key.rawValue) + [0,UInt8(path.count)] + path
        bytes += [0,0]
        return bytes
    }

    static func encode(_ bytes: [UInt8], key: ImageKey, fileID: UInt32? = nil, firstSerial: UInt32 = 1, firstMessage: UInt32 = 1) throws -> [[UInt8]] {
        try encodeFile(bytes, fileID: fileID ?? key.rawValue, firstSerial: firstSerial, firstMessage: firstMessage)
    }

    static func encodeFile(_ bytes: [UInt8], fileID: UInt32, firstSerial: UInt32, firstMessage: UInt32) throws -> [[UInt8]] {
        guard (1...limit).contains(bytes.count) else { throw ImageProblem.size }
        let total = (bytes.count+chunkSize-1)/chunkSize
        guard firstSerial != 0, firstMessage != 0, firstSerial <= UInt32.max - 132,
              firstMessage <= UInt32.max - 4, fileID != 0 else { throw ImageProblem.sequence }
        var frames = [[UInt8]]()
        for i in 0..<total {
            let begin = i*chunkSize, end = min(bytes.count,begin+chunkSize)
            var command = [UInt8(0xa3)] + big(fileID)
            command += big(UInt32(total)) + big(UInt32(i+1)) + big(UInt32(end-begin))
            command += bytes[begin..<end]
            let capacity = Fragment.capacity
            let count = (command.count+capacity-1)/capacity
            for j in 0..<count {
                let lo = j*capacity
                let payload = Array(command[lo..<min(lo+capacity,command.count)])
                frames.append(try Fragment(serial: firstSerial + UInt32(frames.count), message: firstMessage + UInt32(i),
                    index: UInt32(j), count: UInt32(count), payload: payload).encoded())
            }
        }
        return frames
    }

    static func assemble(_ frames: [[UInt8]], key: ImageKey) throws -> [UInt8] {
        let maxParts = (chunkSize + 17 + Fragment.capacity-1)/Fragment.capacity
        guard !frames.isEmpty, frames.count <= maxParts*(limit/chunkSize) else { throw ImageProblem.size }
        var messages = [UInt32:[UInt32:Fragment]]()
        var serials = Set<UInt32>()
        for bytes in frames {
            let f = try Fragment.parse(bytes)
            guard serials.insert(f.serial).inserted, f.count <= maxParts, f.message <= limit/chunkSize,
                  messages[f.message]?[f.index] == nil else { throw ImageProblem.sequence }
            messages[f.message,default:[:]][f.index] = f
        }
        var image = [UInt8]()
        for n in 1...messages.count {
            guard let parts = messages[UInt32(n)] else { throw ImageProblem.sequence }
            var payload = [UInt8]()
            for i in 0..<parts.count {
                guard let f = parts[UInt32(i)], f.count == parts.count else { throw ImageProblem.sequence }
                payload += f.payload
            }
            guard payload.count > 17, payload[0] == 0xa3, readBig(payload,1) == key.rawValue,
                  readBig(payload,5) == messages.count, readBig(payload,9) == n,
                  readBig(payload,13) == payload.count-17, payload.count-17 <= chunkSize,
                  n == messages.count || payload.count-17 == chunkSize else { throw ImageProblem.chunk }
            image += payload.dropFirst(17)
        }
        return image
    }
}

struct MemoryPeer {
    private var objects: [ImageKey:[UInt8]]
    private(set) var parts = 0
    init(_ objects: [ImageKey:[UInt8]]) { self.objects = objects }

    mutating func fetch(_ request: [UInt8], allowed: ImageKey) throws -> [UInt8] {
        let part = try Fragment.parse(request)
        guard part.count == 1, part.payload == Transfer.request(allowed),
              let bytes = objects.removeValue(forKey: allowed) else { throw ImageProblem.reference }
        let frames = try Transfer.encode(bytes, key: allowed)
        parts += frames.count
        return try Transfer.assemble(Array(frames.reversed()), key: allowed)
    }
    var empty: Bool { objects.isEmpty }
}
