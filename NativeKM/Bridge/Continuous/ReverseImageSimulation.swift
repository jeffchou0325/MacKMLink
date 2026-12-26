import Foundation
import AppKit

private enum ReverseCase: CaseIterable {
    case bitmapV5, bitmapTailZero, bitmapTailNonzero
    case finishPadded, finishPadFirst, finishPadLast, finishPadSession, finishSix, finishEight
    case finishFragmented, finishShort, finishExtended, finishFile, finishZero
    case attributes, attributesSplit, attributesPath, attributesShort, attributesLong
    case attributesNoEnd, attributesBadSession, attributesWrongKind, attributesSplitShort
    case sevenExtra, sevenWrong, truncatedImage, shortFinish, splitExtra, unverifiedBoundary
    case wrapped, bundled, packageShort, packageCount, packageID, packageNested, packageSize
    case packageExtra, packageWrongEnd, packageBadSession, packageNoFinish, packageSplit
    case sixFrameUnknown, unrelatedStart
    case fragmentedAck, shortAck, unexpectedAckCommand, duplicateAck, dataBeforeAck, shortStart
    case messageMismatch, indexMismatch, countMismatch, extraPart, ignoredStart
    case bmp, dib, late, denied, early, unrelated, noRequest, noReply, rejected, badSession
    case badID, duplicate, reversed, missing, corrupt, oversized, changed, shortWrite, stalled
    case observedShape, prefixedPair, traversal, wrongName, duplicateNotice, partial, badFinish, cancel
    case noOriginal, badOriginal, repeatedField, sameUUID, differentUser, differentPrefix
    case userAt, userTilde, userCharacter, nested, windowsTemp, legacy, extensionAdded, lowerPrefix, malformedID, wrongDrive

    var includesAttributes: Bool {
        switch self {
        case .bitmapV5,.bitmapTailZero,.bitmapTailNonzero,.finishPadded,.finishPadFirst,.finishPadLast,.finishPadSession,.finishSix,.finishEight,
             .finishFragmented,.finishShort,.finishExtended,.finishFile,.finishZero,
             .attributes,.attributesSplit,.attributesPath,.attributesShort,.attributesLong,
             .attributesNoEnd,.attributesBadSession,.attributesWrongKind,.attributesSplitShort: return true
        default: return false
        }
    }
}

