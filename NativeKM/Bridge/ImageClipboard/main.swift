import Foundation

// Only programmatic fixtures. No input file, app launch, screen capture, USB or pasteboard.
guard CommandLine.arguments.count == 1 else { print("Synthetic fixtures only"); exit(2) }
var passed = 0
func check(_ ok: Bool, _ label: String) {
    guard ok else { print("FAIL",label); exit(1) }
    passed += 1
}
func reject(_ label: String, _ work: () throws -> Void) {
    do { try work(); check(false,label) }
    catch is ImageProblem { passed += 1 }
    catch is WireError { passed += 1 }
    catch { check(false,label) }
}

func wrap(_ payload: [UInt8]) throws -> [UInt8] {
    try Fragment(serial: 3,message: 3,index: 0,count: 1,payload: payload).encoded()
}
func exchange(_ direction: ImageNotice, _ files: [ImageKey:[UInt8]]) throws -> [ImageKey:[UInt8]] {
    var peer = MemoryPeer(files)
    let notice = try wrap(direction.command())
    let parsed = try ImageNotice.parse(notice)
    check(parsed == direction, "notice direction")
    let label = notice.withUnsafeBufferPointer(LoginProbe.inspectPeer)
    check(label.xml == "HookAppService inner=Cmd_Transfer_Clipboard fragment", "existing XML classifier")
    do { _ = try PlainText.decode(notice); check(false,"image treated as text") }
    catch is TextError { passed += 1 }
    var received = [ImageKey:[UInt8]]()
    for key in parsed.keys {
        let request = try wrap(Transfer.request(key))
        let bytes = try peer.fetch(request, allowed: key)
        check(bytes == files[key], "byte preservation")
        received[key] = bytes
        reject("stale reference") { _ = try peer.fetch(request, allowed:key) }
    }
    check(peer.empty,"session objects consumed")
    print("Synthetic", direction, "objects",received.count,"frames",peer.parts)
    return received
}

