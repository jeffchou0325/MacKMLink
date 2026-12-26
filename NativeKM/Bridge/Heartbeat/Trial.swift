import Foundation

enum TrialError: Error, Equatable {
    case vendorActive, deviceCount, unexpectedLayout, timeout, shortTransfer, unexpectedInput
    case usb(String, Int32)
}

struct Pipe: Equatable {
    let address: UInt8
    let type: UInt8
    let maxPacket: UInt16
}

protocol Transport {
    func ensureVendorStopped() throws
    func layout() throws -> [Pipe]
    func submit(_ operation: OperationSlot) throws
    func poll()
    func poll(maxWaitMs: Int)
    func cancel(_ pipe: UInt8)
    var now: TimeInterval { get }
}

extension Transport {
    // Existing simulations without a file-pause clock keep their normal poll.
    func poll(maxWaitMs: Int) { poll() }
}

final class OperationSlot {
    let pipe: UInt8
    let capacity: Int
    let buffer: UnsafeMutablePointer<UInt8>
    var classifyReply: ((UnsafeBufferPointer<UInt8>) -> (result: UInt8?, summary: String))?
    var inspectPeer: ((UnsafeBufferPointer<UInt8>) -> (login: Bool, logout: Bool, xml: String?))?
    private(set) var peerLogin = false
    private(set) var peerLogout = false
    private(set) var xmlKind: String?
    private(set) var frameSummary: String?
    private(set) var loginResult: UInt8?
    var compareFixedText = false
    var watchDownload = false
    var reverseImageRead = false
    var mixedClipboardRead = false
    private(set) var downloadReady = false
    // A completed sync frame may be consumed once by the enclosing poll loop.
    var syncGeneration: (() -> UInt64?)?
    private(set) var receivedGeneration: UInt64?
    func discardFrame() {
        _ = memset_s(buffer, capacity, 0, capacity)
        receivedGeneration = nil
        downloadReady = false
    }
    private(set) var fixedTextMatched = false
    var result: (Int32, Int)? {
        didSet {
            // Only clear after IOKit has finished using the receive buffer.
            if pipe == 2, let (status, length) = result {
                if status == 0 && length == capacity {
                    let bytes = UnsafeBufferPointer(start: buffer, count: capacity)
                    if compareFixedText { fixedTextMatched = ReverseFixture.matches(bytes) }
                    if let classifyReply {
                        let classification = classifyReply(bytes)
                        loginResult = classification.result
                        frameSummary = classification.summary
                    }
                    if let inspectPeer {
                        let peer = inspectPeer(bytes)
                        peerLogin = peer.login
                        peerLogout = peer.logout
                        xmlKind = peer.xml
                    }
                }
                if status == 0 && length == capacity && (mixedClipboardRead || buffer[20] == 0x39) {
                    receivedGeneration = syncGeneration?()
                }
                if (watchDownload || (mixedClipboardRead && receivedGeneration != nil)) && status == 0 && length == capacity {
                    downloadReady = [0x10,0x11,0x0f,0x0b].contains(buffer[20])
                }
                if receivedGeneration == nil && !downloadReady &&
                   !(reverseImageRead && status == 0 && length == capacity) { discardFrame() }
            } else if pipe == 1 && result != nil {
                discardFrame()
            }
        }
    }
    // Same monotonic clock as Transport.now. Set at callback delivery, not bus time.
    var callbackTime: TimeInterval?
    init(pipe: UInt8, bytes: [UInt8]) {
        self.pipe = pipe
        precondition((pipe == 3 || pipe == 4) && bytes.count == 63)
        capacity = bytes.count
        buffer = .allocate(capacity: capacity)
        buffer.initialize(from: bytes, count: bytes.count)
    }
    init(dataRead: Void) {
        pipe = 2
        capacity = Fragment.frameSize
        buffer = .allocate(capacity: capacity)
        buffer.initialize(repeating: 0, count: capacity)
    }
    init(fixedTextOnly: Void) throws {
        let frame = try Fragment(serial: 3, message: 3, index: 0, count: 1,
                                 payload: PlainText.command(PlainText.fixture)).encoded()
        pipe = 1
        capacity = frame.count
        buffer = .allocate(capacity: capacity)
        buffer.initialize(from: frame, count: capacity)
    }
    init(syncFrame frame: [UInt8]) throws {
        guard frame.count == Fragment.frameSize, frame[20] == 0x39 else { throw TextError.unsupported }
        pipe = 1
        capacity = frame.count
        buffer = .allocate(capacity: capacity)
        buffer.initialize(from: frame, count: capacity)
    }
    #if IMAGE_TRIAL
    // Only SessionLogout can construct the fixed logout packet.
    init(logout packet: LogoutPacket) {
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:packet.bytes,count:capacity)
    }

    init(selected packet: SampleFileLink.SelectedPacket) {
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:packet.bytes,count:capacity)
    }

    init(sample packet: SampleFileLink.Packet) throws {
        let part = try Fragment.parse(packet.bytes)
        guard part.count == 1, (3...6).contains(part.serial), part.message == part.serial,
              part.payload[0] == [UInt8(0x39),0xa1,0xa3,0xa7][Int(part.serial)-3]
        else { throw TrialError.unexpectedLayout }
        if part.serial == 5 {
            guard part.payload.count == 43, part.payload.dropFirst(17).elementsEqual(SampleText.small.bytes)
            else { throw TrialError.unexpectedLayout }
        }
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:packet.bytes,count:capacity)
    }

    init(reverseFile request: ReverseFileLink.Request) {
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:request.bytes,count:capacity)
    }

    init(reverseImageRequest request: ReverseImageLink.Request) {
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:request.bytes, count:capacity)
    }

    init(imageTrialFrame packet: FixedOffer.Packet) throws {
        let frame = packet.bytes
        let part = try Fragment.parse(frame)
        if part.index == 0 && ![0x39,0xa1,0xa3,0xa7].contains(part.payload[0]) {
            throw TrialError.unexpectedLayout
        }
        pipe = 1
        capacity = frame.count
        buffer = .allocate(capacity: capacity)
        buffer.initialize(from: frame, count: capacity)
    }
    #endif
    #if NATIVEKM_W5
    init(fileFrame packet: FileFrame) {
        pipe = 1
        capacity = packet.bytes.count
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:packet.bytes,count:capacity)
    }
    #endif
    #if NATIVEKM_W4
    init(clipFrame packet: ClipFrame) {
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:packet.bytes,count:capacity)
    }
    #endif
    #if NATIVEKM_W2
    init(nativeControl packet: NativeControl) {
        pipe = 1
        capacity = Fragment.frameSize
        buffer = .allocate(capacity:capacity)
        buffer.initialize(from:packet.bytes,count:capacity)
    }
    #endif
    static let loginName = "NativeKM-Test"

    // Two fixed Pipe 1 frames. Never reflect peer data into the response.
    init(testLogin: Void, acceptingPeer: Bool = false, peerFirst: Bool = false) throws {
        let id: UInt32 = acceptingPeer == peerFirst ? 1 : 2
        let payload: [UInt8]
        if acceptingPeer {
            // ResponseResult: success, empty session/error/size fields, OS extension,
            // zero-initialized extraInfoLength, six-byte tag and empty error string.
            var body: [UInt8] = [0xa1, 1, 0]
            body += [UInt8](repeating: 0, count: 16)
            body += [3,0,0,0,0] + "OSVERSION".utf8 + [0x10]
            body += [UInt8](repeating: 0, count: 10)
            payload = body
        } else {
            payload = try Login(os: 0x10, codePage: 0, name: Self.loginName).encoded()
        }
        let frame = try Fragment(serial: id, message: id, index: 0, count: 1, payload: payload).encoded()
        pipe = 1
        capacity = frame.count
        buffer = .allocate(capacity: capacity)
        buffer.initialize(from: frame, count: capacity)
    }
    deinit {
        if pipe == 1 || pipe == 2 { discardFrame() }
        buffer.deallocate()
    }

    func check() throws {
        guard let (rc, length) = result else { return }
        guard rc == 0 else { throw TrialError.usb("pipe \(pipe)", rc) }
        if pipe == 2 {
            guard (1...capacity).contains(length) else { throw TrialError.shortTransfer }
        } else {
            guard length == capacity else { throw TrialError.shortTransfer }
        }
    }
}

