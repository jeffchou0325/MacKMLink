import AppKit

final class MixedBoard: FileSyncPort {
    var fixture: SelectedFile?
    var fileCopied = false, receivedFile = false
    var offers = 0, approvals = 0, checks = 0
    var decline = false, waiting = false
    var published: URL?
    var frameInspection: () throws -> Void = {}
    func checkFrame() throws { checks += 1; try frameInspection() }
    func beginCopy(revision: UInt64) throws -> Bool {
        precondition(!receivedFile, "download echoed as a local offer")
        guard fileCopied else { return false }
        fileCopied = false
        offers += 1
        return true
    }
    func pollCopy() throws -> SelectedFile? {
        if decline { throw SelectionFailure.confirmCancelled }
        return waiting ? nil : fixture
    }
    func approveDownload(_ notice: WindowsFileNotice) -> ReverseFileLink.Decision {
        approvals += 1
        return decline ? .decline : .accept
    }
    func publishFile(_ url: URL, revision: Int) throws -> UInt64 {
        precondition(self.revision == revision && published == nil)
        copy()
        published = url
        receivedFile = true
        return self.revision
    }
    func closeOffer() {}

    var revision: UInt64 = 0
    var text: String?
    var image: Raster?
    var writes = 0
    var reads = 0
    func copy(_ text: String? = nil, image: Raster? = nil) {
        receivedFile = false
        self.text = text
        self.image = image
        revision += 1
    }
    func currentText() -> String? { reads += 1; return text }
    func currentImage() throws -> Raster {
        reads += 1
        guard let image else { throw ScreenshotFailure.unsupported }
        return image
    }
    func replace(_ text: String, ifRevision expected: UInt64) -> UInt64? {
        guard revision == expected else { return nil }
        copy(text)
        writes += 1
        return revision
    }
    func replaceImage(_ tiff: Data, ifRevision expected: Int) throws -> UInt64 {
        guard revision == expected else { throw ReceiveImageError.clipboardChanged }
        copy(image:try Raster.imageIO(Array(tiff)))
        writes += 1
        return revision
    }
}

private enum MixedCase: CaseIterable {
    case stress180, busyControl, busyText, busyImage, supersededImage
    case pptText, textSkipped, textControl, alternate, resume, changedBeforeNotice, paused, conflict, blocked, pauseDownload, stopWrite, timeout, superseded, badFinish
}

