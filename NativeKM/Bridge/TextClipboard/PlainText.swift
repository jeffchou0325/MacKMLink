import Foundation

enum TextError: Error, Equatable {
    case unsupported, tooLarge, invalidXML, invalidHex, invalidText, invalidLength
}

// Pure wire codec. No OS pasteboard, file transfer, or transport dependency.
enum PlainText {
    static let fixture = "NativeKM-Test | 中文 & <OK>\n🙂"
    private static let hex = Array("0123456789ABCDEF".utf8)
    static let pipeName = #"\\.\pipe\OTI_ClipboardAgent"#

    static func content(_ text: String) throws -> String {
        guard !text.utf8.contains(0) else { throw TextError.invalidText }
        guard text.utf8.count <= Fragment.capacity else { throw TextError.tooLarge }
        let canonical = normalizeLines(text.precomposedStringWithCanonicalMapping)
            .replacingOccurrences(of: "\n", with: "\r\n")
        guard canonical.utf16.count < Fragment.capacity / 4 else { throw TextError.tooLarge }
        var output = [UInt8]()
        for unit in canonical.utf16 {
            for shift in [4, 0, 12, 8] { output.append(hex[Int(unit >> shift) & 15]) }
        }
        output += "0000".utf8
        return String(decoding: output, as: UTF8.self)
    }

    private static func normalizeLines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func decodeContent(_ field: String) throws -> String {
        let ascii = field.utf8
        guard ascii.count <= Fragment.capacity else { throw TextError.tooLarge }
        guard ascii.count >= 4, ascii.count % 4 == 0, field.hasSuffix("0000") else {
            throw TextError.invalidHex
        }
        var units = [UInt16]()
        var word: UInt16 = 0
        for (index, byte) in ascii.dropLast(4).enumerated() {
            let nibble: UInt8
            switch byte {
            case 48...57: nibble = byte - 48
            case 65...70: nibble = byte - 55
            case 97...102: nibble = byte - 87
            default: throw TextError.invalidHex
            }
            word = (word << 4) | UInt16(nibble)
            if index % 4 == 3 {
                guard word != 0 else { throw TextError.invalidText }
                units.append(word.byteSwapped)
                word = 0
            }
        }
        guard let text = String(validating: units, as: UTF16.self) else { throw TextError.invalidText }
        return normalizeLines(text)
    }

    static func command(_ text: String) throws -> [UInt8] {
        let value = try content(text)
        let inner = "<OTIMSG><CB_Format_Type>CB_Format_UnicodeText</CB_Format_Type><CP_Content>\(value)</CP_Content></OTIMSG>"
        let message = "<OTIMSG><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>"
            + "<NP_Up_Notice_NamePipe_Name>\(pipeName)</NP_Up_Notice_NamePipe_Name>"
            + "<Param_Clipboard_Info_2>\(inner)</Param_Clipboard_Info_2></OTIMSG>"
        let xml = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam>\(message)</ExtraXmlParam>"
        let n = xml.utf8.count
        guard n <= Fragment.capacity - 5 else { throw TextError.tooLarge }
        let length = [24,16,8,0].map { UInt8(truncatingIfNeeded: n >> $0) }
        return [0x39] + length + xml.utf8
    }

    static func decode(_ frame: [UInt8]) throws -> String {
        let part = try Fragment.parse(frame)
        let data = part.payload
        guard part.index == 0, part.count == 1, data.count > 5, data[0] == 0x39 else {
            throw TextError.unsupported
        }
        let length = data[1...4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length == data.count - 5 || length.byteSwapped == data.count - 5 else {
            throw TextError.invalidLength
        }
        return try decodeContent(TextEnvelope.extract(data.dropFirst(5)))
    }
}

// Strict subset of the two nested OTIMSG dictionaries. Field order is insignificant.
private final class TextEnvelope: NSObject, XMLParserDelegate {
    private static let outer = "Root/ExtraXmlParam/OTIMSG"
    private static let inner = outer + "/Param_Clipboard_Info_2/OTIMSG"
    private static let fields: Set<String> = [
        "Root/ExtraXmlCommand", outer + "/NP_Cmd", outer + "/NP_Up_Notice_NamePipe_Name",
        inner + "/CB_Format_Type", inner + "/CP_Content"
    ]
    private static let containers: Set<String> = [
        "Root", "Root/ExtraXmlParam", outer, outer + "/Param_Clipboard_Info_2", inner
    ]
    private var stack = [String]()
    private var seen = Set<String>()
    private var values = [String:String]()
    private var failed = false

