import AppKit
import UniformTypeIdentifiers

enum ReceiveImageError: Error, Equatable {
    case timeout, writeTimeout, malformedNotice, blockedReference, duplicate, rejected
    case badSession, badChunk, badOrder, incomplete, unsupportedBitmap, clipboardChanged, publishFailed
}

// Compare an unrecognized start with the 17-byte transfer layout. These
// diagnostic matches never supply bytes, lengths or IDs to the receiver.
enum ReverseHeaderProbe {
    static func summary(_ f: Fragment, fileID: UInt32, session: UInt32) -> String {
        let p = f.payload
        let command = String(format:"0x%02X",Int(p[0]))
        let label = "Reverse image ignoredStart command=\(command) frames=\(f.count) bytes=\(p.count)"
        guard p.count >= 17 else { return label + " layout=short" }
        func little(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(p[offset+$1]) << (8*$1) }
        }
        func layout(_ big: Bool) -> String {
            func field(_ offset: Int) -> UInt32 {
                let value = little(offset)
                return big ? value.byteSwapped : value
            }
            let key = field(1)
            let match = key == fileID ? "file" : (key == session ? "session" : "other")
            let single = field(5) == 1 && field(9) == 1
            let length = Int(field(13))
            let fits = (40...Transfer.chunkSize).contains(length) &&
                (length+17+Fragment.capacity-1)/Fragment.capacity == f.count
            return "id:\(match),single:\(single),sizeFits:\(fits)"
        }
        // Check a bounded prefix only. Report the header type and offset, never pixel data.
        var image = "none"
        for offset in 0...min(64,p.count-16) {
            let bmp = p[offset] == 0x42 && p[offset+1] == 0x4d
            let base = offset + (bmp ? 14 : 0)
            guard base+16 <= p.count, [40,108,124].contains(little(base)),
                  p[base+12] == 1, p[base+13] == 0,
                  [24,32].contains(p[base+14]), p[base+15] == 0 else { continue }
            image = (bmp ? "BMP" : "DIB") + "@\(offset)"
            break
        }
        return label + " LE=\(layout(false)) BE=\(layout(true)) image=\(image)"
    }
}

// A single Windows clipboard object, never a general file download.
final class ReverseImageLink {
    struct Request {
        let bytes: [UInt8]
        fileprivate init(_ encoded: [UInt8]) { bytes = encoded }
    }
    private let status: () -> Int32
    private let session = UInt32.random(in:1...0x00fffffe)
    private var fileID: UInt32 { session + 1 }
    private var armed: TimeInterval?
    private var requested: TimeInterval?
    var hasRequested: Bool { requested != nil }
    private var pending: OperationSlot?
    private var accepted = false
    private var ignoredStart: (message: UInt32, count: UInt32, summary: String)?
    private var message: UInt32?
    private var parts = 0, expected = 0, index = 0
    private var pixels = [UInt8]()
    private var hasSecondCommand = false
    private var secondBytes = [UInt8]()
    private var complete = false
    private let currentRevision: () -> Int
    private var revision: Int?
    private(set) var decoded: Raster?
    var syncSequence: ClipboardSequence?

    func armSync(at arrival: TimeInterval, revision: Int, sequence: ClipboardSequence) {
        armed = arrival
        self.revision = revision
        syncSequence = sequence
    }
    static let ready = "REVERSE_IMAGE_READY seconds=120"

    init(status: @escaping () -> Int32, currentRevision: @escaping () -> Int) {
        self.status = status
        self.currentRevision = currentRevision
    }

    enum Refusal: String {
        case missingOriginal, invalidOriginal, length, nonASCII, pairMismatch
        case directory, userLength, userStart, userEnd, userCharacter, prefix
        case bitmapUUID, originalUUID, sameUUID
    }

    // Compare the entire drive, directory and three-letter prefix byte for byte.
    // Neither field is a local file path or a fallback for the other field.
    static func permitted(_ bitmap: String, original: String) -> Bool {
        refusal(bitmap,original:original) == nil
    }

