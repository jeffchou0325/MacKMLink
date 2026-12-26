import Foundation

private enum LoginCase: CaseIterable {
    case success, tagged, denied, noReply, early, late, corrupt, wrongCommand, peerRequest
    case incomplete, split, stuck, shortWrite, submitFailed, badPipe, stalled, noHeartbeat, notReady
    case slowSuccess, exactWrite, overWrite, slowNoReply, heartbeatLost, heartbeatStuck
    case continuation, invalidFields, heartbeatRecovery, fullWindow
}

private final class LoginMock: Transport {
    let scenario: LoginCase
    let realtime: Bool
    lazy var beats = Mock(scenario == .noHeartbeat ? .quiet :
                          scenario == .heartbeatLost ? .lostAfterStart : .different, realtime: realtime)
    let response: [UInt8]
    var send: OperationSlot?, read: OperationSlot?
    var requests = 0, replies = 0
    var submittedMs = 0
    var completedMs: Int?
    var now: TimeInterval { beats.now }

    init(_ scenario: LoginCase, realtime: Bool = false) throws {
        self.scenario = scenario
        self.realtime = realtime
        // Construct separately from LoginReply.fixture and never consult the host identity.
        var body: [UInt8] = [161,1,scenario == .denied ? 1 : 0]
        body += [UInt8](repeating: 0, count: 16)
        body += [3,0,0,0,10] + "OSVERSION".utf8 + [32]
        if scenario == .tagged { body += [0,0,0,0,0,0] }
        if scenario == .wrongCommand { body[1] = 2 }
        if scenario == .peerRequest { body = try Login(os: 32, codePage: 0, name: "Fake-Peer").encoded() }
        var frame = try Fragment(serial: 2, message: 3, index: scenario == .continuation ? 1 : 0,
                                 count: [.split,.continuation].contains(scenario) ? 2 : 1,
                                 payload: body).encoded()
        if scenario == .corrupt { frame[frame.count - 1] ^= 1 }
        if scenario == .invalidFields { frame[19] = 255; frame[frame.count-1] = 255 }
        response = frame
    }
    func ensureVendorStopped() throws { try beats.ensureVendorStopped() }
    func layout() throws -> [Pipe] {
        var pipes = try beats.layout()
        if scenario == .badPipe { pipes[0] = Pipe(address: 8, type: 3, maxPacket: 64) }
        return pipes
    }
    func submit(_ op: OperationSlot) throws {
        switch op.pipe {
        case 1:
            requests += 1
            precondition(beats.ms >= 500 && requests == 1 && read != nil && beats.nextIn > 500 && !beats.writes.isEmpty)
            let frame = Array(UnsafeBufferPointer(start: op.buffer, count: op.capacity))
            let message = try Fragment.parse(frame)
            let expected: [UInt8] = [1,16,0,0,13] + "NativeKM-Test".utf8
            let header: [UInt8] = [1,0,0,0, 1,0,0,0, 0,0,0,0, 1,0,0,0, 18,0,0,0]
            precondition(frame.count == 262144 && frame.prefix(20).elementsEqual(header))
            precondition(frame.suffix(20).elementsEqual(header) && frame[20..<38].elementsEqual(expected))
            precondition(message == Fragment(serial: 1, message: 1, index: 0, count: 1, payload: expected))
            precondition(frame[38..<(frame.count - 20)].allSatisfy { $0 == 0 })
            if scenario == .submitFailed { throw TrialError.usb("submit 1", -1) }
            submittedMs = Int((now * 1000).rounded())
            send = op
        case 2:
            precondition(read == nil)
            read = op
        default: try beats.submit(op)
        }
    }
    func poll() {
        let pause = scenario == .heartbeatRecovery && beats.ms >= 600 && beats.ms < 4000
        let held = (scenario == .heartbeatStuck && requests == 1) || pause ? beats.pending.removeValue(forKey: 3) : nil
        let heldIn = pause ? beats.pending.removeValue(forKey: 4) : nil
        beats.poll()
        if let held { beats.pending[3] = held }
        if let heldIn { beats.pending[4] = heldIn }
        let age = beats.ms - submittedMs
        switch scenario {
        case .heartbeatRecovery: if age < 4000 { return }
        case .slowSuccess, .slowNoReply: if age < 8000 { return }
        case .exactWrite, .fullWindow: if age < 10000 { return }
        case .overWrite: if age <= 10000 { return }
        default: break
        }
        if let op = send, scenario != .stuck, scenario != .early || replies > 0 {
            op.callbackTime = now
            op.result = (0, scenario == .shortWrite ? 1 : op.capacity)
            completedMs = beats.ms
            send = nil
        }
        guard let op = read, requests == 1, replies == 0, scenario != .noReply,
              ![.slowNoReply,.stuck,.heartbeatLost,.heartbeatStuck].contains(scenario) else { return }
        if let completedMs {
            if scenario == .late && beats.ms - completedMs < 20000 { return }
            if scenario == .fullWindow && beats.ms - completedMs < 19980 { return }
            if scenario == .slowSuccess && beats.ms - completedMs < (realtime ? 6000 : 4980) { return }
        }
        replies += 1
        response.withUnsafeBufferPointer { op.buffer.update(from: $0.baseAddress!, count: $0.count) }
        op.callbackTime = now
        op.result = (0, scenario == .incomplete ? 100 : op.capacity)
        precondition(UnsafeBufferPointer(start: op.buffer, count: op.capacity).allSatisfy { $0 == 0 })
        read = nil
    }
    func cancel(_ pipe: UInt8) {
        switch pipe {
        case 1: precondition(send != nil); send = nil
        case 2: precondition(read != nil); read = nil
        default: beats.cancel(pipe)
        }
    }
}