private final class ReversePeer: Transport {
    let base: DuplexMock
    let mode: ReverseCase
    let fixture: Raster
    var now: TimeInterval { base.now }
    var ready: TimeInterval?
    var revision = 8
    var out: OperationSlot?
    var sent = 0
    var controls = [[UInt8]]()
    var advertised = false
    private let bitmapID = "11112222-3333-4444-aaaa-bbbbccccdddd"
    private let originalID = "22223333-4444-5555-bbbb-ccccddddeeee"
    private var temp: String {
        if mode == .windowsTemp { return #"C:\Windows\Temp\"# }
        if mode == .observedShape { return #"C:\Users\PrivateCanary\AppData\Local\Temp\"# }
        let root = #"C:\Users\CanaryUser\AppData\Local\Temp\"#
        if mode == .userAt { return root.replacingOccurrences(of:"CanaryUser",with:"Canary@Usr") }
        if mode == .userTilde { return root.replacingOccurrences(of:"CanaryUser",with:"Canary~123") }
        if mode == .userCharacter { return root.replacingOccurrences(of:"CanaryUser",with:"Canary:Usr") }
        if mode == .nested { return root + #"SmartData\"# }
        if mode == .traversal { return root + #"..\"# }
        return root
    }
    private var prefix: String {
        if mode == .observedShape { return "" }
        if mode == .prefixedPair { return "Qz7" }
        if mode == .lowerPrefix { return "qzk" }
        return "QZK"
    }
    var path: String {
        if mode == .wrongName { return temp + "Private.bmp" }
        if mode == .legacy { return temp + "CBBitmapContent.tmp" }
        return temp + prefix + bitmapID
    }
    var original: String {
        var folder = temp
        if mode == .differentUser { folder = temp.replacingOccurrences(of:"CanaryUser",with:"OtherCanary") }
        if mode == .wrongDrive { folder = "D" + temp.dropFirst() }
        let tag = mode == .prefixedPair ? "CB_" : (mode == .differentPrefix ? "ABC" : prefix)
        if mode == .sameUUID { return folder + tag + bitmapID.uppercased() }
        if mode == .malformedID { return folder + tag + "Z" + originalID.dropFirst() }
        return folder + tag + originalID + (mode == .extensionAdded ? ".bmp" : "")
    }

    init(_ mode: ReverseCase) throws {
        self.mode = mode
        switch mode {
        case .bitmapTailZero: fixture = try screenshot(889,728)
        case .bitmapTailNonzero: fixture = try screenshot(456,156)
        case .bitmapV5: fixture = try screenshot(844,677)
        case .finishPadded: fixture = try screenshot(800,512)
        case .finishExtended: fixture = try screenshot(640,440)
        case .attributes: fixture = try screenshot(164,1987)
        case .attributesSplit,.attributesSplitShort: fixture = try screenshot(349,250)
        case .sixFrameUnknown: fixture = try screenshot(800,600)
        case .wrapped: fixture = try screenshot(800,480)
        case .sevenExtra, .sevenWrong: fixture = try screenshot(800,700)
        case .packageSplit, .splitExtra: fixture = try screenshot(237,368)
        default: fixture = try screenshot(517,257)
        }
        base = try DuplexMock(mode == .denied ? .denied60 : .windows60, realtime:false,peerFirst:true)
        base.beats.horizon = 170000
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && out != nil { out = nil } else { base.cancel(pipe) }
    }

    func notice() throws -> [UInt8] {
        var ref = try PlainText.content(path)
        if mode != .dib { ref.removeLast(4) }
        var fields = "<CB_Format_Type>CB_Format_DIB</CB_Format_Type><CP_Content_Bitmap_ImageFile>"
            + ref + "</CP_Content_Bitmap_ImageFile>"
        if mode != .noOriginal {
            var other = try PlainText.content(original)
            if mode != .dib { other.removeLast(4) }
            if mode == .badOriginal { other = "GGGG" }
            let field = "<CP_Content_ImageFile>" + other + "</CP_Content_ImageFile>"
            fields += field
            if mode == .repeatedField { fields += field }
        }
        let xml = "<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG>"
            + "<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd><NP_Up_Notice_NamePipe_Name>" + PlainText.pipeName
            + "</NP_Up_Notice_NamePipe_Name><Param_Clipboard_Info_2><OTIMSG>" + fields
            + "</OTIMSG></Param_Clipboard_Info_2></OTIMSG></ExtraXmlParam>"
        let n = xml.utf8.count
        let body: [UInt8] = [0x39,UInt8(n & 255),UInt8(n >> 8),0,0] + xml.utf8
        return try Fragment(serial:9,message:9,index:0,count:1,payload:body).encoded()
    }

    func submit(_ slot: OperationSlot) throws {
        guard slot.pipe == 1 && base.sent == 2 else { try base.submit(slot); return }
        precondition(sent == 0 && ready != nil && out == nil)
        sent += 1
        out = slot
        let request = try Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity)))
        precondition(request.serial == 3 && request.message == 3 && request.count == 1)
        try respond(to:request.payload)
    }

    func respond(to p: [UInt8]) throws {
        let ref = Array(path.data(using:.utf16BigEndian)!) + [0,0]
        precondition(p[0] == 16 && p[5..<7].elementsEqual([0,1]))
        precondition(Int(p[11])*256 + Int(p[12]) == ref.count && p.dropFirst(13).elementsEqual(ref+[0,0]))
        if mode == .noReply || mode == .stalled || mode == .shortWrite { return }
        let session = Array(p[1..<5].reversed())
        var file = Array(p[7..<11].reversed())
        func single(_ n: UInt32,_ payload: [UInt8]) throws -> [UInt8] {
            try Fragment(serial:n,message:n,index:0,count:1,payload:payload).encoded()
        }
        var ack = [UInt8(0xa1),16,0] + session + [UInt8](repeating:0,count:27)
        if mode == .rejected { ack[2] = 1 }
        if mode == .badSession { ack[3] ^= 1 }
        if mode == .fragmentedAck {
            controls.append(try Fragment(serial:10,message:10,index:0,count:2,payload:ack).encoded())
            return
        }
        if mode == .shortAck { ack = [0xa1] }
        if mode == .unexpectedAckCommand { ack[1] = 0x12 }
        if mode != .dataBeforeAck { controls.append(try single(10,ack)) }
        if mode == .duplicateAck { controls.append(try single(10,ack)); return }
        if mode == .shortAck || mode == .unexpectedAckCommand { return }
        if mode == .shortStart { controls.append(try single(11,[0xa3]+Array(repeating:0,count:16))); return }
        if mode == .packageShort { controls.append(try single(11,[0x3a])); return }
        if mode == .cancel { controls.append(try single(11,[17]+session)); return }
        if mode == .duplicateNotice { controls.append(try notice()); return }
        if mode == .badID { file[0] ^= 1 }
        var bmp = try Bitmap.encode(fixture,topDown:mode == .dib,dib:mode == .dib,bits:mode == .dib ? 32 : 24)
        if mode == .corrupt { bmp[26] = 0 }
        if mode == .bitmapTailZero || mode == .bitmapTailNonzero {
            bmp = try Bitmap.encode(fixture,topDown:false,bits:32)
            bmp += mode == .bitmapTailZero ? [0,0,0,0] : Array("TEST".utf8)
            let size = bmp.count
            for i in 0..<4 { bmp[2+i] = UInt8(truncatingIfNeeded:size >> (8*i)) }
        }
        if mode == .bitmapV5 {
            // A synthetic alternative matching the observed size, not a captured Windows file.
            bmp = try Bitmap.encode(fixture,topDown:true,bits:32)
            bmp.insert(contentsOf:repeatElement(0,count:84),at:54)
            let size = bmp.count
            for i in 0..<4 { bmp[2+i] = UInt8(truncatingIfNeeded:size >> (8*i)) }
            bmp[10] = 138
            bmp[14] = 124
            bmp[30] = 3
            for i in [56,59,62,69] { bmp[i] = 255 }
        }
        let count = mode == .oversized ? Transfer.chunkSize+1 : bmp.count
        let length = (0..<4).map { UInt8(truncatingIfNeeded:count >> ($0*8)) }
        var body = [UInt8(0xa3)] + file
        body += [1,0,0,0,1,0,0,0]
        body += length
        body += bmp
        let bundled = mode.includesAttributes || [.bundled,.packageSplit,.packageWrongEnd,.packageBadSession,.sevenExtra,
                       .sevenWrong,.truncatedImage,.shortFinish,.splitExtra,.unverifiedBoundary].contains(mode)
        if bundled || [.wrapped,.packageCount,.packageID,.packageNested,.packageSize,.packageExtra,.packageNoFinish].contains(mode) {
            if mode == .packageID { body[1] ^= 1 }
            if mode == .packageNested { body[0] = 0x3a }
            if mode == .packageSize { body[13...16] = [255,255,255,255] }
            let commands: UInt8 = mode == .packageCount ? 3 : (bundled ? 2 : 1)
            body = [0x3a,commands,0,0,0] + Array(repeating:0,count:11) + body
            if mode == .packageSplit {
                // The last byte of frame zero must be the completion opcode.
                precondition(body.count == Fragment.capacity - 1)
            }
            if mode.includesAttributes {
                if mode == .attributesSplit || mode == .attributesSplitShort {
                    precondition(body.count == Fragment.capacity-17)
                }
                body.append(mode == .attributesWrongKind ? 0x38 : 0x37)
                body += Array("PrivateCanary".utf8) + Array(repeating:0x55,count:15)
                body += [0,0,0,0]
                if mode == .attributesPath { body[body.count-1] = 1 }
                if mode == .attributesShort || mode == .attributesSplitShort { body.removeLast() }
                if mode == .attributesLong { body.append(0) }
            } else if bundled {
                body.append(mode == .packageWrongEnd || mode == .sevenWrong ? 0xa3 : 0xa7)
                body += session
                if mode == .packageBadSession { body[body.count-1] ^= 1 }
                if mode == .sevenExtra { body += [0,0,0] }
                if mode == .truncatedImage { body.removeLast(6) }
                if mode == .shortFinish { body.removeLast(2) }
                if mode == .splitExtra { body += Array("PrivateCanary".utf8) }
                if mode == .unverifiedBoundary { body[35] ^= 1; body.append(0) }
            }
            if mode == .packageExtra { body.append(0) }
        }
        if [.ignoredStart,.sixFrameUnknown,.unrelatedStart].contains(mode) { body[0] = 0xfe }
        let parts = (body.count + Fragment.capacity - 1) / Fragment.capacity
        for i in 0..<parts {
            if (mode == .reversed && i == 0) || (mode == .missing && i == parts-1) { continue }
            let chunk = body.dropFirst(i*Fragment.capacity).prefix(Fragment.capacity)
            let message: UInt32 = (mode == .messageMismatch || mode == .unrelatedStart) && i == 1 ? 987654321 : 11
            let index = mode == .indexMismatch && i == 1 ? 2 : i
            let total = i == 1 && (mode == .indexMismatch || mode == .countMismatch) ? parts+1 : parts
            let packet = try Fragment(serial:UInt32(11+i),message:message,index:UInt32(index),
                                      count:UInt32(total),payload:Array(chunk)).encoded()
            controls.append(packet)
            if mode == .duplicate && i == 0 { controls.append(packet) }
        }
        if mode == .extraPart {
            controls.append(try Fragment(serial:13,message:11,index:1,count:2,payload:[0xaa]).encoded())
        }
        if (bundled && !mode.includesAttributes) || mode == .packageNoFinish || mode == .attributesNoEnd { return }
        var end = [UInt8(0xa7)] + session
        switch mode {
        case .finishFragmented:
            controls.append(try Fragment(serial:UInt32(11+parts),message:17,index:0,count:2,payload:end).encoded())
            return
        case .bitmapV5,.bitmapTailZero,.bitmapTailNonzero,.finishPadded: end += [0,0]
        case .finishPadFirst: end += [1,0]
        case .finishPadLast: end += [0,1]
        case .finishPadSession: end[1] ^= 1; end += [0,0]
        case .finishSix: end.append(0)
        case .finishEight: end += [0,0,0]
        case .finishShort: end = [0xa7]
        case .finishExtended: end += [0,0,0,0]
        case .finishFile: end = [0xa7] + file
        case .finishZero: end = [0xa7,0,0,0,0]
        case .badFinish,.attributesBadSession: end[1] ^= 1
        default: break
        }
        controls.append(try single(UInt32(11+parts),end))
    }

    func poll() {
        base.poll()
        if let slot = out, mode != .stalled {
            slot.callbackTime = now
            slot.result = (0,mode == .shortWrite ? 1 : slot.capacity)
            out = nil
        }
        guard let slot = base.read, slot.reverseImageRead else { return }
        if !advertised {
            if mode == .noRequest { return }
            if mode != .early {
                guard let ready, now-ready >= (mode == .late ? 119 : 0.5) else { return }
            }
            advertised = true
            if mode == .unrelated {
                let text = try! PlainText.command("PrivateCanary")
                controls.append(try! Fragment(serial:8,message:8,index:0,count:1,payload:text).encoded())
            }
            controls.append(try! notice())
        }
        guard !controls.isEmpty else { return }
        controls.removeFirst().withUnsafeBufferPointer { slot.buffer.update(from:$0.baseAddress!,count:$0.count) }
        if mode == .changed && sent == 1 { revision = 9 }
        slot.callbackTime = now
        slot.result = (0,mode == .partial ? 17 : slot.capacity)
        base.read = nil
    }
}

private func runReverse(_ mode: ReverseCase, verbose: Bool = false, testBoard: NSPasteboard? = nil) throws {
    let peer = try ReversePeer(mode)
    let receiver = ReverseImageLink(status:{0},currentRevision:{ peer.revision })
    let probe = LoginProbe(peerFirst:true,status:peer.base.status)
    var lines = [String]()
    var writes = 0
    let orderReasons: [ReverseCase:String] = [
        .packageShort:"shortStart", .fragmentedAck:"fragmentedAck", .shortAck:"shortAck", .unexpectedAckCommand:"unexpectedAckCommand",
        .duplicateAck:"duplicateAck", .dataBeforeAck:"dataBeforeAck", .shortStart:"shortStart",
        .sixFrameUnknown:"missingStart", .unrelatedStart:"missingStart",
        .duplicate:"duplicateStart", .reversed:"missingStart", .ignoredStart:"missingStart",
        .messageMismatch:"messageMismatch", .indexMismatch:"indexMismatch",
        .countMismatch:"countMismatch", .extraPart:"extraPart"
    ]
    var reject: [ReverseCase:ReceiveImageError] = [
        .finishPadFirst:.badSession,.finishPadLast:.badSession,.finishPadSession:.badSession,
        .finishSix:.badSession,.finishEight:.badSession,
        .finishFragmented:.badSession,.finishShort:.badSession,.finishExtended:.badSession,
        .finishFile:.badSession,.finishZero:.badSession,
        .attributesPath:.badChunk,.attributesShort:.badChunk,.attributesLong:.badChunk,
        .attributesNoEnd:.timeout,.attributesBadSession:.badSession,.attributesWrongKind:.badChunk,
        .attributesSplitShort:.badChunk,
        .sevenExtra:.badChunk,.sevenWrong:.badChunk,.truncatedImage:.badChunk,.shortFinish:.badChunk,
        .splitExtra:.badChunk,.unverifiedBoundary:.badChunk,
        .packageCount:.badChunk,.packageID:.badSession,.packageNested:.badChunk,.packageSize:.badChunk,
        .packageExtra:.badChunk,.packageWrongEnd:.badChunk,.packageBadSession:.badSession,.packageNoFinish:.timeout,
        .early:.timeout,.noRequest:.timeout,.noReply:.timeout,.stalled:.writeTimeout,
        .badSession:.badSession,.badID:.badSession,.missing:.incomplete,
        .bitmapV5:.unsupportedBitmap,.corrupt:.unsupportedBitmap,.oversized:.badChunk,.rejected:.rejected,
        .observedShape:.blockedReference,.prefixedPair:.blockedReference,
        .noOriginal:.blockedReference,.badOriginal:.blockedReference,.repeatedField:.malformedNotice,
        .sameUUID:.blockedReference,.differentUser:.blockedReference,.differentPrefix:.blockedReference,
        .userCharacter:.blockedReference,.nested:.blockedReference,.windowsTemp:.blockedReference,.legacy:.blockedReference,
        .extensionAdded:.blockedReference,.lowerPrefix:.blockedReference,.malformedID:.blockedReference,
        .wrongDrive:.blockedReference,
        .changed:.clipboardChanged,.traversal:.blockedReference,.wrongName:.blockedReference,
        .duplicateNotice:.duplicate,.badFinish:.badSession,.cancel:.rejected
    ]
    if orderReasons[mode] != nil { reject[mode] = .badOrder }
    do {
        _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,login:probe,
                        holdAfterLogin:true,reverseTransfer:receiver,report:{ line in
            if line == ReverseImageLink.ready { peer.ready = peer.now }
            lines.append(line)
            if verbose && line.hasPrefix("Reverse") { print(line) }
        })
        try receiver.publish { tiff,rev in
            let raster = try Raster.imageIO(Array(tiff))
            precondition(rev == 8 && raster == peer.fixture)
            if let testBoard {
                try verifyImageWrite(tiff,expected:peer.fixture,on:testBoard)
            }
            writes += 1
        }
        precondition([.bmp,.dib,.late,.unrelated,.userAt,.userTilde,.wrapped,.bundled,.packageSplit,.attributes,.attributesSplit,.finishPadded,.bitmapTailZero,.bitmapTailNonzero].contains(mode) && writes == 1)
        do { try receiver.publish { _,_ in fatalError("duplicate write") }; fatalError("replay") }
        catch ReceiveImageError.incomplete {}
    } catch let error as ReceiveImageError {
        precondition(reject[mode] == error && writes == 0, "\(mode) \(error)")
    } catch LoginFailure.rejected(1) { precondition(mode == .denied) }
      catch TrialError.shortTransfer { precondition(mode == .shortWrite || mode == .partial) }
    precondition(peer.base.cleaned && peer.out == nil)
    let refused = reject[mode] == .blockedReference || reject[mode] == .malformedNotice
    precondition(peer.sent == (refused || [.early,.noRequest,.denied,.partial].contains(mode) ? 0 : 1))
    if [.bmp,.userAt,.userTilde].contains(mode) {
        precondition(lines.contains("Reverse image notice bytes=1060 bitmapField=true imageField=true"))
        precondition(lines.contains("Reverse image DIB units=78 terminated=false temp=true suffix=other allowed=true"))
    }
    if mode == .observedShape || mode == .prefixedPair {
        precondition(lines.contains("Reverse image notice bytes=1060 bitmapField=true imageField=true"))
        precondition(lines.contains("Reverse image DIB units=78 terminated=false temp=true suffix=other allowed=false"))
        precondition(lines.contains { $0.hasPrefix("Reverse shape bitmap") && $0.contains("tempRoot=user belowTemp=0") && $0.contains("ext=none") && $0.contains("idShape=uuid idUnits=36") })
        precondition(lines.contains { $0.hasPrefix("Reverse shape original terminated=false same=false sameDir=true") })
        if mode == .prefixedPair {
            precondition(lines.contains { $0.hasPrefix("Reverse shape bitmap") && $0.contains("stemUnits=39") })
            precondition(lines.contains("Reverse prefix bitmap category=other shape=ULD"))
            precondition(lines.contains("Reverse prefix original category=cbUnderscore shape=UU_"))
            precondition(lines.contains("Reverse prefix pair match=different sameUUID=false"))
        } else {
            precondition(!lines.contains { $0.hasPrefix("Reverse prefix") })
        }
    }
    if writes > 0 { precondition(!lines.contains { $0.hasPrefix("Reverse shape") || $0.hasPrefix("Reverse prefix") }) }
    let reasons: [ReverseCase:String] = [
        .noOriginal:"missingOriginal", .badOriginal:"invalidOriginal", .userCharacter:"userCharacter",
        .sameUUID:"sameUUID", .wrongDrive:"pairMismatch", .lowerPrefix:"prefix",
        .nested:"directory", .malformedID:"originalUUID", .differentUser:"length"
    ]
    let diagnostics = lines.filter { $0.hasPrefix("Reverse image refused reason=") }
    precondition(diagnostics.count == (reject[mode] == .blockedReference ? 1 : 0))
    if let reason = reasons[mode] {
        precondition(diagnostics == ["Reverse image refused reason=" + reason], "Unexpected reason for \(mode)")
    }
    if mode == .packageSplit {
        precondition(lines.contains("Reverse image part=2/2 received=262070"))
    }
    if mode == .wrapped {
        precondition(lines.contains("Reverse image package commands=one dataFirst=true fileMatch=true single=true"))
        precondition(lines.contains("Reverse image part=1/5 received=262071"))
    }
    if mode == .attributes {
        precondition(lines.contains("Reverse image part=3/4 received=786279"))
        precondition(lines.contains("Reverse image part=4/4 received=977658"))
    }
    let bitmap = lines.filter { $0.hasPrefix("Reverse image bitmap ") }
    if mode == .bitmapTailZero || mode == .bitmapTailNonzero {
        let last = mode == .bitmapTailZero ? "10/10 received=2588826" : "2/2 received=284602"
        precondition(lines.contains("Reverse image part=" + last))
        precondition(lines.contains("Reverse image 0xA7 accepted bytes=7"))
        precondition(bitmap.count == 1 && bitmap[0].contains("reason=accepted kind=BMP") &&
                     bitmap[0].hasSuffix(" ignoredTailBytes=4") && !bitmap[0].contains("TEST"))
    } else if mode == .bitmapV5 {
        precondition(lines.contains("Reverse image part=9/9 received=2285690"))
        precondition(lines.contains("Reverse image 0xA7 accepted bytes=7"))
        precondition(bitmap == ["Reverse image bitmap reason=pixelOffset kind=BMP bytes=2285690 fileSize=2285690 offset=138 dib=124 width=844 height=-677 planes=1 bpp=32 compression=3 imageSize=2285552 colors=0 stride=3376 rowsFit=true rgb888=true alpha=highByte"])
    } else if mode == .corrupt {
        precondition(bitmap.count == 1 && bitmap[0].contains("reason=planes "))
    } else if writes > 0 || mode == .changed {
        precondition(bitmap.count == 1 && bitmap[0].contains("reason=accepted "))
    } else { precondition(bitmap.isEmpty) }
    let skipped = lines.filter { $0.hasPrefix("Reverse image pathless attribute") }
    let finishChecks: [ReverseCase:String] = [
        .finishPadFirst:"reason=padding frames=1 bytes=7", .finishPadLast:"reason=padding frames=1 bytes=7",
        .finishPadSession:"reason=session frames=1 bytes=7",
        .finishSix:"reason=length frames=1 bytes=6", .finishEight:"reason=length frames=1 bytes=8",
        .finishFragmented:"reason=frameCount frames=2 bytes=5 first=LE:session",
        .finishShort:"reason=length frames=1 bytes=1 id=short",
        .finishExtended:"extraZero=true last=LE:zero,BE:zero",
        .finishFile:"reason=session frames=1 bytes=5 first=LE:file",
        .finishZero:"first=LE:zero,BE:zero",
        .badFinish:"reason=session", .attributesBadSession:"reason=session"
    ]
    let finishes = lines.filter { $0.hasPrefix("Reverse image finish ") }
    if let check = finishChecks[mode] {
        precondition(finishes.count == 1 && finishes[0].contains(check))
    } else { precondition(finishes.isEmpty) }
    if mode == .finishPadded {
        precondition(lines.contains("Reverse image part=5/5 received=1228854"))
        precondition(lines.contains("Reverse image 0xA7 accepted bytes=7"))
    }
    if mode == .attributes { precondition(lines.contains("Reverse image 0xA7 accepted bytes=5")) }
    if mode == .finishExtended {
        precondition(lines.contains("Reverse image part=4/4 received=844854"))
    }
    let ignoredAttribute = mode.includesAttributes && (finishChecks[mode] != nil ||
        [.attributes,.attributesSplit,.attributesNoEnd,.finishPadded,.bitmapV5,.bitmapTailZero,.bitmapTailNonzero].contains(mode))
    precondition(skipped.count == (ignoredAttribute ? 1 : 0))
    let tails = lines.filter { $0.hasPrefix("Reverse image tail ") }
    let tailChecks: [ReverseCase:String] = [
        .attributesPath:"reason=attributePath",.attributesShort:"tailBytes=32",.attributesLong:"tailBytes=34",
        .attributesWrongKind:"command=0x38",.attributesSplitShort:"tailBytes=32",
        .sevenExtra:"tailBytes=8 bmpSizeMatch=true command=0xA7 sessionMatch=true fileMatch=false paddingOnly=true",
        .sevenWrong:"reason=finishCommand part=7/7", .packageWrongEnd:"command=0xA3 sessionMatch=true",
        .packageBadSession:"reason=finishSession", .truncatedImage:"tailBytes=0 bmpSizeMatch=true",
        .shortFinish:"tailBytes=3 bmpSizeMatch=true command=0xA7",
        .splitExtra:"tailBytes=18 bmpSizeMatch=true command=0xA7 sessionMatch=true fileMatch=false paddingOnly=false",
        .unverifiedBoundary:"tailBytes=6 bmpSizeMatch=false", .packageExtra:"tailBytes=1 bmpSizeMatch=true"
    ]
    if let check = tailChecks[mode] {
        precondition(tails.count == 1 && tails[0].contains(check), "Tail diagnostic mismatch: \(mode)")
        if mode == .unverifiedBoundary || mode == .packageExtra || mode == .truncatedImage {
            precondition(!tails[0].contains("command="))
        }
        if mode == .sevenExtra || mode == .sevenWrong {
            precondition(lines.contains("Reverse image part=6/7 received=1572591"))
            precondition(tails[0].contains("part=7/7 required=107468 actual=\(mode == .sevenExtra ? 107471 : 107468)"))
        }
    } else { precondition(tails.isEmpty) }
    let correlated = mode == .ignoredStart || mode == .sixFrameUnknown
    let headers = lines.filter { $0.hasPrefix("Reverse image ignoredStart ") }
    if correlated {
        let frames = mode == .sixFrameUnknown ? 6 : 2
        precondition(headers.count == 1 && headers[0].hasPrefix("Reverse image ignoredStart command=0xFE frames=\(frames) bytes=262104 LE=id:file,single:true,sizeFits:true "))
        precondition(headers[0].hasSuffix(" image=BMP@17"))
    } else { precondition(headers.isEmpty) }
    let order = lines.filter { $0.hasPrefix("Reverse image badOrder ") }
    if let reason = orderReasons[mode] {
        precondition(order.count == 1 && order[0].hasPrefix("Reverse image badOrder reason=\(reason) "))
        precondition(order[0].hasSuffix(" followsIgnored=\(correlated)"))
        if mode == .sixFrameUnknown {
            precondition(order[0].contains("ack=true received=0/0 incomingIndex=1 incomingCount=6 bytes=262104 "))
        }
        if mode == .reversed || mode == .ignoredStart {
            precondition(order[0].contains("ack=true received=0/0 incomingIndex=1 incomingCount=2 "))
        }
    } else { precondition(order.isEmpty) }
    let trace = lines.joined().lowercased()
    for secret in ["987654321","Qz7","QZK","OtherCanary","Canary@Usr","Canary~123","Canary:Usr","CanaryUser","11112222","22223333",
                   "bbbbccccdddd","ccccddddeeee","PrivateCanary","Private.bmp","CBBitmapContent",
                   "CP_Content","frame IN",try PlainText.content(peer.path),try PlainText.content(peer.original)] {
        precondition(!trace.contains(secret.lowercased()))
    }
}

