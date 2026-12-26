import AppKit
import UniformTypeIdentifiers

enum ReverseFileFailure: String, Error, Equatable {
    case envelope, list, hex, narrow, wide, source, attributes, size, order, session, length
    case rejected, expired, changed, declined, approvalTimeout, incomplete, staging, publish
}

// Candidate Windows layout. No general XML parser, remote commands or destination paths.
struct WindowsFileNotice {
    let path: String
    let size: Int

    static func little(_ p: [UInt8], _ pos: Int) -> UInt32 {
        p[pos..<(pos+4)].reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    enum SourceReason: String, CaseIterable {
        case forwardSeparator, mixedSeparators, tooFewComponents, networkOrDevice, rooted, drive
        case empty, traversal, directoryName, leaf
    }

    var name: String { path.components(separatedBy:"\\").last! }

    // Validate the literal Windows spelling. Never fill missing components or resolve a peer path locally.
    static func sourceRefusal(_ path: String) -> SourceReason? {
        if path.contains("/") { return path.contains("\\") ? .mixedSeparators : .forwardSeparator }
        if path.hasPrefix("\\\\") { return .networkOrDevice }
        if path.hasPrefix("\\") { return .rooted }
        let fields = path.components(separatedBy:"\\")
        guard fields.count >= 2 else { return .tooFewComponents }
        let drive = Array(fields[0].utf8)
        guard drive.count == 2, drive[1] == 58,
              (65...90).contains(drive[0]) || (97...122).contains(drive[0]) else { return .drive }
        for (i,component) in fields.enumerated().dropFirst() {
            guard !component.isEmpty else { return .empty }
            guard component != "." && component != ".." else { return .traversal }
            let directory = i < fields.count-1
            if SelectedFile.nameRefusal(component,isDirectory:directory) != nil {
                return directory ? .directoryName : .leaf
            }
        }
        return nil
    }

    static func parse(_ f: Fragment, onSourceFailure: (SourceReason) -> Void = { _ in }) throws -> Self {
        let p = f.payload
        guard f.count == 1, (6...8197).contains(p.count), p[0] == 0x39,
              little(p,1) == p.count-5 || little(p,1).byteSwapped == p.count-5,
              let xml = String(bytes:p.dropFirst(5),encoding:.ascii) else { throw ReverseFileFailure.envelope }
        var text = xml[...]
        func take(_ token: String) -> Bool {
            guard text.hasPrefix(token) else { return false }
            text = text.dropFirst(token.count)
            return true
        }
        guard take("<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>") else {
            throw ReverseFileFailure.envelope
        }
        let format = "<CB_Format_Type>CB_Format_File</CB_Format_Type>"
        var command = false, pipe = false, row: [UInt8]?
        for _ in 0..<3 {
            if !command && take("<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>") { command = true }
            else if !pipe && take("<NP_Up_Notice_NamePipe_Name>\(PlainText.pipeName)</NP_Up_Notice_NamePipe_Name>") { pipe = true }
            else if row == nil && take("<Param_Clipboard_Info_2><OTIMSG>") {
                let first = take(format)
                guard take("<NodeInfoList><Line><NodeInfo>") else { throw ReverseFileFailure.list }
                let hex = text.prefix { $0 != "<" }
                guard hex.count == 1648 else { throw ReverseFileFailure.list }
                text = text.dropFirst(1648)
                guard take("</NodeInfo></Line></NodeInfoList>"), first || take(format),
                      take("</OTIMSG></Param_Clipboard_Info_2>") else { throw ReverseFileFailure.list }
                let digits = Array(hex.utf8)
                func nibble(_ b: UInt8) throws -> UInt8 {
                    switch b {
                    case 48...57: return b-48
                    case 65...70: return b-55
                    case 97...102: return b-87
                    default: throw ReverseFileFailure.hex
                    }
                }
                var bytes = [UInt8]()
                for i in stride(from:0,to:1648,by:2) {
                    bytes.append(try nibble(digits[i]) << 4 | nibble(digits[i+1]))
                }
                row = bytes
            } else { throw ReverseFileFailure.envelope }
        }
        guard command,pipe,let r = row,take("</OTIMSG></ExtraXmlParam>"),text.isEmpty else {
            throw ReverseFileFailure.envelope
        }
        guard let n = r.prefix(260).firstIndex(of:0), n > 0, r[n..<260].allSatisfy({$0 == 0}),
              let path = String(bytes:r.prefix(n),encoding:.ascii) else { throw ReverseFileFailure.narrow }
        guard let wide = path.data(using:.utf16LittleEndian), r[260..<780].starts(with:wide),
              r[(260+wide.count)..<780].allSatisfy({$0 == 0}) else { throw ReverseFileFailure.wide }
        if let reason = sourceRefusal(path) {
            onSourceFailure(reason)
            throw ReverseFileFailure.source
        }
        guard little(r,0x32c) == 0, little(r,0x330) == 0,
              [0,0x20,0x80].contains(little(r,0x334)) else { throw ReverseFileFailure.attributes }
        guard let size = FileLayout.size(high:little(r,0x324),low:little(r,0x328))
        else { throw ReverseFileFailure.size }
        return Self(path:path,size:size)
    }
}

// Only the receiver accepts the two known layouts. Never use a peer-supplied
// length as a stride. The first validated data header selects the layout.
private struct WindowsReceiveLayout {
    static let large = 128 * (Fragment.capacity - 17)
    let size: Int
    let capacity: Int