private final class MixedPeer: Transport {
    let mode: MixedCase
    let base: DuplexMock
    let board = MixedBoard()
    let remote: (notice: [UInt8], image: Raster, reply: ([UInt8]) throws -> [[UInt8]])
    let local: Raster
    let textFrame: [UInt8]
    var pending: OperationSlot?
    var queue = [[UInt8]]()
    var serial: UInt32 = 3, message: UInt32 = 3
    var requests = 0, images = 0, cancels = 0
    var texts = [String]()
    var body = [UInt8]()
    var now: TimeInterval { base.now }
    var stage = 0
    var fileTest: FileFlow?
    var fileBytes = [UInt8]()
    var stopOnText = false
    var logouts = 0
    var fileWrites = 0
    var releaseAt = 0
    var sendingFile = false
    let remoteBytes: [UInt8] = [0,1,2,255,254]
    var download = false
    init(_ mode: MixedCase) throws {
        self.mode = mode
        base = try DuplexMock(.windows60,realtime:false,peerFirst:true)
        base.beats.horizon = mode == .stress180 ? 190000 : 50000
        local = try screenshot(517,257)
        remote = try mixedReverseFixture(blocked:mode == .blocked)
        textFrame = try Fragment(serial:51,message:51,index:0,count:1,
                                 payload:PlainText.command(ReverseFixture.text)).encoded()
        board.copy("PrivateCanary")
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && pending != nil { pending = nil; cancels += 1 }
        else { base.cancel(pipe) }
    }
    func control() -> SyncControl {
        let ms = base.beats.ms
        if let fileTest {
            if fileTest.waitingTest {
                let stopAt = fileTest == .expired ? 128000 : 25000
                return ms < 1800 ? .paused : (ms >= stopAt ? .stop : .enabled)
            }
            if fileTest == .pause && board.offers == 1 { return .paused }
            if ms >= (fileTest == .alternate ? 605000 : 14500) { return .stop }
            return ms < 1800 ? .paused : .enabled
        }
        if mode == .stopWrite && pending != nil { return .stop }
        if mode == .pauseDownload && requests > 0 { return .paused }
        if ms >= 7500 && mode != .timeout && mode != .stress180 { return .stop }
        if mode == .resume && ms >= 2600 && ms < 3600 { return .paused }
        if ms < 1800 || (mode == .paused && ms < 3200) { return .paused }
        return .enabled
    }
    func submit(_ slot: OperationSlot) throws {
        guard slot.pipe == 1 && base.sent == 2 else { try base.submit(slot); return }
        precondition(pending == nil)
        pending = slot
        let raw = Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))
        let f = try Fragment.parse(raw)
        precondition(f.serial == serial && f.message == message)
        serial += 1
        if f.index+1 == f.count { message += 1 }
        if f.index == 0 && f.payload.first == 2 {
            precondition(fileTest != nil && logouts == 0 && board.checks == fileWrites + 1)
            precondition(f.count == 1 && f.payload == [2,13] + "NativeKM-Test".utf8)
            logouts += 1
            let ack: [UInt8] = [0xa1,2,0] + Array(repeating:0,count:31)
            queue.append(try Fragment(serial:99,message:80,index:0,count:1,payload:ack).encoded())
            return
        }
        if fileTest != nil && ((sendingFile && (f.index != 0 || f.payload[0] != 0x39)) || (f.index == 0 && f.payload.first == 0x39 &&
            Data(f.payload).range(of:Data("CB_Format_File".utf8)) != nil)) {
            fileWrites += 1
            precondition(board.checks == fileWrites)
            if !sendingFile {
                sendingFile = true
                let normalized = try Fragment(serial:3,message:3,index:0,count:1,payload:f.payload).encoded()
                let (path,size) = try FileNotice.decode(normalized,expectedName:board.fixture!.name)
                precondition(size == board.fixture!.size)
                var ref = Array(path.replacingOccurrences(of:"\\",with:"/").data(using:.utf16LittleEndian)!)
                if fileTest == .forged || fileTest == .controlForged { ref[2] ^= 1 }
                let p: [UInt8] = [16,4,3,2,1,1,0,8,7,6,5,UInt8(ref.count),0] + ref
                if fileTest == .alternate {
                    let status = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>" +
                        "<NP_Cmd>Cmd_Check_Bridge_Block_Status</NP_Cmd></OTIMSG></ExtraXmlParam>"
                    queue.append(try diagnosticFrame(Array(status.utf8)))
                }
                if let fileTest, fileTest.waitingTest {
                    // Replay the two-frame order, not real peer data. Unknown command, 148-byte payload.
                    releaseAt = base.beats.ms + (fileTest == .expired ? 119000 : 13000)
                    let command = "Cmd_PrivateCanary_Control_123"
                    let xml = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>" +
                        "<NP_Cmd>\(command)</NP_Cmd></OTIMSG></ExtraXmlParam>"
                    precondition(xml.utf8.count + 5 == 148)
                    switch fileTest {
                    case .newCopy: queue.append(textFrame)
                    case .invalidXML: queue.append(try diagnosticFrame(Array(xml.dropLast().utf8)))
                    default: queue.append(try diagnosticFrame(Array(xml.utf8)))
                    }
                }
                if fileTest == .cancelOffer {
                    queue.append(try Fragment(serial:6,message:6,index:0,count:1,payload:[0x11,4,3,2,1]).encoded())
                }
                queue.append(try Fragment(serial:7,message:7,index:0,count:1,payload:p).encoded())
            } else if f.index != 0 { fileBytes += f.payload }
            else if f.payload[0] == 0xa3 { fileBytes += f.payload.dropFirst(17) }
            else if f.payload[0] == 0xa7 { sendingFile = false }
            else { precondition(f.payload[0] == 0xa1) }
            return
        }
        if f.index != 0 { body += f.payload; return }
        switch f.payload[0] {
        case 0x39:
            if let text = try? PlainText.decode(raw) { texts.append(text) }
            else if mode != .timeout { queue.append(try mixedImageRequest(f.payload)) }
        case 0xa1: precondition(f.payload[1] == 0x10)
        case 0xa3:
            body = f.payload
            switch mode {
            case .busyText: queue.append(textFrame)
            case .busyImage: queue.append(remote.notice)
            case .busyControl:
                let xml = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>" +
                    "<NP_Cmd>Cmd_Check_Bridge_Block_Status</NP_Cmd></OTIMSG></ExtraXmlParam>"
                queue.append(try diagnosticFrame(Array(xml.utf8)))
            default: break
            }
        case 0xa7:
            let raster = try Raster.imageIO(Array(body.dropFirst(17)))
            precondition(raster == local)
            images += 1
            body.removeAll()
        case 0x10:
            if download {
                precondition(fileTest == .alternate)
                precondition(board.approvals == 1)
                let id = Array(f.payload[1...4].reversed())
                let file = Array(f.payload[7...10].reversed())
                let ack = [UInt8(161),16,0] + id + [UInt8](repeating:0,count:27)
                let header = [UInt8(163)] + file + [1,0,0,0,1,0,0,0,5,0,0,0]
                let end = [UInt8(167)] + id + [0,0]
                for (i,p) in [ack,header + remoteBytes,end].enumerated() {
                    queue.append(try Fragment(serial:UInt32(i+10),message:UInt32(i+10),index:0,count:1,payload:p).encoded())
                }
                download = false
                return
            }
            requests += 1
            queue += try remote.reply(f.payload)
            if mode == .badFinish {
                var end = queue.removeLast()
                end[21] ^= 1
                queue.append(end)
            }
            if mode == .supersededImage { queue.insert(remote.notice,at:1) }
            if mode == .superseded { queue.insert(textFrame,at:1) }
        default: fatalError("unexpected mixed clipboard command")
        }
    }
    func poll() {
        base.poll()
        if let pending, mode != .stopWrite {
            pending.callbackTime = now
            pending.result = (0,pending.capacity)
            self.pending = nil
        }
        let ms = base.beats.ms
        if let fileTest {
            if fileTest == .changed && board.offers == 1 && board.waiting {
                board.copy("newer")
                board.waiting = false
            }
            let times = [2500,4000,10500,11500,12500,13500,603000]
            if stage < times.count && (!fileTest.waitingTest || stage < 2) && ms >= times[stage] {
                switch stage {
                case 0: board.copy(PlainText.fixture)
                case 1: board.copy(); board.fileCopied = true
                case 2: board.copy(image:local)
                case 3:
                    download = true
                    var notice = try! FileNotice.encode(#"D:\PrivateCanary\Downloads\Test+1.zip"#,size:remoteBytes.count)
                    if fileTest == .invalid {
                        let i = 20 + 5 + FileNotice.start.utf8.count + 520
                        notice[i] = 70
                    }
                    queue.append(notice)
                case 4: download = false; queue.append(textFrame)
                case 5: queue.append(remote.notice)
                default: board.copy("after600")
                }
                stage += 1
            }
        } else if mode == .stress180 {
            if stage < 36 && ms >= 2100 + stage * 5000 {
                let cycle = stage / 4
                precondition(queue.isEmpty && pending == nil)
                switch stage % 4 {
                case 0:
                    precondition(images == cycle && board.writes == cycle * 2)
                    board.copy(PlainText.fixture + String(cycle))
                case 1:
                    precondition(texts.last == PlainText.fixture + String(cycle))
                    queue.append(remote.notice)
                case 2:
                    precondition(board.image == remote.image && board.writes == cycle * 2 + 1)
                    queue.append(textFrame)
                default:
                    precondition(board.text == ReverseFixture.text && board.writes == cycle * 2 + 2)
                    board.copy(image:local)
                }
                stage += 1
            }
        } else if ms >= 2100 && stage == 0 {
            stage = 1
            switch mode {
            case .pptText:
                // Untrusted sibling values must never produce any Pipe 1 command.
                let frame = try! pptFixture()
                queue += [frame,frame]
            case .alternate,.resume,.textSkipped,.textControl: board.copy(PlainText.fixture)
            case .changedBeforeNotice: board.copy(image:local)
            case .paused: board.copy(image:local); queue.append(remote.notice)
            case .stopWrite where stopOnText: board.copy(PlainText.fixture)
            case .busyText,.busyImage,.busyControl,.stopWrite,.timeout: board.copy(image:local)
            default: queue.append(remote.notice)
            }
        }
        if (mode == .textSkipped || mode == .textControl) && stage < 3 && ms >= 2100+stage*600 {
            stage += 1
            if mode == .textControl {
                queue.append(try! Fragment(serial:91,message:91,index:0,count:1,payload:[0xa1,0x10,0]).encoded())
            } else {
                let body = String(decoding:try! PlainText.command("PrivateCanary").dropFirst(5),as:UTF8.self)
                let xml = stage == 2 ? body.replacingOccurrences(of:"0000</CP_Content>",with:"</CP_Content>") :
                    body.replacingOccurrences(of:"CP_Content",with:"CP_Content_Text")
                queue.append(try! diagnosticFrame(Array(xml.utf8)))
            }
        }
        if mode == .resume {
            if ms >= 3000 && stage == 1 { stage += 1; board.copy(image:local); queue.append(remote.notice) }
            if ms >= 4100 && stage == 2 { stage += 1; queue.append(remote.notice) }
        }
        if mode == .changedBeforeNotice && stage == 1 && board.reads >= 2 {
            stage += 1
            board.copy(PlainText.fixture)
        }
        if mode == .alternate {
            if ms >= 2600 && stage == 1 { stage += 1; board.copy(image:local) }
            if ms >= 3400 && stage == 2 { stage += 1; board.copy(image:local) }
            if ms >= 3900 && stage == 3 { stage += 1; queue.append(textFrame) }
            if ms >= 4400 && stage == 4 { stage += 1; queue.append(remote.notice) }
            if ms >= 5000 && stage == 5 { stage += 1; queue.append(remote.notice) }
            if ms >= 5700 && stage == 6 { stage += 1; board.copy(PlainText.fixture) }
            if ms >= 6200 && stage == 7 { stage += 1; board.copy(image:local) }
            if ms >= 6800 && stage == 8 { stage += 1; queue.append(remote.notice) }
        }
        if mode == .conflict && requests == 1 && stage == 1 {
            stage += 1
            board.copy(PlainText.fixture)
        }
        guard ms >= releaseAt, !queue.isEmpty, let read = base.read else { return }
        if queue.count == 1 {
            if fileTest == .localChange { board.copy("newer") }
            if fileTest == .expired && ms < releaseAt + 2000 { return }
        }
        queue.removeFirst().withUnsafeBufferPointer { read.buffer.update(from:$0.baseAddress!,count:$0.count) }
        read.callbackTime = now
        read.result = (0,read.capacity)
        base.read = nil
    }
}

