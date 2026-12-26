import AppKit

private enum WindowsFileCase: CaseIterable {
    case windowsAttributes, attributeSerial, attributeMessage, attributeFragments, duplicateAttribute
    case attributeShort, attributeExtra, attributePath, attributeNoEnd, attributeWrongEnd, attributeAfterWrapped
    case abortOff, abortTimeout, abortShort, abortRejected, abortPipe, abortWrongID, nextMetadata, nextAck
    case windowsStepTwo, windowsStepChange, windowsRepeatedMessage, windowsWrap, classicStepTwo
    case windowsSix, windowsSingle, windowsExact, windowsMixed, windowsShort, windowsExcess
    case windowsBadSerial, windowsBadMessage, windowsBadNumber, windowsBadLength, windowsBadFinish
    case hundredMB, excessParts, shortPart, tooLong, truncated, extraTail, shortMetadata, differentChunk
    case largeBinary, splitText, wrongBlock, earlyFinish, badTotal
    case exe, unknownSuffix, noSuffix
    case pdf, xlsx, pptx, png, zip, binaryLimit, binaryDisguised
    case plain, multi, bundled, metadata, late, noFinish, beforePublish, noCopy, mismatch, traversal, otherName, directory
    case declined, approvalTimeout, changedDuringApproval, superseded, unsafeName, nested
    case oversize, duplicate, badPipe, rejected, session, wrongID, length, missing, repeated
    case cancel, changed, stalled, shortWrite, badFinish, badPad, pathTail, nul, invalidUTF8
    // Independent fixtures for the 16:15 observed first header and inferred continuation.
    var windowsSize: Int? {
        switch self {
        case .windowsSix,.windowsStepTwo,.windowsAttributes: return 167_772_163
        case .windowsStepChange: return 67_094_275
        case .windowsRepeatedMessage,.windowsWrap: return 33_547_139
        case .windowsSingle: return 8_388_609
        case .windowsExact: return 33_547_136
        case .windowsMixed,.windowsShort,.windowsExcess,.windowsBadSerial,.windowsBadMessage,
             .windowsBadNumber,.windowsBadLength,.windowsBadFinish: return 33_547_139
        default: return nil
        }
    }

    var failure: ReverseFileFailure? {
        switch self {
        case .pdf,.xlsx,.pptx,.png,.zip,.binaryLimit,.largeBinary,.splitText: return nil
        case .windowsAttributes: return nil
        case .attributeSerial,.attributeMessage,.attributeFragments,.duplicateAttribute,.attributeAfterWrapped: return .order
        case .attributeShort,.attributeExtra,.attributePath: return .length
        case .attributeNoEnd: return .expired
        case .attributeWrongEnd,.abortWrongID: return .session
        case .abortOff,.abortTimeout,.abortShort,.abortRejected,.abortPipe,.nextMetadata,.nextAck: return .order
        case .hundredMB,.windowsSix,.windowsSingle,.windowsExact: return nil
        case .windowsMixed,.windowsShort,.windowsExcess,.windowsBadNumber,.windowsBadLength: return .length
        case .windowsBadSerial,.windowsBadMessage,.windowsStepChange,.windowsRepeatedMessage,.windowsWrap,.classicStepTwo: return .order
        case .windowsStepTwo: return nil
        case .windowsBadFinish: return .session
        case .excessParts,.shortPart,.tooLong,.truncated,.extraTail,.shortMetadata,.differentChunk: return .length
        case .wrongBlock,.badTotal: return .length
        case .earlyFinish: return .incomplete
        case .binaryDisguised,.exe,.unknownSuffix,.noSuffix,.nul,.invalidUTF8: return nil
        case .plain,.multi,.bundled,.metadata,.late,.otherName,.nested: return nil
        case .declined: return .declined
        case .approvalTimeout: return .approvalTimeout
        case .changedDuringApproval,.superseded: return .changed
        case .mismatch: return .wide
        case .traversal,.unsafeName: return .source
        case .directory: return .attributes
        case .oversize: return .size
        case .duplicate: return .list
        case .badPipe: return .envelope
        case .session,.wrongID,.badFinish,.badPad: return .session
        case .length,.pathTail: return .length
        case .missing: return .incomplete
        case .cancel,.rejected: return .rejected
        case .changed: return .changed
        case .noCopy,.noFinish: return .expired
        case .beforePublish: return .changed
        case .repeated: return .order
        case .stalled,.shortWrite: return nil // transport errors
        }
    }
}

private final class WindowsFilePeer: Transport {
    let base: DuplexMock
    let mode: WindowsFileCase
    let path: String
    let data: [UInt8]
    var now: TimeInterval { base.now }
    var armed: TimeInterval?
    var sent = 0, revision = 1
    var aborts = 0
    private var group = [UInt8]()
    var advertised = false, approved = false
    var pending: OperationSlot?
    var controls = [[UInt8]]()