private func headerTests() {
    func probe(_ p: [UInt8]) -> String {
        let f = Fragment(serial:1,message:987654321,index:0,count:2,payload:p)
        return ReverseHeaderProbe.summary(f,fileID:0x12345678,session:0x11223344)
    }
    var p: [UInt8] = [0xfe,0x11,0x22,0x33,0x44, 0,0,0,1, 0,0,0,1, 0,5,0,0]
    for n in 1..<17 { precondition(probe(Array(p.prefix(n))).hasSuffix("layout=short")) }
    precondition(probe(p).contains("BE=id:session,single:true,sizeFits:true image=none"))
    p += [40,0,0,0,1,0,0,0,1,0,0,0,1,0,32,0]
    p += Array("PrivateCanary".utf8)
    precondition(probe(p) == "Reverse image ignoredStart command=0xFE frames=2 bytes=46 LE=id:other,single:false,sizeFits:false BE=id:session,single:true,sizeFits:true image=DIB@17")
    p[13...16] = [255,255,255,255]
    precondition(!probe(p).contains("sizeFits:true"))
    p.insert(contentsOf:repeatElement(0,count:48),at:17)
    precondition(probe(p).hasSuffix("image=none"))
    print("PASS reverse header short, endian, bounded length, DIB, privacy and scan limit")
}