private func runLogin(_ scenario: LoginCase, realtime: Bool = false) throws {
    let link = try LoginMock(scenario, realtime: realtime)
    let control = MockControl(scenario == .notReady ? .absent : .slow)
    let probe = LoginProbe(status: { scenario == .stalled ? -1 : 0 })
    var lines = [String]()
    func report(_ line: String) { lines.append(line); if realtime { print(line) } }
    do {
        try withReadyControl(control, guardVendor: {}, sleep: {
            control.delays.append($0)
            if realtime { Thread.sleep(forTimeInterval: $0) }
        }, report: report) {
            link.beats.horizon = 45000
            let summary = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true,
                                      login: probe, report: report)
            precondition(summary.dataReads == 1 && lines.contains("login response result=0"))
        }
        precondition([.success,.tagged,.slowSuccess,.exactWrite,.heartbeatRecovery,.fullWindow].contains(scenario))
        if scenario == .fullWindow { precondition(link.beats.ms == 30480) }
        if scenario == .slowSuccess {
            precondition(link.beats.ms - link.submittedMs >= (realtime ? 11000 : 12980) && link.beats.writes.count > 25)
        }
    } catch InitFailure.notReady { precondition(scenario == .notReady) }
      catch TrialError.unexpectedLayout { precondition(scenario == .badPipe) }
      catch TrialError.shortTransfer { precondition(scenario == .shortWrite) }
      catch TrialError.usb("submit 1", -1) { precondition(scenario == .submitFailed) }
      catch TrialError.usb("pipe 1 before", -1) { precondition(scenario == .stalled) }
      catch MonitorFailure.receiveGap {
        precondition(lines.contains { $0.hasPrefix("Heartbeat stopped phase=beforeLogin ") })
        precondition((scenario == .noHeartbeat && link.beats.ms == 10000) ||
                     (scenario == .heartbeatLost && link.beats.ms == 15000))
        precondition(link.beats.writes.last! >= link.beats.ms - 400)
    } catch MonitorFailure.writeTimeout {
        precondition(scenario == .heartbeatStuck && link.beats.ms == 10800)
    }
    catch LoginFailure.rejected(1) { precondition(scenario == .denied) }
    catch LoginFailure.writeTimeout {
        precondition([.stuck,.overWrite].contains(scenario) && link.beats.ms - link.submittedMs == 10020)
    }
    catch LoginFailure.replyTimeout {
        precondition([.early,.late,.corrupt,.wrongCommand,.peerRequest,.incomplete,.split,.noReply,.slowNoReply,.continuation,.invalidFields].contains(scenario))
        precondition(link.beats.ms - link.completedMs! == 20000)
    }
    let blocked = [LoginCase.notReady,.badPipe,.noHeartbeat,.stalled].contains(scenario)
    precondition(link.requests == (blocked ? 0 : 1))
    precondition(link.read == nil && link.send == nil && link.beats.pending.isEmpty)
    precondition(control.closes == 1 && !control.opened)
    let log = lines.joined()
    precondition(!log.contains("Fake-Peer") && !log.contains("NativeKM-Test"))
    let incoming = lines.filter { $0.hasPrefix("frame IN") }.joined()
    switch scenario {
    case .success: precondition(incoming.contains("index=0 count=1 length=34 command=0xA1 request=0x01 loginResult=0"))
    case .split: precondition(incoming.contains("index=0 count=2") && !incoming.contains("loginResult"))
    case .continuation: precondition(incoming.contains("index=1 count=2") && !incoming.contains("command="))
    case .corrupt, .invalidFields, .incomplete: precondition(!incoming.isEmpty && !incoming.contains("command="))
    case .peerRequest: precondition(incoming.contains("command=0x01"))
    case .heartbeatLost: precondition(log.contains("warning pipe=4 at=7000"))
    case .heartbeatStuck: precondition(log.contains("warning pipe=3 at=2800"))
    case .heartbeatRecovery:
        for pipe in [3,4] {
            precondition(lines.filter { $0.hasPrefix("warning pipe=\(pipe)") }.count == 1)
            precondition(log.contains("recovered pipe=\(pipe)"))
        }
    default: break
    }
}