    static func refusal(_ bitmap: String, original: String) -> Refusal? {
        let pattern = #"(?i)\A[A-Z]:\\Users\\[A-Z0-9_-][A-Z0-9_. @~()+'-]{0,62}(?<![. ])\\AppData\\Local\\Temp\\\z"#
        guard bitmap.utf8.count <= 260, original.utf8.count == bitmap.utf8.count else { return .length }
        guard bitmap.utf8.allSatisfy({ $0 < 128 }), original.utf8.allSatisfy({ $0 < 128 }) else { return .nonASCII }
        guard bitmap.utf8.dropLast(36).elementsEqual(original.utf8.dropLast(36)) else { return .pairMismatch }
        let directory = bitmap.dropLast(39)
        guard directory.range(of:pattern,options:.regularExpression) != nil else {
            // Diagnose only after rejection. Never use the substituted path for a request.
            var parts = directory.components(separatedBy:"\\")
            guard parts.count == 7 else { return .directory }
            let user = parts[2]
            parts[2] = "A"
            guard parts.joined(separator:"\\").range(of:pattern,options:.regularExpression) != nil else { return .directory }
            guard (1...63).contains(user.utf8.count) else { return .userLength }
            guard user.range(of:#"\A[A-Za-z0-9_-]"#,options:.regularExpression) != nil else { return .userStart }
            if user.hasSuffix(".") || user.hasSuffix(" ") { return .userEnd }
            return .userCharacter
        }
        guard bitmap.utf8.suffix(39).prefix(3).allSatisfy({ (65...90).contains($0) }) else { return .prefix }
        guard let first = UUID(uuidString:String(bitmap.suffix(36))),
              first.uuidString == bitmap.suffix(36).uppercased() else { return .bitmapUUID }
        guard let second = UUID(uuidString:String(original.suffix(36))),
              second.uuidString == original.suffix(36).uppercased() else { return .originalUUID }
        return first == second ? .sameUUID : nil
    }

    private func request(_ body: [UInt8], report: (String)->Void) throws -> Request? {
        guard body.count <= 8197 else { throw ReceiveImageError.malformedNotice }
        let label = body.withUnsafeBufferPointer(FixedImageXML.summary)
        guard label.hasPrefix("Cmd_Transfer_Clipboard") else {
            report("Reverse image XML label=" + label)
            return nil
        }
        let xml = Data(body.dropFirst(5))
        func has(_ tag: String) -> Bool { xml.range(of:Data(tag.utf8)) != nil }
        report("Reverse image notice bytes=\(xml.count) bitmapField=\(has("<CP_Content_Bitmap_ImageFile>")) imageField=\(has("<CP_Content_ImageFile>"))")
        guard has("<CB_Format_Type>CB_Format_DIB</CB_Format_Type>") else {
            report("Reverse image ignored non-DIB notification")
            return nil
        }
        guard let fields = try? ImageNotice.fields(body,limit:1044) else {
            throw ReceiveImageError.malformedNotice
        }
        guard fields["CB_Format_Type"] == "CB_Format_DIB" else {
            report("Reverse image ignored non-DIB notification")
            return nil
        }
        guard requested == nil else { throw ReceiveImageError.duplicate }
        let reference = fields["CP_Content_Bitmap_ImageFile"] ?? ""
        let terminated = reference.hasSuffix("0000")
        guard !reference.isEmpty,
              let path = try? PlainText.decodeContent(terminated ? reference : reference+"0000") else {
            throw ReceiveImageError.malformedNotice
        }
        let other = fields["CP_Content_ImageFile"]
        let decodedOriginal = other.flatMap { field in
            try? PlainText.decodeContent(field.hasSuffix("0000") ? field : field+"0000")
        }
        let reason: Refusal?
        if let decodedOriginal {
            reason = Self.refusal(path,original:decodedOriginal)
        } else {
            reason = other == nil ? .missingOriginal : .invalidOriginal
        }
        let allowed = reason == nil
        let lower = path.lowercased()
        let temp = lower.contains("\\temp\\")
        let suffix = lower.hasSuffix(".tmp") ? "tmp" : (lower.hasSuffix(".bmp") ? "bmp" : "other")
        report("Reverse image DIB units=\(path.utf16.count) terminated=\(terminated) temp=\(temp) suffix=\(suffix) allowed=\(allowed)")
        if let reason {
            report("Reverse image refused reason=\(reason.rawValue)")
            ImageReferenceShape.reportBlocked(bitmap:path,other:other,report:report)
            throw ReceiveImageError.blockedReference
        }
        func be(_ value: UInt32) -> [UInt8] {
            [24,16,8,0].map { UInt8(truncatingIfNeeded:value >> $0) }
        }
        var source: [UInt8] = path.utf16.flatMap { [UInt8($0 >> 8),UInt8(truncatingIfNeeded:$0)] }
        source += [0,0]
        var command = [UInt8(0x10)] + be(session) + [0,1] + be(fileID)
        command += [UInt8(source.count >> 8),UInt8(truncatingIfNeeded:source.count)]
        command += source + [0,0]
        return Request(try Fragment(serial:3,message:3,index:0,count:1,payload:command).encoded())
    }

    // Describe a rejected standalone 0xA7 without logging any peer-supplied ID.
    // Alternate byte orders and offsets are diagnostic only.
    static func finishRejection(_ f: Fragment, session: UInt32, fileID: UInt32) -> String? {
        let p = f.payload
        let reason: String
        if f.count != 1 {
            reason = "frameCount"
        } else if p.count != 5 && p.count != 7 {
            reason = "length"
        } else if p.count == 7 && (p[5] != 0 || p[6] != 0) {
            reason = "padding"
        } else {
            let id = p[1..<5].reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if id == session { return nil }
            reason = "session"
        }
        var line = "Reverse image finish reason=\(reason) frames=\(f.count) bytes=\(p.count)"
        guard p.count >= 5 else { return line + " id=short" }
        func match(_ id: UInt32) -> String {
            if id == session { return "session" }
            if id == fileID { return "file" }
            return id == 0 ? "zero" : "other"
        }
        func compare(_ bytes: ArraySlice<UInt8>) -> String {
            let value = bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return "LE:\(match(value)),BE:\(match(value.byteSwapped))"
        }
        line += " first=\(compare(p[1..<5]))"
        if p.count > 5 {
            line += " extraZero=\(p.dropFirst(5).allSatisfy { $0 == 0 })"
            if p.count >= 9 { line += " last=\(compare(p.suffix(4)))" }
        }
        return line
    }

    // Numeric fields sent by Windows are little endian. Only one bounded chunk is allowed.
    private func accept(_ f: Fragment, report: (String)->Void) throws {
        let p = f.payload
        func word(_ offset: Int) -> UInt32 {
            p[offset..<(offset+4)].reversed().reduce(0) { ($0 << 8) | UInt32($1) }
        }
        func badOrder(_ reason: StaticString) -> ReceiveImageError {
            let ignored = ignoredStart?.message == f.message && ignoredStart?.count == f.count
            if ignored, let ignoredStart { report(ignoredStart.summary) }
            report("Reverse image badOrder reason=\(reason) ack=\(accepted) received=\(index)/\(parts) incomingIndex=\(f.index) incomingCount=\(f.count) bytes=\(p.count) followsIgnored=\(ignored)")
            return .badOrder
        }
        var header = 0
        if f.index == 0 {
            switch p[0] {
            case 0xa1:
                guard f.count == 1 else { throw badOrder("fragmentedAck") }
                guard p.count >= 11 else { throw badOrder("shortAck") }
                guard p[1] == 0x10 else { throw badOrder("unexpectedAckCommand") }
                guard !accepted else { throw badOrder("duplicateAck") }
                report("Reverse image ACK result=\(p[2]) errorLE=\(word(7))")
                guard word(3) == session else { throw ReceiveImageError.badSession }
                guard p[2] == 0, word(7) == 0 else { throw ReceiveImageError.rejected }
                accepted = true
                return
            case 0xa3, 0x3a:
                guard accepted else { throw badOrder("dataBeforeAck") }
                guard message == nil else { throw badOrder("duplicateStart") }
                // A 16-byte MultipleFilePackage can contain one image and either
                // its completion or pathless metadata. Metadata never completes a transfer.
                let offset = p[0] == 0x3a ? 16 : 0
                header = offset + 17
                guard p.count > header else { throw badOrder("shortStart") }
                if offset != 0 {
                    let commands = word(1)
                    let dataFirst = p[offset] == 0xa3
                    let countLabel = commands == 1 ? "one" : (commands == 2 ? "two" : "other")
                    report("Reverse image package commands=\(countLabel) dataFirst=\(dataFirst) fileMatch=\(word(offset+1) == fileID) single=\(word(offset+5) == 1 && word(offset+9) == 1)")
                    guard (commands == 1 || commands == 2), dataFirst else { throw ReceiveImageError.badChunk }
                    hasSecondCommand = commands == 2
                }
                guard word(offset+1) == fileID else { throw ReceiveImageError.badSession }
                expected = Int(word(offset+13))
                let tailLengths = hasSecondCommand ? [5,33] : [0]
                guard word(offset+5) == 1, word(offset+9) == 1, (40...Transfer.chunkSize).contains(expected),
                      tailLengths.contains(where: {
                          f.count == (header+expected+$0+Fragment.capacity-1)/Fragment.capacity
                      }) else {
                    throw ReceiveImageError.badChunk
                }
                message = f.message
                parts = Int(f.count)
            case 0xa7:
                if let rejection = Self.finishRejection(f,session:session,fileID:fileID) {
                    report(rejection)
                    throw ReceiveImageError.badSession
                }
                guard accepted, expected > 0, index == parts, pixels.count == expected else {
                    throw ReceiveImageError.incomplete
                }
                report("Reverse image 0xA7 accepted bytes=\(p.count)")
                complete = true
                return
            case 0x0f,0x11: throw ReceiveImageError.rejected
            default:
                // Only a multi-frame start can be followed by a continuation.
                ignoredStart = f.count > 1
                    ? (f.message,f.count,ReverseHeaderProbe.summary(f,fileID:fileID,session:session))
                    : nil
                return
            }
        }
        guard let message else { throw badOrder("missingStart") }
        guard message == f.message else { throw badOrder("messageMismatch") }
        guard index < parts else { throw badOrder("extraPart") }
        guard index == f.index else { throw badOrder("indexMismatch") }
        guard parts == f.count else { throw badOrder("countMismatch") }
        let bytes = p.dropFirst(header)
        let remaining = expected - pixels.count
        let extra = bytes.dropFirst(remaining)
        let attribute = hasSecondCommand && (secondBytes.first ?? extra.first) == 0x37
        let tailLength = hasSecondCommand ? (attribute ? 33 : 5) : 0
        let total = remaining + tailLength - secondBytes.count
        let space = Fragment.capacity - header
        let last = index+1 == parts
        let required = min(total,space)
        // Diagnose only at the declared boundary. Never search pixels for an opcode.
        func reportTail(_ reason: StaticString) {
            let image = pixels.prefix(6) + bytes.prefix(min(6,remaining))
            let bmp = image.count >= 6 && image.starts(with:[0x42,0x4d]) &&
                image.dropFirst(2).prefix(4).reversed().reduce(0) { ($0 << 8) | Int($1) } == expected
            let length = secondBytes.count + extra.count
            var line = "Reverse image tail reason=\(reason) part=\(index+1)/\(parts) required=\(required) actual=\(bytes.count) imageRemaining=\(remaining) tailBytes=\(length) bmpSizeMatch=\(bmp)"
            if hasSecondCommand && bmp && length > 0 {
                let prefix = secondBytes.prefix(5) + extra.prefix(max(0,5-secondBytes.count))
                let opcode = String(format:"0x%02X",Int(prefix[0]))
                line += " command=\(opcode)"
                if !attribute && prefix.count == 5 {
                    let id = prefix.dropFirst().reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    line += " sessionMatch=\(id == session) fileMatch=\(id == fileID)"
                }
                if !attribute && length > 5 {
                    line += " paddingOnly=\(extra.dropFirst(5-secondBytes.count).allSatisfy { $0 == 0 })"
                }
            }
            report(line)
        }
        guard bytes.count == required, last == (total <= space) else {
            reportTail("frameLength")
            throw ReceiveImageError.badChunk
        }
        if hasSecondCommand && last {
            let tail = secondBytes + extra
            if attribute {
                // ChangeFileAttribute: skip flags and FILETIMEs. Never use a path.
                guard tail.count == 33, tail[29..<33].allSatisfy({ $0 == 0 }) else {
                    reportTail("attributePath")
                    throw ReceiveImageError.badChunk
                }
                report("Reverse image pathless attribute ignored; awaiting 0xA7")
            } else {
                guard tail.count == 5, tail[0] == 0xa7 else {
                    reportTail("finishCommand")
                    throw ReceiveImageError.badChunk
                }
                let id = tail.dropFirst().reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard id == session else {
                    reportTail("finishSession")
                    throw ReceiveImageError.badSession
                }
                complete = true
            }
            secondBytes.removeAll()
        }
        pixels.append(contentsOf:bytes.prefix(remaining))
        if hasSecondCommand && !last { secondBytes.append(contentsOf:extra) }
        index += 1
        report("Reverse image part=\(index)/\(parts) received=\(pixels.count)")
    }

    func step(_ link: Transport, incoming: OperationSlot?, ready: Bool, report: (String)->Void) throws -> Bool {
        defer { if incoming?.result != nil { incoming?.discardFrame() } }
        let now = link.now
        guard let armed else {
            if ready {
                revision = currentRevision()
                self.armed = now
                report(Self.ready)
                fflush(stdout)
            }
            return false
        }
        if let requested {
            if let op = pending {
                guard (op.callbackTime ?? now) - requested < 10 else { throw ReceiveImageError.writeTimeout }
                if op.result != nil { try op.check(); pending = nil }
            }
            guard now-requested < 30 else { throw ReceiveImageError.timeout }
        } else if now-armed >= 120 { throw ReceiveImageError.timeout }
        if let slot = incoming, let (_,length) = slot.result, (slot.callbackTime ?? now) >= armed {
            guard slot.reverseImageRead, length == Fragment.frameSize else { throw TrialError.shortTransfer }
            let f = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:length)))
            if f.index == 0 && f.payload[0] == 0x39 {
                guard f.count == 1 else { throw ReceiveImageError.malformedNotice }
                if let packet = try request(f.payload,report:report) {
                    guard currentRevision() == revision else { throw ReceiveImageError.clipboardChanged }
                    try link.ensureVendorStopped()
                    let rc = status()
                    guard rc == 0 else { throw TrialError.usb("pipe 1 reverse image",rc) }
                    let op = OperationSlot(reverseImageRequest:packet)
                    requested = link.now
                    syncSequence?.stamp(op)
                    try link.submit(op)
                    pending = op
                    report("Reverse image request sent once")
                }
            } else if requested != nil {
                guard !complete else { throw ReceiveImageError.duplicate }
                try accept(f,report:report)
            }
        }
        guard complete, pending == nil else { return false }
        try link.ensureVendorStopped()
        report("Reverse image completed bytes=\(pixels.count) bmpHeader=\(pixels.starts(with:[66,77]))")
        guard let raster = try? Bitmap.decode(pixels,allowWindowsScreenshotTail:true,report:{ report("Reverse image " + $0) }) else { throw ReceiveImageError.unsupportedBitmap }
        decoded = raster
        report("Reverse image decoded \(raster.width)x\(raster.height)")
        return true
    }

    func finish(_ link: Transport) {
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        pixels.removeAll(keepingCapacity:false)
    }

    // One-shot mode publishes after USB release. Mixed mode checks its active control and revision first.
    func publish(_ write: (Data,Int) throws -> Void) throws {
        guard let raster = decoded, let revision else { throw ReceiveImageError.incomplete }
        decoded = nil
        let tiff = Data(try raster.encoded(as:"public.tiff"))
        guard currentRevision() == revision else { throw ReceiveImageError.clipboardChanged }
        try write(tiff,revision)
    }

    static func writeLocal(_ tiff: Data, revision: Int) throws {
        _ = try writeImage(tiff,revision:revision,to:.general)
    }

    @discardableResult static func writeImage(_ tiff: Data, revision: Int, to board: NSPasteboard) throws -> Int {
        // NSPasteboardItem requires a UTI. AppKit maps the legacy marker through public.data.
        let item = NSPasteboardItem()
        guard let marker = UTType(tag:"NSPboardTypeSKM",tagClass:.init(rawValue:"com.apple.nspboard-type"),
                                  conformingTo:.data),
              item.setData(tiff,forType:.tiff),
              item.setData(Data(),forType:.init(marker.identifier)) else {
            throw ReceiveImageError.publishFailed
        }
        guard board.changeCount == revision else { throw ReceiveImageError.clipboardChanged }
        let own = board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount == own, board.writeObjects([item]) else { throw ReceiveImageError.publishFailed }
        return board.changeCount
    }
}
