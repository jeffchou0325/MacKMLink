import Foundation

// The offer owns bytes only. It never resolves filesystem URLs.
enum FileStop: Error { case closed, notice, reference, cancelled, expired, sequence, content }

func be32(_ value: UInt32) -> [UInt8] {
    [24,16,8,0].map { UInt8(truncatingIfNeeded: value >> $0) }
}

private func bigWord(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    bytes[offset..<(offset+4)].reduce(0) { ($0 << 8) | UInt32($1) }
}

private func single(_ payload: [UInt8], _ serial: UInt32, _ message: UInt32) throws -> [UInt8] {
    try Fragment(serial: serial, message: message, index: 0, count: 1, payload: payload).encoded()
}

enum SampleText {
    case small, fullFrame, fragmented, fullBlock, multiBlock
    var bytes: [UInt8] {
        let line = "NativeKM 中文 🙂 e\u{301}\r\n"
        switch self {
        case .small: return Array(line.utf8)
        case .fullFrame: return Array(repeating: 65, count: Fragment.capacity-17)
        case .fullBlock: return Array(repeating: 66, count: Transfer.chunkSize)
        case .fragmented: return Array(String(repeating: line, count: 24000).utf8)
        case .multiBlock: return Array(String(repeating: "a", count: Transfer.chunkSize-1).utf8) + line.utf8
        }
    }
}

// The wire uses a 64-bit byte size, 32-bit block counters and nonwrapping frame serials.
struct FileLayout {
    static let fullFrames = (Transfer.chunkSize + 16) / Fragment.capacity + 1
    let size: Int
    var blocks: Int { (size-1)/Transfer.chunkSize + 1 }
    var frames: Int { (blocks-1)*Self.fullFrames + pieces(blocks-1) }
    func length(_ block: Int) -> Int { min(Transfer.chunkSize,size-block*Transfer.chunkSize) }
    func pieces(_ block: Int) -> Int { (length(block)+16)/Fragment.capacity + 1 }
    func range(_ frame: Int) -> Range<Int> {
        let base = frame/Self.fullFrames * Transfer.chunkSize
        let offset = frame%Self.fullFrames * Fragment.capacity - 17
        return (base+max(0,offset))..<min(size,base+min(Transfer.chunkSize,offset+Fragment.capacity))
    }
    static func valid(_ size: Int) -> Bool {
        size > 0 && FileLayout(size:size).frames <= Int(UInt32.max)-5
    }
    static func size(high: UInt32, low: UInt32) -> Int? {
        guard let n = Int(exactly:UInt64(high)<<32 | UInt64(low)), valid(n) else { return nil }
        return n
    }
}

// Canonical, single-row fixture. No XML parser or arbitrary user input.
enum FileNotice {
    static let start = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>"
        + "<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>"
        + "<NP_Up_Notice_NamePipe_Name>\(PlainText.pipeName)</NP_Up_Notice_NamePipe_Name>"
        + "<Param_Clipboard_Info_2><OTIMSG><CB_Format_Type>CB_Format_File</CB_Format_Type>"
        + "<NodeInfoList><Line><NodeInfo>"
    static let end = "</NodeInfo></Line></NodeInfoList></OTIMSG></Param_Clipboard_Info_2></OTIMSG></ExtraXmlParam>"

    static func encode(_ token: String, size: Int) throws -> [UInt8] {
        guard FileLayout.valid(size) else { throw FileStop.notice }
        var row = [UInt8](repeating: 0, count: 824)
        for (i, byte) in token.utf8.enumerated() {
            guard i < 259, byte > 0, byte < 128 else { throw FileStop.reference }
            row[i] = byte
            row[260+2*i] = byte
        }
        row.replaceSubrange(0x324..<0x328, with: be32(UInt32(size >> 32)).reversed())
        row.replaceSubrange(0x328..<0x32c, with: be32(UInt32(truncatingIfNeeded:size)).reversed())
        row[0x334] = 0x20
        let xml = start + row.map { String(format: "%02X", $0) }.joined() + end
        return try single([0x39] + be32(UInt32(xml.utf8.count)) + xml.utf8, 3, 3)
    }