func run() throws {
    let desktop = try screenshot(517,257)
    let png = try desktop.encoded(as:"public.png")
    let source = try Raster.imageIO(png)
    check(source == desktop,"PNG reference")
    let bmp = try Bitmap.encode(source,topDown:false)
    let tiff = try source.encoded(as:"public.tiff")
    let mac = try exchange(.mac,[.macBitmap:bmp,.macOriginal:tiff])
    check(try Raster.imageIO(mac[.macOriginal]!) == desktop,"Mac TIFF")
    check(try Bitmap.decode(mac[.macBitmap]!) == desktop,"Mac BMP")
    check(try Raster.imageIO(bmp) == desktop,"independent BMP decoder")
    let win = try exchange(.windows,[.windowsBitmap:Bitmap.encode(desktop,topDown:false)])
    let imported = try Bitmap.decode(win[.windowsBitmap]!)
    check(imported == desktop,"bottom-up Windows import")
    check(try Raster.imageIO(imported.encoded(as:"public.tiff")) == desktop,"Windows to TIFF")
    check(try Raster.imageIO(imported.encoded(as:"public.png")) == desktop,"Windows to PNG")

    // Hand-built 2x2 DIB, BGR, bottom row first, two nonzero padding bytes per row.
    let dib: [UInt8] = [40,0,0,0, 2,0,0,0, 2,0,0,0, 1,0,24,0] + [UInt8](repeating:0,count:24)
        + [255,0,0, 255,255,255, 17,18, 0,0,255, 0,255,0, 19,20]
    let expected: [UInt8] = [255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,255,255]
    check(try Bitmap.decode(dib).rgba == expected,"independent DIB fixture")
    for width in 1...4 {
        let pattern = try screenshot(width,57)
        for depth in [24,32] {
            for topDown in [false,true] {
                for raw in [false,true] {
                    let file = try Bitmap.encode(pattern,topDown:topDown,dib:raw,bits:depth)
                    check(try Bitmap.decode(file) == pattern,"stride, depth, orientation and header")
                }
            }
        }
    }
    let transparent = try Raster(3,1,[0,0,0,0, 255,0,0,128, 0,0,255,255])
    for type in ["public.png","public.tiff"] {
        let image = try Raster.imageIO(transparent.encoded(as:type))
        check(image == transparent, "alpha "+type)
    }
    let flat = try Bitmap.decode(Bitmap.encode(transparent,topDown:true))
    check(flat.rgba == [255,255,255,255,255,127,127,255,0,0,255,255],"white matte")

    let large = try screenshot(2049,1081)
    let largeDIB = try Bitmap.encode(large,topDown:false,dib:true,bits:32)
    check(largeDIB.count > Transfer.chunkSize,"cross 8 MiB boundary")
    let rebuilt = try exchange(.windows,[.windowsBitmap:largeDIB])
    check(try Bitmap.decode(rebuilt[.windowsBitmap]!) == large,"multi-chunk pixel identity")

    for (i,v) in [(0,255),(2,1),(10,53),(14,108),(26,2),(28,8),(30,1),(46,2)] {
        var invalid = bmp
        invalid[i] = UInt8(v)
        reject("invalid header") { _ = try Bitmap.decode(invalid) }
    }
    for i in [4,8] {
        var invalid = dib
        invalid.replaceSubrange(i..<(i+4),with: [0,0,0,128])
        reject("dimension cap") { _ = try Bitmap.decode(invalid) }
    }
    reject("truncated") { _ = try Bitmap.decode(Array(dib.dropLast())) }
    reject("short") { _ = try Bitmap.decode([66,77]) }
    let frames = try Transfer.encode(bmp,key:.macBitmap)
    check(frames.count == 2,"multi-frame BMP")
    for broken in [[frames[0]], [frames[1]], [frames[0],frames[0]], []] {
        reject("missing or duplicate") { _ = try Transfer.assemble(broken,key:.macBitmap) }
    }
    reject("session mismatch") { _ = try Transfer.assemble(frames,key:.windowsBitmap) }
    for offset in [0,20,24,28,32,36,262143] {
        var tampered = frames
        tampered[0][offset] ^= 1
        reject("corrupt transfer header") { _ = try Transfer.assemble(tampered,key:.macBitmap) }
    }
    var peer = MemoryPeer([.macBitmap:bmp])
    var request = Transfer.request(.macBitmap)
    check(request.prefix(11).elementsEqual([16,0,0,0,1,0,1,0,0,0,12]), "single file request")
    check(request[13..<17].elementsEqual([0,47,0,92]), "UTF16BE locator")
    check(request.suffix(4).allSatisfy { $0 == 0 }, "terminator and zero destination")
    check(request.count == 15 + Int(request[11])*256 + Int(request[12]), "locator byte count")
    let response = try Fragment.parse(frames[0]).payload
    check(response.prefix(13).elementsEqual([163,0,0,0,12,0,0,0,1,0,0,0,1]), "file data header")
    check(response[13..<17].reduce(0) { $0*256 + Int($1) } == bmp.count, "big endian length")
    request[13] ^= 1
    reject("unregistered reference") { _ = try peer.fetch(wrap(request),allowed:.macBitmap) }
    var notification = try ImageNotice.windows.command()
    notification[5] ^= 1
    reject("bad wrapper") { _ = try ImageNotice.parse(wrap(notification)) }
    let original = try ImageNotice.windows.command()
    var forged = original
    let key = Array(try PlainText.content(ImageKey.windowsBitmap.token).utf8)
    let index = (5...(original.count-key.count)).first { original[$0...].starts(with:key) }!
    forged[index] ^= 1
    reject("different bitmap token") { _ = try ImageNotice.parse(wrap(forged)) }
    print("Offline image checks passed:",passed,"large DIB bytes:",largeDIB.count)
}

do { try run() } catch { print("FAIL",error); exit(1) }

