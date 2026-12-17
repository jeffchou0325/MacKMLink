import Foundation

private enum SyncCase: CaseIterable {
    case roundTrip, disabled, pauseResume, conflict, duplicate, failed, timeout, stopPending
    case denied, malformed, screenshot, blocked, unplugged, stale, shortWrite
}

private final class SyncMock: Transport {
    let base: DuplexMock
    let mode: SyncCase
    let board = SimulatedBoard()
    var now: TimeInterval { base.now }
    var ms: Int { base.beats.ms }
    var calls = 0, localEvents = 0, copies = 0, inbound = 0
    var pending: OperationSlot?
    var cancels = 0
    let inboundFrame: [UInt8]
    init(_ mode: SyncCase, realtime: Bool) throws {
        self.mode = mode
        base = try DuplexMock(mode == .denied ? .denied60 : .windows60, realtime: realtime, peerFirst: true)
        base.beats.horizon = 136000
        board.copy("Preexisting")
        let incoming = mode == .duplicate ? PlainText.fixture : ReverseFixture.text
        var payload = try PlainText.command(incoming)
        if mode == .screenshot {
            let body = String(decoding: payload.dropFirst(5), as: UTF8.self)
                .replacingOccurrences(of: "CB_Format_UnicodeText", with: "CB_Format_Bitmap")
            payload = [57,0,0,UInt8(body.utf8.count >> 8),UInt8(truncatingIfNeeded: body.utf8.count)] + body.utf8
        }
        var frame = try Fragment(serial: 77,message: 88,index: 0,count: 1,payload: payload).encoded()
        if mode == .malformed { frame[0] ^= 1 }
        inboundFrame = frame
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func state() -> SyncControl {
        calls += 1
        precondition(base.received >= 3 && base.sent == 2)
        if mode == .stopPending && pending != nil { return .stop }
        if ms >= 5200 && mode != .timeout { return .stop }
        if mode == .disabled || ms < 1800 { return .paused }
        if mode == .pauseResume && ms >= 2400 && ms < 3400 { return .paused }
        if mode == .stale && ms >= 2600 && ms < 3300 { return .paused }
        return .enabled
    }
    func submit(_ slot: OperationSlot) throws {
        guard slot.pipe == 1 && base.sent == 2 else { try base.submit(slot); return }
        precondition(pending == nil && ms >= 2000)
        copies += 1
        let bytes = Array(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity))
        let fragment = try Fragment.parse(bytes)
        let text = try PlainText.decode(bytes)
        precondition(fragment.serial == 2 + copies && fragment.message == fragment.serial)
        precondition(text == PlainText.fixture)
        if mode == .failed { throw TrialError.usb("submit 1", -1) }
        pending = slot
    }
    func poll() {
        base.poll()
        if let slot = pending, mode != .timeout && mode != .stopPending {
            slot.callbackTime = now
            slot.result = (0, mode == .shortWrite ? 12 : slot.capacity)
            precondition(slot.buffer[20] == 0)
            pending = nil
        }
        if ms >= 2000 && localEvents == 0 {
            board.copy(mode == .screenshot ? nil : PlainText.fixture)
            localEvents += 1
        }
        if mode == .pauseResume && ms >= 2700 && localEvents == 1 {
            board.copy("Paused")
            localEvents += 1
        }
        if mode == .duplicate && ms >= 2300 && localEvents == 1 {
            board.copy(PlainText.fixture)
            localEvents += 1
        }
        guard ms >= 2600, let slot = base.read, inbound == 0 || (mode == .roundTrip && ms >= 3000 && inbound == 1) else { return }
        if mode == .conflict { board.copy(PlainText.fixture) }
        inbound += 1
        inboundFrame.withUnsafeBufferPointer { slot.buffer.update(from: $0.baseAddress!, count: $0.count) }
        slot.callbackTime = now
        slot.result = (mode == .unplugged ? -2 : 0, slot.capacity)
        if mode == .disabled || mode == .pauseResume || mode == .unplugged {
            precondition(slot.receivedGeneration == nil && slot.buffer[20] == 0)
        }
        base.read = nil
    }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && pending != nil { cancels += 1; pending = nil }
        else { base.cancel(pipe) }
    }
}

