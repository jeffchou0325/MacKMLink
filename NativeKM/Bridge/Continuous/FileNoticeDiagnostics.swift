import Foundation

// Only protocol labels and structural facts may leave this parser. No XML text is logged.
private final class NoticeShape: NSObject, XMLParserDelegate {
    private var stack = [String]()
    private var values = [String:String]()
    private var current: String?
    private var value = ""
    private var failure: String?
    private var rows = 0
    private var hasList = false
    private var hasIndirect = false
    private var hasInfo = false
    private static let formats = ["CB_Format_File","CB_Format_UnicodeText","CB_Format_Text",
                                  "CB_Format_DIB","CB_Format_RTF","CB_Format_PPT_ActiveClipboard",
                                  "CB_Format_MutipleImages","Apple TIFF Format"]

    static func read(_ body: String) -> String {
        guard !body.contains("<!DOCTYPE"), !body.contains("<!ENTITY"), !body.contains("\0") else {
            return "xml=blocked"
        }
        var xml = body
        if xml.hasPrefix("<?xml "), let end = xml.range(of:"?>") { xml.removeSubrange(..<end.upperBound) }
        let parser = XMLParser(data:Data(("<Envelope>"+xml+"</Envelope>").utf8))
        let probe = NoticeShape()
        parser.delegate = probe
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let ok = parser.parse()
        if let failure = probe.failure { return "xml="+failure }
        guard ok, parser.parserError == nil, probe.stack.isEmpty else { return "xml=malformed" }
        let v = probe.values
        var line = "xml=parsed service=" + (v["ExtraXmlCommand"] ?? "absent")
        line += " command=" + (v["NP_Cmd"] ?? "absent")
        line += " format=" + (v["CB_Format_Type"] ?? "absent")
        line += " inline=\(probe.hasInfo) indirect=\(probe.hasIndirect) list=\(probe.hasList)"
        line += " rows=" + (probe.rows > 1 ? "multiple" : probe.rows == 1 ? "one" : "none")
        return line + " node=" + (v["NodeInfo"] ?? "absent")
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        guard stack.count < 24, current == nil else {
            failure = current == nil ? "depthLimit" : "nestedField"
            parser.abortParsing()
            return
        }
        let parent = stack.last
        stack.append(name)
        switch name {
        case "Param_Clipboard_Info_2": hasInfo = true
        case "Param_Clipboard_Info_FileName": hasIndirect = true
        case "NodeInfoList": hasList = true
        case "Line" where parent == "NodeInfoList": rows += 1
        case "ExtraXmlCommand","NP_Cmd","CB_Format_Type","NodeInfo":
            current = name
            value = ""
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let current else { return }
        let limit = current == "NodeInfo" ? 1648 : 96
        if value.utf8.count + string.utf8.count > limit {
            failure = current == "NodeInfo" ? "nodeLimit" : "fieldLimit"
            parser.abortParsing()
            return
        }
        value += string
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        guard current != nil else { return }
        guard let string = String(data:data,encoding:.utf8) else {
            failure = "invalidCDATA"
            parser.abortParsing()
            return
        }
        self.parser(parser,foundCharacters:string)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { _ = stack.popLast() }
        guard let field = current else { return }
        defer { current = nil; value = "" }
        guard values[field] == nil else { values[field] = "multiple"; return }
        let token = value.trimmingCharacters(in:.whitespacesAndNewlines)
        switch field {
        case "NodeInfo": values[field] = Self.node(token)
        case "CB_Format_Type":
            values[field] = Self.formats.first { $0.utf8.elementsEqual(token.utf8) } ?? "other"
        default: values[field] = FixedImageXML.commandLabel(token) ?? "other"
        }
    }

    // Infer the wide field's byte order only if the entire ASCII field and zero padding agree.
    private static func node(_ token: String) -> String {
        guard token.utf8.count == 1648 else { return "otherSize" }
        var row = [UInt8]()
        var high: UInt8?
        for byte in token.utf8 {
            let nibble: UInt8
            switch byte {
            case 48...57: nibble = byte-48
            case 65...70: nibble = byte-55
            case 97...102: nibble = byte-87
            default: return "invalidHex"
            }
            if let h = high { row.append(h << 4 | nibble); high = nil }
            else { high = nibble }
        }
        let ascii = row.prefix(260)
        guard let n = ascii.firstIndex(of:0), n > 0, ascii[n...].allSatisfy({ $0 == 0 }),
              ascii.prefix(n).allSatisfy({ $0 < 128 }) else { return "hex824Unpaired" }
        if (0..<260).allSatisfy({ row[260+2*$0] == row[$0] && row[261+2*$0] == 0 }) { return "hex824PairLE" }
        if (0..<260).allSatisfy({ row[260+2*$0] == 0 && row[261+2*$0] == row[$0] }) { return "hex824PairBE" }
        return "hex824Mismatch"
    }
}

enum FileNoticeDiagnostics {
    static func summary(_ f: Fragment) -> String {
        guard f.index == 0 else { return "frame=continuation" }
        let p = f.payload
        guard let opcode = p.first else { return "frame=empty" }
        let base = String(format:"opcode=0x%02X",Int(opcode))
        guard f.count == 1 else { return base+" frame=fragmented" }
        guard opcode == 0x39 else { return base+" frame=binary" }
        guard p.count > 5 else { return base+" xml=short" }
        guard p.count <= 8197 else { return base+" xml=sizeLimit" }
        let bytes = p.dropFirst(5)
        let length = WindowsFileNotice.little(p,1)
        let le = length == bytes.count, be = length.byteSwapped == bytes.count
        let order = le && be ? "ambiguous" : le ? "LE" : be ? "BE" : "invalid"
        let encoding: String.Encoding
        let label: String
        if bytes.starts(with:[0xff,0xfe]) || bytes.starts(with:[60,0]) {
            encoding = .utf16LittleEndian
            label = "utf16le"
        } else if bytes.starts(with:[0xfe,0xff]) || bytes.starts(with:[0,60]) {
            encoding = .utf16BigEndian
            label = "utf16be"
        } else {
            encoding = .utf8
            label = bytes.allSatisfy({ $0 < 128 }) ? "asciiCompatible" : "utf8"
        }
        let prefix = base+" lengthOrder="+order
        guard var text = String(bytes:bytes,encoding:encoding) else { return prefix+" encoding=invalid" }
        let bom = text.first == "\u{feff}"
        if bom { text.removeFirst() }
        let nul = text.last == "\0"
        if nul { text.removeLast() }
        let shape = prefix+" encoding="+label+" bom=\(bom) nul=\(nul) "
        guard le || be else { return shape+"xml=lengthMismatch" }
        return shape + NoticeShape.read(text)
    }