private func diagnosticFrame(_ body: [UInt8]) throws -> [UInt8] {
    let length = (0..<4).map { UInt8(truncatingIfNeeded:body.count >> (8*$0)) }
    return try Fragment(serial:77,message:88,index:0,count:1,payload:[0x39]+length+body).encoded()
}

private func pptFixture() throws -> [UInt8] {
    let text = String(try PlainText.content(ReverseFixture.text).dropLast(4))
    let xml = String(decoding:try PlainText.command(ReverseFixture.text).dropFirst(5),as:UTF8.self)
    let decoy = try PlainText.content("PrivateCanary")
    let fields = "<CP_Content>" + decoy + "</CP_Content>" +
        "<CP_Content_ImageFile>PrivateCanary</CP_Content_ImageFile>" +
        "<CP_Content_Text>" + text + "</CP_Content_Text>" +
        "<CP_Content_Extra>Cmd_Delete_Src_Temp_File</CP_Content_Extra>" +
        "<CP_Content_Bitmap_ImageFile>PrivateCanary</CP_Content_Bitmap_ImageFile>" +
        "<CB_Format_Type>CB_Format_PPT_ActiveClipboard</CB_Format_Type>"
    let start = xml.range(of:"<CB_Format_Type>")!.lowerBound
    let end = xml.range(of:"</CP_Content>")!.upperBound
    return try diagnosticFrame(Array((String(xml[..<start])+fields+xml[end...]).utf8))
}

