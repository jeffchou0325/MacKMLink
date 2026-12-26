import Foundation

// Mock peer with fixed asymmetric IDs so byte-order mistakes cannot pass unnoticed.
func paste(_ wire: [UInt8]) throws -> ([UInt8], Int) {
    let (token, size) = try FileNotice.decode(wire)
    let name = token.replacingOccurrences(of: "\\", with: "/")
    let path = name.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] }
    let header: [UInt8] = [0x10,4,3,2,1,1,0,8,7,6,5,UInt8(path.count),0]
    return (try Fragment(serial: 9, message: 7, index: 0, count: 1, payload: header + path).encoded(),size)
}

final class MockDownload {
    private var serial: UInt32 = 4
    private var message: UInt32 = 4
    private var index: UInt32 = 0
    private var staging = [UInt8]()
    private let size: Int
    private let original: [UInt8] // test oracle only, never transmitted as a checksum
    private(set) var published: [UInt8]?
    private(set) var ended = false
    var discarded: Bool { ended && staging.isEmpty && published == nil }

    init(_ size: Int, _ sample: SampleText) {
        self.size = size
        original = sample.bytes
    }

    func abort() { staging = []; ended = true }

    func take(_ wire: [UInt8]) throws {
        guard !ended else { throw FileStop.closed }
        do {
            let f = try Fragment.parse(wire)
            guard f.serial == serial, f.message == message, f.index == index else { throw FileStop.sequence }
            let p = f.payload
            if message == 4 {
                guard f.count == 1, p == [0xa1,0x10,0,1,2,3,4] + [UInt8](repeating:0,count:27)
                else { throw FileStop.sequence }
            } else if staging.count == size {
                guard f.count == 1, p == [0xa7,1,2,3,4] else { throw FileStop.sequence }
                guard staging == original else { throw FileStop.content }
                published = staging
                staging = []
                ended = true
                return
            } else {
                let block = Int(message)-5
                let total = (size+Transfer.chunkSize-1)/Transfer.chunkSize
                let length = min(Transfer.chunkSize, size-block*Transfer.chunkSize)
                let remaining = 17+length-Int(index)*Fragment.capacity
                guard block < total, f.count == (17+length+Fragment.capacity-1)/Fragment.capacity,
                      p.count == min(Fragment.capacity,remaining) else { throw FileStop.sequence }
                if index == 0 {
                    let header: [UInt8] = [0xa3,5,6,7,8] + be32(UInt32(total))
                        + be32(UInt32(block+1)) + be32(UInt32(length))
                    guard p.starts(with: header) else { throw FileStop.sequence }
                    staging += p.dropFirst(17)
                } else { staging += p }
            }
            serial += 1
            index += 1
            if index == f.count { index = 0; message += 1 }
        } catch { abort(); throw error }
    }
}

func reject(_ expected: FileStop, _ action: () throws -> Void) throws {
    do { try action(); fatalError("expected rejection") }
    catch let reason as FileStop { precondition(reason == expected) }
}

for (sample,expectedFrames) in [(SampleText.small,1), (.fullFrame,1), (.fragmented,3),
                                (.fullBlock,33), (.multiBlock,34)] {
    let mac = TextFileOffer(sample)
    let (request,size) = try paste(mac.advertise(at: 0))
    let peer = MockDownload(size,sample)
    try mac.receive(request, at: 100)
    var count = 0
    while !mac.cleared {
        precondition(peer.published == nil)
        try peer.take(mac.next(at: 110+count))
        count += 1
    }
    precondition(count == expectedFrames+2 && peer.ended && peer.published == sample.bytes)
    precondition(size == sample.bytes.count)
    try reject(.closed) { try mac.receive(request, at: 500) }
    print("PASS transfer", sample, "bytes", size, "data frames", count-2)
}