private func finishDiagnosticTests() {
    func probe(_ body: [UInt8]) -> String? {
        let f = Fragment(serial:1,message:2,index:0,count:1,payload:[0xa7]+body)
        return ReverseImageLink.finishRejection(f,session:0x12345678,fileID:0x12345679)
    }
    let valid: [UInt8] = [0x78,0x56,0x34,0x12]
    precondition(probe(valid) == nil && probe(valid + [0,0]) == nil)
    precondition(probe(Array(valid.reversed()) + [0,0]) != nil)
    precondition(probe([0x79,0x56,0x34,0x12,0,0]) != nil)
    for byte in UInt8(1)...UInt8.max {
        precondition(probe(valid + [byte,0]) != nil && probe(valid + [0,byte]) != nil)
    }
    print("PASS reverse finish 5/7 bytes, 510 invalid tails, swapped session and file ID")
    let label = "Reverse image finish reason="
    for n in 0..<4 {
        precondition(probe(Array(repeating:0x55,count:n)) == label+"length frames=1 bytes=\(n+1) id=short")
    }
    precondition(probe([0x12,0x34,0x56,0x78]) == label+"session frames=1 bytes=5 first=LE:other,BE:session")
    precondition(probe([0x12,0x34,0x56,0x79]) == label+"session frames=1 bytes=5 first=LE:other,BE:file")
    let extended = Array("PrivateCanary".utf8) + [0x78,0x56,0x34,0x12]
    precondition(probe(extended) == label+"length frames=1 bytes=18 first=LE:other,BE:other extraZero=false last=LE:session,BE:other")
    print("PASS reverse finish short fields, endian, trailing ID and redaction")
}