    init(size: Int, windowsLarge: Bool = false) {
        self.size = size
        capacity = windowsLarge ? Self.large : Transfer.chunkSize
    }

    var blocks: Int { (size-1)/capacity + 1 }
    func length(_ block: Int) -> Int { min(capacity,size-block*capacity) }
}

final class ReverseFileLink: ReverseTransfer {
    struct Request {
        let bytes: [UInt8]
        // The only packet after our 0x10 (serial/message 3). Never echo a peer ID.
        fileprivate init(cancelGroup session: UInt32) throws {
            bytes = try Fragment(serial:4,message:4,index:0,count:1,
                                 payload:[0x11] + be32(session) + be32(0)).encoded()
        }
        fileprivate init(_ notice: WindowsFileNotice, session: UInt32) throws {
            let path = Array(notice.path.data(using:.utf16BigEndian)!) + [0,0]
            var command = [UInt8(16)] + be32(session) + [0,1] + be32(session+1)
            command += [UInt8(path.count >> 8),UInt8(truncatingIfNeeded:path.count)]
            command += path + [0,0]
            bytes = try Fragment(serial:3,message:3,index:0,count:1,payload:command).encoded()
        }
    }
    static let ready = "WINDOWS_FILE_READY seconds=120"
    enum Decision { case waiting, accept, decline }
    private let approval: (WindowsFileNotice) -> Decision
    var syncSequence: ClipboardSequence?
    func armSync(at time: TimeInterval, revision: Int) {
        baseline = revision
        armed = time
    }
    private var candidate: WindowsFileNotice?
    private var offeredAt: TimeInterval?
    private let status: () -> Int32
    private let revision: () -> Int
    private let session = UInt32.random(in:1...0xfffffe)
    private var baseline = 0
    private var armed: TimeInterval?, requested: TimeInterval?
    private var pending: OperationSlot?
    private var acknowledged = false, complete = false
    private var layout: WindowsReceiveLayout?
    private var parts = 0, next = 0, offset = 0
    private var message: UInt32 = 0, serial: UInt32 = 0
    private var messageStep: Int64?
    private var sawAttributes = false
    private var payload = [UInt8]()
    private var staging: ReceivedFile?
    private var received: ReceivedFile?
    private var block = 0
    private var progress: TimeInterval?
    private let allowGroupAbort: Bool
    private var abortAttempted = false
    private var verifiedNextHeader = false
    var transferring: Bool { requested != nil }

    init(status:@escaping () -> Int32,revision:@escaping () -> Int,
         allowGroupAbort: Bool = false, approval:@escaping (WindowsFileNotice) -> Decision) {
        self.allowGroupAbort = allowGroupAbort
        self.approval = approval
        self.status = status
        self.revision = revision
    }

