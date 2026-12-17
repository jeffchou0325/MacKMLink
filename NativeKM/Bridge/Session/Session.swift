// Pure simulation: time is monotonic milliseconds supplied by the caller.
// A generation labels local callbacks, not a field of the vendor protocol.
enum SessionError: Error, Equatable {
    case reversedClock, invalidHeartbeat, invalidReply, unexpectedLogin, wrongPhase, stale
}

struct LoginReply: Equatable {
    let result: UInt8
    let os: UInt8

    // Offline subset: zero/default or explicit ten-byte OS extension, no opaque tail.
    static func parse(_ bytes: [UInt8]) throws -> LoginReply {
        guard (bytes.count == 34 || bytes.count == 40), bytes[0] == 0xa1, bytes[1] == 1,
              [0, 10].contains(bytes[20..<24].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }),
              bytes[19] == 3, bytes[24..<33].elementsEqual("OSVERSION".utf8)
        else { throw SessionError.invalidReply }
        return LoginReply(result: bytes[2], os: bytes[33])
    }

    // Synthetic prefix for the peer simulator, not a production wire response.
    var fixture: [UInt8] {
        var bytes: [UInt8] = [0xa1, 1, result]
        bytes += [UInt8](repeating: 0, count: 16)
        bytes += [3, 0, 0, 0, 0]
        return bytes + "OSVERSION".utf8 + [os]
    }
}

struct Session {
    enum Phase: Equatable {
        case probing, awaitingReply, accepted(UInt8), rejected(UInt8), loginTimedOut
    }
    enum Output: Equatable {
        case heartbeat([UInt8]), frame([UInt8])
    }
    let local: Login
    let peerBigEndian: Bool
    private(set) var phase = Phase.probing
    private(set) var generation = 1
    private(set) var peer: Login?
    private(set) var differingHeartbeats = 0
    private var now = 0
    private var timing = HeartbeatTiming()
    private var activity: Int?
    private var loginStart: Int?
    private var sequence: UInt32 = 0

    init(local: Login, peerBigEndian: Bool) {
        self.local = local
        self.peerBigEndian = peerBigEndian
    }

    mutating func disconnect() {
        generation += 1
        phase = .probing
        peer = nil
        activity = nil
        loginStart = nil
        sequence = 0
        timing = HeartbeatTiming()
    }

    // At most one send per tick, even after a long pause. Local sends do not prove liveness.
    mutating func tick(_ milliseconds: Int) throws -> [Output] {
        guard milliseconds >= now else { throw SessionError.reversedClock }
        now = milliseconds
        if let activity, now - activity > HeartbeatTiming.silenceLimit {
            disconnect()
        } else if let loginStart, now - loginStart >= 5000, phase == .awaitingReply {
            phase = .loginTimedOut
        }
        guard timing.due(at: now) else { return [] }
        return [.heartbeat(BridgeWire.heartbeat)]
    }

    private mutating func frame(_ payload: [UInt8]) throws -> Output {
        sequence = sequence == UInt32.max ? 1 : sequence + 1
        return .frame(try Fragment(serial: sequence, message: sequence, index: 0, count: 1,
                                   payload: payload).encoded())
    }

    mutating func receive(_ event: Output, generation token: Int) throws -> [Output] {
        guard token == generation else { throw SessionError.stale }
        switch event {
        case .heartbeat(let bytes):
            guard bytes.count == 63 else { throw SessionError.invalidHeartbeat }
            if bytes != BridgeWire.heartbeat { differingHeartbeats += 1 }
            if phase == .probing {
                let request = try frame(local.encoded())
                activity = now
                phase = .awaitingReply
                loginStart = now
                return [request]
            }
            activity = now
        case .frame(let bytes):
            guard phase == .awaitingReply || isAccepted else { throw SessionError.wrongPhase }
            let fragment = try Fragment.parse(bytes)
            guard fragment.count == 1, fragment.index == 0 else { throw SessionError.invalidReply }
            let payload = fragment.payload
            if payload.first == 1 {
                let incoming = try Login.parse(payload, bigEndian: peerBigEndian)
                guard peer == nil || peer == incoming else { throw SessionError.unexpectedLogin }
                if case let .accepted(os) = phase, os != incoming.os { throw SessionError.unexpectedLogin }
                let response = try frame(LoginReply(result: 0, os: local.os).fixture)
                peer = incoming
                activity = now
                return [response]
            }
            guard phase == .awaitingReply else { throw SessionError.wrongPhase }
            let reply = try LoginReply.parse(payload)
            guard reply.result != 0 || peer == nil || peer?.os == reply.os else {
                throw SessionError.unexpectedLogin
            }
            phase = reply.result == 0 ? .accepted(reply.os) : .rejected(reply.result)
            activity = now
        }
        return []
    }

    private var isAccepted: Bool {
        if case .accepted = phase { return true }
        return false
    }
}