let early = TextFileOffer(.small)
try reject(.closed) { _ = try early.next(at: 0) }
precondition(early.cleared)
let waiting = TextFileOffer(.small)
_ = try waiting.advertise(at: 0)
try reject(.closed) { _ = try waiting.next(at: 1) }
precondition(waiting.cleared)
let first = TextFileOffer(.small)
let notice = try first.advertise(at: 0)
let (oldRequest,_) = try paste(notice)
try reject(.notice) { _ = try FileNotice.encode("unused",size:0) }
try reject(.notice) { _ = try FileNotice.encode("unused",size:Int.max) }
for size in [Transfer.limit+1,Int(UInt32.max),Int(UInt32.max)+1,Int(UInt32.max)+123] {
    let wire = try FileNotice.encode("/\\KM-\(UUID().uuidString)\\Sample.txt",size:size)
    let (_,decoded) = try FileNotice.decode(wire)
    precondition(decoded == size)
}
for offset in [20,24,25] {
    var bad = notice
    bad[offset] ^= 1
    try reject(.notice) { _ = try paste(bad) }
}
let rowStart = 25 + FileNotice.start.utf8.count
for offset in [0, 260, 0x323, 0x32c, 0x334] {
    var bad = notice
    bad[rowStart+offset*2] = 65
    try reject(.reference) { _ = try paste(bad) }
}
try first.tick(19999)
try reject(.expired) { try first.receive(oldRequest, at: 20000) }
precondition(first.cleared)
let stale = TextFileOffer(.small)
_ = try stale.advertise(at: 0)
try reject(.reference) { try stale.receive(oldRequest, at: 1) }
precondition(stale.cleared)

func reframe(_ payload: [UInt8]) throws -> [UInt8] {
    try Fragment(serial: 9, message: 7, index: 0, count: 1, payload: payload).encoded()
}

for mutation in 0..<10 {
    let mac = TextFileOffer(.small)
    let (request,_) = try paste(mac.advertise(at: 0))
    var p = try Fragment.parse(request).payload
    switch mutation {
    case 0: p[1...4] = [0,0,0,0]
    case 1: p[7...10] = [0,0,0,0]
    case 2: p[5] = 2
    case 3: p[11] -= 1
    case 4: p[17...22] = [46,0,46,0,47,0]
    case 5: p[13] = 92
    case 6: p[23] = 0
    case 7: p += [2,0,65,0]
    case 8: p.removeLast()
    default: p[0] = 0x39
    }
    try reject(mutation < 2 ? .sequence : .reference) { try mac.receive(reframe(p), at: 1) }
    precondition(mac.cleared)
    try reject(.closed) { _ = try mac.next(at: 2) }
}
print("PASS notice fields, attributes, expiration, stale offer and 10 invalid requests")

enum Fault: CaseIterable {
    case cancel, cancelAll, disconnect, timeout, replay, duplicate, missing, truncated
    case fileID, chunk, length, corrupt, session, ack, missingFinish
}
for fault in Fault.allCases {
    let mac = TextFileOffer(.fragmented)
    let (request,size) = try paste(mac.advertise(at: 0))
    let peer = MockDownload(size,.fragmented)
    try mac.receive(request, at: 1)
    do {
        var ack = try mac.next(at: 2)
        if fault == .ack { ack[23] ^= 1 }
        try peer.take(ack)
        var part = try mac.next(at: 3)
        switch fault {
        case .fileID: part[21] ^= 1
        case .chunk: part[32] ^= 1
        case .length: part[36] ^= 1
        case .corrupt: part[37] ^= 1
        case .truncated: part.removeLast()
        default: break
        }
        try peer.take(part)
        switch fault {
        case .cancel,.cancelAll:
            try mac.receive(reframe([fault == .cancel ? 0x0f : 0x11]), at: 4)
        case .disconnect: mac.stop(); peer.abort()
        case .timeout: try mac.tick(20000)
        case .replay: try mac.receive(request, at: 4)
        case .duplicate: try peer.take(part)
        case .missing: _ = try mac.next(at: 4)
        default: break
        }
        while !mac.cleared {
            var frame = try mac.next(at: 5)
            if mac.cleared {
                if fault == .missingFinish { peer.abort(); break }
                if fault == .session { frame[24] ^= 1 }
            }
            try peer.take(frame)
        }
        precondition(fault == .disconnect || fault == .missingFinish)
    } catch {
        switch (fault,error) {
        case (.cancel,FileStop.cancelled), (.cancelAll,FileStop.cancelled), (.timeout,FileStop.expired),
             (.replay,FileStop.closed): precondition(mac.cleared)
        case (.truncated,WireError.invalidFrame), (.corrupt,FileStop.content),
             (.duplicate,FileStop.sequence), (.missing,FileStop.sequence), (.fileID,FileStop.sequence),
             (.chunk,FileStop.sequence), (.length,FileStop.sequence), (.session,FileStop.sequence),
             (.ack,FileStop.sequence): precondition(peer.discarded)
        default: throw error
        }
        mac.stop()
        peer.abort()
    }
    precondition(mac.cleared && peer.discarded)
    try reject(.closed) { _ = try mac.next(at: 6) }
    try reject(.closed) { try peer.take(oldRequest) }
}
print("PASS", Fault.allCases.count, "interruptions and corruptions, no partial publication or resume")
