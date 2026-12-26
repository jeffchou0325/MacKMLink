import AppKit

private enum ImageCase: CaseIterable {
    case xmlFollowup, followup, heartbeatLoss, slowBatch
    case bitmap, original, both, invalidBatch, omittedDestination, littleEndian, windowsObserved, windowsBitmap, windowsDifference, windowsBoth, windowsInvalidBatch, cancelled, noRequest, stalled, shortWrite, refused, denied, replay
}

private final class ImageMock: Transport {
    let base: DuplexMock
    let mode: ImageCase
    var now: TimeInterval { base.now }
    var expectedScreenshot: Raster?
    var writing: OperationSlot?
    var request: [UInt8]?
    var writes = 0, requests = 0, finished = false
    var chunks = [UInt32:[UInt8]]()
    var completedAt: TimeInterval?
    var submittedAt: TimeInterval = 0
    var noticeAt: TimeInterval = 0
    var nextSerial = 3
    var nextMessage = 3
    var keys: [ImageKey] {
        if [.both,.invalidBatch,.windowsBoth,.windowsInvalidBatch].contains(mode) { return [.macBitmap,.macOriginal] }
        return mode == .original ? [.macOriginal] : [.macBitmap]
    }
    init(_ mode: ImageCase, realtime: Bool) throws {
        self.mode = mode
        base = try DuplexMock(mode == .denied ? .denied60 : .windows60, realtime:realtime,peerFirst:true)
        base.beats.horizon = 200000
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && writing != nil { writing = nil } else { base.cancel(pipe) }
    }
    fileprivate func makeRequest(_ payload: [UInt8]) throws -> [UInt8] {
        // Read the generated notice like a peer; no access to the sender's object table.
        let xml = String(decoding:payload.dropFirst(5),as:UTF8.self)
        let windows = [.windowsObserved,.windowsDifference,.windowsBitmap,.windowsBoth,.windowsInvalidBatch].contains(mode)
        var body: [UInt8] = windows ? [16,71,0,0,0,UInt8(keys.count),0] : [16,0,0,0,71,0,UInt8(keys.count)]
        for (index,key) in keys.enumerated() {
            let name = key == .macBitmap ? "CP_Content_Bitmap_ImageFile" : "CP_Content_ImageFile"
            guard let start = xml.range(of:"<"+name+">"), let end = xml.range(of:"</"+name+">") else {
                throw ImageProblem.notice
            }
            var ref = try PlainText.decodeContent(String(xml[start.upperBound..<end.lowerBound]))
            if mode == .windowsObserved {
                let normalized = ref.replacingOccurrences(of:"\\",with:"/")
                let path = Array(normalized.data(using:.utf16LittleEndian)!)
                precondition(path.count == 114 && normalized.hasPrefix("//KM-"))
                body += [41,0,0,0,114,0] + path
                continue
            }
            if windows && key == .macBitmap {
                precondition(ref.first == "/")
                ref.removeFirst()
                if mode == .windowsDifference {
                    ref = ref.replacingOccurrences(of:"\\",with:"/").replacingOccurrences(of:"CBBitmap",with:"cbbitmap")
                }
            }
            if [.invalidBatch,.windowsInvalidBatch].contains(mode) && index == 1 { ref = "unadvertised" }
            if windows {
                let path = Array(ref.data(using:.utf16LittleEndian)!) + [0,0]
                body += [UInt8(41+index),0,0,0,UInt8(path.count),0] + path
                continue
            }
            let path = Array(ref.data(using:.utf16BigEndian)!) + [0,0]
            body += [0,0,0,UInt8(41+index),0,UInt8(path.count)] + path + [0,0]
        }
        if mode == .omittedDestination { body.removeLast(2) }
        if mode == .littleEndian {
            body = [16,71,0,0,0,1,0,41,0,0,0,body[12],0] + Array(body.dropFirst(13))
            body.removeLast(2)
        }
        return try Fragment(serial: 9,message:9,index:0,count:1,payload:body).encoded()
    }
    func submit(_ slot: OperationSlot) throws {
        guard slot.pipe == 1, base.sent == 2 else { try base.submit(slot); return }
        precondition(writing == nil && base.received == 3)
        let frame = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity)))
        precondition(frame.serial == nextSerial && frame.message == nextMessage)
        nextSerial += 1
        if frame.index+1 == frame.count { nextMessage += 1 }
        writes += 1
        let p = frame.payload
        if writes == 1 {
            precondition(p[0] == 0x39 && frame.count == 1)
            request = try makeRequest(p)
        } else if writes == 2 {
            precondition(requests == 1 && p.count == 34 && p.prefix(7).elementsEqual([161,16,0,0,0,0,71]))
        } else if frame.index == 0 && p[0] == 0xa7 {
            precondition(p == [167,0,0,0,71] && chunks.count == keys.count)
            let expected = try expectedScreenshot ?? screenshot(517,257)
            for (i,key) in keys.enumerated() {
                let data = chunks[UInt32(i+5)]!
                precondition(data.prefix(13).elementsEqual([163,0,0,0,UInt8(41+i),0,0,0,1,0,0,0,1]))
                let bytes = Array(data.dropFirst(17))
                precondition(data[13..<17].reduce(0){ ($0 << 8) | Int($1) } == bytes.count)
                let image = try Raster.imageIO(bytes)
                precondition(image == expected)
                if key == .macBitmap {
                    let row = (expected.width*3+3) & ~3
                    precondition(bytes.count == 54+row*expected.height && bytes.starts(with:[66,77]))
                    precondition(bytes[22..<26].reversed().reduce(0){ ($0 << 8) | Int($1) } == expected.height)
                    precondition(bytes[26..<30].elementsEqual([1,0,24,0]))
                    if expectedScreenshot == nil { precondition(bytes.count == 398918) }
                }
            }
            finished = true
        } else { chunks[frame.message,default:[]] += p }
        precondition(completedAt == nil)
        submittedAt = now
        writing = slot
    }
    func poll() {
        base.poll()
        if let op = writing {
            if writes == 3 && mode == .stalled { return }
            if mode == .slowBatch && writes > 1 && now - submittedAt < 5 { return }
            if writes == 1 { noticeAt = now }
            if finished {
                completedAt = now
                if mode == .heartbeatLoss { base.beats.nextIn = 130000 }
            }
            op.callbackTime = now
            op.result = (0,mode == .shortWrite && writes == 3 ? 15 : op.capacity)
            writing = nil
        }
        guard let slot = base.read, let request, mode != .noRequest else { return }
        let bytes: [UInt8]
        if requests == 0 {
            if mode == .slowBatch && now - noticeAt < 17 { return }
            bytes = request
        } else if let completedAt, mode == .xmlFollowup {
            let body: String
            switch requests {
            case 1: body = "<NP_Cmd>Cmd_Check_Bridge_Block_Status</NP_Cmd>"
            case 2: body = "<NP_Cmd>Cmd_Replay_Bridge_Block_Status</NP_Cmd><Param_Sync_Running_Info><OTIMSG><Param_Remote_Bridge_Blocked>1</Param_Remote_Bridge_Blocked></OTIMSG></Param_Sync_Running_Info>"
            case 3: body = "<NP_Cmd>Cmd_Delete_Src_Temp_File</NP_Cmd><Param_Temp_File_Path_Unicode>PrivateCanary</Param_Temp_File_Path_Unicode>"
            case 4:
                guard now - completedAt >= 119 else { return }
                body = "<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd><ErrorCode>5</ErrorCode><Param_Clipboard_Info_2><OTIMSG><CP_Content_Text>PrivateCanary</CP_Content_Text></OTIMSG></Param_Clipboard_Info_2>"
            default: return
            }
            let xml = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>" + body + "</OTIMSG></ExtraXmlParam>"
            let n = xml.utf8.count
            let header: [UInt8] = [57,UInt8(truncatingIfNeeded:n),UInt8(n >> 8),0,0]
            let seq = UInt32(requests+9)
            bytes = try! Fragment(serial:seq,message:seq,index:0,count:1,payload:header + Array(xml.utf8)).encoded()
        } else if let completedAt, mode == .followup || mode == .heartbeatLoss {
            let elapsed = now - completedAt
            var payload: [UInt8]
            var index: UInt32 = 0
            switch requests {
            case 1: payload = [0xa1,0x10,1,71,0,0,0,5,0,0,0] + Array("PrivateCanary".utf8)
            case 2: payload = [0x11,71,0,0,0]
            case 3: payload = [0xa1,0x10]
            case 4: payload = [0x39] + Array("PrivateCanary".utf8)
            case 5: payload = [0xa1,0x10,1]; index = 1
            case 6: payload = [0x10]
            case 7: payload = [0xa1,0x10,0]
            case 8:
                guard elapsed >= (mode == .heartbeatLoss ? 8 : 29) else { return }
                payload = [0xa1,0xa7,0,71,0,0,0,0,0,0,0]
            default: return
            }
            let serial = UInt32(requests+9)
            var packet = try! Fragment(serial:serial,message:serial,index:index,count:index+1,payload:payload).encoded()
            if requests == 7 { packet[0] ^= 1 }
            bytes = packet
        }
        else if requests == 1 && mode == .cancelled {
            bytes = try! Fragment(serial:10,message:10,index:0,count:1,payload:[17,0,0,0,71]).encoded()
        } else if requests == 1 && mode == .replay { bytes = request }
        else { return }
        if completedAt == nil { precondition(slot.watchDownload) }
        bytes.withUnsafeBufferPointer { slot.buffer.update(from:$0.baseAddress!,count:$0.count) }
        slot.callbackTime = now
        slot.result = (0,slot.capacity)
        requests += 1
        base.read = nil
    }
}

