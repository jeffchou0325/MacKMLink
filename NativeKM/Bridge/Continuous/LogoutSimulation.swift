import Foundation

private enum LogoutCase: CaseIterable {
    case normal, silent, delayed, boundary, early, rejected, unrelated, brokenTrailer, shortReply, fragmented
    case busy, abnormal, deniedLogin, vendorActive, badStatus, unplugged, shortWrite, stalledWrite
    case pausedStop, earlyStop, duringStop, staleGuard, sameMillisecond
    case rxLost, txStalled, peerLogout, staleWrite, writeBoundary, invalidFields, staleReply, shortRead
}

// Uses the real monitor clock conversions, login handshake, operation slots,
// heartbeat scheduling and cleanup, with memory-backed USB completions only.
private final class LogoutPeer: Transport {
    let base: DuplexMock
    let scenario: LogoutCase
    var now: TimeInterval { base.now }
    var ms: Int { base.beats.ms }
    private(set) var checks = 0, writes = 0, cancellations = 0
    private(set) var start: Int?
    private(set) var txStallStart: Int?
    private(set) var lastRx = 0
    private var out: OperationSlot?
    private var replied = false
    var cleaned: Bool { out == nil && base.cleaned }

    init(_ scenario: LogoutCase) throws {
        self.scenario = scenario
        base = try DuplexMock(scenario == .deniedLogin ? .denied60 : .windows60,
                              realtime:false,peerFirst:true)
    }

    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func status() -> Int32 { scenario == .badStatus ? -1 : 0 }
    func checkFrame() throws {
        checks += 1
        if scenario == .staleGuard { base.beats.ms += 2200 }
        try simulatedFrameGuard(scenario == .vendorActive ? "GoBridgeDemonU3" : "Other")
    }
    func submit(_ op: OperationSlot) throws {
        guard op.pipe == 1 && base.sent == 2 else {
            if op.pipe == 3 && start != nil && scenario == .txStalled { txStallStart = ms }
            try base.submit(op)
            return
        }
        precondition(checks == 1 && writes == 0 && base.write == nil && out == nil)
        let raw = Array(UnsafeBufferPointer(start:op.buffer,count:op.capacity))
        let f = try Fragment.parse(raw)
        precondition(f.serial == 5 && f.message == 4 && f.index == 0 && f.count == 1)
        precondition(f.payload == [2,13] + "NativeKM-Test".utf8)
        precondition(raw[35..<(raw.count-20)].allSatisfy { $0 == 0 })
        writes += 1
        start = ms
        out = op
    }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && out != nil { out = nil; cancellations += 1 }
        else { base.cancel(pipe) }
    }

    func poll() {
        let watch = base.beats
        let rx = start != nil && scenario == .rxLost ? watch.pending.removeValue(forKey:4) : nil
        let tx = txStallStart != nil ? watch.pending.removeValue(forKey:3) : nil
        let armed = watch.pending[4] != nil
        base.poll()
        if armed && watch.pending[4] == nil { lastRx = ms }
        if let rx { watch.pending[4] = rx }
        if let tx { watch.pending[3] = tx }
        guard let start else { return }
        let age = ms-start
        let writeDelay: Int
        switch scenario {
        case .rxLost,.txStalled: writeDelay = 9500
        case .writeBoundary: writeDelay = 10000
        default: writeDelay = 40
        }
        if let out, age >= writeDelay && scenario != .stalledWrite {
            out.callbackTime = scenario == .staleWrite ? Double(start-1)/1000 : now
            out.result = (0,scenario == .shortWrite ? 8 : out.capacity)
            self.out = nil
        }
        guard !replied, let read = base.read else { return }
        if scenario == .unplugged {
            read.callbackTime = now
            read.result = (-2,0)
            base.read = nil
            return
        }
        let replyAge: Int
        switch scenario {
        case .silent,.stalledWrite,.rxLost,.txStalled,.writeBoundary: return
        case .early,.peerLogout: replyAge = 20
        case .duringStop: replyAge = writeDelay + 200
        case .delayed: replyAge = writeDelay + 1980
        case .boundary: replyAge = writeDelay + 2000
        default: replyAge = writeDelay + 60
        }
        guard age >= replyAge else { return }
        var p: [UInt8] = [0xa1,2,0] + Array(repeating:0,count:31)
        switch scenario {
        case .peerLogout: p = [2,0]
        case .rejected: p[2] = 1
        case .unrelated: p[1] = 0x10
        case .duringStop: p = try! PlainText.command("PrivateUser")
        case .shortReply: p = [0xa1,2,0]
        case .invalidFields: p[6] = 1
        default: break
        }
        var bytes = try! Fragment(serial:4,message:12,index:0,count:scenario == .fragmented ? 2 : 1,payload:p).encoded()
        if scenario == .brokenTrailer { bytes[bytes.count-1] ^= 1 }
        bytes.withUnsafeBufferPointer { read.buffer.update(from:$0.baseAddress!,count:$0.count) }
        read.callbackTime = scenario == .staleReply ? Double(start-1)/1000 : now
        if scenario == .sameMillisecond { read.callbackTime = Double(start+writeDelay)/1000 - 0.0001 }
        read.result = (0,scenario == .shortRead ? 12 : read.capacity)
        base.read = nil
        replied = true
    }
}