private func bitmapDiagnosticTests() throws {
    let image = try screenshot(8,8)
    let original = try Bitmap.encode(image,topDown:false)
    func rejected(_ bytes: [UInt8], _ reason: String) {
        var trace = [String]()
        let result = try? Bitmap.decode(bytes,report:{ trace.append($0) })
        precondition(result == nil && trace.count == 1 && trace[0].hasPrefix("bitmap reason=\(reason) "),reason)
        precondition(!trace[0].contains("PrivateCanary"))
    }
    for n in 0..<54 { rejected(Array(original.prefix(n)),"shortHeader") }
    for (index,value,reason) in [(2,0,"fileSize"),(10,66,"pixelOffset"),(14,108,"dibSize"),
        (18,0,"dimensions"),(26,2,"planes"),(28,16,"bitDepth"),(30,3,"compression"),
        (46,1,"palette"),(22,9,"pixelLength"),(34,1,"imageSize")] {
        var bad = original
        bad[index] = UInt8(value)
        bad.replaceSubrange(54..<67,with:"PrivateCanary".utf8)
        rejected(bad,reason)
    }
    let rgb32 = try Bitmap.encode(image,topDown:false,bits:32)
    func checkTail(_ input: [UInt8], _ delta: Int, zero: Bool? = nil, dib: Bool = false, acceptsTail: Bool = false) {
        var sample = input
        if delta > 0 { sample += Array(repeating:0,count:delta) }
        if delta < 0 { sample.removeLast(-delta) }
        if !dib {
            let size = sample.count
            for i in 0..<4 { sample[2+i] = UInt8(truncatingIfNeeded:size >> (8*i)) }
        }
        var trace = ""
        let decoded = try? Bitmap.decode(sample,report:{ trace = $0 })
        precondition(decoded == nil && trace.contains("reason=pixelLength ") && trace.contains("delta=\(delta)"))
        if let zero { precondition(trace.hasSuffix(" tail4Zero=\(zero)")) }
        else { precondition(!trace.contains("tail4Zero=")) }
        let reverse = try? Bitmap.decode(sample,allowWindowsScreenshotTail:true)
        if acceptsTail { precondition(reverse == image) }
        else { precondition(reverse == nil) }
    }
    for delta in [-4,-1,1,2,3,5,8] { checkTail(rgb32,delta) }
    checkTail(rgb32,4,zero:true,acceptsTail:true)
    checkTail(original,4)
    checkTail(Array(rgb32.dropFirst(14)),4,dib:true)
    var inconsistent = rgb32
    inconsistent[34] = 1
    checkTail(inconsistent,4)
    inconsistent[34] = 0
    inconsistent[35] = 0
    checkTail(inconsistent,4)
    checkTail(try Bitmap.encode(image,topDown:true,bits:32),4,zero:true)
    let staleSize = rgb32 + [0,0,0,0]
    precondition((try? Bitmap.decode(staleSize,allowWindowsScreenshotTail:true)) == nil)
    for i in 0..<4 {
        var sample = rgb32 + [0,0,0,0]
        sample[rgb32.count+i] = 1
        sample[2] += 4
        var trace = ""
        let decoded = try? Bitmap.decode(sample,report:{ trace = $0 })
        precondition(decoded == nil && trace.hasSuffix(" delta=4 tail4Zero=false"))
        let reverse = try Bitmap.decode(sample,allowWindowsScreenshotTail:true)
        precondition(reverse == image)
    }
    print("PASS bitmap tail boundaries, all four byte positions, DIB and inconsistent sizes")
    var shortMasks = Array(original.prefix(55))
    shortMasks[2] = 55
    shortMasks[10] = 66
    shortMasks[30] = 3
    rejected(shortMasks,"pixelOffset")
    print("PASS bitmap diagnostic rejection reasons, short headers, bounded masks and privacy")
}