private func diagnosticTests() throws {
    let secret = "PrivateCanary"
    let hex = try PlainText.content(secret)
    let xml = String(decoding:try PlainText.command(secret).dropFirst(5),as:UTF8.self)
    let board = MixedBoard()
    let endpoint = SyncEndpoint(board)
    endpoint.setEnabled(true)
    // An exact match is evidence for diagnosis only, never permission to publish.
    let fixture = "Windows 測試 123"
    let le = try PlainText.content(fixture)
    let be = fixture.data(using:.utf16BigEndian)!.map { String(format:"%02X",$0) }.joined()
    let utf8 = fixture.utf8.map { String(format:"%02X",$0) }.joined()
    let content = "<CP_Content>"+hex+"</CP_Content>"
    let image = "<CP_Content_ImageFile>PrivateCanary</CP_Content_ImageFile>"
    let bitmap = "<CP_Content_Bitmap_ImageFile>PrivateCanary</CP_Content_Bitmap_ImageFile>"
    func alternate(_ format: String, _ field: String, prefix: String = "", suffix: String = "",
                   badPipe: Bool = false) throws -> String {
        let body = xml.replacingOccurrences(of:"CB_Format_UnicodeText",with:format)
            .replacingOccurrences(of:content,with:prefix+"<CP_Content_Text>"+field+"</CP_Content_Text>"+suffix)
            .replacingOccurrences(of:PlainText.pipeName,with:badPipe ? secret : PlainText.pipeName)
        let frame = try diagnosticFrame(Array(body.utf8))
        let d = TextReceiveDiagnostic()
        let result = endpoint.receive(frame,generation:endpoint.generation,diagnostic:d)
        precondition(result == .skipped && board.writes == 0)
        precondition((try? PlainText.decode(frame)) == nil)
        let line = d.summary("skipped")
        for forbidden in [fixture,le,be,utf8,secret,hex,"CP_Content","<",">","PrivateElement","\\pipe"] {
            precondition(!line.contains(forbidden))
        }
        return line
    }
    for (format,label) in [("CB_Format_RTF","rtf"),("HTML Format","html"),
                           ("CB_Format_PPT_ActiveClipboard","ppt"),("CB_Format_Text","text"),
                           ("CB_Format_DIB","dib"),("PrivateCanary","other")] {
        let line = try alternate(format,le.lowercased(),prefix:image,suffix:bitmap)
        precondition(line.contains("format="+label+" field=alternateText alternate=utf16le companions=imageBitmap terminator=single"))
    }
    for (value,label,terminator) in [(String(le.dropLast(4)),"utf16le","none"),(be,"utf16be","none"),
            (utf8+"00","utf8","single"),("","empty","unknown"),(le+"0000","unmatched","unknown"),
            (hex,"unmatched","unknown"),(secret,"unmatched","unknown")] {
        let line = try alternate("CB_Format_RTF",value,prefix:content)
        precondition(line.contains("alternate="+label+" companions=content terminator="+terminator))
    }
    for (suffix,stage) in [("<CP_Content_Text>"+le+"</CP_Content_Text>","duplicate"),
                           ("<PrivateElement/>","unknownInner"),("<CP_Content bad='1'/>","attributes"),
                           ("<Param_Clipboard_Info_FileName>PrivateCanary</Param_Clipboard_Info_FileName>","fileNameField"),
                           ("<ErrorCode>PrivateCanary</ErrorCode>","errorField")] {
        let line = try alternate("CB_Format_PPT_ActiveClipboard",le,suffix:suffix)
        precondition(line.contains("probe="+stage))
        precondition(line.contains(stage == "duplicate" ? "alternate=notChecked" : "alternate=utf16le"))
    }
    let ppt = "CB_Format_PPT_ActiveClipboard"
    let noNul = String(le.dropLast(4))
    for invalid in [le, "", "00D8", "00004100", "XYZ1", "410", "410000004200"] {
        _ = try alternate(ppt,invalid)
    }
    for extra in [content+content,"<CP_Content><NP_Cmd/></CP_Content>","<CP_Content attr='1'/>","<CP_Content_Text/>","<CP_Content_text/>","<CP_Content_/>",
                  "<PrivateElement/>","<CP_Content_Extra bad='1'/>",
                  "<CP_Content_Extra><NP_Cmd>Cmd_Delete_Src_Temp_File</NP_Cmd></CP_Content_Extra>",
                  "<CP_Content_Extra><CP_Content_Text>"+noNul+"</CP_Content_Text></CP_Content_Extra>",
                  "<NP_Cmd>Cmd_Delete_Src_Temp_File</NP_Cmd>",image+image,bitmap+bitmap,
                  (0..<17).map { "<CP_Content_\($0)/>" }.joined()] {
        _ = try alternate(ppt,noNul,suffix:extra)
    }
    _ = try alternate(ppt,noNul,prefix:image,badPipe:true)
    _ = try alternate("CB_Format_RTF",noNul,suffix:image)
    _ = try alternate("CB_Format_UnicodeText",noNul,suffix:bitmap)
    for extra in [image,bitmap,"<CP_Content_Extra/>","<CP_Content_PPT>PrivateCanary</CP_Content_PPT>"] {
        let pptBody = xml.replacingOccurrences(of:"CB_Format_UnicodeText",with:ppt)
            .replacingOccurrences(of:content,with:extra+"<CP_Content_Text>"+noNul+"</CP_Content_Text>")
        let good = try PlainText.decode(diagnosticFrame(Array(pptBody.utf8)))
        precondition(good == fixture)
        for invalid in [pptBody.replacingOccurrences(of:"HookAppService",with:secret),
                        pptBody.replacingOccurrences(of:"Cmd_Transfer_Clipboard",with:"Cmd_Delete_Src_Temp_File"),
                        pptBody.replacingOccurrences(of:"<CP_Content_Text>"+noNul+"</CP_Content_Text>",with:""),
                        xml.replacingOccurrences(of:content,with:extra+content)] {
            let rejected = try diagnosticFrame(Array(invalid.utf8))
            precondition((try? PlainText.decode(rejected)) == nil)
        }
    }
    // Probe labels are secondary. The original parser must retain the first rejection.
    let sibling = "<CP_Content_Extra/>"
    let nested = "<CP_Content_Extra><PrivateElement/></CP_Content_Extra>"
    let attributed = "<CP_Content_Extra name='PrivateCanary'/>"
    let invalidName = "<CP_Content_Extra-A/>"
    let many = (0..<17).map { "<CP_Content_\($0)/>" }.joined()
    for (suffix,reason) in [(invalidName,"contentNameCharacters"),(nested,"nestedContent"),
        (sibling+sibling,"duplicateContent"),(sibling+content+content,"duplicateField"),(attributed,"attributes"),
        ("<CP_Content_Text/>","duplicateField"),("<CP_Content_text/>","ambiguousTextName"),
        ("<CP_Content_/>","emptyContentName"),(many,"contentLimit"),
        ("<CP_Content_"+String(repeating:"A",count:130)+"/>","contentNameLength"),
        ("PrivateCanary","unexpectedCharacters"),(invalidName+attributed,"contentNameCharacters"),
        (attributed+invalidName,"attributes"),(sibling+attributed,"attributes")] {
        let line = try alternate(ppt,noNul,suffix:suffix)
        precondition(line.contains("reason="+reason+" "),reason)
    }
    let before = try alternate(ppt,noNul,prefix:sibling,suffix:invalidName)
    precondition(before.contains("reason=contentNameCharacters ") && before.contains("probe=otherContentField"))
    let pipeFailure = try alternate(ppt,noNul,prefix:image,badPipe:true)
    precondition(pipeFailure.contains("reason=pipe "))
    print("PASS clipboard primary rejection retained, probe isolated, multiple faults and privacy")
    // A valid legacy value must never rescue invalid PowerPoint text.
    for invalid in ["",le,"00D8","410000004200","XYZ1","410"] {
        _ = try alternate(ppt,invalid,prefix:content)
    }
    for format in ["CB_Format_UnicodeText","CB_Format_RTF","HTML Format","CB_Format_DIB","PrivateCanary"] {
        _ = try alternate(format,noNul,suffix:content)
    }
    _ = try alternate(ppt,noNul,prefix:content,badPipe:true)
    let pptBoard = MixedBoard()
    let pptEndpoint = SyncEndpoint(pptBoard)
    pptEndpoint.setEnabled(true)
    let sample = "PrivateCanary\n中文🙂"
    let sampleHex = String(try PlainText.content(sample).dropLast(4)).lowercased()
    let validPPT = xml.replacingOccurrences(of:"CB_Format_UnicodeText",with:ppt)
        .replacingOccurrences(of:content,with:"<CP_Content_Text>"+sampleHex+"</CP_Content_Text>")
    let textTag = "<CP_Content_Text>"+sampleHex+"</CP_Content_Text>"
    for companion in [content,"<CP_Content/>","<CP_Content>Cmd_Delete_Src_Temp_File</CP_Content>"] {
        for fields in [companion+textTag,textTag+companion] {
            let wire = validPPT.replacingOccurrences(of:textTag,with:fields)
            let dual = try diagnosticFrame(Array(wire.utf8))
            let d = TextReceiveDiagnostic()
            let decoded = try PlainText.decode(dual,diagnostic:d)
            let summary = d.summary("test")
            precondition(decoded == sample && summary.contains("field=alternateText") &&
                         summary.contains("companions=ignoredContent"))
            for value in [secret,hex,sample,sampleHex,"Cmd_Delete_Src_Temp_File","CP_Content"] {
                precondition(!summary.contains(value))
            }
        }
    }
    let missing = validPPT.replacingOccurrences(of:textTag,with:content)
    let missingFrame = try diagnosticFrame(Array(missing.utf8))
    precondition(pptEndpoint.receive(missingFrame,generation:pptEndpoint.generation) == .skipped && pptBoard.writes == 0)
    print("PASS clipboard PPT ignores legacy field in both orders, no fallback, other formats strict")
    let pptFrame = try diagnosticFrame(Array(validPPT.utf8))
    let trace = TextReceiveDiagnostic()
    let applied = pptEndpoint.receive(pptFrame,generation:pptEndpoint.generation,diagnostic:trace)
    precondition(applied == .applied && pptBoard.text == sample && pptBoard.writes == 1)
    precondition(pptEndpoint.receive(pptFrame,generation:pptEndpoint.generation) == .duplicate)
    for forbidden in [secret,sampleHex,sample,"CP_Content","<",">"] {
        precondition(!trace.summary("applied").contains(forbidden))
    }
    print("PASS clipboard PPT exact text-only envelope, UTF-16LE, CRLF, emoji, duplicate and rejections")
    let invalidPipe = try alternate("HTML Format",le,badPipe:true)
    precondition(invalidPipe.contains("probe=pipeMismatch") && invalidPipe.contains("alternate=utf16le"))
    print("PASS clipboard alternate format, fixed fixture encoding, terminator, strict rejection and redaction")
    let valid = try diagnosticFrame(Array(xml.utf8))
    func check(_ frame: [UInt8], _ result: SyncResult, _ reason: String) {
        let d = TextReceiveDiagnostic()
        let seen = endpoint.receive(frame,generation:endpoint.generation,diagnostic:d)
        let summary = d.summary("test")
        precondition(seen == result && summary.contains("reason=" + reason + " "),reason)
        for forbidden in [secret,hex,"CP_Content","<",">","PrivateElement","\\pipe"] {
            precondition(!summary.contains(forbidden))
        }
    }
    for (old,new,reason) in [
        (hex,String(hex.dropLast(4)),"missingTerminator"),
        (hex,"Z0000000","invalidHex"), (hex,"00D80000","invalidUTF16"),
        (hex,"00000000","embeddedNul"), (hex,"0000","emptyText"), (hex,"10000","hexLength"),
        ("CP_Content","CP_Content_Text","unexpectedField"),
        ("</CP_Content>","</CP_Content><PrivateElement>PrivateCanary</PrivateElement>","unexpectedField"),
        ("</CP_Content>","</CP_Content><CP_Content>0000</CP_Content>","duplicateField"),
        ("<CP_Content>"+hex+"</CP_Content>","","missingField"),
        ("<CP_Content>","<CP_Content name='PrivateCanary'>","attributes"),
        ("Cmd_Transfer_Clipboard",secret,"command"),("CB_Format_UnicodeText",secret,"format"),
        (PlainText.pipeName,secret,"pipe"),("HookAppService",secret,"service")] {
        let body = xml.replacingOccurrences(of:old,with:new)
        try check(diagnosticFrame(Array(body.utf8)),.skipped,reason)
    }
    try check(diagnosticFrame(Array(xml.data(using:.utf16LittleEndian)!)),.skipped,"xmlEncoding")
    var damaged = valid
    damaged[21] ^= 1
    check(damaged,.skipped,"xmlLength")
    damaged[0] ^= 1
    check(damaged,.skipped,"frame")
    precondition(board.writes == 0)
    check(valid,.applied,"written")
    check(valid,.duplicate,"duplicate")
    board.copy("local")
    check(valid,.conflict,"localChange")
    precondition(board.writes == 1)
    print("PASS clipboard text diagnostics: frame, XML, encoding, fields, termination, conflict and privacy")
}