func boardTests() throws {
    let before = passed
    var mac = ImageBoard(.mac), windows = ImageBoard(.windows)
    let first = try screenshot(517,257)
    let second = try screenshot(259,143)
    mac.copyGenerated(first)
    guard var outbound = try mac.takeOffer() else { throw ImageProblem.session }
    try outbound.consume(into:&windows)
    check(windows.current == first, "Mac to Windows image board")
    check(outbound.released, "release Mac virtual files")
    check(try windows.takeOffer() == nil, "no Windows echo")
    reject("expired offer") { try outbound.consume(into:&windows) }
    windows.copyGenerated(second)
    guard var inbound = try windows.takeOffer() else { throw ImageProblem.session }
    try inbound.consume(into:&mac)
    check(mac.current == second, "Windows to Mac image board")
    check(inbound.released, "release Windows virtual files")
    check(try mac.takeOffer() == nil, "no Mac echo")
    let expected = mac.current
    reject("truncated bitmap") { try mac.receive(inbound.notification) { _,_ in [66,77] } }
    check(mac.current == expected, "preserve on bad bitmap")
    reject("failed download") { try mac.receive(inbound.notification) { _,_ in throw ImageProblem.session } }
    check(mac.current == expected, "preserve on failed download")
    reject("self delivery") { try mac.receive(outbound.notification) { _,_ in fatalError("unexpected fetch") } }
    mac.copyGenerated(first)
    reject("pending local copy") { try mac.receive(inbound.notification) { _,_ in fatalError("unexpected fetch") } }
    check(mac.current == first, "local copy protected")
    let alpha = try Raster(2,1,[255,0,0,128,0,0,0,0])
    mac.copyGenerated(alpha)
    guard var alphaOffer = try mac.takeOffer() else { throw ImageProblem.session }
    try alphaOffer.consume(into:&windows)
    check(windows.current?.rgba == [255,127,127,255,255,255,255,255], "opaque Windows preview")
    check(mac.current == alpha, "preserve original alpha")
    print("Offline clipboard flow checks passed:",passed-before,"total:",passed)
}
do { try boardTests() } catch { print("FAIL",error); exit(1) }

// Fixed offer accepts only exact virtual locators from this one invocation.
func negativeOfferTests() throws {
    let before = passed
    let other = UUID()
    for mode in ["stale","windows","traversal","absolute","empty","badID","trailing","wrongEndian",
                 "destination","duplicate","privateDest","shortSource","shortDest","noDest","zeroSession","noID","badHeader","truncated","beforeNotify","expired","delete","cancel"] {
        let offer = try FixedOffer()
        let first = try offer.next(at:0)!
        let notice = try ImageNotice.parse(first.bytes,scope:offer.scope)
        check(notice == .mac,"scoped notice")
        if mode != "beforeNotify" { try offer.written(bytes:Fragment.frameSize,at:1) }
        let token = ImageKey.macBitmap.locator(offer.scope)
        var candidate = token
        switch mode {
        case "stale": candidate = ImageKey.macBitmap.locator(other)
        case "windows": candidate = ImageKey.windowsBitmap.locator(offer.scope)
        case "traversal": candidate = "../" + token
        case "absolute": candidate = "/unregistered/image"
        case "empty": candidate = ""
        default: break
        }
        let path = Array(candidate.data(using:mode == "wrongEndian" ? .utf16LittleEndian : .utf16BigEndian)!) + [0,0]
        let entry: [UInt8] = [0,0,0,1,0,UInt8(path.count)] + path + [0,0]
        var request: [UInt8] = [0x10,0,0,0,5,0,1] + entry
        switch mode {
        case "badID": request[10] = 0
        case "trailing": request.append(0)
        case "destination": request[request.count-1] = 2; request += [0,0]
        case "privateDest":
            let dest = Array("SensitiveDestination".data(using:.utf16LittleEndian)!) + [0,0]
            request[request.count-1] = UInt8(dest.count)
            request += dest
        case "shortSource": request[12] = 255
        case "shortDest": request[request.count-1] = 8
        case "noDest": request.removeLast(2)
        case "zeroSession": request[4] = 0
        case "noID": request = Array(request.prefix(7))
        case "duplicate": request[6] = 2; request += entry
        case "delete": request[0] = 0x08
        case "cancel": request[0] = 0x11
        default: break
        }
        var frame = try wrap(request)
        if mode == "badHeader" { frame[0] ^= 1 }
        if mode == "truncated" { frame.removeLast() }
        var lines = [String]()
        do {
            try frame.withUnsafeBufferPointer {
                try offer.receive($0, at:mode == "expired" ? 21 : 2,report:{ lines.append($0) })
            }
            fatalError("accepted invalid request")
        } catch let error as OfferFailure {
            check(offer.closed && !offer.completed && offer.submitted == 1,"failure closed")
            if mode == "expired" { check(error == .expired,"expiry") }
            if mode == "cancel" { check(error == .cancelled,"cancel") }
        }
        let trace = lines.joined(separator:" ")
        for secret in ["SensitiveDestination","unregistered","CBBitmapContent.tmp",
                       offer.scope.uuidString.replacingOccurrences(of:"-",with:"")] {
            check(!trace.contains(secret),"private metadata")
        }
        let reasons = ["badHeader":"headerMirror","truncated":"frameSize","badID":"file[0].id",
            "shortSource":"file[0].sourceBounds","shortDest":"file[0].destinationBounds",
            "noDest":"file[0].destinationLength.truncated","privateDest":"file[0].destinationNonempty",
            "destination":"file[0].destinationNonempty","zeroSession":"session","noID":"file[0].id.truncated",
            "duplicate":"file[1].duplicateToken","delete":"command","trailing":"trailingBytes"]
        if !["expired","beforeNotify","cancel"].contains(mode) {
            check(lines.last == "Download rejected field=" + (reasons[mode] ?? "file[0].sourceToken"),mode)
        }
        if mode == "wrongEndian" { check(trace.contains("encodingHint=UTF16LE token=LE-terminated"),mode) }
        if mode == "privateDest" { check(trace.contains("destinationBytes=42 encodingHint=UTF16LE"),mode) }
        check(try offer.next(at:22) == nil,"no reply after refusal")
    }
    print("Fixed-offer checks:",passed-before,"total:",passed)
}
do { try negativeOfferTests() } catch { print("FAIL",error); exit(1) }