func reverseImageTests() throws {
    try bitmapDiagnosticTests()
    finishDiagnosticTests()
    headerTests()
    pairTests()
    try prefixTests()
    let fixtures = [
        (#"C:\Windows\Temp\OTi\CBBitmapContent_00314159.DIB"#, "prefix=bitmap stem=other idShape=digits idUnits=8"),
        (#"C:\Windows\Temp\OTi\CBBitmapContent_00314159.DIB"#, "tempRoot=system belowTemp=1 parent=oti ext=dib"),
        (#"D:\Users\PrivateCanary\AppData\Local\Temp\SmartData\cbcontent-8aefc52a.PrivateCanary"#, "ext=letters extUnits=13"),
        (#"C:\Windows\Temp\PrivateCanary_8aefc52a.png"#, "idShape=hex idUnits=8"),
        (#"C:\Windows\Temp\{11112222-3333-4444-aaaa-bbbbccccdddd}.bmp"#, "idShape=bracedUUID"),
        (#"C:\Windows\Temp\PrivateCanary.123456"#, "ext=digits"),
        (#"C:\Windows\Temp\PrivateCanary.5A4B6201"#, "ext=hex"),
        (#"C:\Windows\Temp\PrivateCanary."#, "ext=empty"),
        (#"\\server\PrivateCanary\Secret.tmp"#, "root=network"),
        (#"C:\Windows\Temp\..\Secret.bmp"#, "unsafe=true"),
        (#"C:/Users/測試/AppData/Local/Temp/Secret.tmp"#, "slash=forward ascii=false"),
        (#"C:\Windows/Temp/Secret.tmp:stream"#, "slash=mixed ascii=true unsafe=true"),
        ("PrivateCanary\n", "layout=control"),
        (String(repeating:"z",count:261), "layout=tooLong")
    ]
    for (input, expected) in fixtures {
        let result = ImageReferenceShape.summary(input)
        precondition(result.contains(expected),expected)
        for secret in ["privatecanary","secret","server","00314159","8aefc52a","11112222","測試","stream"] {
            precondition(!result.lowercased().contains(secret))
        }
    }
    var reports = [String]()
    let sample = #"C:\Windows\Temp\PrivateCanary.dat"#
    for item in [nil,"ZZZZ",try PlainText.content(sample)] {
        ImageReferenceShape.reportBlocked(bitmap:sample,other:item,report:{ reports.append($0) })
    }
    precondition(reports[1] == "Reverse shape original absent" && reports[3] == "Reverse shape original invalid")
    precondition(reports[5].contains("terminated=true same=true sameDir=true"))
    precondition(!reports.joined().contains("PrivateCanary"))
    print("PASS reverse shape",fixtures.count,"fixtures and 3 field comparisons")
    for mode in ReverseCase.allCases { try runReverse(mode); print("PASS reverse image",mode) }
    print("Offline reverse image:", ReverseCase.allCases.count, "passed. No device or pasteboard access.")
}

private func pairTests() {
    let folder = #"C:\Users\CanaryUser\AppData\Local\Temp\"#
    let id = "12345678-1234-4abc-8123-123456789abc"
    let other = "12345678-1234-4abc-8123-123456789abd"
    let first = folder + "QZK" + id
    let second = folder + "QZK" + other
    precondition(ReverseImageLink.permitted(first,original:folder+"QZK"+other.uppercased()))
    precondition(!ReverseImageLink.permitted(first,original:first.uppercased()))
    precondition(!ReverseImageLink.permitted(first,original:folder+"QZK"+id.uppercased()))
    func userRoot(_ user: String) -> String {
        folder.replacingOccurrences(of:"CanaryUser",with:user)
    }
    for user in ["a@b","a~1","a (b)","a+b","a'b","a"+String(repeating:"@",count:62)] {
        let root = userRoot(user)
        precondition(ReverseImageLink.permitted(root+"QZK"+id,original:root+"QZK"+other))
        precondition(!ReverseImageLink.permitted(root+"QZK"+id,original:userRoot(user.uppercased())+"QZK"+other))
        precondition(!ReverseImageLink.permitted(root+"QZK"+id,original:root+"QZK"+id.uppercased()))
    }
    for user in ["@abc","a@.", "a~ ", "a/b", "a\\b", "a\\..\\b", "a:b","a|b","a*b","a?b",
                 "a<b","a>b","a\"b","a%TEMP%b","a\0b","a\nb","a\rb","a\tb","a\u{7f}b"] {
        let root = userRoot(user)
        precondition(!ReverseImageLink.permitted(root+"QZK"+id,original:root+"QZK"+other))
    }
    let users: [(String,ReverseImageLink.Refusal)] = [
        (".test",.userStart), ("test.",.userEnd), ("test ",.userEnd),
        ("a:b",.userCharacter), (String(repeating:"a",count:64),.userLength), ("測試",.nonASCII)
    ]
    for (user,reason) in users {
        let root = folder.replacingOccurrences(of:"CanaryUser",with:user)
        precondition(ReverseImageLink.refusal(root+"QZK"+id,original:root+"QZK"+other) == reason)
    }
    let roots = [#"\\server\Users\CanaryUser\AppData\Local\Temp\"#,
                 #"C:\Users\..\AppData\Local\Temp\"#, #"C:\Windows\Temp\"#,
                 #"C:\Users\CanaryUser.\AppData\Local\Temp\"#,
                 #"C:\Users\CanaryUser\AppData\Local\Temp\..\Temp\"#,
                 folder + #"SmartData\"#,folder.replacingOccurrences(of:"\\",with:"/")]
    for root in roots {
        precondition(!ReverseImageLink.permitted(root+"QZK"+id,original:root+"QZK"+other))
    }
    let tags = ["","A","AB","ABCD","Qzk","A1B","AB_","圖AB","A:B","A.B","AA\n"]
    for tag in tags {
        precondition(!ReverseImageLink.permitted(folder+tag+id,original:folder+tag+other))
    }
    let variants = ["",first,first+".bmp",first+":stream",first+"\n",first+"\0",
                    folder+"QZK{"+id+"}",folder+"QZK"+id.replacingOccurrences(of:"-",with:""),
                    folder+"QZK"+String(repeating:"z",count:36),folder+"CBBitmapContent.tmp"]
    for value in variants {
        precondition(!ReverseImageLink.permitted(first,original:value))
        if value != first { precondition(!ReverseImageLink.permitted(value,original:second)) }
    }
    print("PASS reverse pair",roots.count,"invalid roots,",tags.count,"invalid prefixes,",variants.count,"invalid references")
}

// Explicit local integration test. Keep the normal offline suite independent of pboard.
private func verifyImageWrite(_ tiff: Data, expected: Raster, on board: NSPasteboard) throws {
    try ReverseImageLink.writeImage(tiff,revision:board.changeCount,to:board)
    let legacy = NSPasteboard.PasteboardType("NSPboardTypeSKM")
    guard board.pasteboardItems?.count == 1, board.types?.contains(legacy) == true,
          board.data(forType:legacy) == Data(),
          let stored = board.data(forType:.tiff), stored == tiff,
          try Raster.imageIO(Array(stored)) == expected else { throw ReceiveImageError.publishFailed }
}

func testReverseImagePasteboard() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let image = try screenshot(1129,305)
    let tiff = Data(try image.encoded(as:"public.tiff"))
    let stale = board.changeCount
    board.clearContents()
    guard board.setString("synthetic",forType:.string) else { throw ReceiveImageError.publishFailed }
    let current = board.changeCount
    do {
        try ReverseImageLink.writeImage(tiff,revision:stale,to:board)
        throw ReceiveImageError.publishFailed
    } catch ReceiveImageError.clipboardChanged {}
    guard board.changeCount == current, board.string(forType:.string) == "synthetic" else {
        throw ReceiveImageError.publishFailed
    }
    try verifyImageWrite(tiff,expected:image,on:board)
    print("PASS isolated pasteboard: stale revision preserved, 1129x305 pixels, TIFF and legacy marker")
    try runReverse(.bitmapTailNonzero,testBoard:board)
    print("PASS simulated Windows transfer to isolated pasteboard. No USB or general pasteboard access.")
}

func simulateReverseImage() throws {
    try runReverse(.bmp,verbose:true)
    try runReverse(.attributes,verbose:true)
    try runReverse(.finishPadded,verbose:true)
    try runReverse(.bitmapTailNonzero,verbose:true)
    print("Synthetic Windows screenshot matched in memory. No USB or pasteboard access.")
}

private func prefixTests() throws {
    let folder = #"C:\Users\CanaryUser\AppData\Local\Temp\"#
    let id = "12345678-1234-4abc-8123-123456789abc"
    let fixtures = [
        ("BMP","bitmap","UUU"), ("dib","dib","LLL"), ("Img","image","ULL"),
        ("PNG","png","UUU"), ("Jpg","jpeg","ULL"), ("TIF","tiff","UUU"),
        ("tmp","temporary","LLL"), ("CLP","clip","UUU"), ("Pic","picture","ULL"),
        ("CB_","cbUnderscore","UU_"), ("cb-","cbDash","LL-"), ("OTI","vendor","UUU"),
        ("KML","kmLink","UUU"), ("KM_","kmUnderscore","UU_"), ("km-","kmDash","LL-"),
        ("Qz7","other","ULD"), ("~7_","other","XD_"), ("963","other","DDD")
    ]
    func lines(_ path: String, _ other: String?) throws -> [String] {
        var output = [String]()
        ImageReferenceShape.reportBlocked(bitmap:path,other:try other.map(PlainText.content),
                                          report:{ output.append($0) })
        let trace = output.joined().lowercased()
        for secret in ["canaryuser","qz7","12345678","00000000","963","~7_"] {
            precondition(!trace.contains(secret))
        }
        return output.filter { $0.hasPrefix("Reverse prefix") }
    }
    for (prefix,kind,shape) in fixtures {
        let path = folder + prefix + id
        let output = try lines(path,nil)
        precondition(output == ["Reverse prefix bitmap category=\(kind) shape=\(shape)"])
        precondition(!ReverseImageLink.permitted(path,original:""))
    }
    let first = folder + "Qz7" + id
    for (other,expected) in [
        (folder + "Qz7" + id.uppercased(),"exact sameUUID=true"),
        (folder + "qZ7" + id,"caseOnly sameUUID=true"),
        (folder + "BMP" + id,"different sameUUID=true"),
        (folder + "Qz7" + "00000000-0000-0000-0000-000000000000","exact sameUUID=false")
    ] {
        let output = try lines(first,other)
        precondition(output.count == 3 && output.last == "Reverse prefix pair match=" + expected)
    }
    let invalid = [id,"AA"+id,"AAAA"+id,"圖ab"+id,"AA:"+id,"A.B"+id,
                   "AB\n"+id,"Qz7"+id+".bmp","Qz7"+String(repeating:"Z",count:36)]
    for leaf in invalid {
        let output = try lines(folder+leaf,nil)
        precondition(output.isEmpty)
    }
    print("PASS reverse prefix",fixtures.count,"categories/shapes, 4 comparisons,",invalid.count,"excluded layouts")
}


func mixedReverseFixture(blocked: Bool = false) throws -> (notice: [UInt8], image: Raster, reply: ([UInt8]) throws -> [[UInt8]]) {
    let peer = try ReversePeer(blocked ? .traversal : .bitmapTailNonzero)
    return (try peer.notice(),peer.fixture,{ payload in
        peer.controls.removeAll()
        try peer.respond(to:payload)
        return peer.controls
    })
}