func clipboardSyncTests() throws {
    let distinct = ClipboardCountRows(sent:1,applied:2,imageSent:3,imageApplied:4)
    precondition(distinct.toWindows == "Mac → Windows    文字 1    圖片 3")
    precondition(distinct.toMac == "Windows → Mac    文字 2    圖片 4")
    let textOnly = ClipboardCountRows(sent:1,applied:0,imageSent:nil,imageApplied:nil)
    precondition(textOnly.toWindows == "Mac → Windows    文字 1" && textOnly.toMac == "Windows → Mac    文字 0")
    print("PASS clipboard directional counters for mixed and text-only windows")
    try diagnosticTests()
    let fixture = try screenshot(20,30)
    let item = NSPasteboardItem()
    let png = Data(try fixture.encoded(as:"public.png"))
    precondition(item.setData(png,forType:.png))
    let raster = try MacTextPort.automaticImage([item],types:[.png])
    precondition(raster == fixture)
    for type: NSPasteboard.PasteboardType in [.string,.rtf,.rtfd,.pdf,.html,.fileURL,
        .init("org.nspasteboard.ConcealedType"),.init("org.nspasteboard.TransientType"),.init("NSPboardTypeSKM")] {
        precondition((try? MacTextPort.automaticImage([item],types:[type])) == nil)
    }
    print("PASS clipboard image input, mixed content, private types and echo marker")
    for mode in MixedCase.allCases {
        let link = try MixedPeer(mode)
        let sync = TextSyncLink(port:link.board,state:link.control,pipeStatus:{0},images:link.board)
        let images = sync.images!
        var trace = [String]()
        do {
            _ = try monitor(link,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:link.base.status),
                            holdAfterLogin:true,sync:sync,report:{ trace.append($0) })
            switch mode {
            case .stress180:
                precondition(sync.remaining == 0 && link.now >= 180 && link.now < 190)
                precondition(trace.contains("Clipboard activeMs=180000 countdownComplete=true"))
                precondition(link.stage == 36 && link.requests == 9 && link.images == 9 && link.texts.count == 9)
                precondition(link.queue.isEmpty && link.board.writes == 18)
                precondition(ClipboardCountRows(sync) == ClipboardCountRows(sent:9,applied:9,imageSent:9,imageApplied:9))
                precondition(sync.skipped + sync.conflicts + sync.duplicates == 0)
                precondition(images.skipped + images.conflicts + images.duplicates == 0)
                precondition(!trace.contains { $0.contains("imageBusy") })
            case .busyControl,.busyText,.busyImage:
                let kind = mode == .busyControl ? "control" : (mode == .busyText ? "text" : "imageNotice")
                let busy = trace.filter { $0.contains("route=imageBusy") }
                precondition(busy == ["Sync IN route=imageBusy image=sending kind=" + kind])
                precondition(images.sent == 1 && link.images == 1 && images.conflicts == 1)
                precondition(link.requests == 0 && link.queue.isEmpty && sync.applied == 0 && images.applied == 0)
            case .pptText:
                precondition(ClipboardCountRows(sync) == ClipboardCountRows(sent:0,applied:1,imageSent:0,imageApplied:0))
                precondition(link.board.writes == 1 && link.board.text == ReverseFixture.text)
                precondition(sync.applied == 1 && sync.duplicates == 1 && sync.sent == 0)
                precondition(link.serial == 3 && link.requests == 0 && link.images == 0)
                precondition(trace.contains { $0.contains("result=applied") && $0.contains("companions=ignoredContent") })
                for secret in ["CP_Content_Extra","Cmd_Delete_Src_Temp_File",try PlainText.content(ReverseFixture.text).dropLast(4).description] {
                    precondition(!trace.joined().contains(secret))
                }
            case .textSkipped,.textControl:
                precondition(ClipboardCountRows(sync) == ClipboardCountRows(sent:1,applied:0,imageSent:0,imageApplied:0))
                precondition(sync.sent == 1 && sync.applied == 0 && sync.duplicates == 0 && sync.conflicts == 0)
                let lines = trace.filter { $0.hasPrefix("Sync IN route=") }
                precondition(lines.count == 2)
                if mode == .textControl {
                    precondition(sync.skipped == 0 && sync.otherFrames == 2)
                    precondition(lines.allSatisfy { $0 == "Sync IN route=nonXML command=ack" })
                } else {
                    precondition(sync.skipped == 2 && sync.otherFrames == 0)
                    precondition(lines[0].contains("reason=missingTerminator") && lines[1].contains("field=alternateText"))
                }
            case .alternate:
                precondition(trace.contains { $0.contains("result=applied reason=written") })
                precondition(link.texts == [PlainText.fixture,PlainText.fixture] && sync.applied == 1)
                precondition(link.images == 2 && images.sent == 2 && images.applied == 2)
                precondition(link.requests == 3 && images.duplicates == 2)
                precondition(link.board.image == link.remote.image && link.board.writes == 3)
            case .resume:
                precondition(link.texts == [PlainText.fixture] && link.images == 0 && link.requests == 1)
                precondition(link.board.image == link.remote.image && images.applied == 1)
            case .changedBeforeNotice:
                precondition(link.images == 0 && link.texts == [PlainText.fixture] && images.conflicts == 1)
            case .paused: precondition(link.serial == 3 && link.board.reads == 0 && link.board.writes == 0)
            case .conflict: precondition(images.conflicts == 1 && link.texts == [PlainText.fixture])
            case .superseded,.supersededImage:
                let kind = mode == .superseded ? "text" : "imageNotice"
                precondition(trace.contains("Sync IN route=imageBusy image=receiving kind=" + kind))
                precondition(images.conflicts == 1 && link.board.writes == 0 && link.requests == 1 && link.queue.isEmpty)
            case .blocked: precondition(images.skipped == 1 && link.requests == 0)
            case .pauseDownload: precondition(link.requests == 1 && link.board.writes == 0)
            case .stopWrite: precondition(link.cancels == 1)
            case .timeout,.badFinish: fatalError("expected rejection")
            }
        } catch OfferFailure.expired { precondition(mode == .timeout) }
          catch ReceiveImageError.badSession { precondition(mode == .badFinish) }
        if mode != .stress180 && mode != .alternate && mode != .resume && mode != .pptText { precondition(link.board.writes == 0) }
        precondition(!sync.endpoint.enabled && !images.busy && link.pending == nil && link.base.cleaned)
        for secret in ["PrivateCanary",try PlainText.content("PrivateCanary"),"NativeKM-","CP_Content",PlainText.fixture,ReverseFixture.text,"CanaryUser","frame IN"] {
            precondition(!trace.joined().contains(secret))
        }
        print("PASS clipboard",mode,"text",sync.sent,sync.applied,"images",images.sent,images.applied)
    }
    print("Offline mixed clipboard:",MixedCase.allCases.count,"passed. No USB or pasteboard access.")
}