    private func accept(_ f: Fragment, report: (String)->Void) throws {
        let p = f.payload
        func word(_ pos: Int) -> UInt32 { WindowsFileNotice.little(p,pos) }
        verifiedNextHeader = false
        func orderFailure(_ reason: String) -> ReverseFileFailure {
            // Do not interpret continuation data as a command or print raw frame data.
            let command: String
            if f.index != 0 { command = "continuation" }
            else {
                switch p[0] {
                case 0xa1: command = "ack"
                case 0xa3: command = "data"
                case 0x3a: command = "wrapped"
                case 0x37: command = "metadata"
                case 0x39: command = "notification"
                case 0xa7: command = "finish"
                default: command = "other"
                }
            }
            report("Reverse file order reason=\(reason) block=\(block+1) command=\(command)" +
                   " expectedIndex=\(next) actualIndex=\(f.index) priorParts=\(parts) actualParts=\(f.count)" +
                   " serialDelta=\(Int64(f.serial)-Int64(serial)) messageDelta=\(Int64(f.message)-Int64(message))")
            return .order
        }
        guard var layout else { throw orderFailure("noLayout") }
        // Keep the original stop code. Only report structural numbers, never payload or IDs.
        func lengthFailure(_ reason: String, _ expected: Int, _ actual: Int) -> ReverseFileFailure {
            report("Reverse file length reason=\(reason) expected=\(expected) actual=\(actual)" +
                   " block=\(block+1) total=\(layout.blocks) part=\(f.index) parts=\(f.count) wrapped=\(offset != 0)")
            return .length
        }
        guard !complete else { throw orderFailure("afterFinish") }
        if f.index == 0 {
            switch p[0] {
            case 0x0f,0x11: throw ReverseFileFailure.rejected
            case 0xa1:
                guard !acknowledged else { throw orderFailure("duplicateAck") }
                guard f.count == 1, p.count >= 11, p[1] == 16 else { throw orderFailure("ackShape") }
                guard word(3) == session else { throw ReverseFileFailure.session }
                guard p[2] == 0, word(7) == 0 else { throw ReverseFileFailure.rejected }
                acknowledged = true
                return
            case 0x37:
                // Never apply peer attributes or resolve a supplied destination.
                guard acknowledged, block == layout.blocks, parts == 0, next == 0, offset == 0 else {
                    throw orderFailure("attributePosition")
                }
                guard !sawAttributes else { throw orderFailure("duplicateAttribute") }
                guard f.count == 1 else { throw orderFailure("attributeFragments") }
                guard serial != UInt32.max, f.serial == serial+1 else { throw orderFailure("attributeSerial") }
                guard message != UInt32.max, f.message == message+1 else { throw orderFailure("attributeMessage") }
                guard p.count == 33 else { throw lengthFailure("attributeBytes",33,p.count) }
                guard p.suffix(4).allSatisfy({ $0 == 0 }) else {
                    report("Reverse file length reason=attributePath completedBlocks=\(block)")
                    throw ReverseFileFailure.length
                }
                sawAttributes = true
                report("Reverse file pathless attribute ignored; awaiting 0xA7")
                return
            case 0xa7:
                guard acknowledged, block == layout.blocks, parts == 0 else { throw ReverseFileFailure.incomplete }
                guard ReverseImageLink.finishRejection(f,session:session,fileID:session+1) == nil else {
                    throw ReverseFileFailure.session
                }
                complete = true
                return
            case 0xa3,0x3a:
                guard acknowledged else { throw orderFailure("missingAck") }
                guard parts == 0 else { throw orderFailure("interleavedBlock") }
                guard block < layout.blocks else { throw orderFailure("extraBlock") }
                let previousOffset = offset
                offset = p[0] == 0x3a ? 16 : 0
                guard p.count >= offset+17 else { throw orderFailure("shortHeader") }
                guard p[offset] == 0xa3 else { throw orderFailure("innerCommand") }
                guard offset == 0 || (word(1) == 1 || word(1) == 2) else { throw orderFailure("wrapperCount") }
                guard word(offset+1) == session+1 else { throw ReverseFileFailure.session }
                if block > 0 {
                    verifiedNextHeader = true
                    guard serial != UInt32.max, f.serial == serial+1 else { throw orderFailure("blockSerial") }
                    // Only the observed unwrapped Windows data stream may use stride two.
                    // Signed differences reject both rollover and repeated message numbers.
                    let step = Int64(f.message) - Int64(message)
                    let directLarge = layout.capacity == WindowsReceiveLayout.large && previousOffset == 0 && offset == 0
                    guard step == 1 || (directLarge && step == 2),
                          messageStep == nil || messageStep == step else { throw orderFailure("blockMessage") }
                }
                let total = Int(word(offset+5)), number = Int(word(offset+9)), bytes = Int(word(offset+13))
                if block == 0 && total != layout.blocks {
                    let large = WindowsReceiveLayout(size:layout.size,windowsLarge:true)
                    if total == large.blocks { layout = large }
                }
                let expected = layout.length(block)
                let maxParts = (expected+offset+17+33+Fragment.capacity-1)/Fragment.capacity
                let header = "Reverse file block expectedTotal=\(layout.blocks) actualTotal=\(total)" +
                    " expectedNumber=\(block+1) actualNumber=\(number) expectedBytes=\(expected) actualBytes=\(bytes)" +
                    " maxParts=\(maxParts) actualParts=\(f.count) wrapped=\(offset != 0)"
                if block == 0 || total != layout.blocks || number != block+1 || bytes != expected || f.count > maxParts {
                    report(header)
                }
                guard total == layout.blocks else { throw lengthFailure("totalBlocks",layout.blocks,total) }
                guard number == block+1 else { throw lengthFailure("blockNumber",block+1,number) }
                guard bytes == expected else { throw lengthFailure("blockBytes",expected,bytes) }
                guard f.count <= maxParts else { throw lengthFailure("maxParts",maxParts,Int(f.count)) }
                if layout.capacity == WindowsReceiveLayout.large {
                    let minParts = (expected+offset+17+Fragment.capacity-1)/Fragment.capacity
                    guard f.count >= minParts else { throw lengthFailure("minParts",minParts,Int(f.count)) }
                }
                if block == 0 {
                    self.layout = layout
                    report("Reverse file layout blockCapacity=\(layout.capacity) blocks=\(layout.blocks)")
                }
                if block == 1 {
                    let step = Int64(f.message) - Int64(message)
                    messageStep = step
                    report("Reverse file sequence serialStep=1 messageStep=\(step)")
                }
                message = f.message
                parts = Int(f.count)
            default: throw orderFailure("unexpectedCommand")
            }
        }
        guard f.message == message else { throw orderFailure("fragmentMessage") }
        guard f.index == next else { throw orderFailure("fragmentIndex") }
        guard f.count == parts else { throw orderFailure("fragmentCount") }
        guard next < parts else { throw orderFailure("fragmentOverflow") }
        guard next == 0 || (serial != UInt32.max && f.serial == serial+1) else {
            throw orderFailure("fragmentSerial")
        }
        guard next+1 == parts || p.count == Fragment.capacity else {
            throw lengthFailure("nonFinalFrameBytes",Fragment.capacity,p.count)
        }
        let maxBytes = layout.length(block)+offset+17+33
        guard payload.count+p.count <= maxBytes else {
            throw lengthFailure("maxEnvelopeBytes",maxBytes,payload.count+p.count)
        }
        payload += p
        serial = f.serial
        next += 1
        guard next == parts else { return }
        let end = offset+17+layout.length(block)
        guard payload.count >= end else { throw lengthFailure("minEnvelopeBytes",end,payload.count) }
        let tail = payload.dropFirst(end)
        if offset == 16 && WindowsFileNotice.little(payload,1) == 2 {
            if tail.count == 5 && tail.first == 0xa7 {
                guard block+1 == layout.blocks else { throw ReverseFileFailure.incomplete }
                guard WindowsFileNotice.little(payload,end+1) == session else { throw ReverseFileFailure.session }
                complete = true
            } else {
                guard tail.count == 33 else { throw lengthFailure("metadataBytes",33,tail.count) }
                guard tail.first == 0x37, tail.suffix(4).allSatisfy({$0 == 0}) else {
                    report("Reverse file length reason=metadataFormat block=\(block+1) total=\(layout.blocks)")
                    throw ReverseFileFailure.length
                }
            }
        } else if !tail.isEmpty { throw lengthFailure("unexpectedTail",0,tail.count) }
        guard let staging else { throw ReverseFileFailure.incomplete }
        do { try staging.append(Data(payload[(offset+17)..<end])) }
        catch ReverseFileFailure.length {
            report("Reverse file length reason=stagingBounds block=\(block+1) total=\(layout.blocks)")
            throw ReverseFileFailure.length
        }
        block += 1
        parts = 0
        next = 0
        payload = []
    }