private func runImageTrial(_ mode: ImageCase, realtime: Bool = false, capture: (FixedOffer,Raster)? = nil) throws {
    let control = MockControl(.slow)
    var mock: ImageMock?
    var log = [String]()
    var cueTime: TimeInterval?
    func report(_ line: String) {
        if line == "IMAGE_PASTE_READY seconds=120" {
            precondition(cueTime == nil && mock?.completedAt != nil && mock?.writing == nil)
            precondition(log.last?.hasPrefix("Image write completed frame=") == true)
            cueTime = mock!.now
            if !realtime { precondition(cueTime == mock!.completedAt) }
        }
        log.append(line)
        if realtime { print(line) }
    }
    do {
        try withReadyControl(control, guardVendor: {}, sleep: {
            control.delays.append($0)
            if realtime { Thread.sleep(forTimeInterval:$0) }
        }, report:report) {
            let link = try ImageMock(mode,realtime:realtime)
            link.expectedScreenshot = capture?.1
            mock = link
            let probe = LoginProbe(peerFirst:true,status:link.base.status)
            let timeline = ImageTimeline(start:link.now, utcStart:Date(timeIntervalSince1970:1767225600))
            let image = FixedImageLink(status:{ mode == .refused ? -1 : 0 }, timeline:timeline, prepared:capture?.0)
            _ = try monitor(link,dataRead:true,outStatus:{0},activityMode:true,login:probe,
                            holdAfterLogin:true,image:image,report:report)
            let elapsed = link.now - link.completedAt!
            precondition(elapsed >= 120 && (realtime || elapsed < 120.05))
            precondition(cueTime != nil && link.base.beats.writes.last! >= Int((link.completedAt! + 119)*1000))
            precondition(log.contains { $0.hasPrefix("Image observation complete seconds=120") })
            let finalWrites = log.filter { $0.contains("event=finalWrite ") }
            precondition(finalWrites.count == 1 && log.contains { $0.contains("event=notice utcMs=") })
            if !realtime { precondition(finalWrites[0].hasSuffix(timeline.stamp(link.completedAt!))) }
            precondition(log.filter { $0.hasPrefix("Image IN ") }.allSatisfy { $0.contains(" utcMs=") && $0.contains(" trialMs=") })
            if mode == .slowBatch { precondition(link.now - link.noticeAt > 150) }
            if mode == .xmlFollowup {
                let post = log.filter { $0.hasPrefix("Image IN phase=post") }
                precondition(link.writes == 5 && post.count == 4)
                precondition(post[0].hasSuffix("label=Cmd_Check_Bridge_Block_Status"))
                precondition(post[1].hasSuffix("label=Cmd_Replay_Bridge_Block_Status blocked=1"))
                precondition(post[2].hasSuffix("label=Cmd_Delete_Src_Temp_File"))
                precondition(post[3].contains("elapsedMs=119") && post[3].hasSuffix("label=Cmd_Transfer_Clipboard errorCode=0x00000005"))
                precondition(!log.joined().contains("CP_Content_Text") && !log.joined().contains("Param_Temp_File_Path_Unicode"))
            } else if mode == .followup {
                let post = log.filter { $0.hasPrefix("Image IN phase=post") }
                precondition(link.writes == 5 && post.count == 8)
                precondition(post[0].contains("elapsedMs=0") && post[0].contains("request=0x10 result=1 sessionLE=71 errorLE=0x00000005"))
                precondition(post[1].contains("kind=cancel"))
                precondition(post[2].contains("response=truncated") && !post[2].contains("errorLE"))
                precondition(post[3].contains("kind=XML"))
                precondition(post[4].contains("continuation") && !post[4].contains("command="))
                precondition(post[5].contains("kind=download"))
                precondition(post[6].contains("headerMatch=false") && !post[6].contains("result="))
                precondition(post[7].contains("elapsedMs=29") && post[7].contains("request=0xA7 result=0"))
            } else { precondition(log.contains { $0.contains("seconds=120 frames=0") }) }
            precondition([.xmlFollowup,.followup,.slowBatch,.bitmap,.original,.both,.windowsObserved,.windowsBitmap,.windowsBoth].contains(mode) && link.finished)
            if mode == .windowsObserved {
                precondition(log.contains("Download order=LE sourceBytes=114 encodingHint=UTF16LE token=LE-bitmap-forward-no-nul"))
                precondition(log.contains("Download destination=absent remaining=0 last=true"))
                precondition(!log.contains { $0.hasPrefix("Download diff") })
            }
            if mode == .windowsBitmap || mode == .windowsBoth {
                precondition(log.contains { $0.contains("order=LE sourceBytes=114 encodingHint=UTF16LE token=LE-bitmap-no-leading-slash") })
                precondition(log.contains("Download destination=absent remaining=0 last=true"))
            }
        }
    } catch LoginFailure.rejected(1) { precondition(mode == .denied && mock?.writes == 0) }
      catch MonitorFailure.receiveGap {
          precondition(mode == .heartbeatLoss && mock?.requests == 9)
          precondition(log.contains { $0.hasPrefix("warning pipe=4") })
          precondition(!log.contains { $0.contains("Image observation complete") })
      }
      catch OfferFailure.invalidRequest {
          precondition(mock?.writes == 1)
          let fields: [ImageCase:String] = [.invalidBatch:"file[1].sourceToken",
              .omittedDestination:"file[0].destinationLength.truncated", .littleEndian:"file[0].sourceToken",
              .windowsDifference:"file[0].sourceToken", .windowsInvalidBatch:"file[1].sourceToken"]
          precondition(log.contains("Download rejected field=" + fields[mode]!))
          if mode == .windowsDifference {
              precondition(log.contains("Download diff trailingNUL=1 leading=forward marker=exact uuid=exact separator=forward bitmap=caseOnly original=lengthMismatch"))
              precondition(log.contains { $0.contains("order=LE sourceBytes=114 encodingHint=UTF16LE token=none") })
          }
          if mode == .littleEndian {
              precondition(log.contains { $0.contains("sessionLE=71 countLE=1") })
              precondition(log.contains { $0.contains("order=LE") && $0.contains("token=BE-terminated") })
          }
          if mode == .omittedDestination { precondition(log.contains("Download destination=absent")) }
      }
      catch OfferFailure.cancelled { precondition(mode == .cancelled && mock?.writes == 2) }
      catch OfferFailure.repeated { precondition(mode == .replay && mock?.writes == 2) }
      catch OfferFailure.expired { precondition(mode == .noRequest && mock?.writes == 1) }
      catch OfferFailure.writeTimeout { precondition(mode == .stalled && mock?.writes == 3) }
      catch TrialError.shortTransfer { precondition(mode == .shortWrite && mock?.writes == 3) }
      catch TrialError.usb("pipe 1 image",-1) { precondition(mode == .refused && mock?.writes == 0) }
    precondition((cueTime != nil) == (mock?.completedAt != nil))
    precondition(control.closes == 1 && mock?.writing == nil && mock?.base.cleaned == true)
    for token in ["PrivateCanary","CBContent.tmp","CBBitmapContent.tmp","unadvertised","frame IN","XML kind"] {
        precondition(!log.joined().contains(token))
    }
}