func validateHeartbeatPipes(_ link: Transport, dataRead: Bool = false) throws {
    let pipes = try link.layout()
    guard pipes.map(\.address) == [8, 137, 10, 139],
          pipes.suffix(2).allSatisfy({ ($0.type == 2 && $0.maxPacket > 0) || ($0.type == 3 && $0.maxPacket >= 63) })
    else { throw TrialError.unexpectedLayout }
    if dataRead && (pipes[1].type != 2 || pipes[1].maxPacket == 0) {
        throw TrialError.unexpectedLayout
    }
}

// Read first. A matching inbound message may already have been queued by the peer.
func exchange(_ link: Transport, report: (String) -> Void = { _ in }) throws {
    try validateHeartbeatPipes(link)
    let rx = OperationSlot(pipe: 4, bytes: [UInt8](repeating: 0, count: 63))
    let tx = OperationSlot(pipe: 3, bytes: BridgeWire.heartbeat)
    var queued: [OperationSlot] = []
    defer {
        for slot in queued {
            if let (rc, n) = slot.result {
                report("pipe \(slot.pipe) status=\(rc) bytes=\(n)")
            } else {
                link.cancel(slot.pipe)
                report("pipe \(slot.pipe) cancelled")
            }
        }
    }
    try link.ensureVendorStopped()
    let deadline = link.now + 5
    for slot in [rx, tx] {
        try link.submit(slot)
        queued.append(slot)
    }
    while true {
        try rx.check()
        try tx.check()
        if let _ = rx.result, let _ = tx.result { break }
        guard link.now < deadline else { throw TrialError.timeout }
        link.poll()
    }
    let incoming = UnsafeBufferPointer(start: rx.buffer, count: 63)
    let differences = incoming.indices.filter { incoming[$0] != BridgeWire.heartbeat[$0] }
    if let first = differences.first {
        report("IN mismatch: count=\(differences.count) firstOffset=\(first) allZero=\(incoming.allSatisfy { $0 == 0 })")
        throw TrialError.unexpectedInput
    }
}