private func heartbeatRecoveryTests() throws {
    var watch = HeartbeatWatch()
    var lines = [String]()
    func tick(_ now: Int, _ rx: Int?, _ submitted: Int?, _ tx: Int?) throws {
        try watch.check(now:now,received:rx,submitted:submitted,written:tx,report:{lines.append($0)})
    }
    try tick(1,nil,0,1)
    precondition(!watch.fresh(at:1))
    watch = HeartbeatWatch()
    try tick(1,1,1,1)
    precondition(watch.fresh(at:2000) && !watch.fresh(at:2001))
    // Reproduce the 2026-12-22 13:28 trace. Pipe 3 status succeeded but the write never completed.
    try tick(2014,nil,423,nil)
    try tick(2431,nil,423,nil)
    try tick(10000,nil,423,nil)
    do { try tick(10023,nil,423,nil); fatalError("missed two-way stall") }
    catch MonitorFailure.receiveGap {
        precondition(lines.last == "Heartbeat timeout stalled=both receiveGapMs=10022 writeAgeMs=9600")
    }
    watch = HeartbeatWatch()
    try tick(100,100,90,100)
    try tick(2200,nil,2190,2200)
    precondition(!watch.fresh(at:2200))
    try tick(2300,2300,nil,nil)
    precondition(watch.fresh(at:2300))
    try tick(4800,4800,2400,nil)
    precondition(!watch.fresh(at:4800))
    try tick(4900,nil,2400,4900)
    precondition(watch.fresh(at:4900))
    do { try tick(14900,14900,4900,nil); fatalError("missed exact timeout") }
    catch MonitorFailure.receiveGap {}
    print("PASS heartbeat replay, stale evidence, both directions and exact deadline")
}

func loginTests() throws {
    try heartbeatRecoveryTests()
    for scenario in LoginCase.allCases {
        try runLogin(scenario)
        print("PASS login", scenario)
    }
    print("Offline login:", LoginCase.allCases.count, "passed. No USB access.")
}

func simulateLogin() throws {
    try runLogin(.slowSuccess, realtime: true)
    print("Simulated login only. No USB access.")
}