    // Parse the actual wire bytes. Neither path field can substitute for the other.
    static func decode(_ wire: [UInt8], expectedName: String = "Sample.txt") throws -> (String, Int) {
        let f = try Fragment.parse(wire)
        let p = f.payload
        guard f.serial == 3, f.message == 3, f.count == 1,
              p.count == 5 + start.utf8.count + 1648 + end.utf8.count,
              p[0] == 0x39, bigWord(p,1) == p.count-5,
              p.dropFirst(5).starts(with: start.utf8), p.suffix(end.utf8.count).elementsEqual(end.utf8)
        else { throw FileStop.notice }
        let hex = Array(p.dropFirst(5 + start.utf8.count).prefix(1648))
        func digit(_ b: UInt8) throws -> UInt8 {
            switch b {
            case 48...57: return b-48
            case 65...70: return b-55
            default: throw FileStop.notice
            }
        }
        var row = [UInt8]()
        for i in stride(from: 0, to: 1648, by: 2) {
            row.append(try digit(hex[i]) << 4 | digit(hex[i+1]))
        }
        guard let n = row[..<260].firstIndex(of: 0),
              let token = String(bytes: row[..<n], encoding: .ascii),
              token.hasPrefix("/\\KM-"), token.hasSuffix("\\\(expectedName)"),
              let uuid = UUID(uuidString: String(token.dropFirst(5).prefix(36))),
              token == "/\\KM-\(uuid.uuidString)\\\(expectedName)",
              row[n..<260].allSatisfy({ $0 == 0 }),
              let wide = token.data(using: .utf16LittleEndian),
              row[260..<780].starts(with: wide),
              row[(260+wide.count)..<0x324].allSatisfy({ $0 == 0 }),
              row[0x32c..<0x334].allSatisfy({ $0 == 0 }), bigWord(row,0x334) == 0x20000000
        else { throw FileStop.reference }
        guard let size = FileLayout.size(high:bigWord(row,0x324).byteSwapped,low:bigWord(row,0x328).byteSwapped)
        else { throw FileStop.notice }
        return (token, size)
    }
}

final class TextFileOffer {
    private enum Phase { case new, waiting, sending, closed }
    private var phase = Phase.new
    private let token: String
    private let layout: FileLayout
    private var read: ((Range<Int>) throws -> [UInt8])?
    private var session: UInt32 = 0, fileID: UInt32 = 0
    private var cursor = -1
    private var deadline = 0
    private var selected = false
    var cleared: Bool { phase == .closed && read == nil }

    init(_ sample: SampleText) {
        token = "/\\KM-\(UUID().uuidString)\\Sample.txt"
        let bytes = sample.bytes
        layout = FileLayout(size:bytes.count)
        read = { Array(bytes[$0]) }
    }

    #if IMAGE_TRIAL
    init(selected file: SelectedFile) {
        token = "/\\KM-\(UUID().uuidString)\\\(file.name)"
        layout = FileLayout(size:file.size)
        read = file.read
        selected = true
    }
    #endif

    func advertise(at ms: Int, lifetimeMS: Int = 20000) throws -> [UInt8] {
        guard phase == .new else { stop(); throw FileStop.closed }
        let notice = try FileNotice.encode(token, size: layout.size)
        deadline = ms + lifetimeMS
        phase = .waiting
        return notice
    }

    func stop() {
        phase = .closed
        read = nil
    }

    func tick(_ ms: Int) throws {
        if (phase == .waiting || phase == .sending) && ms >= deadline {
            stop()
            throw FileStop.expired
        }
    }

    func receive(_ wire: [UInt8], at ms: Int) throws {
        do {
            try tick(ms)
            let f = try Fragment.parse(wire)
            let p = f.payload
            guard f.count == 1 else { throw FileStop.sequence }
            if p[0] == 0x0f || p[0] == 0x11 { throw FileStop.cancelled }
            guard phase == .waiting else { throw FileStop.closed }
            // Candidate Windows form based on BMP observations. Compare raw bytes only.
            let expected = token.replacingOccurrences(of: "\\", with: "/").data(using: .utf16LittleEndian)!
            guard p.count == 13 + expected.count, p[0] == 0x10, p[5] == 1, p[6] == 0,
                  Int(p[11]) + 256*Int(p[12]) == expected.count,
                  p.dropFirst(13).elementsEqual(expected) else { throw FileStop.reference }
            let session = bigWord(p,1).byteSwapped
            let id = bigWord(p,7).byteSwapped
            guard session != 0, id != 0 else { throw FileStop.sequence }
            self.session = session
            fileID = id
            phase = .sending
        } catch { stop(); throw error }
    }

    func next(at ms: Int) throws -> [UInt8] {
        try tick(ms)
        guard phase == .sending, let read else { stop(); throw FileStop.closed }
        do {
            if selected { deadline = ms + 30000 }
            defer { cursor += 1 }
            if cursor < 0 {
                return try single([0xa1,0x10,0] + be32(session) + Array(repeating:0,count:27),4,4)
            }
            let serial = UInt32(5+cursor)
            if cursor == layout.frames {
                stop()
                return try single([0xa7] + be32(session),serial,UInt32(5+layout.blocks))
            }
            let block = cursor/FileLayout.fullFrames, index = cursor%FileLayout.fullFrames
            var p = [UInt8]()
            if index == 0 {
                p = [0xa3] + be32(fileID) + be32(UInt32(layout.blocks))
                p += be32(UInt32(block+1)) + be32(UInt32(layout.length(block)))
            }
            p += try read(layout.range(cursor))
            return try Fragment(serial:serial,message:UInt32(5+block),index:UInt32(index),
                                count:UInt32(layout.pieces(block)),payload:p).encoded()
        } catch { stop(); throw error }
    }
}