    // A failed cancellation must never replace the first transfer error. This is
    // an opt-in experiment; the existing live receiver leaves it disabled.
    private func abortGroup(_ link: Transport, ready: Bool, report: (String)->Void) {
        guard allowGroupAbort, !abortAttempted, verifiedNextHeader, ready, acknowledged,
              requested != nil, pending == nil, !complete, staging != nil, revision() == baseline else { return }
        abortAttempted = true
        let started = link.now
        do {
            try link.ensureVendorStopped()
            guard status() == 0 else { report("Reverse file abort=pipeUnavailable"); return }
            let op = OperationSlot(reverseFile:try Request(cancelGroup:session))
            guard revision() == baseline, link.now >= started, link.now-started < 0.25 else {
                report("Reverse file abort=stale")
                return
            }
            try link.submit(op)
            for _ in 0..<32 {
                if op.result != nil { break }
                guard link.now >= started, link.now-started < 0.25 else { break }
                link.poll()
            }
            guard op.result != nil else {
                link.cancel(1)
                report("Reverse file abort=timeout")
                return
            }
            try op.check()
            report("Reverse file abort=writeCompleted")
        } catch { report("Reverse file abort=failed") }
    }

    func step(_ link: Transport,incoming: OperationSlot?,ready: Bool,report: (String)->Void) throws -> Bool {
        defer { if incoming?.result != nil { incoming?.discardFrame() } }
        let now = link.now
        guard let armed else {
            if ready {
                baseline = revision()
                self.armed = now
                report(Self.ready)
                fflush(stdout)
            }
            return false
        }
        guard revision() == baseline else { throw ReverseFileFailure.changed }
        if let requested {
            guard now-(progress ?? requested) < 30 else { throw ReverseFileFailure.expired }
            if let pending {
                guard (pending.callbackTime ?? now)-requested < 10 else { throw TrialError.timeout }
                if pending.result != nil { try pending.check(); self.pending = nil }
            }
        } else if let offeredAt {
            guard now-offeredAt < 60 else { throw ReverseFileFailure.approvalTimeout }
        } else if now-armed >= 120 { throw ReverseFileFailure.expired }
        if let slot = incoming, let (_,length) = slot.result, (slot.callbackTime ?? now) >= armed {
            guard slot.reverseImageRead, length == Fragment.frameSize else { throw TrialError.shortTransfer }
            let f = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:length)))
            if candidate != nil {
                // Never transfer an older selection after another frame arrives during approval.
                throw ReverseFileFailure.changed
            } else if requested == nil {
                guard let notice = try FileNoticeDiagnostics.inspect(f,elapsed:(slot.callbackTime ?? now)-armed,
                                                                     to:report) else { return false }
                guard revision() == baseline else { throw ReverseFileFailure.changed }
                candidate = notice
                offeredAt = now
                report("WINDOWS_FILE_CONFIRM seconds=60")
                fflush(stdout)
            } else {
                do { try accept(f,report:report) }
                catch let failure as ReverseFileFailure {
                    if failure == .order || failure == .length {
                        abortGroup(link,ready:ready,report:report)
                    }
                    throw failure
                }
                progress = now
            }
        }
        if let notice = candidate, let offeredAt {
            switch approval(notice) {
            case .waiting: return false
            case .decline: throw ReverseFileFailure.declined
            case .accept: break
            }
            try link.ensureVendorStopped()
            let rc = status()
            guard rc == 0 else { throw TrialError.usb("pipe 1 reverse file",rc) }
            let op = OperationSlot(reverseFile:try Request(notice,session:session))
            guard link.now-offeredAt < 60 else { throw ReverseFileFailure.approvalTimeout }
            guard revision() == baseline else { throw ReverseFileFailure.changed }
            candidate = nil
            self.offeredAt = nil
            staging = try ReceivedFile(name:notice.name,size:notice.size)
            layout = WindowsReceiveLayout(size:notice.size)
            try syncSequence?.requireRoom(for:1)
            syncSequence?.stamp(op)
            requested = link.now
            try link.submit(op)
            pending = op
            report("Reverse file request sent once")
        }
        guard complete, pending == nil else { return false }
        guard let staging else { throw ReverseFileFailure.incomplete }
        try staging.seal()
        received = staging
        self.staging = nil
        return true
    }

    func finish(_ link: Transport) {
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        candidate = nil
        staging = nil
        payload = []
    }

    func publish(_ write: (URL,Int) throws -> Void) throws {
        guard let file = received else { throw ReverseFileFailure.incomplete }
        received = nil
        guard revision() == baseline else { throw ReverseFileFailure.changed }
        try file.publish { try write($0,baseline) }
    }
}