    init(_ mode: WindowsFileCase) throws {
        self.mode = mode
        base = try DuplexMock(.windows60,realtime:false,peerFirst:true)
        base.beats.horizon = 230000
        if let length = mode.windowsSize {
            path = #"D:\PrivateCanary\Downloads\Multi+Block.zip"#
            var bytes = [UInt8](repeating:0x91,count:length)
            for i in stride(from:0,to:length,by:262104) { bytes[i] = UInt8(truncatingIfNeeded:i/262104) }
            bytes[length-1] = 0
            data = bytes
            return
        }
        switch mode {
        case .exe: path = #"D:\PrivateCanary\Downloads\Test+Sample.exe"#
        case .unknownSuffix: path = #"D:\PrivateCanary\Downloads\Sample.unknown"#
        case .noSuffix: path = #"D:\PrivateCanary\Downloads\SampleNoSuffix"#
        case .pdf: path = #"D:\PrivateCanary\Downloads\Report.PDF"#
        case .xlsx: path = #"D:\PrivateCanary\Downloads\Table.xlsx"#
        case .pptx: path = #"D:\PrivateCanary\Downloads\Slides.pPtX"#
        case .png: path = #"D:\PrivateCanary\Downloads\Picture.png"#
        case .zip: path = #"D:\PrivateCanary\Downloads\Archive.zip"#
        case .hundredMB,.largeBinary,.wrongBlock,.badTotal,.earlyFinish,.differentChunk: path = #"D:\PrivateCanary\Downloads\Large+A++B (1).zip"#
        case .binaryLimit: path = #"D:\PrivateCanary\Downloads\Boundary.bin"#
        case .binaryDisguised: path = #"D:\PrivateCanary\Downloads\Archive.zip.txt"#
        case .traversal: path = #"C:\Users\..\Desktop\Test.txt"#
        case .otherName: path = #"D:\PrivateCanary\Downloads\Example (1).txt"#
        case .nested: path = #"e:\PrivateCanary\folder\sub folder\deeper\Archive\Report-02.TXT"#
        case .unsafeName: path = #"C:\Users\PrivateCanary\Desktop\NUL.txt"#
        case .multi: path = #"C:\Users\PrivateCanary\Downloads\Test.txt"#
        default: path = #"C:\Users\PrivateCanary\Desktop\Test.txt"#
        }
        let line = "PrivateCanary 中文🙂\r\n"
        switch mode {
        // Synthetic transport payloads, not documents. Include every byte value.
        case .pdf,.xlsx,.pptx,.png,.zip,.binaryLimit,.binaryDisguised,.unknownSuffix,.noSuffix:
            let length: Int
            switch mode {
            case .binaryLimit: length = Transfer.chunkSize
            case .zip: length = Fragment.capacity - 16
            case .pptx: length = Fragment.capacity - 17
            case .png: length = Fragment.capacity * 2 + 31
            default: length = 512
            }
            var bytes = [UInt8](repeating:0,count:length)
            for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded:i + i / 256) }
            bytes[length-1] = 0
            data = bytes
        case .classicStepTwo,.abortOff,.abortTimeout,.abortShort,.abortRejected,.abortPipe,.abortWrongID,.nextMetadata,.nextAck,
             .hundredMB,.largeBinary,.exe,.wrongBlock,.earlyFinish,.badTotal,.differentChunk:
            let full = mode == .hundredMB ? 13 : (mode == .largeBinary ? 4 : 1)
            var bytes = [UInt8](repeating:0xff,count:Transfer.chunkSize*full+3)
            for i in 0...full { bytes[Transfer.chunkSize*i] = UInt8(i) }
            bytes[bytes.count-1] = 0
            data = bytes
        case .splitText:
            data = Array(repeating:65,count:Transfer.chunkSize-1) + Array("🙂".utf8)
        case .nul: data = [65,0,66]
        case .invalidUTF8: data = [255]
        case .multi,.repeated,.missing,.shortPart: data = Array(String(repeating:line,count:13000).utf8)
        case .bundled: data = [UInt8](repeating:65,count:Fragment.capacity-34)
        default: data = Array(line.utf8)
        }
    }

    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && pending != nil { pending = nil } else { base.cancel(pipe) }
    }
    func single(_ n: UInt32, _ p: [UInt8]) throws -> [UInt8] {
        try Fragment(serial:n,message:n,index:0,count:1,payload:p).encoded()
    }

    func notice() throws -> [UInt8] {
        let mac = try Fragment.parse(FileNotice.encode(path,size:data.count))
        var xml = String(decoding:mac.payload.dropFirst(5),as:UTF8.self)
        let first = xml.range(of:"<NodeInfo>")!.upperBound
        func change(_ byte: Int) {
            let i = xml.index(first,offsetBy:byte*2)
            xml.replaceSubrange(i...i,with:"F")
        }
        switch mode {
        case .mismatch: change(260)
        case .oversize: change(0x327)
        case .directory: change(0x32c)
        case .badPipe: xml = xml.replacingOccurrences(of:PlainText.pipeName,with:"PrivateCanary")
        case .duplicate: xml = xml.replacingOccurrences(of:"</Line>",with:"</Line><Line></Line>")
        default: break
        }
        let length = be32(UInt32(xml.utf8.count)).reversed()
        return try single(9,[0x39]+length+Array(xml.utf8))
    }

    func submit(_ slot: OperationSlot) throws {
        guard slot.pipe == 1 && base.sent == 2 else { try base.submit(slot); return }
        if sent == 1 {
            precondition(aborts == 0 && pending == nil && approved && group.count == 4)
            let abort = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity)))
            precondition(abort.serial == 4 && abort.message == 4 && abort.index == 0 && abort.count == 1)
            precondition(abort.payload == [0x11] + group + [0,0,0,0])
            aborts += 1
            if mode == .abortRejected { throw TrialError.unexpectedLayout }
            pending = slot
            return
        }
        precondition(armed != nil && advertised && approved && sent == 0)
        sent += 1
        pending = slot
        let frame = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity)))
        let p = frame.payload
        let expected = Array(path.data(using:.utf16BigEndian)!) + [0,0]
        precondition(frame.serial == 3 && frame.message == 3 && frame.count == 1)
        precondition(p[0] == 16 && p[5...6].elementsEqual([0,1]) && p[11] == 0 && p[12] == expected.count)
        precondition(p.dropFirst(13).elementsEqual(expected + [0,0]))
        group = Array(p[1...4])
        let session = Array(group.reversed())
        let file = Array(p[7...10].reversed())
        precondition(file != session && session.contains(where:{$0 != 0}))
        var ack = [UInt8(161),16,0] + session + [UInt8](repeating:0,count:27)
        if mode == .session { ack[3] ^= 1 }
        if mode == .rejected { ack[2] = 1 }
        controls.append(try single(10,ack))
        if mode == .stalled { controls = []; return }
        if mode == .cancel { controls.append(try single(11,[17]+session)); return }
        if mode == .differentChunk {
            // A synthetic peer announces 1 MiB blocks, zero-based index. Do not adapt to it.
            var packet = [UInt8(163)] + file
            packet += be32(9).reversed()
            packet += be32(0).reversed()
            packet += be32(1048576).reversed()
            packet += Array(repeating:0,count:Fragment.capacity-packet.count)
            controls.append(try Fragment(serial:11,message:11,index:0,count:5,payload:packet).encoded())
            return
        }
        if data.count > Transfer.chunkSize {
            var seq: UInt32 = 11
            let capacity = mode.windowsSize == nil ? Transfer.chunkSize : 33_547_136
            let total = (data.count+capacity-1)/capacity
            for block in 0..<total {
                if block == 1 && mode == .earlyFinish { break }
                let chunk = data.dropFirst(block*capacity).prefix(capacity)
                let second = block == 1
                if second && mode == .nextMetadata { controls.append(try single(seq,[0x37])); return }
                if second && mode == .nextAck { controls.append(try single(seq,ack)); return }
                if second && [.windowsBadSerial,.abortOff,.abortTimeout,.abortShort,.abortRejected,.abortPipe,.abortWrongID].contains(mode) {
                    seq += 1
                }
                let message: UInt32
                switch mode {
                case .windowsAttributes,.windowsStepTwo,.classicStepTwo: message = UInt32(11+2*block)
                case .windowsStepChange: message = [11,13,14][block]
                case .windowsRepeatedMessage: message = 11
                case .windowsWrap: message = second ? 1 : UInt32.max
                case .windowsBadMessage: message = second ? 14 : 11
                default: message = UInt32(11+block)
                }
                var packet = [UInt8(163)] + file
                if second && mode == .abortWrongID { packet[1] ^= 1 }
                let mixed = second && mode == .windowsMixed
                let wrong = mode == .wrongBlock || (second && mode == .windowsBadNumber)
                packet += be32(mode == .badTotal ? 3 : (mixed ? 4 : UInt32(total))).reversed()
                packet += be32(wrong ? 1 : UInt32(block+1)).reversed()
                let length = mixed ? 8_388_608 : chunk.count + (second && mode == .windowsBadLength ? 1 : 0)
                packet += be32(UInt32(length)).reversed()
                packet += chunk
                let count = (packet.count+Fragment.capacity-1)/Fragment.capacity
                if mode == .windowsShort || mode == .windowsExcess {
                    let first = Array(packet.prefix(Fragment.capacity))
                    controls.append(try Fragment(serial:seq,message:message,index:0,
                        count:mode == .windowsShort ? 127 : 129,payload:first).encoded())
                    return
                }
                for j in 0..<count {
                    let piece = Array(packet.dropFirst(j*Fragment.capacity).prefix(Fragment.capacity))
                    controls.append(try Fragment(serial:seq,message:message,index:UInt32(j),
                                                 count:UInt32(count),payload:piece).encoded())
                    seq += 1
                }
            }
            if mode == .windowsAttributes {
                // The observed frame after six blocks advances both counters by one.
                let attrs = [UInt8(0x37)] + Array(repeating:0x81,count:28) + [0,0,0,0]
                controls.append(try Fragment(serial:seq,message:22,index:0,count:1,payload:attrs).encoded())
                let end = [UInt8(167)] + session + [0,0]
                controls.append(try Fragment(serial:seq+1,message:23,index:0,count:1,payload:end).encoded())
                return
            }
            var end = [UInt8(167)] + session
            if mode == .windowsBadFinish { end[1] ^= 1 }
            controls.append(try single(seq,end))
            return
        }
        var body = [UInt8(163)] + file + [1,0,0,0,1,0,0,0]
        body += be32(UInt32(data.count)).reversed()
        body += data
        if mode == .wrongID { body[1] ^= 1 }
        if mode == .length { body[13] ^= 1 }
        if [.attributeAfterWrapped,.metadata,.pathTail,.bundled,.shortMetadata].contains(mode) {
            body = [58,2] + Array(repeating:0,count:14) + body
            if mode == .bundled { body += [167] + session }
            else {
                body += [55] + Array(repeating:0,count:32)
                if mode == .pathTail { body[body.count-1] = 1 }
            }
        }
        switch mode {
        case .tooLong: body += Array(repeating:0,count:34)
        case .truncated,.shortMetadata: body.removeLast()
        case .extraTail: body.append(0)
        default: break
        }
        let count = (body.count+Fragment.capacity-1)/Fragment.capacity
        for i in 0..<count {
            if mode == .missing && i == 1 { continue }
            var piece = Array(body.dropFirst(i*Fragment.capacity).prefix(Fragment.capacity))
            if mode == .shortPart && i == 0 { piece.removeLast() }
            let frag = try Fragment(serial:UInt32(11+i),message:11,index:UInt32(i),
                                    count:mode == .excessParts ? UInt32.max : UInt32(count),payload:piece).encoded()
            controls.append(frag)
            if mode == .repeated { controls.append(frag) }
        }
        if mode == .bundled || mode == .noFinish { return }
        switch mode {
        case .attributeSerial,.attributeMessage,.attributeFragments,.duplicateAttribute,.attributeShort,
             .attributeExtra,.attributePath,.attributeNoEnd,.attributeWrongEnd,.attributeAfterWrapped:
            var attrs = [UInt8(0x37)] + Array(repeating:0,count:32)
            if mode == .attributePath { attrs[29] = 1 }
            if mode == .attributeShort { attrs.removeLast() }
            if mode == .attributeExtra { attrs.append(0) }
            let attr = try Fragment(serial:mode == .attributeSerial ? 13 : 12,
                                    message:mode == .attributeMessage ? 13 : 12,index:0,
                                    count:mode == .attributeFragments ? 2 : 1,payload:attrs).encoded()
            controls.append(attr)
            if mode == .duplicateAttribute { controls.append(attr) }
            if mode == .attributeNoEnd { return }
        default: break
        }
        var finish = [UInt8(167)] + session
        if mode != .plain { finish += [0,0] }
        if mode == .badFinish || mode == .attributeWrongEnd { finish[1] ^= 1 }
        if mode == .badPad { finish[6] = 1 }
        controls.append(try single(99,finish))
    }

    func poll() {
        base.poll()
        if let slot = pending, mode != .stalled {
            if aborts != 0 && mode == .abortTimeout { return }
            slot.callbackTime = now
            slot.result = (0,mode == .shortWrite || (aborts != 0 && mode == .abortShort) ? 8 : slot.capacity)
            pending = nil
        }
        guard let read = base.read, read.reverseImageRead, let armed else { return }
        if !advertised {
            guard mode != .noCopy, now-armed >= (mode == .late ? 119 : 0.3) else { return }
            advertised = true
            controls.append(try! notice())
            if mode == .superseded { controls.append(try! notice()) }
        }
        guard !controls.isEmpty else { return }
        if mode == .changed && sent > 0 { revision += 1 }
        controls.removeFirst().withUnsafeBufferPointer { read.buffer.update(from:$0.baseAddress!,count:$0.count) }
        read.callbackTime = now
        read.result = (0,read.capacity)
        base.read = nil
    }
}