private enum FileFlow: CaseIterable {
    case alternate, decline, pause, invalid, forged, changed
    case control, controlForged, newCopy, localChange, invalidXML, cancelOffer, expired

    var waitingTest: Bool { [.control,.controlForged,.newCopy,.localChange,.invalidXML,.cancelOffer,.expired].contains(self) }
}

private func offerXMLTests() throws {
    func classify(_ xml: String, expected: String, utf16: Bool = false) throws {
        let body = Array(xml.data(using:utf16 ? .utf16LittleEndian : .utf8)!)
        let f = try Fragment.parse(diagnosticFrame(body))
        let kind = f.payload.withUnsafeBufferPointer(FixedImageXML.offerDisposition)
        precondition(kind == expected && !kind.contains("PrivateCanary"))
    }
    let cmd = "<NP_Cmd>Cmd_PrivateCanary</NP_Cmd>"
    try classify(cmd,expected:"control",utf16:true)
    try classify("<NP_Cmd>Cmd_Check_Bridge_Block_Status</NP_Cmd>",expected:"status")
    try classify("<NP_Cmd>Cmd_Replay_Bridge_Block_Status</NP_Cmd>",expected:"status")
    try classify("<NP_Cmd>Cmd_Cancel_Late_Send_Waiting</NP_Cmd>",expected:"ambiguous")
    try classify(cmd + cmd,expected:"ambiguous")
    try classify(cmd + "<ErrorCode>5</ErrorCode>",expected:"ambiguous")
    try classify(cmd + "<CB_Format_Type>CB_Format_File</CB_Format_Type>",expected:"ambiguous")
    try classify("<!DOCTYPE x>" + cmd,expected:"unsupported")
    try classify("<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>",expected:"clipboard")
    print("PASS clipboard file control classification and privacy")
}

