import Foundation

// Never use a peer-supplied string as a log label. No XML command is dispatched.
private final class CommandReader: NSObject, XMLParserDelegate {
    private static let known: Set<String> = [
        "Cmd_Transfer_Clipboard", "Cmd_Post_Remote_KM_Setting_Info",
        "Cmd_Notify_KM_Switch_To_Remote", "Cmd_Check_Bridge_Block_Status",
        "Cmd_Replay_Bridge_Block_Status", "Cmd_Notify_This_PC_Package_Version",
        "NP_Cmd_Post_Drive_Update_Info", "NP_Cmd_Get_Drive_Update_Info",
        "NP_Cmd_Move_File_To_Trash", "NP_Cmd_Finish_Move_File_To_Trash", "HookAppService"
    ]
    private static let imageCommands: Set<String> = [
        "Cmd_Delete_Src_Temp_File", "Cmd_Drag_File_Is_Beginning", "Cmd_Late_Send_Drop_Data",
        "Cmd_Get_Remote_Dragging_Info", "Cmd_Cancel_Late_Send_Waiting",
        "Cmd_Force_Remote_To_Switch_Local", "Cmd_Get_KM_Switch_Acknowlege",
        "Cmd_Notify_KM_Switch_To_Local", "Cmd_Notify_Remote_To_Switch_Back"
    ]
    fileprivate static func commandLabel(_ token: String) -> String? {
        known.first { $0.utf8.elementsEqual(token.utf8) }
            ?? imageCommands.first { $0.utf8.elementsEqual(token.utf8) }
    }
    // A pending offer only needs to distinguish a competing copy from
    // unrelated control traffic. Never dispatch a command or retain its text.
    private var pendingFile = false
    private var fileCommand: String?
    private var fileConflict = false
    private var clipboardFields = false
    private var image = false
    private var blocked: String?
    private var errorCode: String?
    private var syncDepth: Int?
    private var syncMessageDepth: Int?
    private var rootMessage = false
    private var depth = 0
    private var fieldDepth: Int?
    private var value = ""
    private var kind: String?
    private var failure: String?
    private var offset = 0
    private var parameterDepth: Int?
    private var messageDepth: Int?
    private var inner: String?