private func stageFixture(_ data: Data, name: String, publish: (URL) throws -> Void) throws {
    let file = try ReceivedFile(name:name,size:data.count)
    try file.append(data)
    try file.seal()
    try file.publish(publish)
}

func reverseFileTests() throws {
    // Check the two independent LE words without creating a multi-GiB fixture.
    for size in [Int(UInt32.max),Int(UInt32.max)+1,Int(UInt32.max)+124] {
        let wire = try FileNotice.encode(#"D:\Downloads\Boundary.zip"#,size:size)
        let notice = try WindowsFileNotice.parse(Fragment.parse(wire))
        precondition(notice.size == size)
    }
    print("PASS reverse file size fields across 4 GiB")
    try sourceReasonTests()
    try fileNoticeTests()
    for mode in WindowsFileCase.allCases {
        let peer = try WindowsFilePeer(mode)
        var shown: TimeInterval?
        let rx = ReverseFileLink(status:{ mode == .abortPipe && peer.sent == 1 ? -1 : 0 },
                                 revision:{peer.revision},allowGroupAbort:mode != .abortOff,approval:{ notice in
            precondition(peer.sent == 0 && notice.path == peer.path && notice.size == peer.data.count)
            if shown == nil { shown = peer.now }
            switch mode {
            case .declined: return .decline
            case .approvalTimeout,.superseded: return .waiting
            case .changedDuringApproval: peer.revision += 1
            case .late where peer.now-shown! < 59: return .waiting
            default: break
            }
            peer.approved = true
            return .accept
        })
        var log = [String]()
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,reverseTransfer:rx,report:{ line in
                if line == ReverseFileLink.ready { precondition(peer.armed == nil); peer.armed = peer.now }
                log.append(line)
            })
            precondition([WindowsFileCase.windowsAttributes,.windowsStepTwo,.windowsSix,.windowsSingle,.windowsExact,.hundredMB,.exe,.unknownSuffix,.noSuffix,.nul,.invalidUTF8,.binaryDisguised,
                          .largeBinary,.splitText,.pdf,.xlsx,.pptx,.png,.zip,.binaryLimit,.plain,.multi,.bundled,.metadata,.late,.beforePublish,.otherName,.nested].contains(mode))
            if mode == .beforePublish { peer.revision += 1 }
            try rx.publish { file,baseline in
                let name = file.lastPathComponent
                let attrs = try FileManager.default.attributesOfItem(atPath:file.path)
                precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
                let data = try Data(contentsOf:file)
                precondition(name == peer.path.components(separatedBy:"\\").last!)
                precondition(mode != .beforePublish && data == Data(peer.data) && baseline == 1)
                defer { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
                let item = try ReceivedFile.item(file)
                precondition(item.string(forType:.fileURL) == file.absoluteString)
                do {
                    _ = try FinderCopy.extract([item],types:item.types,filenames:{nil})
                    fatalError("remote file echoed")
                } catch FinderFailure.blocked {}
                if [.largeBinary,.pdf,.xlsx,.pptx,.png,.zip,.binaryLimit,.binaryDisguised,
                    .exe,.unknownSuffix,.noSuffix,.nul,.invalidUTF8].contains(mode) {
                    // Simulate an explicit new Finder copy, never reuse the remote marker.
                    let local = NSPasteboardItem()
                    precondition(local.setString(file.absoluteString,forType:.fileURL))
                    var confirms = 0
                    let snapshot = try SelectedFile.copied(baseline:0,revision:{1},inFinder:{true},load:{
                        try FinderCopy.extract([local],types:local.types,filenames:{nil})
                    },confirm:{ url,count in
                        precondition(url.path == file.path && count == peer.data.count)
                        confirms += 1
                    })
                    precondition(confirms == 1 && snapshot.name == name && (try? snapshot.read(0..<snapshot.size)) == peer.data)
                    try runSelectedPeer(snapshot)
                }
            }
        } catch let error as ReverseFileFailure {
            precondition(error == mode.failure,"\(mode) \(error)")
        } catch TrialError.timeout { precondition(mode == .stalled) }
          catch TrialError.shortTransfer { precondition(mode == .shortWrite) }
        if mode == .traversal || mode == .unsafeName {
            let reason = mode == .traversal ? "traversal" : "leaf"
            precondition(log.contains { $0.hasSuffix("validation=source reason=" + reason) })
        }
        let orders = log.filter { $0.hasPrefix("Reverse file order ") }
        let reason: String?
        switch mode {
        case .windowsBadSerial,.abortOff,.abortTimeout,.abortShort,.abortRejected,.abortPipe: reason = "blockSerial"
        case .windowsBadMessage,.windowsStepChange,.windowsRepeatedMessage,.windowsWrap,.classicStepTwo: reason = "blockMessage"
        case .nextMetadata,.attributeAfterWrapped: reason = "attributePosition"
        case .attributeSerial: reason = "attributeSerial"
        case .attributeMessage: reason = "attributeMessage"
        case .attributeFragments: reason = "attributeFragments"
        case .duplicateAttribute: reason = "duplicateAttribute"
        case .nextAck: reason = "duplicateAck"
        case .repeated: reason = "interleavedBlock"
        default: reason = nil
        }
        if let reason {
            precondition(orders.count == 1 && orders[0].hasPrefix("Reverse file order reason=\(reason) "))
            if mode == .windowsBadSerial { precondition(orders[0].hasSuffix("serialDelta=2 messageDelta=1")) }
            if mode == .windowsBadMessage { precondition(orders[0].hasSuffix("serialDelta=1 messageDelta=3")) }
            if mode == .classicStepTwo { precondition(orders[0].hasSuffix("serialDelta=1 messageDelta=2")) }
            if mode == .windowsStepChange { precondition(orders[0].contains("block=3 ")) }
        } else { precondition(orders.isEmpty) }
        let abortReports = log.filter { $0.hasPrefix("Reverse file abort=") }
        let expectedAbort: String?
        switch mode {
        case .windowsStepChange,.windowsRepeatedMessage,.windowsWrap,.classicStepTwo,
             .windowsBadSerial,.windowsBadMessage,.windowsMixed,.windowsBadNumber,.windowsBadLength,.wrongBlock:
            expectedAbort = "writeCompleted"
        case .abortTimeout: expectedAbort = "timeout"
        case .abortShort,.abortRejected: expectedAbort = "failed"
        case .abortPipe: expectedAbort = "pipeUnavailable"
        default: expectedAbort = nil
        }
        precondition(peer.aborts == ((expectedAbort == nil || mode == .abortPipe) ? 0 : 1),"abort count \(mode)")
        precondition(abortReports == (expectedAbort.map { ["Reverse file abort="+$0] } ?? []),"abort report \(mode)")
        if let first = abortReports.first {
            let index = log.firstIndex(of:first)!
            precondition(log[..<index].contains { $0.hasPrefix("Reverse file order ") || $0.hasPrefix("Reverse file length ") })
        }
        let failures = log.filter { $0.hasPrefix("Reverse file length ") }
        let headers = log.filter { $0.hasPrefix("Reverse file block ") }
        let expectedReason: String?
        switch mode {
        case .badTotal,.differentChunk,.windowsMixed: expectedReason = "totalBlocks"
        case .wrongBlock,.windowsBadNumber: expectedReason = "blockNumber"
        case .length,.windowsBadLength: expectedReason = "blockBytes"
        case .windowsShort: expectedReason = "minParts"
        case .excessParts,.windowsExcess: expectedReason = "maxParts"
        case .shortPart: expectedReason = "nonFinalFrameBytes"
        case .tooLong: expectedReason = "maxEnvelopeBytes"
        case .truncated: expectedReason = "minEnvelopeBytes"
        case .extraTail: expectedReason = "unexpectedTail"
        case .shortMetadata: expectedReason = "metadataBytes"
        case .attributeShort,.attributeExtra: expectedReason = "attributeBytes"
        case .attributePath: expectedReason = "attributePath"
        case .pathTail: expectedReason = "metadataFormat"
        default: expectedReason = nil
        }
        if let expectedReason {
            precondition(failures.count == 1 && failures[0].hasPrefix("Reverse file length reason=\(expectedReason) "))
        } else { precondition(failures.isEmpty) }
        let acceptedAttribute = [WindowsFileCase.windowsAttributes,.duplicateAttribute,.attributeNoEnd,.attributeWrongEnd].contains(mode)
        precondition(log.filter { $0 == "Reverse file pathless attribute ignored; awaiting 0xA7" }.count == (acceptedAttribute ? 1 : 0))
        let layouts = log.filter { $0.hasPrefix("Reverse file layout ") }
        if mode.windowsSize != nil {
            if mode == .windowsShort || mode == .windowsExcess { precondition(layouts.isEmpty) }
            else { precondition(layouts.count == 1 && layouts[0].contains("blockCapacity=33547136 ")) }
        }
        switch mode {
        case .windowsSix,.windowsStepTwo,.windowsAttributes:
            let sequence = log.filter { $0.hasPrefix("Reverse file sequence ") }
            precondition(sequence == ["Reverse file sequence serialStep=1 messageStep=" + (mode == .windowsSix ? "1" : "2")])
            precondition(headers == ["Reverse file block expectedTotal=6 actualTotal=6 expectedNumber=1 actualNumber=1 expectedBytes=33547136 actualBytes=33547136 maxParts=128 actualParts=128 wrapped=false"])
            precondition(layouts == ["Reverse file layout blockCapacity=33547136 blocks=6"])
            print("PASS reverse file observed header, six blocks, exact bytes",peer.data.count)
        case .windowsMixed: precondition(failures[0].contains("expected=2 actual=4 block=2"))
        case .differentChunk:
            precondition(headers == ["Reverse file block expectedTotal=2 actualTotal=9 expectedNumber=1 actualNumber=0 expectedBytes=8388608 actualBytes=1048576 maxParts=33 actualParts=5 wrapped=false"])
            precondition(failures[0].contains("expected=2 actual=9 block=1"))
        case .wrongBlock:
            precondition(headers.count == 2 && failures[0].contains("expected=2 actual=1 block=2"))
        case .hundredMB:
            precondition(layouts == ["Reverse file layout blockCapacity=8388608 blocks=14"])
            precondition(headers.count == 1 && headers[0].contains("expectedTotal=14 actualTotal=14"))
            print("PASS reverse file received bytes",peer.data.count,"blocks",14)
        case .wrongID,.session,.declined,.mismatch,.traversal: precondition(headers.isEmpty)
        default: break
        }
        let invalid = [WindowsFileCase.noCopy,.mismatch,.traversal,.unsafeName,.directory,.oversize,.duplicate,.badPipe]
        let refused = invalid + [.declined,.approvalTimeout,.changedDuringApproval,.superseded]
        precondition((shown == nil) == invalid.contains(mode))
        precondition(log.filter { $0 == "WINDOWS_FILE_CONFIRM seconds=60" }.count == (shown == nil ? 0 : 1))
        if mode == .late { precondition(peer.now-shown! >= 59) }
        precondition(peer.sent == (refused.contains(mode) ? 0 : 1))
        precondition(peer.pending == nil && peer.base.cleaned)
        do {
            try rx.publish { _,_ in fatalError("partial or duplicate publication") }
            fatalError("unexpected publication")
        } catch ReverseFileFailure.incomplete {}
        let leaf = peer.path.components(separatedBy:"\\").last!
        for value in [leaf,"PrivateCanary","Test.txt","Example (1).txt","Report-02.TXT","NodeInfo","C:\\","frame IN"] {
            precondition(!log.joined().contains(value))
        }
        if mode == .largeBinary { print("PASS reverse file round trip bytes",peer.data.count) }
        print("PASS reverse file",mode)
    }
    var staged: URL?
    let original = Data([65])
    try stageFixture(original,name:"Test.txt") { staged = $0 }
    guard let first = staged else { fatalError("no staging file") }
    defer { try? FileManager.default.removeItem(at:first.deletingLastPathComponent()) }
    var failed: URL?
    do {
        try stageFixture(Data([66]),name:"Test.txt") { file in
            failed = file
            precondition(file != first && file.lastPathComponent == first.lastPathComponent)
            throw ReverseFileFailure.publish
        }
        fatalError("expected failure")
    } catch ReverseFileFailure.publish {}
    let saved = try Data(contentsOf:first)
    let attributes = try FileManager.default.attributesOfItem(atPath:first.path)
    precondition(saved == original && (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    precondition(!FileManager.default.fileExists(atPath:failed!.deletingLastPathComponent().path))
    print("PASS reverse file private staging, no overwrite, failed publication cleanup")
    print("Offline reverse file:",WindowsFileCase.allCases.count,"passed. No USB or system pasteboard.")
}

private func fileNoticeTests() throws {
    let peer = try WindowsFilePeer(.plain)
    let good = try Fragment.parse(peer.notice())
    let xml = String(decoding:good.payload.dropFirst(5),as:UTF8.self)
    let canary = "PrivateCanary"
    func frame(_ p: [UInt8], index: UInt32 = 0, count: UInt32 = 1) -> Fragment {
        Fragment(serial:8,message:8,index:index,count:count,payload:p)
    }
    func xmlFrame(_ text: String, _ encoding: String.Encoding = .utf8, little: Bool = true) -> Fragment {
        let data = Array(text.data(using:encoding)!)
        let size = be32(UInt32(data.count))
        return frame([57]+(little ? Array(size.reversed()) : size)+data)
    }
    func check(_ f: Fragment, _ expected: [String]) {
        let line = FileNoticeDiagnostics.summary(f)
        for marker in expected { precondition(line.contains(marker),marker) }
        for forbidden in [canary,"Test.txt","C:\\",peer.path,"NodeInfo","<",">","50726976617465",
                          "PrivateCommand","PrivateFormat","PrivateField","errorCode="] {
            precondition(!line.contains(forbidden))
        }
    }
    let fileLabels = ["opcode=0x39","command=Cmd_Transfer_Clipboard","format=CB_Format_File",
                      "inline=true","rows=one","node=hex824PairLE"]
    check(good,fileLabels+["encoding=asciiCompatible","lengthOrder=LE"])
    let le = xmlFrame("\u{feff}"+xml+"\0",.utf16LittleEndian)
    let be = xmlFrame(xml,.utf16BigEndian,little:false)
    check(le,fileLabels+["encoding=utf16le","bom=true nul=true"])
    check(be,fileLabels+["encoding=utf16be","lengthOrder=BE"])
    precondition((try? WindowsFileNotice.parse(le)) == nil && (try? WindowsFileNotice.parse(be)) == nil)
    let indirect = "<OTIMSG><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd><Param_Clipboard_Info_FileName>PrivateCanary中文</Param_Clipboard_Info_FileName></OTIMSG>"
    check(xmlFrame(indirect),["encoding=utf8","indirect=true","inline=false"])
    let other = "<OTIMSG><NP_Cmd>PrivateCommand</NP_Cmd><CB_Format_Type>PrivateFormat</CB_Format_Type><PrivateField>PrivateCanary</PrivateField></OTIMSG>"
    check(xmlFrame(other),["command=other","format=other"])
    check(xmlFrame("<OTIMSG><NP_Cmd>Cmd_Late_Send_Drop_Data</NP_Cmd><ErrorCode>123456</ErrorCode></OTIMSG>"),["command=Cmd_Late_Send_Drop_Data"])
    check(xmlFrame("<OTIMSG><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd><NP_Cmd>PrivateCommand</NP_Cmd></OTIMSG>"),["command=multiple"])
    check(xmlFrame("<!DOCTYPE PrivateCanary><OTIMSG/>"),["xml=blocked"])
    check(xmlFrame("<OTIMSG>\0</OTIMSG>"),["xml=blocked"])
    check(xmlFrame("<OTIMSG>"),["xml=malformed"])
    check(xmlFrame("<NP_Cmd><PrivateField/></NP_Cmd>"),["xml=nestedField"])
    check(xmlFrame(String(repeating:"<x>",count:25)),["xml=depthLimit"])
    check(xmlFrame(String(repeating:"a",count:8193)),["xml=sizeLimit"])
    check(frame([57,1,0,0,0,255]),["encoding=invalid"])
    check(frame([57,2,0,0,0,65]),["lengthOrder=invalid","xml=lengthMismatch"])
    check(frame([57]),["xml=short"])
    check(frame([0x37,1,2,3]),["opcode=0x37","frame=binary"])
    check(frame([57],count:2),["frame=fragmented"])
    precondition(FileNoticeDiagnostics.summary(frame([57],index:1,count:2)) == "frame=continuation")
    let mismatch = try WindowsFilePeer(.mismatch)
    check(try Fragment.parse(mismatch.notice()),["node=hex824Mismatch"])
    // Include a source rejection and a mismatched pair before a fully valid offer.
    // The probe must never submit a post-login write, even for the valid offer.
    peer.advertised = true
    let wrongSource = try WindowsFilePeer(.unsafeName)
    peer.controls = [try peer.single(7,[0x37,1,2,3]),try le.encoded(),try wrongSource.notice(),
                     try mismatch.notice(),try good.encoded()]
    var lines = [String]()
    _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                    login:LoginProbe(peerFirst:true,status:peer.base.status),holdAfterLogin:true,
                    reverseTransfer:FileNoticeProbe(),report:{ line in
        if line == FileNoticeProbe.ready { peer.armed = peer.now }
        lines.append(line)
    })
    let events = lines.filter { $0.hasPrefix("Reverse file IN ") }
    precondition(events.count == 5 && events[0].contains("opcode=0x37") &&
                 events[1].contains("encoding=utf16le") && events[1].hasSuffix("validation=ignored") &&
                 events[2].hasSuffix("validation=source reason=leaf") &&
                 events[3].hasSuffix("validation=wide") && !events[3].contains("reason=") &&
                 events[4].contains("node=hex824PairLE") && events[4].hasSuffix("validation=accepted"))
    precondition(peer.sent == 0 && peer.base.sent == 2 && peer.base.cleaned && peer.controls.isEmpty)
    precondition(peer.now-peer.armed! >= 120 && lines.contains("Reverse file diagnostic complete frames=5"))
    for forbidden in [canary,"Test.txt","NodeInfo","C:\\","frame IN","request sent","WINDOWS_FILE_WRITTEN"] {
        precondition(!lines.joined().contains(forbidden))
    }
    print("PASS reverse file diagnostic encodings, structure, limits, privacy and 5 reads without download")
}


private func sourceReasonTests() throws {
    typealias Reason = WindowsFileNotice.SourceReason
    let base = #"C:\Users\PrivateCanary\Desktop\Test.txt"#
    let user = "PrivateCanary"
    func withUser(_ value: String) -> String { base.replacingOccurrences(of:user,with:value) }
    let cases: [(String,Reason)] = [
        ("C:/Users/PrivateCanary/Desktop/Test.txt",.forwardSeparator),
        (#"C:\Users\PrivateCanary/Desktop\Test.txt"#,.mixedSeparators),
        (#"Test.txt"#,.tooFewComponents), (#"C:Test.txt"#,.tooFewComponents),
        (#"\\server\share\Test.txt"#,.networkOrDevice), (#"\\?\C:\a.txt"#,.networkOrDevice),
        (#"\\.\device"#,.networkOrDevice), (#"\Downloads\Test.txt"#,.rooted),
        (#"C:relative\Test.txt"#,.drive), (#"1:\Test.txt"#,.drive), (#"Downloads\Test.txt"#,.drive),
        (#"C:\Downloads\\"#,.empty), (withUser(""),.empty),
        (withUser(".."),.traversal), (#"C:\.\x"#,.traversal), (#"C:\x\.."#,.traversal),
        (withUser("A+B"),.directoryName), (#"D:\folder\A%2BB.zip"#,.leaf),
        (#"D:\folder\A+B.zip:stream"#,.leaf), (#"D:\folder\NUL.a+b"#,.leaf),
        (withUser("PrivateCanary@x"),.directoryName), (withUser(".X"),.directoryName),
        (withUser(" X"),.directoryName), (withUser("X."),.directoryName),
        (withUser("X "),.directoryName), (withUser("CON.txt"),.directoryName),
        (withUser("com1"),.directoryName), (withUser(String(repeating:"a",count:201)),.directoryName),
        (#"D:\LPT1.txt"#,.leaf), (#"E:\Test.txt:stream"#,.leaf),
        (#"D:\folder\file."#,.leaf), (#"D:\folder\file "#,.leaf),
        (#"D:\folder\.file"#,.leaf), (#"C:\bad:\NUL.txt"#,.directoryName)
    ]
    precondition(Set(cases.map { $0.1 }) == Set(Reason.allCases))
    for name in ["../x","a/b","..","A:B","NUL.txt","a\\b",".hidden","end.","end "] {
        do {
            try stageFixture(Data([65]),name:name) { _ in fatalError("unsafe destination") }
            fatalError("unchecked destination")
        } catch ReverseFileFailure.source {}
    }
    for (path,expected) in cases {
        let f = try Fragment.parse(FileNotice.encode(path,size:1))
        var lines = [String]()
        do {
            _ = try FileNoticeDiagnostics.inspect(f,elapsed:1,to:{lines.append($0)})
            fatalError("unexpected source accepted")
        } catch ReverseFileFailure.source {}
        precondition(lines.count == 1 && lines[0].hasSuffix("validation=source reason=" + expected.rawValue))
        let hex = path.utf8.map {String(format:"%02X",$0)}.joined()
        for secret in [path,hex,user,"SecretFile","Test.txt","C:","Desktop","Users","\\","/","NodeInfo"] {
            precondition(!lines[0].contains(secret))
        }
    }
    for path in [base,withUser(String(repeating:"a",count:64)),base.replacingOccurrences(of:"Desktop",with:"Downloads"),
                 #"C:\PrivateCanary\Desktop\Test.txt"#, #"D:\Downloads\Test.txt"#, #"C:\Test.txt"#,
                 #"c:\users\PrivateCanary\downloads\test.TXT"#, #"D:\Other\Sub\More\Example (1).txt"#,
                 #"D:\PrivateCanary\Downloads\Other.txt"#] {
        let f = try Fragment.parse(FileNotice.encode(path,size:1))
        let good = try WindowsFileNotice.parse(f) { _ in fatalError("unexpected refusal") }
        precondition(good.path == path)
    }
    // A literal plus must never compare equal to a space in either path field.
    let plusPath = #"D:\Downloads\A+B.zip"#
    let plusFrame = try Fragment.parse(FileNotice.encode(plusPath,size:42))
    let parsed = try WindowsFileNotice.parse(plusFrame)
    precondition(parsed.path == plusPath && parsed.name == "A+B.zip")
    let plus = plusPath.utf8.firstIndex(of:0x2b)!
    let i = plusPath.utf8.distance(from:plusPath.utf8.startIndex,to:plus)
    for pos in [i,260+2*i] {
        var bytes = plusFrame.payload
        let digit = 5 + FileNotice.start.utf8.count + pos*2
        precondition(bytes[digit...digit+1].elementsEqual("2B".utf8))
        bytes[digit+1] = 0x30
        let altered = Fragment(serial:3,message:3,index:0,count:1,payload:bytes)
        do {
            _ = try WindowsFileNotice.parse(altered)
            fatalError("plus and space conflated")
        } catch ReverseFileFailure.wide {}
    }
    print("PASS reverse file literal plus, both path mismatch directions, directory restrictions")
    // Earlier field errors cannot be masked by a later source failure.
    let invalid = try Fragment.parse(FileNotice.encode(withUser(".."),size:1))
    for (pos,expected) in [(0,ReverseFileFailure.narrow),(260,.wide)] {
        var p = invalid.payload
        let start = 5 + FileNotice.start.utf8.count + pos*2
        p[start] = 70
        let f = Fragment(serial:3,message:3,index:0,count:1,payload:p)
        do {
            _ = try WindowsFileNotice.parse(f) { _ in fatalError("unverified pair inspected") }
            fatalError("malformed field accepted")
        } catch let error as ReverseFileFailure { precondition(error == expected) }
    }
    print("PASS reverse file source reasons",Reason.allCases.count,"categories, first failure, privacy, path pairs")
}