func clipboardFileTests() throws {
    try offerXMLTests()
    let root = URL(fileURLWithPath:"/private/tmp").appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? FileManager.default.removeItem(at:root) }
    let url = root.appendingPathComponent("PrivateCanary+1.zip")
    let bytes = [UInt8](repeating:0xab,count:Transfer.chunkSize+123)
    try Data(bytes).write(to:url)
    let item = NSPasteboardItem()
    precondition(item.setString(url.absoluteString,forType:.fileURL))
    let source = try FinderCopy.extract([item],types:[.fileURL],filenames:{nil})
    func snapshot(approve: Bool) throws -> SelectedFile? {
        let job = PendingSnapshot(source)
        defer { job.decide(false) }
        let end = ProcessInfo.processInfo.systemUptime + 10
        var asked = false
        while ProcessInfo.processInfo.systemUptime < end {
            switch job.current() {
            case .asking(let size):
                precondition(!asked && size == bytes.count)
                asked = true
                job.decide(approve)
            case .cancelled: precondition(asked && !approve); return nil
            case .done(let file): precondition(asked && approve); return file
            default: Thread.sleep(forTimeInterval:0.001)
            }
        }
        throw TrialError.timeout
    }
    _ = try snapshot(approve:false)
    let file = try snapshot(approve:true)!
    for mode in FileFlow.allCases {
        let link = try MixedPeer(.paused)
        link.fileTest = mode
        link.base.beats.horizon = 610000
        let board = link.board
        board.fixture = file
        board.decline = mode == .decline || mode == .changed
        board.waiting = mode == .pause || mode == .changed
        defer { if let url = board.published { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) } }
        let sync = TextSyncLink(port:board,state:link.control,pipeStatus:{0},files:board)
        let files = sync.files!
        var trace = [String]()
        do {
            _ = try monitor(link,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:link.base.status),
                            holdAfterLogin:true,sync:sync,report:{trace.append($0)})
            precondition(mode != .forged && mode != .controlForged && mode != .cancelOffer)
        } catch FileStop.cancelled {
            precondition(mode == .cancelOffer && link.fileWrites == 1)
        } catch FileStop.reference { precondition((mode == .forged || mode == .controlForged) && link.fileWrites == 1) }
        precondition(!files.busy && !sync.endpoint.enabled && link.base.cleaned && link.pending == nil)
        precondition(!trace.joined().contains("PrivateCanary") && board.offers == 1)
        if mode == .alternate {
            precondition(trace.contains("FILE_PASTE_READY seconds=120") && trace.contains("WINDOWS_FILE_WRITTEN"))
            let rows = ClipboardCountRows(sync)
            precondition(rows.toWindows.hasSuffix("檔案 1") && rows.toMac.hasSuffix("檔案 1"))
        }
        if mode.waitingTest {
            let idleDownload = trace.contains("Sync IN route=nonXML command=download")
            print("Waiting file",mode,"idleDownload",idleDownload,"writes",link.fileWrites,"bytes",link.fileBytes.count)
            fflush(stdout)
            if mode == .control {
                precondition(!idleDownload && trace.contains("Selected file request validated"),"download lost after control")
                precondition(trace.contains("Clipboard file stage=waiting keep=control"))
            } else if mode != .controlForged && mode != .cancelOffer {
                precondition(link.fileWrites == 1 && idleDownload == (mode != .localChange) && !trace.contains("Selected file request validated"))
            }
        }
        if mode == .localChange {
            precondition(trace.contains("Clipboard file stage=waiting clear=localChange") && link.texts.last == "newer")
        }
        if mode == .expired { precondition(trace.contains("Clipboard file paste expired")) }
        if mode == .newCopy { precondition(trace.contains("Clipboard file stage=waiting clear=clipboard")) }
        if mode == .invalidXML { precondition(trace.contains("Clipboard file stage=waiting clear=invalid")) }
        let normalExit = ![FileFlow.pause,.forged,.controlForged,.cancelOffer].contains(mode)
        precondition(link.logouts == (normalExit ? 1 : 0) && board.checks == link.fileWrites + link.logouts)
        if normalExit {
            precondition(sync.logout?.result == .acknowledged && sync.logout?.finished == true)
        } else { precondition(sync.logout == nil) }
        if mode == .alternate || mode == .invalid || mode == .control {
            precondition(link.fileBytes == bytes && files.sent == 1 && link.fileWrites == FileLayout(size:bytes.count).frames+3)
        } else { precondition(link.fileBytes.isEmpty && files.sent == 0) }
        if mode == .alternate {
            let content = try Data(contentsOf:board.published!)
            precondition(Array(content) == link.remoteBytes && files.applied == 1 && board.approvals == 1)
            precondition(sync.images?.sent == 1 && sync.images?.applied == 1 && sync.applied == 1)
            precondition(link.texts == [PlainText.fixture,"after600"] && link.now >= 605)
        } else {
            precondition(board.published == nil && files.applied == 0)
            precondition(board.approvals == (mode == .decline || mode == .changed ? 1 : 0))
        }
        if mode == .changed { precondition(link.texts == [PlainText.fixture,"newer"] && link.fileWrites == 0) }
        if mode == .invalid || mode == .decline { precondition(sync.images?.applied == 1 && sync.applied == 1) }
        print("PASS clipboard files",mode,"sent",files.sent,"applied",files.applied,"fileChecks",link.fileWrites,"logouts",link.logouts)
    }
}

// Stop with an actual pending Pipe 1 clipboard frame, not a synthetic busy flag.
func busyStopTests() throws {
    for text in [true,false] {
        let peer = try MixedPeer(.stopWrite)
        peer.stopOnText = text
        let sync = TextSyncLink(port:peer.board,state:peer.control,pipeStatus:{0},files:peer.board)
        _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                        login:LoginProbe(peerFirst:true,status:peer.base.status),
                        holdAfterLogin:true,sync:sync)
        precondition(sync.logout?.result == .skipped && peer.logouts == 0 && peer.board.checks == 0)
        precondition(peer.cancels == 1 && peer.pending == nil && peer.base.cleaned && !sync.writing)
        precondition(peer.texts.count == (text ? 1 : 0))
        print("PASS resident stop with pending",text ? "text" : "image")
    }
}