func simulateMacScreenshot() throws {
    for (type,mode,w,h) in [("public.png",ImageCase.windowsObserved,801,503),
                            ("public.tiff",.windowsBoth,801,503),("public.png",.windowsBoth,2090,1292)] {
        let expected = try screenshot(w,h)
        let encoded = Data(try expected.encoded(as:type))
        let item = NSPasteboardItem()
        precondition(item.setData(encoded,forType:.init(type)))
        let offer = try MacScreenshot.prepare(baseline:10,revision:{11},load:{
            try MacScreenshot.read([item],boardTypes:item.types,report:{ print($0) })
        },confirm:{ $0 == expected },report:{ print($0) })
        try runImageTrial(mode,capture:(offer,expected))
        precondition(offer.completed && offer.closed)
        print("Synthetic Mac screenshot",type,"\(w)x\(h): Windows pixel match, positive 24-bit BMP, one paste cue")
    }
}

private func screenshotInputTests() throws {
    let fixture = try screenshot(19,41)
    func reject(_ expected: ScreenshotFailure, _ body: () throws -> Void) throws {
        do { try body(); preconditionFailure("unexpected screenshot acceptance") }
        catch let failure as ScreenshotFailure { precondition(failure == expected) }
    }
    try reject(.timeout) {
        _ = try MacScreenshot.prepare(baseline:1,revision:{1},load:{ fatalError() },confirm:{ _ in fatalError() })
    }
    try reject(.cancelled) {
        _ = try MacScreenshot.prepare(baseline:1,revision:{2},load:{fixture},confirm:{ _ in false })
    }
    var revision = 2
    try reject(.changed) {
        _ = try MacScreenshot.prepare(baseline:1,revision:{revision},load:{revision += 1; return fixture},
                                      confirm:{ _ in fatalError() })
    }
    try reject(.changed) {
        _ = try MacScreenshot.prepare(baseline:1,revision:{revision},load:{fixture},
                                      confirm:{ _ in revision += 1; return true })
    }
    let item = NSPasteboardItem()
    let png = Data(try fixture.encoded(as:"public.png"))
    precondition(item.setData(png,forType:.png))
    try reject(.unsupported) { _ = try MacScreenshot.read([],boardTypes:[]) }
    try reject(.unsupported) { _ = try MacScreenshot.read([item,item],boardTypes:[]) }
    try reject(.unsupported) { _ = try MacScreenshot.read([item],boardTypes:[.fileURL]) }
    for blocked in ["public.file-url","NSFilenamesPboardType","org.nspasteboard.ConcealedType",
                    "org.nspasteboard.TransientType","NSPboardTypeSKM","public.url"] {
        try reject(.unsupported) { _ = try MacScreenshot.select(["public.png",blocked]) }
    }
    try reject(.unsupported) { _ = try MacScreenshot.select(["public.utf8-plain-text"]) }
    try reject(.unsupported) { _ = try MacScreenshot.decode(Data([1,2]),type:"public.png") }
    try reject(.unsupported) {
        _ = try MacScreenshot.decode(Data(try fixture.encoded(as:"public.png")),type:"public.tiff")
    }
    func diagnose(_ data: Data, _ type: String, _ reason: String, _ fields: String) throws {
        var log = [String]()
        let result: Raster?
        do {
            result = try MacScreenshot.decode(data,type:type,report:{ log.append($0) })
        } catch ScreenshotFailure.tooLarge { result = nil }
        precondition((reason == "accepted") == (result != nil))
        precondition(log.count == 1 && log[0].contains("reason=\(reason) ") &&
            log[0].contains("inputBytes=\(data.count) ") && log[0].contains(fields))
        precondition(!log[0].contains("PrivateCanary"))
        print("Synthetic",log[0])
    }
    try diagnose(Data(),"public.png","empty","dimensions=unknown")
    var oversized = Data(count:Transfer.chunkSize+1)
    oversized.replaceSubrange(0..<8,with:[73,73,42,0,255,255,255,255])
    try diagnose(oversized,"public.tiff","inputLimit","dimensions=unknown")
    try diagnose(oversized,"PrivateCanary","inputLimit","format=other")
    for (w,h) in [(400,300),(800,600),(1024,600),(2048,1200),(2048,1024),(2049,1024),(2560,1440)] {
        let n = w*h*4
        let raster = try Raster(w,h,[UInt8](repeating:255,count:n))
        let encoded = Data(try raster.encoded(as:"public.png"))
        let fields = "width=\(w) height=\(h) rgbaBytes=\(n) rgbaExceedsWireLimit=\(n > Transfer.chunkSize)"
        try diagnose(encoded,"public.png",w == 2560 ? "bmpLimit" : "accepted",fields)
        if w == 800 {
            for type in ["public.png","public.tiff"] {
                var big = Data(try raster.encoded(as:type))
                big.append(Data(count:Transfer.chunkSize+1-big.count))
                try diagnose(big,type,"inputLimit",fields)
            }
        }
        if n == Transfer.chunkSize {
            var outputs = [String]()
            let offer = try FixedOffer(raster:raster,report:{ outputs.append($0) })
            defer { offer.close() }
            precondition(outputs.contains("Image capture tiff=opaqueRGB"))
            var alpha = raster.rgba
            alpha[alpha.count-1] = 254
            do {
                _ = try FixedOffer(raster:Raster(w,h,alpha))
                preconditionFailure("non-opaque TIFF unexpectedly accepted")
            } catch ImageProblem.size {}
            print("PASS opaque TIFF fallback and non-opaque rejection")
        }
    }
    print("PASS screenshot input: stale, cancellation, revision race, sensitive types, invalid and oversized images")
    try simulateMacScreenshot()
}

func imageTrialTests() throws {
    try screenshotInputTests()
    // Shared synthetic Windows fixture. Neither PC needs an actual clipboard.
    let timeline = ImageTimeline(start:123.125, utcStart:Date(timeIntervalSince1970:1767225600))
    precondition(timeline.stamp(125.125) == "utcMs=1767225602000 trialMs=2000")
    precondition(timeline.stamp(125.162) == "utcMs=1767225602037 trialMs=2037")
    precondition(timeline.stamp(126.625) == "utcMs=1767225603500 trialMs=3500")
    print("PASS image UTC timeline +37 ms / +1500 ms")
    for mode in ImageCase.allCases {
        try runImageTrial(mode)
        print("PASS image",mode)
    }
    print("Offline image transfer:",ImageCase.allCases.count,"passed. No device or pasteboard access.")
}
func simulateImageTrial() throws {
    try runImageTrial(.windowsObserved,realtime:true)
    print("Synthetic bitmap transfer only. No device or pasteboard access.")
}


func mixedImageRequest(_ payload: [UInt8]) throws -> [UInt8] {
    try ImageMock(.windowsObserved,realtime:false).makeRequest(payload)
}