func logoutTests() throws {
    for scenario in LogoutCase.allCases {
        let peer = try LogoutPeer(scenario)
        let login = LoginProbe(peerFirst:true,status:peer.base.status)
        let board = MixedBoard()
        board.frameInspection = peer.checkFrame
        let sync = TextSyncLink(port:board,state:{
            if scenario == .earlyStop { return .stop }
            if scenario == .pausedStop && peer.ms < 3600 { return .paused }
            if scenario == .duringStop && peer.start != nil {
                board.copy("PrivateUser")
                return .enabled // A queued UI event cannot resume a closing session.
            }
            if scenario == .busy || scenario == .abnormal {
                if board.offers > 0 { return scenario == .busy ? .stop : .paused }
                if peer.ms >= 3000 && !board.fileCopied {
                    board.waiting = true
                    board.fileCopied = true
                    board.copy()
                }
            }
            return peer.ms >= 3600 ? .stop : .enabled
        },pipeStatus:peer.status,files:board)
        let sequence = sync.images!.sequence
        // Consume two fragment numbers and one message number in memory.
        for index: UInt32 in 0...1 {
            let prior = try Fragment(serial:1,message:1,index:index,count:2,payload:[0x39]).encoded()
            sequence.stamp(try OperationSlot(syncFrame:prior))
        }
        var lines = [String]()
        let control = MockControl(.slow)
        do {
            try withReadyControl(control,guardVendor:{},sleep:{ control.delays.append($0) },
                                 report:{ lines.append($0) }) {
                defer {
                    precondition(control.opened && peer.cleaned)
                    precondition(sync.logout?.finished ?? true)
                }
                _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,login:login,
                                holdAfterLogin:true,sync:sync,report:{ lines.append($0) })
            }
            if scenario == .abnormal {
                precondition(board.offers == 1 && sync.logout == nil)
            } else {
                guard let logout = sync.logout else { fatalError("missing stop handling") }
                switch scenario {
                case .normal,.delayed,.pausedStop:
                    precondition(logout.result == .acknowledged)
                    precondition(peer.ms - logout.completed! == (scenario == .delayed ? 1980 : 60))
                case .silent,.boundary,.early,.unrelated,.staleReply,.duringStop,.sameMillisecond:
                    precondition(logout.result == .unconfirmed && peer.ms - peer.start! == 2040)
                    precondition(peer.base.beats.writes.filter { $0 > peer.start! }.count >= 4)
                case .rejected: precondition(logout.result == .rejected)
                case .earlyStop,.staleGuard: precondition(logout.result == .skipped)
                case .busy: precondition(board.offers == 1 && logout.result == .skipped)
                default: fatalError("unexpected normal exit: \(scenario)")
                }
            }
        } catch MonitorFailure.receiveGap {
            precondition(scenario == .rxLost && peer.ms - peer.lastRx == 10000)
        } catch MonitorFailure.writeTimeout {
            precondition(scenario == .txStalled && peer.ms - peer.txStallStart! == 10000)
        } catch LogoutFailure.writeDeadline {
            precondition((scenario == .stalledWrite || scenario == .writeBoundary) && peer.ms - peer.start! == 10000)
        } catch LogoutFailure.staleWrite {
            precondition(scenario == .staleWrite)
        } catch LogoutFailure.malformedReply {
            precondition(scenario == .shortReply || scenario == .fragmented || scenario == .invalidFields)
        } catch WireError.invalidFrame { precondition(scenario == .brokenTrailer) }
          catch TrialError.shortTransfer { precondition(scenario == .shortWrite || scenario == .shortRead) }
          catch LoginFailure.rejected(1) { precondition(scenario == .deniedLogin) }
          catch TrialError.vendorActive { precondition(scenario == .vendorActive) }
          catch TrialError.usb("logout status",-1) { precondition(scenario == .badStatus) }
          catch TrialError.usb("pipe 2",-2) { precondition(scenario == .unplugged) }
          catch HoldFailure.peerLogout { precondition(scenario == .peerLogout) }
        precondition(!control.opened && control.closes == 1 && lines.last == "control close rc=0")
        if scenario == .rxLost || scenario == .txStalled {
            precondition(sync.logout?.completed != nil && sync.logout?.result == nil)
        }
        precondition(lines.filter { $0 == "Clipboard logout submitted" }.count == peer.writes)
        if scenario == .duringStop { precondition(board.reads == 0 && sync.sent == 0 && sync.applied == 0) }
        precondition(!sync.endpoint.enabled && !sync.writing && board.writes == 0)
        precondition((sync.logout == nil) == (scenario == .deniedLogin || scenario == .abnormal))
        let skipped = [.busy,.abnormal,.deniedLogin,.earlyStop].contains(scenario)
        let blocked = skipped || scenario == .vendorActive || scenario == .badStatus || scenario == .staleGuard
        let abortedWrite = [.unplugged,.peerLogout,.stalledWrite].contains(scenario)
        precondition(peer.checks == (skipped ? 0 : 1) && peer.writes == (blocked ? 0 : 1))
        precondition(peer.cancellations == (abortedWrite ? 1 : 0) && peer.cleaned && (sync.logout?.finished ?? true))
        precondition(!lines.joined().contains("PrivateUser") && !lines.joined().contains("NativeKM-Test"))
        print("PASS offline logout",scenario,sync.logout?.result.map { String(describing:$0) } ?? "aborted",
              "writes",peer.writes,"cancelled",peer.cancellations)
        fflush(stdout)
    }
    try busyStopTests()
    print("Offline logout:",LogoutCase.allCases.count,"passed. Synthetic peer only.")
}