func windowsOfferTests() throws {
    let before = passed
    for mode in ["bitmap","full","stale","changed","extra","odd","short","zeroID","duplicate",
                 "duplicateID","badSecond","mixed","destination","trailing","badCount","zeroSession",
                 "winExact","winUUID","winCase","winName","winNUL","winSlash","winBE","winTraversal","winSingle","winDuplicate"] {
        let offer = try FixedOffer()
        _ = try offer.next(at:0)
        try offer.written(bytes:Fragment.frameSize,at:1)
        let name = ImageKey.macBitmap.locator(mode == "stale" ? UUID() : offer.scope)
        var src = Array(name.data(using:.utf16LittleEndian)!) + [0,0]
        check(src.count == 116 && src.prefix(2).elementsEqual([47,0]),"bitmap prefix")
        if mode != "full" { src.removeFirst(2) }
        check(src.count == (mode == "full" ? 116 : 114),"bitmap size")
        let uuid = offer.scope.uuidString.replacingOccurrences(of:"-",with:"")
        if mode.hasPrefix("win") {
            let wireName = "//KM-" + uuid + "/CBBitmapContent.tmp"
            src = Array(wireName.data(using:mode == "winBE" ? .utf16BigEndian : .utf16LittleEndian)!)
            check(src.count == 114,"observed Windows length")
            switch mode {
            case "winUUID": src[10] = src[10] == 48 ? 49 : 48
            case "winCase": src[76] = 99
            case "winName": src[76] = 68
            case "winNUL": src += [0,0]
            case "winSlash": src[74] = 92
            case "winSingle": src.removeFirst(2)
            case "winTraversal": src.insert(contentsOf:[46,0,46,0,47,0],at:76)
            default: break
            }
        }
        switch mode {
        case "changed": src[20] ^= 1
        case "extra": src = [92,0] + src
        case "odd": src.removeLast()
        case "mixed": src = Array(name.data(using:.utf16BigEndian)!) + [0,0]
        default: break
        }
        var body: [UInt8] = [16,4,3,2,1,1,0,8,7,6,5,UInt8(src.count),0] + src
        switch mode {
        case "zeroID": body.replaceSubrange(7..<11,with:[0,0,0,0])
        case "zeroSession": body.replaceSubrange(1..<5,with:[0,0,0,0])
        case "badCount": body[5] = 3
        case "short": body[11] += 2
        case "destination": body += [2,0,0,0]
        case "trailing": body.append(0)
        case "duplicate","duplicateID","badSecond","winDuplicate":
            body[5] = 2
            var second = Array(ImageKey.macOriginal.locator(offer.scope).data(using:.utf16LittleEndian)!) + [0,0]
            if mode == "duplicate" || mode == "winDuplicate" { second = Array(name.data(using:.utf16LittleEndian)!) + [0,0] }
            if mode == "badSecond" { second[8] ^= 1 }
            let id: UInt8 = mode == "duplicateID" ? 8 : 9
            body += [id,7,6,5,UInt8(second.count),0] + second
        default: break
        }
        let valid = mode == "bitmap" || mode == "full" || mode == "winExact"
        var log = [String]()
        do {
            try wrap(body).withUnsafeBufferPointer { try offer.receive($0,at:2,report:{log.append($0)}) }
            check(valid,"unexpected acceptance " + mode)
            let ack = try Fragment.parse(offer.next(at:2)!.bytes)
            check(ack.payload.prefix(7).elementsEqual([161,16,0,1,2,3,4]),"session order")
            try offer.written(bytes:Fragment.frameSize,at:3)
            let first = try Fragment.parse(offer.next(at:3)!.bytes)
            check(first.payload.prefix(5).elementsEqual([163,5,6,7,8]),"file order")
            if mode == "winExact" {
                try offer.written(bytes:Fragment.frameSize,at:4)
                let second = try Fragment.parse(offer.next(at:4)!.bytes)
                try offer.written(bytes:Fragment.frameSize,at:5)
                let done = try Fragment.parse(offer.next(at:5)!.bytes)
                try offer.written(bytes:Fragment.frameSize,at:6)
                check(ack.payload == [161,16,0,1,2,3,4] + [UInt8](repeating:0,count:27),"unchanged download ACK")
                check(first.index == 0 && first.count == 2 && second.index == 1 && second.count == 2 &&
                      first.message == second.message && second.serial == first.serial+1,"BMP fragments")
                check(done.payload == [167,1,2,3,4] && offer.completed && offer.submitted == 5,"unchanged completion")
                let bmp = Array(first.payload.dropFirst(17)) + second.payload
                check(bmp.count == 398918 && bmp[22..<30].elementsEqual([1,1,0,0,1,0,24,0]),"positive 257 height, planes=1, 24bpp")
                let fixture = try screenshot(517,257)
                let previous = try Bitmap.encode(fixture,topDown:true)
                check(bmp[..<22] == previous[..<22] && bmp[26..<54] == previous[26..<54],"only height changes in BMP header")
                check((0..<257).allSatisfy { y in
                    let out = 54+y*1552, old = 54+(256-y)*1552
                    return bmp[out..<(out+1552)] == previous[old..<(old+1552)]
                },"reversed rows including padding")
                check(try Bitmap.decode(bmp) == fixture,"bottom-up transfer pixel match")
                check(try Raster.imageIO(bmp) == fixture,"bottom-up transfer ImageIO")
            }
        } catch OfferFailure.invalidRequest {
            check(!valid,"Windows rejected " + mode + " " + log.joined(separator:" "))
            check(offer.closed && offer.submitted == 1,"Windows refusal")
            check(try offer.next(at:3) == nil,"Windows no reply")
        }
        check(!log.joined().contains(uuid) && !log.joined().contains("CBBitmapContent.tmp") && !log.joined().contains("KM-"),"metadata only")
    }
    print("Windows checks:",passed-before,"total:",passed)
}
do { try windowsOfferTests() } catch { print("FAIL",error); exit(1) }