    // The probe discards the result. Only the transfer mode may act on a validated notice.
    static func inspect(_ f: Fragment, elapsed: TimeInterval,
                        to output: (String)->Void) throws -> WindowsFileNotice? {
        let shape = autoreleasepool { self.summary(f) }
        var verdict = "ignored"
        defer {
            output("Reverse file IN elapsedMs=\(Int(elapsed*1000)) \(shape) validation=\(verdict)")
            fflush(stdout)
        }
        guard f.index == 0, f.payload.first == 0x39,
              Data(f.payload.dropFirst(5)).range(of:Data("CB_Format_File".utf8)) != nil else { return nil }
        var source: WindowsFileNotice.SourceReason?
        do {
            let notice = try WindowsFileNotice.parse(f) { source = $0 }
            verdict = "accepted"
            return notice
        } catch let error as ReverseFileFailure {
            verdict = error.rawValue
            if let source { verdict += " reason=" + source.rawValue }
            throw error
        }
    }
}

// A separate trial with no file request, filesystem, or pasteboard capability.
final class FileNoticeProbe: ReverseTransfer {
    static let ready = "WINDOWS_NOTICE_READY seconds=120"
    private var start: TimeInterval?
    private var frames = 0
    func step(_ link: Transport, incoming: OperationSlot?, ready: Bool, report: (String)->Void) throws -> Bool {
        defer { if incoming?.result != nil { incoming?.discardFrame() } }
        guard let start else {
            if ready {
                self.start = link.now
                report(Self.ready)
                fflush(stdout)
            }
            return false
        }
        if link.now-start >= 120 {
            report("Reverse file diagnostic complete frames=\(frames)")
            return true
        }
        guard let slot = incoming, let (_,length) = slot.result, (slot.callbackTime ?? link.now) >= start else {
            return false
        }
        guard slot.reverseImageRead, length == Fragment.frameSize else { throw TrialError.shortTransfer }
        let f = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:length)))
        frames += 1
        do {
            _ = try FileNoticeDiagnostics.inspect(f,elapsed:(slot.callbackTime ?? link.now)-start,to:report)
        } catch is ReverseFileFailure {
            // Already reported. Keep listening; no fallback, request or publication.
        }
        return false
    }
    func finish(_ link: Transport) {}
}