    static func extract(_ body: ArraySlice<UInt8>) throws -> String {
        // The text is hex; this profile needs no entity, declaration, attribute or CDATA.
        guard !body.contains(0), !body.contains(38), let xml = String(validating: body, as: UTF8.self),
              !xml.contains("<!"), !xml.contains("<?") else { throw TextError.invalidXML }
        let parser = XMLParser(data: Data(("<Root>" + xml + "</Root>").utf8))
        let reader = TextEnvelope()
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), parser.parserError == nil, !reader.failed, reader.stack.isEmpty,
              reader.seen == fields.union(containers) else { throw TextError.invalidXML }
        let values = reader.values
        guard values["Root/ExtraXmlCommand"] == "HookAppService",
              values[outer + "/NP_Cmd"] == "Cmd_Transfer_Clipboard",
              values[outer + "/NP_Up_Notice_NamePipe_Name"] == PlainText.pipeName,
              values[inner + "/CB_Format_Type"] == "CB_Format_UnicodeText",
              let result = values[inner + "/CP_Content"] else { throw TextError.unsupported }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        stack.append(name)
        let path = stack.joined(separator: "/")
        guard attributes.isEmpty, Self.fields.contains(path) || Self.containers.contains(path),
              seen.insert(path).inserted else { failed = true; parser.abortParsing(); return }
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) {
        let path = stack.joined(separator: "/")
        if Self.fields.contains(path) {
            values[path, default: ""] += text
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            failed = true
            parser.abortParsing()
        }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        if stack.popLast() != name { failed = true; parser.abortParsing() }
    }
}

// Read directly from the callback buffer. Only expected literals are materialized.
// No incoming XML, peer-supplied text or hex is copied into a String or array.
enum ReverseFixture {
    static let text = "NativeKM-WIN | 中文 & <OK>\n🙂"
    private static let expected: [[UInt8]] = {
        let crlf = try! PlainText.content(text)
        return [Array(crlf.utf8), Array(crlf.replacingOccurrences(of: "0D000A00", with: "0A00").utf8)]
    }()

    static func matches(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard bytes.count == Fragment.frameSize,
              bytes.prefix(20).elementsEqual(bytes.suffix(20)) else { return false }
        func word(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        let length = Int(word(16))
        guard word(0) != 0, word(4) != 0, word(8) == 0, word(12) == 1,
              (6...4096).contains(length), bytes[20] == 0x39,
              word(21) == length - 5 || word(21).byteSwapped == length - 5 else { return false }
        var cursor = 25
        let end = 20 + length
        func spaces() {
            while cursor < end && (bytes[cursor] == 32 || (9...10).contains(bytes[cursor]) || bytes[cursor] == 13) {
                cursor += 1
            }
        }
        func take(_ literal: String) -> Bool {
            spaces()
            let n = literal.utf8.count
            guard cursor + n <= end, bytes[cursor..<(cursor+n)].elementsEqual(literal.utf8) else { return false }
            cursor += n
            return true
        }
        func takeHex() -> Bool {
            for value in expected where cursor + value.count <= end {
                var same = true
                for i in value.indices {
                    let raw = bytes[cursor+i]
                    let upper = (97...102).contains(raw) ? raw - 32 : raw
                    if upper != value[i] { same = false }
                }
                if same { cursor += value.count; return true }
            }
            return false
        }
        func info() -> Bool {
            guard take("<OTIMSG>") else { return false }
            var format = false, content = false
            for _ in 0..<2 {
                if !format && take("<CB_Format_Type>CB_Format_UnicodeText</CB_Format_Type>") {
                    format = true
                } else if !content && take("<CP_Content>") {
                    guard takeHex(), take("</CP_Content>") else { return false }
                    content = true
                } else { return false }
            }
            return format && content && take("</OTIMSG>") && take("</Param_Clipboard_Info_2>")
        }
        guard take("<ExtraXmlCommand>HookAppService</ExtraXmlCommand>"),
              take("<ExtraXmlParam>"), take("<OTIMSG>") else { return false }
        var command = false, notice = false, data = false
        for _ in 0..<3 {
            if !command && take("<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>") {
                command = true
            } else if !notice && take("<NP_Up_Notice_NamePipe_Name>\(PlainText.pipeName)</NP_Up_Notice_NamePipe_Name>") {
                notice = true
            } else if !data && take("<Param_Clipboard_Info_2>") {
                guard info() else { return false }
                data = true
            } else { return false }
        }
        guard command && notice && data && take("</OTIMSG>") && take("</ExtraXmlParam>") else { return false }
        spaces()
        return cursor == end
    }
}