func differenceTests() throws {
    let before = passed
    let cases = [
        ("slashes","leading=backBack marker=exact uuid=exact separator=forward bitmap=exact"),
        ("case","marker=caseOnly uuid=exact separator=back bitmap=caseOnly"),
        ("uuidCase","uuid=caseOnly"), ("other","uuid=different"), ("bad","uuid=invalidHex"),
        ("short","uuid=lengthMismatch"), ("missing","separator=missing"),
        ("zero","trailingNUL=0"), ("double","trailingNUL=2"), ("embedded","layout=embeddedNUL"),
        ("odd","layout=oddBytes"), ("unicode","layout=nonASCII"), ("empty","leading=none"),
        ("private","marker=different uuid=unknown"), ("original","original=caseOnly"),
        ("big","separator=forward bitmap=exact"), ("name","bitmap=different")
    ]
    for (mode,expected) in cases {
        var offer = try FixedOffer()
        while mode == "uuidCase" && offer.scope.uuidString == offer.scope.uuidString.lowercased() {
            offer = try FixedOffer()
        }
        _ = try offer.next(at:0)
        try offer.written(bytes:Fragment.frameSize,at:1)
        let uuid = offer.scope.uuidString.replacingOccurrences(of:"-",with:"")
        var name = ImageKey.macBitmap.locator(offer.scope)
        switch mode {
        case "slashes": name = "\\\\KM-" + uuid + "/CBBitmapContent.tmp"
        case "case": name = "/\\km-" + uuid + "\\cbbitmapcontent.tmp"
        case "uuidCase": name = name.replacingOccurrences(of:uuid,with:uuid.lowercased())
        case "other": name = name.replacingOccurrences(of:uuid,with:String(repeating:"F",count:32))
        case "bad": name = name.replacingOccurrences(of:uuid,with:String(repeating:"Z",count:32))
        case "short": name = name.replacingOccurrences(of:uuid,with:String(uuid.dropLast()))
        case "missing": name = "/\\KM-" + uuid
        case "embedded": name += "\0privateCanary"
        case "unicode": name += "圖"
        case "empty": name = ""
        case "private": name = "privateCanary/" + uuid
        case "original": name = "\\KM-" + uuid + "\\cbcontent.tmp"
        case "big": name = "/\\KM-" + uuid + "/CBBitmapContent.tmp"
        case "name": name = name.replacingOccurrences(of:"tmp",with:"abc")
        default: break
        }
        var raw = Array(name.data(using:mode == "big" ? .utf16BigEndian : .utf16LittleEndian)!)
        if mode != "zero" { raw += [0,0] }
        if mode == "double" { raw += [0,0] }
        if mode == "odd" { raw.removeLast() }
        var body: [UInt8] = [16,1,0,0,0,1,0,2,0,0,0,UInt8(raw.count),0] + raw
        if mode == "big" { body = [16,0,0,0,1,0,1,0,0,0,2,0,UInt8(raw.count)] + raw + [0,0] }
        var lines = [String]()
        do {
            try wrap(body).withUnsafeBufferPointer { try offer.receive($0,at:2,report:{lines.append($0)}) }
            fatalError("unexpected token acceptance")
        } catch OfferFailure.invalidRequest {
            check(offer.closed && offer.submitted == 1,"no image " + mode)
            check(try offer.next(at:3) == nil,"no ack " + mode)
        }
        let diff = lines.filter { $0.hasPrefix("Download diff ") }
        check(diff.count == 1 && diff[0].contains(expected),"difference " + mode)
        check(lines.last == "Download rejected field=file[0].sourceToken","rejected " + mode)
        let trace = lines.joined().lowercased()
        for secret in [uuid.lowercased(),"privatecanary","cbbitmapcontent","cbcontent.tmp","km-"] {
            check(!trace.contains(secret),"privacy " + mode)
        }
    }
    print("Difference checks:",passed-before,"total:",passed)
}
do { try differenceTests() } catch { print("FAIL",error); exit(1) }