    static func identify(_ bytes: UnsafeBufferPointer<UInt8>, image: Bool = false, pendingFile: Bool = false) -> String {
        if image && bytes.count > 8197 { return "sizeLimit" }
        guard bytes.count > 5 else { return "invalid" }
        let length = UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset: 1, as: UInt32.self)
        let size = bytes.count - 5
        guard size == Int(UInt32(bigEndian: length)) || size == Int(UInt32(littleEndian: length)) else {
            return "invalidLength"
        }
        let body = bytes.dropFirst(5)
        let encoding: String.Encoding
        if body.starts(with: [0xff,0xfe]) || body.starts(with: [60,0]) { encoding = .utf16LittleEndian }
        else if body.starts(with: [0xfe,0xff]) || body.starts(with: [0,60]) { encoding = .utf16BigEndian }
        else { encoding = .utf8 }
        guard var text = String(bytes: body, encoding: encoding) else { return "invalidEncoding" }
        if text.first == "\u{feff}" { text.removeFirst() }
        if text.last == "\0" { text.removeLast() }
        guard !text.contains("\0"), !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            return "unsupported"
        }
        // Feed only normalized UTF-8 to the parser. A declaration may name the
        // original encoding, which no longer applies after conversion.
        if text.hasPrefix("<?xml "), let end = text.range(of: "?>") { text.removeSubrange(..<end.upperBound) }
        if image {
            // A synthetic root accepts both single documents and sibling command/parameter pairs.
            return parse("<Envelope>" + text + "</Envelope>", wrapped:true, image:true, pendingFile:pendingFile)
        }
        let format = encoding == .utf8 ? "" : (encoding == .utf16LittleEndian ? " utf16le" : " utf16be")
        let normal = parse(text, wrapped: false)
        if normal != "malformed" { return normal + format }
        // Some command builders emit sibling elements without a document root.
        let fragment = parse("<Envelope>" + text + "</Envelope>", wrapped: true)
        if fragment == "malformed" || fragment == "unknown" { return "malformed" + format }
        return fragment + " fragment" + format
    }

    private static func parse(_ text: String, wrapped: Bool, image: Bool = false, pendingFile: Bool = false) -> String {
        let reader = CommandReader()
        reader.image = image
        reader.pendingFile = pendingFile
        reader.offset = wrapped ? 1 : 0
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let ok = parser.parse()
        if let failure = reader.failure { return failure }
        guard ok, parser.parserError == nil, reader.depth == 0 else { return "malformed" }
        if pendingFile {
            guard !reader.fileConflict, let kind = reader.fileCommand,
                  reader.errorCode == nil else { return "ambiguous" }
            return reader.clipboardFields && kind != "clipboard" ? "ambiguous" : kind
        }
        if image {
            guard let outer = reader.kind, outer != "multiple" else { return "unknown" }
            let command = outer == "HookAppService" ? reader.inner : outer
            guard let command, command != "multiple" else { return "unknown" }
            var summary = command
            if command == "Cmd_Replay_Bridge_Block_Status", let flag = reader.blocked {
                summary += " blocked=" + flag
            }
            if let code = reader.errorCode { summary += " errorCode=" + code }
            return summary
        }
        if reader.kind == "HookAppService", let inner = reader.inner {
            return "HookAppService inner=" + inner
        }
        return reader.kind ?? "unknown"
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        depth += 1
        if depth > 24 || fieldDepth != nil {
            failure = depth > 24 ? "depthLimit" : "nestedCommand"
            parser.abortParsing()
            return
        }
        if image {
            if depth == 2 { rootMessage = elementName == "OTIMSG" }
            let top = depth == 2 || (depth == 3 && rootMessage)
            if top && elementName == "ExtraXmlParam" { parameterDepth = depth }
            if parameterDepth == depth - 1 && elementName == "OTIMSG" { messageDepth = depth }
            let direct = top || parameterDepth == depth - 1 || messageDepth == depth - 1
            if direct && elementName == "Param_Sync_Running_Info" { syncDepth = depth }
            if syncDepth == depth - 1 && elementName == "OTIMSG" { syncMessageDepth = depth }
            if pendingFile {
                let name = elementName.lowercased()
                if name.contains("clipboard") || name.hasPrefix("cp_") || name.hasPrefix("cb_") ||
                    name.hasPrefix("nodeinfo") { clipboardFields = true }
                if name.contains("cancel") || name == "errorcode" ||
                    (elementName == "NP_Cmd" && !direct) || (elementName == "ExtraXmlCommand" && !top) {
                    fileConflict = true
                }
            }
            let status = direct || syncDepth == depth - 1 || syncMessageDepth == depth - 1
            if (direct && elementName == "NP_Cmd") || (top && elementName == "ExtraXmlCommand")
                || (status && elementName == "Param_Remote_Bridge_Blocked")
                || (direct && (elementName == "ErrorCode" || elementName == "errorCode")) {
                fieldDepth = depth
                value = ""
            }
            return
        }
        let commandDepth = offset == 0 ? depth <= 2 : depth == 2
        if depth == 2 && elementName == "ExtraXmlParam" { parameterDepth = depth }
        if parameterDepth == depth - 1 && elementName == "OTIMSG" { messageDepth = depth }
        let nestedID = elementName == "NP_Cmd" && (parameterDepth == depth - 1 || messageDepth == depth - 1)
        if nestedID || (commandDepth && (elementName == "NP_Cmd" || elementName == "ExtraXmlCommand")) {
            fieldDepth = depth
            value = ""
        }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard fieldDepth != nil else { return }
        guard CDATABlock.count <= 96, let text = String(data: CDATABlock, encoding: .utf8) else {
            failure = "invalidCDATA"
            parser.abortParsing()
            return
        }
        self.parser(parser, foundCharacters: text)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard fieldDepth != nil else { return }
        guard value.utf8.count + string.utf8.count <= 96 else {
            failure = "commandLimit"
            parser.abortParsing()
            return
        }
        value += string
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName: String?) {
        if depth == fieldDepth {
            let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if image && elementName == "Param_Remote_Bridge_Blocked" {
                blocked = blocked == nil && (token == "0" || token == "1") ? token : "invalid"
            } else if image && (elementName == "ErrorCode" || elementName == "errorCode") {
                let hex = token.hasPrefix("0x") || token.hasPrefix("0X")
                let digits = hex ? token.dropFirst(2) : token[...]
                if errorCode == nil, digits.count <= (hex ? 8 : 10),
                   digits.utf8.allSatisfy({ (48...57).contains($0) || (hex && ((65...70).contains($0) || (97...102).contains($0))) }),
                   let n = UInt32(digits,radix:hex ? 16 : 10) {
                    errorCode = String(format:"0x%08X",n)
                } else { errorCode = "invalid" }
            } else if image {
                // Use the local literal only, never the field text.
                let label = Self.commandLabel(token)
                if pendingFile {
                    if elementName == "ExtraXmlCommand" {
                        if kind != nil || token != "HookAppService" { fileConflict = true }
                    } else if fileCommand != nil || token.isEmpty || token.lowercased().contains("cancel") ||
                        !token.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                            (48...57).contains($0) || $0 == 95 }) {
                        fileConflict = true
                    } else if token.lowercased().contains("clipboard") {
                        fileCommand = "clipboard"
                    } else {
                        fileCommand = label == "Cmd_Check_Bridge_Block_Status" ||
                            label == "Cmd_Replay_Bridge_Block_Status" ? "status" : "control"
                    }
                }
                if parameterDepth != nil {
                    inner = inner == nil ? (label ?? "multiple") : "multiple"
                } else {
                    kind = kind == nil ? (label ?? "multiple") : "multiple"
                }
            } else if Self.known.contains(token) {
                if parameterDepth != nil {
                    inner = inner == nil || inner == token ? token : "multiple"
                } else {
                    kind = kind == nil || kind == token ? token : "multiple"
                }
            }
            value = ""
            fieldDepth = nil
        }
        if depth == syncMessageDepth { syncMessageDepth = nil }
        if depth == syncDepth { syncDepth = nil }
        if depth == messageDepth { messageDepth = nil }
        if depth == parameterDepth { parameterDepth = nil }
        depth -= 1
    }
}

