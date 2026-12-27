import Foundation

enum TextError: Error, Equatable {
    case unsupported, tooLarge, invalidXML, invalidHex, invalidText, invalidLength
}

// No peer strings, lengths, IDs or payloads in diagnostics. Only literal labels.
final class TextReceiveDiagnostic {
    var reason: StaticString = "unclassified"
    var command: StaticString = "unknown"
    var encoding: StaticString = "unknown"
    var lengthOrder: StaticString = "unknown"
    var format: StaticString = "unknown"
    var field: StaticString = "unknown"

    var probe: StaticString = "notRun"
    var alternate: StaticString = "notChecked"
    var companions: StaticString = "unknown"
    var terminator: StaticString = "unknown"

    func summary(_ result: StaticString) -> String {
        "Sync IN route=text result=\(result) reason=\(reason) command=\(command) xml=\(encoding) lengthOrder=\(lengthOrder) format=\(format) field=\(field) alternate=\(alternate) companions=\(companions) terminator=\(terminator) probe=\(probe)"
    }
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

    static func decodeContent(_ field: String, diagnostic d: TextReceiveDiagnostic? = nil) throws -> String {
        d?.reason = "fieldLimit"
        let ascii = field.utf8
        guard ascii.count <= Fragment.capacity else { throw TextError.tooLarge }
        d?.reason = "hexLength"
        guard ascii.count >= 4, ascii.count % 4 == 0 else { throw TextError.invalidHex }
        d?.reason = "missingTerminator"
        guard field.hasSuffix("0000") else { throw TextError.invalidHex }
        d?.reason = "invalidHex"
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
                guard word != 0 else { d?.reason = "embeddedNul"; throw TextError.invalidText }
                units.append(word.byteSwapped)
                word = 0
            }
        }
        d?.reason = "invalidUTF16"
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

    static func decode(_ frame: [UInt8], diagnostic d: TextReceiveDiagnostic? = nil) throws -> String {
        d?.reason = "frame"
        let part = try Fragment.parse(frame)
        let data = part.payload
        d?.reason = "fragmented"
        guard part.index == 0, part.count == 1 else { throw TextError.unsupported }
        d?.reason = "commandHeader"
        guard data.count > 5, data[0] == 0x39 else {
            throw TextError.unsupported
        }
        let length = data[1...4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        d?.reason = "xmlLength"
        guard length == data.count - 5 || length.byteSwapped == data.count - 5 else {
            throw TextError.invalidLength
        }
        d?.lengthOrder = length == data.count-5 ? "BE" : "LE"
        return try decodeContent(TextEnvelope.extract(data.dropFirst(5),diagnostic:d),diagnostic:d)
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
    private var firstFailure: StaticString?
    private var failed: Bool { firstFailure != nil }

    private func reject(_ parser: XMLParser, _ reason: StaticString) {
        guard !failed else { return }
        firstFailure = reason
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, parseErrorOccurred error: Error) {
        // abortParsing may itself generate an error. Never replace the initiating failure.
        if !failed { firstFailure = "xmlParse" }
    }

    private var diagnostic: TextReceiveDiagnostic?

    // Only the alternate text field may participate in a second strict text profile.
    // Only direct, scalar PowerPoint content siblings can be ignored. No values
    // from them enter the field dictionary, command dispatch or file transfer.
    private var ignoredContent = Set<String>()

    private static func isContentSibling(_ name: String) -> Bool {
        let prefix = "CP_Content_"
        guard name.hasPrefix(prefix), name.utf8.count <= 128,
              name.utf8.count > prefix.utf8.count, name.lowercased() != "cp_content_text" else { return false }
        return name.utf8.dropFirst(prefix.utf8.count).allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }
    }

    private static let alternateField = inner + "/CP_Content_Text"
    private static let imageField = inner + "/CP_Content_ImageFile"
    private static let bitmapField = inner + "/CP_Content_Bitmap_ImageFile"
    private static let metadataFields: Set<String> = [alternateField,imageField,bitmapField]
    private var probeOnly = false
    private var probeFailure: StaticString = "malformed"
    private var probeCandidate = false

    private static func classify(_ format: String) -> StaticString {
        switch format {
        case "CB_Format_UnicodeText": return "unicodeText"
        case "CB_Format_Text": return "text"
        case "CB_Format_DIB": return "dib"
        case "CB_Format_RTF": return "rtf"
        case "HTML Format": return "html"
        case "CB_Format_PPT_ActiveClipboard": return "ppt"
        case "CB_Format_File": return "file"
        case "CB_Format_MutipleImages": return "multipleImages"
        default: return "other"
        }
    }

    private static func probeRejected(_ xml: String, _ d: TextReceiveDiagnostic) {
        let reader = TextEnvelope()
        reader.probeOnly = true
        let parser = XMLParser(data:Data(("<Root>" + xml + "</Root>").utf8))
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let valid = parser.parse() && parser.parserError == nil && !reader.failed && reader.stack.isEmpty
        // The fixed fixture may still identify the encoding when a sibling was
        // rejected. It is never a substitute for validating the whole envelope.
        if !valid {
            d.probe = reader.probeFailure
            let open = "<CP_Content_Text>", close = "</CP_Content_Text>"
            if let start = xml.range(of:open), let end = xml.range(of:close),
               start.upperBound <= end.lowerBound,
               !xml[start.upperBound...].contains(open), !xml[end.upperBound...].contains(close) {
                compareFixture(String(xml[start.upperBound..<end.lowerBound]),d)
            }
            return
        }
        guard reader.seen.contains(alternateField) else { d.probe = "noAlternate"; return }
        guard reader.values["Root/ExtraXmlCommand"] == "HookAppService" else { d.probe = "service"; return }
        guard reader.values[outer + "/NP_Cmd"] == "Cmd_Transfer_Clipboard" else { d.probe = "command"; return }
        guard reader.values[outer + "/NP_Up_Notice_NamePipe_Name"] == PlainText.pipeName else {
            d.probe = reader.seen.contains(outer + "/NP_Up_Notice_NamePipe_Name") ? "pipeMismatch" : "pipeMissing"
            compareFixture(reader.values[alternateField] ?? "",d)
            return
        }
        guard let format = reader.values[inner + "/CB_Format_Type"] else { d.probe = "noFormat"; return }
        d.probe = "matchedEnvelope"
        d.command = "clipboard"
        d.format = classify(format)
        d.field = "alternateText"
        let content = reader.seen.contains(inner + "/CP_Content")
        let image = reader.seen.contains(imageField)
        let bitmap = reader.seen.contains(bitmapField)
        switch (content,image,bitmap) {
        case (false,false,false): d.companions = "none"
        case (true,false,false): d.companions = "content"
        case (false,true,false): d.companions = "image"
        case (false,false,true): d.companions = "bitmap"
        case (false,true,true): d.companions = "imageBitmap"
        case (true,true,false): d.companions = "contentImage"
        case (true,false,true): d.companions = "contentBitmap"
        case (true,true,true): d.companions = "contentImageBitmap"
        }
        compareFixture(reader.values[alternateField] ?? "",d)
    }

    // Compare only a fixed, public test fixture. Never return decoded peer data.
    private static func compareFixture(_ value: String, _ d: TextReceiveDiagnostic) {
        guard !value.isEmpty else { d.alternate = "empty"; return }
        guard value.utf8.count <= 256, value.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { d.alternate = "unmatched"; return }
        let normalized = value.uppercased()
        let fixture = "Windows 測試 123"
        for (encoding,label) in [(String.Encoding.utf16LittleEndian,"utf16le" as StaticString),
                                 (.utf16BigEndian,"utf16be"),(.utf8,"utf8")] {
            guard let bytes = fixture.data(using:encoding) else { continue }
            let hex = bytes.map { String(format:"%02X",$0) }.joined()
            if normalized == hex {
                d.alternate = label
                d.terminator = "none"
            } else if normalized == hex + (encoding == .utf8 ? "00" : "0000") {
                d.alternate = label
                d.terminator = "single"
            } else { continue }
            return
        }
        d.alternate = "unmatched"
    }

    static func extract(_ body: ArraySlice<UInt8>, diagnostic d: TextReceiveDiagnostic?) throws -> String {
        // The text is hex; this profile needs no entity, declaration, attribute or CDATA.
        d?.reason = "xmlEncoding"
        if body.starts(with:[0xff,0xfe]) || body.starts(with:[60,0]) { d?.encoding = "utf16leHint" }
        else if body.starts(with:[0xfe,0xff]) || body.starts(with:[0,60]) { d?.encoding = "utf16beHint" }
        guard !body.contains(0), let xml = String(validating: body, as: UTF8.self) else { throw TextError.invalidXML }
        d?.encoding = "utf8"
        d?.reason = "xmlSyntax"
        guard !body.contains(38), !xml.contains("<!"), !xml.contains("<?") else { throw TextError.invalidXML }
        let parser = XMLParser(data: Data(("<Root>" + xml + "</Root>").utf8))
        let reader = TextEnvelope()
        reader.diagnostic = d
        d?.reason = "xmlParse"
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let parsed = parser.parse()
        let values = reader.values
        if let cmd = values[outer + "/NP_Cmd"] {
            d?.command = cmd == "Cmd_Transfer_Clipboard" ? "clipboard" : "other"
        }
        if let format = values[inner + "/CB_Format_Type"] {
            d?.format = classify(format)
        }
        // Never let a second, diagnostic-only parse determine the primary reason.
        guard parsed, parser.parserError == nil, !reader.failed, reader.stack.isEmpty else {
            if let d, reader.probeCandidate { probeRejected(xml,d) }
            d?.reason = reader.firstFailure ?? "xmlParse"
            throw TextError.invalidXML
        }
        // PowerPoint carries plain text as unterminated UTF-16LE hex.
        if values[inner + "/CB_Format_Type"] == "CB_Format_PPT_ActiveClipboard" {
            // CP_Content can accompany the PPT text. It is never decoded or used
            // as a fallback. Its structure and uniqueness were checked by the parser.
            let legacy = inner + "/CP_Content"
            let required = fields.subtracting([legacy]).union(containers).union([alternateField])
            let present = reader.seen.subtracting(reader.ignoredContent).subtracting([legacy])
            guard present == required else {
                d?.reason = "missingField"
                throw TextError.invalidXML
            }
            d?.field = "alternateText"
            d?.companions = reader.seen.contains(legacy) || !reader.ignoredContent.isEmpty ? "ignoredContent" : "none"
            d?.reason = "service"
            guard values["Root/ExtraXmlCommand"] == "HookAppService" else { throw TextError.unsupported }
            d?.reason = "command"
            guard values[outer + "/NP_Cmd"] == "Cmd_Transfer_Clipboard" else { throw TextError.unsupported }
            d?.reason = "pipe"
            guard values[outer + "/NP_Up_Notice_NamePipe_Name"] == PlainText.pipeName else { throw TextError.unsupported }
            guard let text = values[alternateField], !text.isEmpty else {
                d?.reason = "emptyField"
                throw TextError.invalidHex
            }
            guard !text.hasSuffix("0000"), text.utf8.count % 4 == 0 else {
                if let d { probeRejected(xml,d) }
                d?.reason = text.hasSuffix("0000") ? "unexpectedTerminator" : "hexLength"
                throw TextError.invalidHex
            }
            return text + "0000"
        }
        if reader.seen.contains(alternateField) {
            if let d { probeRejected(xml,d) }
            d?.reason = "unexpectedField"
            throw TextError.invalidXML
        }
        d?.reason = "missingField"
        guard reader.seen == fields.union(containers) else { throw TextError.invalidXML }
        d?.reason = "service"
        guard values["Root/ExtraXmlCommand"] == "HookAppService" else { throw TextError.unsupported }
        d?.reason = "command"
        guard values[outer + "/NP_Cmd"] == "Cmd_Transfer_Clipboard" else { throw TextError.unsupported }
        d?.reason = "pipe"
        guard values[outer + "/NP_Up_Notice_NamePipe_Name"] == PlainText.pipeName else { throw TextError.unsupported }
        d?.reason = "format"
        guard values[inner + "/CB_Format_Type"] == "CB_Format_UnicodeText" else { throw TextError.unsupported }
        d?.reason = "emptyField"
        guard let result = values[inner + "/CP_Content"] else { throw TextError.unsupported }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        guard !failed else { return }
        stack.append(name)
        let path = stack.joined(separator: "/")
        if path == Self.inner + "/CP_Content" && !seen.contains(Self.alternateField) { diagnostic?.field = "content" }
        if path == Self.inner + "/CP_Content_Text" { diagnostic?.field = "alternateText" }
        if Self.metadataFields.contains(path) { probeCandidate = true }
        // Format may arrive after the content. Keep the names in seen so every
        // other format still rejects extra fields, and duplicate names always fail.
        if !probeOnly && attributes.isEmpty && stack.dropLast().joined(separator:"/") == Self.inner &&
           Self.isContentSibling(name) {
            guard ignoredContent.count < 16 else { reject(parser,"contentLimit"); return }
            guard seen.insert(path).inserted else { reject(parser,"duplicateContent"); return }
            ignoredContent.insert(path)
            return
        }
        if !attributes.isEmpty { probeFailure = "attributes"; reject(parser,"attributes") }
        else if !Self.fields.contains(path) && !Self.containers.contains(path) &&
                    path != Self.alternateField && !(probeOnly && Self.metadataFields.contains(path)) {
            switch name {
            case "Param_Clipboard_Info_FileName": probeFailure = "fileNameField"
            case "Param_Temp_File_Path_Unicode": probeFailure = "tempPathField"
            case "ErrorCode","errorCode": probeFailure = "errorField"
            case "CP_Content_PPT", "CP_Content_PPT_File": probeFailure = "pptField"
            case "CP_Content_RTF", "CP_Content_RTF_File": probeFailure = "rtfField"
            case "CP_Content_HTML", "CP_Content_HTML_File": probeFailure = "htmlField"
            default:
                if stack.dropLast().joined(separator:"/") == Self.inner {
                    if name.hasPrefix("CP_Content_") { probeFailure = "otherContentField" }
                    else if name.hasPrefix("CP_") { probeFailure = "otherCPField" }
                    else if name.hasPrefix("CB_") { probeFailure = "otherCBField" }
                    else { probeFailure = "unknownInner" }
                } else { probeFailure = "unknownOuter" }
            }
            let parent = stack.dropLast().joined(separator:"/")
            if ignoredContent.contains(parent) { reject(parser,"nestedContent") }
            else if parent == Self.alternateField { reject(parser,"nestedText") }
            else if parent == Self.inner && name.hasPrefix("CP_Content_") {
                if name.utf8.count > 128 { reject(parser,"contentNameLength") }
                else if name == "CP_Content_" { reject(parser,"emptyContentName") }
                else if name.lowercased() == "cp_content_text" { reject(parser,"ambiguousTextName") }
                else { reject(parser,"contentNameCharacters") }
            } else { reject(parser,"unexpectedField") }
        }
        else if !seen.insert(path).inserted { probeFailure = "duplicate"; reject(parser,"duplicateField") }
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) {
        guard !failed else { return }
        let path = stack.joined(separator: "/")
        if ignoredContent.contains(path) { return }
        if path == Self.inner + "/CP_Content" &&
           values[Self.inner + "/CB_Format_Type"] == "CB_Format_PPT_ActiveClipboard" { return }
        if probeOnly && (path == Self.imageField || path == Self.bitmapField || path == Self.inner + "/CP_Content") {
            return
        }
        if Self.fields.contains(path) || path == Self.alternateField {
            values[path, default: ""] += text
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reject(parser,"unexpectedCharacters")
        }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        if !failed && stack.popLast() != name { reject(parser,"xmlParse") }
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