func imageXMLTests() {
    let before = passed
    let transfer = "<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>"
    let reply = "<NP_Cmd>Cmd_Replay_Bridge_Block_Status</NP_Cmd>"
    let blocked = "<Param_Remote_Bridge_Blocked>1</Param_Remote_Bridge_Blocked>"
    let hook = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand>"
    let cases: [(String,String)] = [
        ("<OTIMSG>" + transfer + "</OTIMSG>", "Cmd_Transfer_Clipboard"),
        (hook + "<ExtraXmlParam><OTIMSG>" + reply + blocked + "</OTIMSG></ExtraXmlParam>", "Cmd_Replay_Bridge_Block_Status blocked=1"),
        (hook + "<ExtraXmlParam>" + transfer + "</ExtraXmlParam>", "Cmd_Transfer_Clipboard"),
        (reply + "<Param_Remote_Bridge_Blocked>0</Param_Remote_Bridge_Blocked>", "Cmd_Replay_Bridge_Block_Status blocked=0"),
        (reply + blocked + blocked, "Cmd_Replay_Bridge_Block_Status blocked=invalid"),
        (reply + "<Param_Remote_Bridge_Blocked>PrivateCanary</Param_Remote_Bridge_Blocked>", "Cmd_Replay_Bridge_Block_Status blocked=invalid"),
        (transfer + blocked, "Cmd_Transfer_Clipboard"),
        (transfer + "<errorCode>0x8000000A</errorCode>", "Cmd_Transfer_Clipboard errorCode=0x8000000A"),
        (transfer + "<ErrorCode>0</ErrorCode>", "Cmd_Transfer_Clipboard errorCode=0x00000000"),
        (transfer + "<ErrorCode>4294967296</ErrorCode>", "Cmd_Transfer_Clipboard errorCode=invalid"),
        (transfer + "<ErrorCode>/PrivateCanary</ErrorCode>", "Cmd_Transfer_Clipboard errorCode=invalid"),
        (transfer + "<ErrorCode>1</ErrorCode><ErrorCode>2</ErrorCode>", "Cmd_Transfer_Clipboard errorCode=invalid"),
        (transfer + "<CP_Content_Text><ErrorCode>1234</ErrorCode>" + reply + "</CP_Content_Text>", "Cmd_Transfer_Clipboard"),
        (transfer + "<Param_Clipboard_Info_2><OTIMSG>" + reply + blocked + "</OTIMSG></Param_Clipboard_Info_2>", "Cmd_Transfer_Clipboard"),
        ("<NP_Cmd>PrivateCanary</NP_Cmd><ErrorCode>5</ErrorCode>", "unknown"),
        (hook + "<ExtraXmlParam><NP_Cmd>PrivateCanary</NP_Cmd></ExtraXmlParam>", "unknown"),
        ("<NP_Cmd>Cmd_Delete_Src_Temp_File</NP_Cmd><Param_Temp_File_Path_Unicode>/PrivateCanary</Param_Temp_File_Path_Unicode>", "Cmd_Delete_Src_Temp_File"),
        (transfer + reply, "unknown"),
        ("<NP_Cmd>Cmd_Transfer_Clipboard", "malformed"),
        ("<!DOCTYPE x [<!ENTITY e SYSTEM 'file:///PrivateCanary'>]><NP_Cmd>&e;</NP_Cmd>", "unsupported"),
        ("<NP_Cmd>" + String(repeating:"X",count:97) + "</NP_Cmd>", "commandLimit"),
        (String(repeating:"Z",count:8193), "sizeLimit")
    ]
    for (index,item) in cases.enumerated() {
        for enc in [String.Encoding.utf8,.utf16BigEndian,.utf16LittleEndian] {
            let body = Array(item.0.data(using:enc)!)
            let n = body.count
            var frame: [UInt8] = [57,0,0,UInt8(n >> 8),UInt8(truncatingIfNeeded:n)] + body
            let actual = frame.withUnsafeBufferPointer(FixedImageXML.summary)
            let expected = n > 8192 ? "sizeLimit" : item.1
            check(actual == expected,"image XML case \(index) encoding \(enc.rawValue)")
            frame[4] ^= 1
            check(frame.withUnsafeBufferPointer(FixedImageXML.summary) == (n > 8192 ? "sizeLimit" : "invalidLength"),"length check")
        }
    }
    print("Image XML checks:",passed-before,"total:",passed)
}
imageXMLTests()