extension LoginProbe {
    static func inspectPeer(_ bytes: UnsafeBufferPointer<UInt8>) -> (login: Bool, logout: Bool, xml: String?) {
        guard bytes.count == Fragment.frameSize, bytes.prefix(20).elementsEqual(bytes.suffix(20)) else {
            return (false,false,nil)
        }
        func word(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        let length = Int(word(16))
        guard word(0) != 0, word(4) != 0, word(8) == 0, word(12) == 1,
              (1...Fragment.capacity).contains(length) else { return (false,false,nil) }
        switch bytes[20] {
        case 1:
            guard length >= 5, length == 5 + Int(bytes[24]),
                  String(validating: bytes[25..<(20 + length)], as: UTF8.self) != nil else { return (false,false,nil) }
            return (true,false,nil)
        case 2:
            return (false,true,nil)
        case 0x39:
            return (false,false,CommandReader.identify(UnsafeBufferPointer(rebasing: bytes[20..<(20+length)])))
        default: return (false,false,nil)
        }
    }
}

enum FixedImageXML {
    static func commandLabel(_ token: String) -> String? { CommandReader.commandLabel(token) }

    static func offerDisposition(_ payload: UnsafeBufferPointer<UInt8>) -> String {
        CommandReader.identify(payload,image:true,pendingFile:true)
    }

    static func summary(_ payload: UnsafeBufferPointer<UInt8>) -> String {
        CommandReader.identify(payload, image:true)
    }
}
