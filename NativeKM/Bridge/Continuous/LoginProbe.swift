import Foundation

enum LoginFailure: Error, Equatable, CustomStringConvertible {
    case writeTimeout, replyTimeout, peerRequestTimeout, rejected(UInt8), repeated
    var description: String {
        switch self {
        case .writeTimeout: return "login Pipe 1 writeTimeout"
        case .replyTimeout: return "login Pipe 2 replyTimeout"
        case .peerRequestTimeout: return "peer login request not observed within window"
        case .rejected(let code): return "login rejected (\(code))"
        case .repeated: return "login already submitted"
        }
    }
}

// The original one-way mode stays passive on peer requests.
final class LoginProbe {
    static let writeLimit: TimeInterval = 10
    static let replyLimit: TimeInterval = 20
    private let status: () -> Int32
    private(set) var write: OperationSlot?
    private(set) var started: TimeInterval?
    private var delivered: TimeInterval?

    enum Local: String { case idle, writing, awaitingReply, accepted, rejected }
    enum Peer: String { case unseen, requested, writing, responseWritten }
    let duplex: Bool
    let peerFirst: Bool
    private var listeningSince: TimeInterval?
    private(set) var local = Local.idle
    private(set) var peer = Peer.unseen
    private var writeStart: TimeInterval?
    var summary: String { "MacRequest=\(local.rawValue) peerRequest=\(peer.rawValue)" }
    var needsWrite: Bool {
        guard write == nil else { return false }
        if peerFirst { return peer == .requested || (peer == .responseWritten && local == .idle) }
        return started == nil || (duplex && delivered != nil && peer == .requested)
    }
    private var sendingAck: Bool { peerFirst ? peer == .requested : started != nil }

    func beginListening(at time: TimeInterval) {
        if listeningSince == nil { listeningSince = time }
    }

    init(duplex: Bool = false, peerFirst: Bool = false, status: @escaping () -> Int32) {
        self.peerFirst = peerFirst
        self.duplex = duplex || peerFirst
        self.status = status
    }

    func prepare() throws -> OperationSlot {
        guard needsWrite && write == nil else { throw LoginFailure.repeated }
        let rc = status()
        guard rc == 0 else { throw TrialError.usb("pipe 1 before", rc) }
        return try OperationSlot(testLogin: (), acceptingPeer: sendingAck, peerFirst: peerFirst)
    }

    func queued(_ slot: OperationSlot, at time: TimeInterval) {
        precondition(needsWrite && write == nil && slot.pipe == 1)
        if !sendingAck {
            started = time
            local = .writing
        } else {
            peer = .writing
        }
        writeStart = time
        write = slot
    }

    // Check framing in place. Never copy an arbitrary payload, peer name or trailing tag.
    static func classify(_ bytes: UnsafeBufferPointer<UInt8>) -> (result: UInt8?, summary: String) {
        guard bytes.count == Fragment.frameSize else { return (nil, "incomplete") }
        guard bytes.prefix(20).elementsEqual(bytes.suffix(20)) else { return (nil, "headerMatch=false") }
        func word(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        let serial = word(0), message = word(4), index = word(8), count = word(12), length = word(16)
        guard serial != 0, message != 0, index < count, length > 0, length <= Fragment.capacity
        else { return (nil, "headerMatch=true invalidFields") }
        var summary = "headerMatch=true serial=\(serial) message=\(message) index=\(index) count=\(count) length=\(length)"
        // A continuation starts with payload, never interpret it as a command.
        guard index == 0 else { return (nil, summary + " continuation") }
        summary += String(format: " command=0x%02X", bytes[20])
        if bytes[20] == 0xad { return (nil, summary + " kind=DomainFolders") }
        if bytes[20] == 0xa4 { return (nil, summary + " kind=DriveInfo") }
        guard bytes[20] == 0xa1, length >= 2 else { return (nil, summary) }
        summary += String(format: " request=0x%02X", bytes[21])
        guard bytes[21] == 1, count == 1, length >= 24 else { return (nil, summary) }
        // ResponseResult reads requestResult at payload offset 2, before processing
        // the optional extension. Keep diagnostic evidence separate from acceptance.
        let evidence = " resultByte=\(bytes[22]) extraFlag=\(bytes[39])"
        if length == 60 {
            let hasMarker = bytes[44..<53].elementsEqual("OSVERSION".utf8)
            let detail = evidence + " osMarker=\(hasMarker)"
            guard bytes[39] == 3, hasMarker else { return (nil, summary + detail + " unknownLayout") }
            // The vendor's flag-3 path takes ten bytes at payload offset 24.
            // Do not interpret or copy the unknown Windows suffix.
            return (bytes[22], summary + detail + " loginResult=\(bytes[22])")
        }
        guard length == 34 || length == 40 || length == 44 else { return (nil, summary + evidence + " unknownLength") }
        if length == 44 && bytes[60..<64].contains(where: { $0 != 0 }) {
            return (nil, summary + " unknownTail")
        }
        // LoginReply's optional six trailing tag bytes are not needed for the test.
        guard let reply = try? LoginReply.parse(Array(bytes[20..<54])) else {
            return (nil, summary + " unknownLayout")
        }
        return (reply.result, summary + " loginResult=\(reply.result)")
    }

    func completed(now: TimeInterval, data: OperationSlot?, report: (String) -> Void) throws -> Bool {
        if peerFirst, peer == .unseen, let listeningSince,
           (data?.callbackTime ?? now) - listeningSince >= Self.replyLimit {
            throw LoginFailure.peerRequestTimeout
        }
        if duplex, data?.peerLogin == true, let arrival = data?.callbackTime,
           delivered.map({ arrival - $0 < Self.replyLimit }) ?? true {
            if peer == .unseen {
                peer = .requested
                report("Validated peer login request")
            } else { report("Ignored repeated peer login request") }
        }
        if let write, let writeStart {
            try write.check()
            let elapsed = (write.callbackTime ?? now) - writeStart
            guard elapsed <= Self.writeLimit else {
                report("login OUT exceeded limit elapsedMs=\(Int((elapsed * 1000).rounded()))")
                throw LoginFailure.writeTimeout
            }
            if write.result != nil, let done = write.callbackTime {
                self.write = nil
                if peer == .writing {
                    peer = .responseWritten
                    report("peer login response OUT completed bytes=\(write.capacity)")
                } else {
                    local = .awaitingReply
                    delivered = done
                    report("login OUT completed bytes=\(write.capacity) elapsedMs=\(Int((elapsed * 1000).rounded()))")
                }
            }
        }
        guard let started else { return false }
        if let data, let result = data.loginResult, let time = data.callbackTime {
            if local == .awaitingReply, let delivered, time >= delivered, time >= started, time - delivered < Self.replyLimit {
                report("login response result=\(result)")
                guard result == 0 else {
                    local = .rejected
                    throw LoginFailure.rejected(result)
                }
                local = .accepted
            } else {
                report("Ignored uncorrelated or late response")
            }
        }
        if local == .accepted && (!duplex || peer == .responseWritten) { return true }
        if let delivered, now - delivered >= Self.replyLimit {
            if local != .accepted { throw LoginFailure.replyTimeout }
            if peer == .unseen { throw LoginFailure.peerRequestTimeout }
            // A request seen inside the window has its own bounded write deadline.
        }
        return false
    }
}