// No allocation based on a peer-supplied file size. Delete the partial file on every failed exit.
final class ReceivedFile {
    private let file: URL
    private var fd: Int32
    private var remaining: Int
    private var keep = false
    private var sealed = false

    init(name: String,size: Int) throws {
        guard SelectedFile.validName(name), FileLayout.valid(size) else { throw ReverseFileFailure.source }
        var pattern = Array("/private/tmp/NativeKM-XXXXXXXX".utf8CString)
        guard mkdtemp(&pattern) != nil else { throw ReverseFileFailure.staging }
        let directory = URL(fileURLWithPath:String(cString:pattern),isDirectory:true)
        file = directory.appendingPathComponent(name,isDirectory:false)
        fd = Darwin.open(file.path,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY,0o600)
        guard fd >= 0 else { _ = rmdir(directory.path); throw ReverseFileFailure.staging }
        remaining = size
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
        if !keep {
            _ = unlink(file.path)
            _ = rmdir(file.deletingLastPathComponent().path)
        }
    }

    func append(_ bytes: Data) throws {
        guard fd >= 0, !bytes.isEmpty, bytes.count <= remaining else { throw ReverseFileFailure.length }
        // Treat every file as opaque bytes, including text with NUL or non-UTF-8 encodings.
        try bytes.withUnsafeBytes { raw in
            var pos = 0
            while pos < raw.count {
                let n = Darwin.write(fd,raw.baseAddress!.advanced(by:pos),raw.count-pos)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ReverseFileFailure.staging }
                pos += n
            }
        }
        remaining -= bytes.count
    }

    func seal() throws {
        guard fd >= 0, remaining == 0 else { throw ReverseFileFailure.incomplete }
        let rc = Darwin.close(fd)
        fd = -1
        guard rc == 0 else { throw ReverseFileFailure.staging }
        sealed = true
    }

    func publish(_ write: (URL) throws -> Void) throws {
        guard sealed, !keep else { throw ReverseFileFailure.incomplete }
        try write(file)
        keep = true
    }

    static func item(_ file: URL) throws -> NSPasteboardItem {
        let entry = NSPasteboardItem()
        guard let marker = UTType(tag:"NSPboardTypeSKM",tagClass:.init(rawValue:"com.apple.nspboard-type"),
                                  conformingTo:.data),
              entry.setString(file.absoluteString,forType:.fileURL),
              entry.setData(Data(),forType:.init(marker.identifier)) else { throw ReverseFileFailure.publish }
        return entry
    }

    static func writeLocal(_ file: URL, revision: Int) throws {
        let entry = try item(file)
        let board = NSPasteboard.general
        guard board.changeCount == revision else { throw ReverseFileFailure.changed }
        let own = board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount == own, board.writeObjects([entry]) else { throw ReverseFileFailure.publish }
    }
}