private func runSync(_ mode: SyncCase, realtime: Bool = false) throws {
    let control = MockControl(.slow)
    var messages = [String]()
    func report(_ line: String) { messages.append(line); if realtime { print(line) } }
    var mock: SyncMock?
    var session: TextSyncLink?
    do {
        try withReadyControl(control, guardVendor: {}, sleep: {
            control.delays.append($0)
            if realtime { Thread.sleep(forTimeInterval: $0) }
        }, report: report) {
            let link = try SyncMock(mode, realtime: realtime)
            mock = link
            let sync = TextSyncLink(port: link.board, state: link.state,
                                    pipeStatus: { mode == .blocked ? -1 : 0 })
            session = sync
            _ = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true,
                            login: LoginProbe(peerFirst: true, status: link.base.status),
                            holdAfterLogin: true, sync: sync, report: report)
            switch mode {
            case .roundTrip:
                precondition(sync.sent == 1 && sync.applied == 1 && sync.duplicates == 1)
                precondition(link.board.value == ReverseFixture.text && link.board.writes == 1)
            case .disabled: precondition(link.board.reads == 0 && link.copies == 0 && link.board.writes == 0)
            case .pauseResume: precondition(link.board.value == "Paused" && link.copies == 1 && link.board.reads == 1)
            case .duplicate: precondition(sync.duplicates == 2 && link.copies == 1 && link.board.writes == 0)
            case .conflict: precondition(sync.conflicts == 1 && link.board.writes == 0)
            case .malformed,.stale: precondition(sync.applied == 0 && link.copies == 1)
            case .stopPending: precondition(link.cancels == 1)
            case .screenshot: precondition(link.copies == 0 && link.board.writes == 0)
            default: fatalError("unexpected success")
            }
        }
    } catch LoginFailure.rejected(1) { precondition(mode == .denied && mock?.calls == 0 && mock?.board.reads == 0) }
      catch TrialError.usb("submit 1", -1) { precondition(mode == .failed) }
      catch TrialError.usb("pipe 1 text", -1) { precondition(mode == .blocked && mock?.copies == 0) }
      catch TrialError.usb("pipe 2", -2) { precondition(mode == .unplugged) }
      catch TrialError.shortTransfer { precondition(mode == .shortWrite) }
      catch SyncFailure.writeTimeout { precondition(mode == .timeout && mock?.cancels == 1) }
    precondition(session?.endpoint.enabled == false && mock?.base.cleaned == true)
    precondition(mock?.pending == nil && control.closes == 1)
    for secret in ["Preexisting","Paused","NativeKM-","中文","CP_Content","frame IN","XML kind","4E0061"] {
        precondition(!messages.joined().contains(secret))
    }
}

func syncTests() throws {
    try testActiveCountdown()
    let text = "public.utf8-plain-text"
    precondition(PlainTextPolicy.permits([text]))
    for type in ["public.png","public.tiff","public.jpeg","public.heic","public.file-url",
                 "org.nspasteboard.ConcealedType","org.nspasteboard.TransientType","org.nspasteboard.AutoGeneratedType"] {
        precondition(!PlainTextPolicy.permits([type]) && !PlainTextPolicy.permits([type,text]))
    }
    for mode in SyncCase.allCases {
        try runSync(mode)
        print("PASS sync", mode)
    }
    print("Offline sync:", SyncCase.allCases.count, "scenarios, 17 type checks. No device or pasteboard access.")
}
func simulateTextSync() throws {
    try runSync(.roundTrip, realtime: true)
    print("Synthetic sync only. No device or pasteboard access.")
}

private func testActiveCountdown() throws {
    let link = Mock(.steady)
    let board = SimulatedBoard()
    var state = SyncControl.paused
    let sync = TextSyncLink(port: board, state: { state }, pipeStatus: { 0 })
    var display = -1
    sync.display = { display = $0 }
    func tick(_ seconds: Int, _ expected: Int, running: Bool = true) throws {
        link.ms = seconds * 1000
        let active = try sync.step(link, incoming: nil, canSend: false)
        precondition(active == running && display == expected && board.reads == 0)
    }
    try tick(0,180)
    try tick(80,180)
    state = .enabled
    try tick(90,180)
    try tick(150,120)
    state = .paused
    try tick(160,110)
    board.copy("Paused")
    try tick(240,110)
    state = .enabled
    try tick(250,110)
    try tick(359,1)
    try tick(360,0,running:false)
    sync.finish(link, report: { _ in })
    precondition(!sync.endpoint.enabled)
    print("PASS countdown: preparation, pause, resume, expiry")
}
