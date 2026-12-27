import Foundation

// Use the same fixed identity as login. Never reflect a peer or system name.
struct LogoutPacket {
    let bytes: [UInt8]

    fileprivate init() throws {
        let name = Array(OperationSlot.loginName.utf8)
        guard let length = UInt8(exactly:name.count), length > 0, !name.contains(0)
        else { throw WireError.invalidLength }
        bytes = try Fragment(serial:1,message:1,index:0,count:1,payload:[2,length] + name).encoded()
    }
}

enum LogoutResult: Equatable {
    case skipped, acknowledged, unconfirmed, rejected
}

enum LogoutFailure: Error, Equatable {
    case writeDeadline, malformedReply, staleWrite
}

// One exchange per explicit resident stop. The monitor keeps its existing
// heartbeat clocks and continues to own the only Pipe 2 read.
final class SessionLogout {
    private var pending: OperationSlot?
    private var submitted: Int64?
    private var writeTime: Int64?
    var completed: Int? { writeTime.map { Int($0 / 1_000_000) } }
    private(set) var result: LogoutResult?
    private(set) var finished = false
    static let observationMS = 2000 // local observation budget, not a Windows requirement

    // Convert absolute monotonic stamps once. Adding a floating-point interval
    // to 3.640 s can put the deadline just beyond a callback at 5.640 s.
    private func nanos(_ time: TimeInterval) -> Int64 { Int64((time * 1_000_000_000).rounded()) }

    func begin(_ link: Transport, login: LoginProbe, sequence: ClipboardSequence,
               files: ClipboardFiles, status: () -> Int32, clock: FileClock, busy: Bool,
               report: (String) -> Void) throws {
        guard !finished, submitted == nil, result == nil else { throw TrialError.unexpectedLayout }
        guard !busy, !files.busy, login.local == .accepted, login.peer == .responseWritten,
              login.write == nil, clock.ready else {
            result = .skipped
            report("Clipboard logout skipped busy=\(busy) ready=\(clock.ready)")
            return
        }
        try sequence.requireRoom(for:1)
        let op = OperationSlot(logout:try LogoutPacket())
        try link.ensureVendorStopped()
        try files.checkFrame()
        let rc = status()
        guard rc == 0 else { throw TrialError.usb("logout status",rc) }
        let now = link.now
        guard clock.watch.fresh(at:Int(((now-clock.start)*1000).rounded())) else {
            result = .skipped
            report("Clipboard logout skipped staleHeartbeat")
            return
        }
        sequence.stamp(op)
        submitted = nanos(now)
        try link.submit(op)
        pending = op
        report("Clipboard logout submitted")
        fflush(stdout)
    }

    func step(_ link: Transport, incoming: OperationSlot?) throws -> Bool {
        guard !finished else { throw TrialError.unexpectedLayout }
        defer { if incoming?.result != nil { incoming?.discardFrame() } }
        if result != nil { return true }
        let now = nanos(link.now)
        if let pending, let submitted {
            try pending.check()
            let callback = pending.callbackTime.map(nanos)
            guard (callback ?? now) - submitted < 10_000_000_000 else { throw LogoutFailure.writeDeadline }
            guard pending.result != nil else { return false }
            guard let callback, callback >= submitted, callback <= now else { throw LogoutFailure.staleWrite }
            writeTime = callback
            self.pending = nil
        }
        guard let writeTime else { throw TrialError.unexpectedLayout }
        let deadline = writeTime + Int64(Self.observationMS) * 1_000_000
        if let slot = incoming, let (_,length) = slot.result, let arrival = slot.callbackTime.map(nanos) {
            guard length == Fragment.frameSize else { throw TrialError.shortTransfer }
            if arrival >= writeTime && arrival <= now && arrival < deadline {
                let raw = Array(UnsafeBufferPointer(start:slot.buffer,count:length))
                let part = try Fragment.parse(raw)
                // Only the synthetic 34-byte ResponseResult layout is understood.
                // An unrelated command is never an acknowledgement and cannot extend the timer.
                let p = part.payload
                if part.index == 0 && p.starts(with:[0xa1,2]) {
                    guard part.count == 1, p.count == 34, p.dropFirst(3).allSatisfy({ $0 == 0 })
                    else { throw LogoutFailure.malformedReply }
                    result = p[2] == 0 ? .acknowledged : .rejected
                    return true
                }
            }
        }
        if now >= deadline { result = .unconfirmed }
        return result != nil
    }

    func finish(_ link: Transport) {
        guard !finished else { return }
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        finished = true
    }
}
