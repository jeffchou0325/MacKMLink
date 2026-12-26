import Foundation

enum DuplexCase: CaseIterable {
    case crossed, localFirst, receivedOnly, sentOnly, duplicate, rejected, shortAck, stuckAck
    case busy, malformed, split, corrupt, xmlOnly, invalidName, badTail
    case nearDeadline, afterDeadline
    case windows60, denied60, unknown60
}

private func xmlBody(_ text: String, little: Bool = false) -> [UInt8] {
    let bytes = Array(text.utf8)
    let shifts = little ? [0,8,16,24] : [24,16,8,0]
    return [0x39] + shifts.map { UInt8(truncatingIfNeeded: bytes.count >> $0) } + bytes
}

final class DuplexMock: Transport {
    let scenario: DuplexCase
    let peerFirst: Bool
    let beats: Mock
    var now: TimeInterval { beats.now }
    var frames = [[UInt8]]()
    var read: OperationSlot?, write: OperationSlot?
    var sent = 0, received = 0, checks = 0
    var cleaned: Bool { read == nil && write == nil && beats.pending.isEmpty }
    init(_ scenario: DuplexCase, realtime: Bool, peerFirst: Bool = false) throws {
        self.peerFirst = peerFirst
        self.scenario = scenario
        beats = Mock(.different, realtime: realtime)
        var request = try Login(os: 32, codePage: 0, name: "PrivateUser").encoded()
        var reply = LoginReply(result: scenario == .rejected ? 1 : 0, os: 32).fixture
        reply += [UInt8](repeating: 0, count: 10)
        if [.windows60,.denied60,.unknown60].contains(scenario) {
            reply += [UInt8](repeating: 0x57, count: 16)
            if scenario == .denied60 { reply[2] = 1 }
            if scenario == .unknown60 { reply[24] = 0 }
        }
        if scenario == .badTail { reply[43] = 1 }
        if scenario == .malformed { request[4] = 240 }
        if scenario == .invalidName { request[5] = 255 }
        let xml = xmlBody("<OTIMSG><NP_Cmd>Cmd_Post_Remote_KM_Setting_Info</NP_Cmd><ExtraXmlParam>PrivateText</ExtraXmlParam></OTIMSG>")
        let messages: [[UInt8]]
        switch scenario {
        case .localFirst,.nearDeadline,.afterDeadline: messages = [reply, request]
        case .receivedOnly: messages = [reply]
        case .sentOnly: messages = [request, xml]
        case .xmlOnly: messages = [xml]
        case .duplicate: messages = [request, request, xml, reply]
        case .rejected: messages = [reply]
        default: messages = [request, xml, reply]
        }
        for (i, body) in messages.enumerated() {
            var frame = try Fragment(serial: UInt32(i+1), message: UInt32(i+9), index: 0,
                count: scenario == .split && i == 0 ? 2 : 1, payload: body).encoded()
            if scenario == .corrupt && i == 0 { frame[frame.count-1] ^= 1 }
            frames.append(frame)
        }
    }
    func layout() throws -> [Pipe] { try beats.layout() }
    func ensureVendorStopped() throws { try beats.ensureVendorStopped() }
    func status() -> Int32 {
        checks += 1
        return scenario == .busy && checks == 2 ? -1 : 0
    }
    func submit(_ slot: OperationSlot) throws {
        switch slot.pipe {
        case 1:
            precondition(write == nil && sent < 2 && read != nil)
            sent += 1
            let bytes = Array(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity))
            let frame = try Fragment.parse(bytes)
            precondition(frame.serial == sent && frame.message == sent && frame.index == 0 && frame.count == 1)
            if peerFirst { precondition(received > 0) }
            if sent == (peerFirst ? 2 : 1) { precondition(frame.payload == [1,16,0,0,13] + "NativeKM-Test".utf8) }
            else {
                precondition(received > 0 && frame.payload.count == 44)
                let expected: [UInt8] = [161,1,0] + [UInt8](repeating: 0, count: 16)
                precondition(frame.payload.prefix(19).elementsEqual(expected))
                precondition(frame.payload[19..<34].elementsEqual([3,0,0,0,0,79,83,86,69,82,83,73,79,78,16]))
                precondition(bytes[54..<(bytes.count-20)].allSatisfy { $0 == 0 })
            }
            write = slot
        case 2: precondition(read == nil); read = slot
        default: try beats.submit(slot)
        }
    }
    func poll() {
        beats.poll()
        let ack = sent == (peerFirst ? 1 : 2)
        if let slot = write, !(ack && scenario == .stuckAck),
           !(scenario == .crossed && received == 0) {
            slot.callbackTime = now
            slot.result = (0, ack && scenario == .shortAck ? 64 : slot.capacity)
            write = nil
        }
        guard let slot = read, peerFirst || sent >= 1, received < frames.count else { return }
        if peerFirst && received == 0 && beats.ms < 1300 { return }
        if received == 1 {
            if scenario == .nearDeadline && beats.ms < 20500 { return }
            if scenario == .afterDeadline && beats.ms < 20520 { return }
        }
        frames[received].withUnsafeBufferPointer { slot.buffer.update(from: $0.baseAddress!, count: $0.count) }
        received += 1
        slot.callbackTime = now
        slot.result = (0, slot.capacity)
        precondition(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity).allSatisfy { $0 == 0 })
        read = nil
    }
    func cancel(_ pipe: UInt8) {
        switch pipe {
        case 1: precondition(write != nil); write = nil
        case 2: precondition(read != nil); read = nil
        default: beats.cancel(pipe)
        }
    }
}

private func runPeerFirst(_ scenario: DuplexCase, realtime: Bool = false) throws {
    let control = MockControl(.slow)
    var log = [String]()
    func report(_ line: String) { log.append(line); if realtime { print(line) } }
    try withReadyControl(control, guardVendor: {}, sleep: {
        control.delays.append($0)
        if realtime { Thread.sleep(forTimeInterval: $0) }
    }, report: report) {
        let link = try DuplexMock(scenario, realtime: realtime, peerFirst: true)
        link.beats.horizon = 75000
        let probe = LoginProbe(peerFirst: true, status: link.status)
        do {
            _ = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true, login: probe, report: report)
            precondition([.windows60,.duplicate].contains(scenario) && link.sent == 2)
            precondition(probe.local == .accepted && probe.peer == .responseWritten)
        } catch LoginFailure.peerRequestTimeout {
            precondition([.xmlOnly,.invalidName,.corrupt,.split,.receivedOnly].contains(scenario) && link.sent == 0)
        } catch LoginFailure.replyTimeout {
            precondition([.localFirst,.sentOnly].contains(scenario) && link.sent == 2 && probe.local == .awaitingReply)
        } catch TrialError.shortTransfer { precondition(scenario == .shortAck && link.sent == 1) }
          catch LoginFailure.writeTimeout { precondition(scenario == .stuckAck && link.sent == 1) }
          catch LoginFailure.rejected(1) { precondition(scenario == .denied60 && probe.local == .rejected) }
        precondition(link.cleaned && !log.joined().contains("Private"))
        if link.sent == 2 {
            let done = log.firstIndex { $0.hasPrefix("peer login response OUT completed") }!
            let request = log.firstIndex { $0.hasPrefix("frame OUT") && $0.contains(" command=0x01") }!
            precondition(done < request)
        }
    }
    precondition(control.closes == 1)
}

func peerFirstTests() throws {
    let cases: [DuplexCase] = [.windows60,.duplicate,.xmlOnly,.invalidName,.corrupt,.split,.receivedOnly,
                               .localFirst,.sentOnly,.shortAck,.stuckAck,.denied60]
    for scenario in cases { try runPeerFirst(scenario) }
    print("Offline peer first:", cases.count, "passed. No USB access.")
}

func simulatePeerFirst() throws { try runPeerFirst(.windows60, realtime: true) }

private func runDuplex(_ scenario: DuplexCase, realtime: Bool = false) throws {
    let control = MockControl(.slow)
    var log = [String]()
    func report(_ text: String) { log.append(text); if realtime { print(text) } }
    try withReadyControl(control, guardVendor: {}, sleep: {
        control.delays.append($0)
        if realtime { Thread.sleep(forTimeInterval: $0) }
    }, report: report) {
        let link = try DuplexMock(scenario, realtime: realtime)
        link.beats.horizon = 55000
        let probe = LoginProbe(duplex: true, status: link.status)
        do {
            _ = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true, login: probe, report: report)
            precondition([.crossed,.localFirst,.duplicate,.nearDeadline,.windows60].contains(scenario))
            precondition(probe.local == .accepted && probe.peer == .responseWritten && link.sent == 2)
        } catch LoginFailure.replyTimeout {
            switch scenario {
            case .sentOnly,.badTail,.unknown60:
                precondition(probe.local == .awaitingReply && probe.peer == .responseWritten)
            case .xmlOnly: precondition(probe.local == .awaitingReply && probe.peer == .unseen)
            default: throw LoginFailure.replyTimeout
            }
        } catch LoginFailure.peerRequestTimeout {
            precondition([.receivedOnly,.malformed,.invalidName,.split,.corrupt,.afterDeadline].contains(scenario))
            precondition(probe.local == .accepted && probe.peer == .unseen)
        } catch LoginFailure.rejected(1) { precondition([.rejected,.denied60].contains(scenario) && probe.local == .rejected) }
          catch TrialError.shortTransfer { precondition(scenario == .shortAck && probe.peer != .responseWritten) }
          catch LoginFailure.writeTimeout { precondition(scenario == .stuckAck && probe.peer != .responseWritten) }
          catch TrialError.usb("pipe 1 before",-1) { precondition(scenario == .busy && probe.peer == .requested) }
        precondition(link.cleaned && link.sent == (probe.peer == .unseen || probe.peer == .requested ? 1 : 2))
        precondition(!log.joined().contains("Private"))
        if scenario == .crossed { precondition(log.contains("XML kind=Cmd_Post_Remote_KM_Setting_Info")) }
        if scenario == .duplicate { precondition(log.contains("Ignored repeated peer login request")) }
        if scenario == .unknown60 { precondition(log.joined().contains("resultByte=0 extraFlag=3 osMarker=false unknownLayout")) }
        if scenario == .windows60 { precondition(log.joined().contains("osMarker=true loginResult=0")) }
    }
    precondition(control.closes == 1)
}

func duplexTests() throws {
    for scenario in DuplexCase.allCases {
        try runDuplex(scenario)
        print("PASS duplex", scenario)
    }
    let fixtures = [
        ("<OTIMSG><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd></OTIMSG>", "Cmd_Transfer_Clipboard"),
        ("<OTIMSG><ExtraXmlCommand>HookAppService</ExtraXmlCommand></OTIMSG>", "HookAppService"),
        ("<OTIMSG><NP_Cmd>PrivateName</NP_Cmd></OTIMSG>", "unknown"),
        ("<OTIMSG><ExtraXmlParam><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd></ExtraXmlParam></OTIMSG>", "unknown"),
        ("<OTIMSG><NP_Cmd><![CDATA[Cmd_Check_Bridge_Block_Status]]></NP_Cmd></OTIMSG>", "Cmd_Check_Bridge_Block_Status"),
        ("<OTIMSG><NP_Cmd>Cmd_Transfer_Clipboard</OTIMSG>", "malformed"),
        ("<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam>Private</ExtraXmlParam>", "HookAppService fragment"),
        ("<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><OTIMSG><NP_Cmd>Cmd_Check_Bridge_Block_Status</NP_Cmd></OTIMSG></ExtraXmlParam>", "HookAppService inner=Cmd_Check_Bridge_Block_Status fragment"),
        ("<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><NP_Cmd>PrivateName</NP_Cmd></ExtraXmlParam>", "HookAppService fragment"),
        ("<ExtraXmlCommand>HookAppService</ExtraXmlCommand><ExtraXmlParam><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd></ExtraXmlParam>", "HookAppService inner=Cmd_Transfer_Clipboard fragment"),
        ("<NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd>\0", "Cmd_Transfer_Clipboard"),
        ("<NP_Cmd><Private/></NP_Cmd>", "nestedCommand"),
        ("<NP_Cmd>" + String(repeating: "x", count: 97) + "</NP_Cmd>", "commandLimit"),
        ("<!DOCTYPE test><OTIMSG/>", "unsupported")
    ]
    for (xml, expected) in fixtures {
        for little in [false,true] {
            let frame = try Fragment(serial: 1, message: 1, index: 0, count: 1, payload: xmlBody(xml, little: little)).encoded()
            let info = frame.withUnsafeBufferPointer(LoginProbe.inspectPeer)
            precondition(!info.login && info.xml == expected)
        }
    }
    let text = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><OTIMSG><NP_Cmd>Cmd_Transfer_Clipboard</NP_Cmd></OTIMSG>"
    let le = [UInt8](text.data(using: .utf16LittleEndian)!)
    let be = [UInt8](text.data(using: .utf16BigEndian)!)
    let encodings: [([UInt8],String)] = [
        ([255,254] + le,"Cmd_Transfer_Clipboard utf16le"),
        ([254,255] + be,"Cmd_Transfer_Clipboard utf16be"),
        ([0xff],"invalidEncoding"),
        ([60,65,47,62,0,0],"unsupported")
    ]
    for (bytes, expected) in encodings {
        let n = bytes.count
        let body: [UInt8] = [57,0,0,UInt8(n >> 8),UInt8(truncatingIfNeeded: n)] + bytes
        let frame = try Fragment(serial: 1, message: 1, index: 0, count: 1, payload: body).encoded()
        precondition(frame.withUnsafeBufferPointer(LoginProbe.inspectPeer).xml == expected)
    }
    for (command, kind) in [(UInt8(0xad),"DomainFolders"),(0xa4,"DriveInfo")] {
        let frame = try Fragment(serial: 1, message: 1, index: 0, count: 1,
                                 payload: [command] + "Private".utf8).encoded()
        let info = frame.withUnsafeBufferPointer(LoginProbe.classify)
        precondition(info.result == nil && info.summary.hasSuffix("kind=" + kind) && !info.summary.contains("Private"))
    }
    let invalidLength = try Fragment(serial: 1, message: 1, index: 0, count: 1,
                                     payload: [57,0,0,0,255,60,65,47,62]).encoded()
    precondition(invalidLength.withUnsafeBufferPointer(LoginProbe.inspectPeer).xml == "invalidLength")
    print("Offline duplex:", DuplexCase.allCases.count, "passed; XML:", fixtures.count * 2 + encodings.count + 1,
          "passed; command labels: 2 passed. No USB access.")
}

func simulateDuplex() throws {
    try runDuplex(.crossed, realtime: true)
    print("Simulated duplex only. No USB access.")
}

private enum HoldCase: CaseIterable {
    case steady, recovered, silent, stuck, logout, newLogin, conflictingReply, denied, vendorRestart, unplug
}

private final class HoldMock: Transport {
    let base: DuplexMock
    let mode: HoldCase
    var now: TimeInterval { base.now }
    var start: TimeInterval?
    var elapsed: TimeInterval { start.map { now - $0 } ?? 0 }

    init(_ mode: HoldCase, realtime: Bool) throws {
        self.mode = mode
        base = try DuplexMock(mode == .denied ? .denied60 : .windows60, realtime: realtime, peerFirst: true)
        base.beats.horizon = 136000
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws {
        if mode == .vendorRestart && elapsed > 5 { throw TrialError.vendorActive }
        try base.ensureVendorStopped()
    }
    func submit(_ slot: OperationSlot) throws { try base.submit(slot) }
    func cancel(_ pipe: UInt8) { base.cancel(pipe) }
    func poll() {
        let pause = mode == .recovered && elapsed >= 5 && elapsed < 8
        let holdIn = pause || (mode == .silent && elapsed >= 5)
        let holdOut = pause || (mode == .stuck && elapsed >= 5)
        let input = holdIn ? base.beats.pending.removeValue(forKey: 4) : nil
        let output = holdOut ? base.beats.pending.removeValue(forKey: 3) : nil
        base.poll()
        if let input { base.beats.pending[4] = input }
        if let output { base.beats.pending[3] = output }
        guard elapsed >= 5, base.frames.count == 3 else { return }
        switch mode {
        case .logout:
            base.frames.append(try! Fragment(serial: 4, message: 12, index: 0, count: 1, payload: [2,0]).encoded())
        case .newLogin: base.frames.append(base.frames[0])
        case .conflictingReply:
            var reply = base.frames[2]
            reply[22] = 1
            base.frames.append(reply)
        case .unplug:
            if let slot = base.read {
                slot.callbackTime = now
                slot.result = (-2,0)
                base.read = nil
            }
        default: base.frames.append(base.frames[1])
        }
    }
}

private func runHold(_ mode: HoldCase, realtime: Bool = false) throws {
    let control = MockControl(.slow)
    var log = [String]()
    var mock: HoldMock?
    func report(_ text: String) {
        log.append(text)
        if text.hasPrefix("Handshake confirmed"), let mock { mock.start = mock.now }
        if realtime { print(text) }
    }
    do {
        try withReadyControl(control, guardVendor: {}, sleep: {
            control.delays.append($0)
            if realtime { Thread.sleep(forTimeInterval: $0) }
        }, report: report) {
            let link = try HoldMock(mode, realtime: realtime)
            mock = link
            let probe = LoginProbe(peerFirst: true, status: link.base.status)
            let result = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true,
                                     login: probe, holdAfterLogin: true, report: report)
            precondition(mode == .steady || mode == .recovered)
            precondition(link.elapsed >= 59.999 && result.elapsed >= 60000 && result.dataReads == 4)
            precondition(log.filter { $0.hasPrefix("Handshake confirmed") }.count == 1)
            if !realtime && mode == .steady {
                precondition(log.contains { $0.hasPrefix("postLogin elapsedMs=60000 out=149 in=120 dataReads=1 ") }, log.filter { $0.hasPrefix("postLogin") }.last ?? "no summary")
            }
            if mode == .recovered {
                precondition(log.contains { $0.hasPrefix("warning pipe=4") })
                precondition(log.contains { $0.hasPrefix("recovered pipe=4") })
            }
        }
    } catch MonitorFailure.receiveGap {
        precondition(mode == .silent && log.contains { $0.hasPrefix("Heartbeat stopped phase=afterLogin ") })
    }
      catch MonitorFailure.writeTimeout { precondition(mode == .stuck) }
      catch HoldFailure.peerLogout { precondition(mode == .logout) }
      catch HoldFailure.newLogin { precondition(mode == .newLogin) }
      catch HoldFailure.conflictingReply { precondition(mode == .conflictingReply) }
      catch LoginFailure.rejected(1) { precondition(mode == .denied && mock?.start == nil) }
      catch TrialError.vendorActive { precondition(mode == .vendorRestart) }
      catch TrialError.usb("pipe 2", -2) { precondition(mode == .unplug) }
    precondition(control.closes == 1 && !control.opened)
    precondition(mock?.base.cleaned == true && mock?.base.sent == 2)
    precondition(!log.joined().contains("Private"))
}

func holdTests() throws {
    for mode in HoldCase.allCases {
        try runHold(mode)
        print("PASS hold", mode)
    }
    print("Offline hold:", HoldCase.allCases.count, "passed. No USB access.")
}

func simulateHold() throws {
    try runHold(.steady, realtime: true)
    print("Simulated hold only. No USB access.")
}

private enum TextCase: CaseIterable {
    case success, denied, notReady, blockedPipe, shortWrite, timedOut, interrupted, rejectedSubmit, loggedOut
}

private final class TextLink: Transport {
    let base: DuplexMock
    let mode: TextCase
    var now: TimeInterval { base.now }
    var outgoing: OperationSlot?
    var writes = 0
    var acceptedAt: TimeInterval?
    init(_ mode: TextCase, realtime: Bool) throws {
        self.mode = mode
        base = try DuplexMock(mode == .denied ? .denied60 : .windows60, realtime: realtime, peerFirst: true)
        base.beats.horizon = 136000
        if mode == .loggedOut {
            base.frames.append(try Fragment(serial: 4,message: 4,index: 0,count: 1,payload: [2,0]).encoded())
        }
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws { try base.ensureVendorStopped() }
    func submit(_ slot: OperationSlot) throws {
        guard slot.pipe == 1, base.sent == 2 else { try base.submit(slot); return }
        writes += 1
        precondition(writes == 1 && base.write == nil && base.received == 3)
        precondition(now - acceptedAt! >= 1)
        let frame = Array(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity))
        let part = try Fragment.parse(frame)
        precondition(part.serial == 3 && part.message == 3 && part.payload.first == 57)
        let text = try PlainText.decode(frame)
        precondition(text == "NativeKM-Test | 中文 & <OK>\n🙂")
        if mode == .rejectedSubmit { throw TrialError.usb("submit 1", -1) }
        outgoing = slot
    }
    func poll() {
        base.poll()
        if acceptedAt == nil && base.received == 3 { acceptedAt = now }
        guard let slot = outgoing, mode != .timedOut else { return }
        slot.callbackTime = now
        slot.result = (mode == .interrupted ? -2 : 0, mode == .shortWrite ? 63 : slot.capacity)
        outgoing = nil
    }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && outgoing != nil { outgoing = nil }
        else { base.cancel(pipe) }
    }
}

private func runText(_ scenario: TextCase, realtime: Bool = false) throws {
    let control = MockControl(scenario == .notReady ? .absent : .slow)
    var log = [String]()
    var mock: TextLink?
    func report(_ line: String) {
        log.append(line)
        if realtime { print(line) }
    }
    do {
        try withReadyControl(control, guardVendor: {}, sleep: {
            control.delays.append($0)
            if realtime { Thread.sleep(forTimeInterval: $0) }
        }, report: report) {
            let link = try TextLink(scenario, realtime: realtime)
            mock = link
            let probe = LoginProbe(peerFirst: true, status: link.base.status)
            _ = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true, login: probe,
                            holdAfterLogin: true, fixedTextStatus: { scenario == .blockedPipe ? -1 : 0 },
                            report: report)
            precondition(scenario == .success && link.now - link.acceptedAt! >= 6)
        }
    } catch InitFailure.notReady { precondition(scenario == .notReady) }
      catch HoldFailure.peerLogout { precondition(scenario == .loggedOut) }
      catch LoginFailure.rejected(1) { precondition(scenario == .denied) }
      catch TrialError.usb("pipe 1 fixed text",-1) { precondition(scenario == .blockedPipe) }
      catch TrialError.usb("pipe 1",-2) { precondition(scenario == .interrupted) }
      catch TrialError.usb("submit 1",-1) { precondition(scenario == .rejectedSubmit) }
      catch TrialError.shortTransfer { precondition(scenario == .shortWrite) }
      catch FixedTextFailure.writeTimeout { precondition(scenario == .timedOut) }
    let blocked = [TextCase.denied,.notReady,.blockedPipe,.loggedOut].contains(scenario)
    precondition((mock?.writes ?? 0) == (blocked ? 0 : 1))
    precondition(mock?.outgoing == nil && mock?.base.cleaned != false && control.closes == 1)
    precondition(!log.joined().contains("NativeKM-Test") && !log.joined().contains("XML kind="))
}
func fixedTextTests() throws {
    for scenario in TextCase.allCases { try runText(scenario) }
    print("Offline fixed text:", TextCase.allCases.count, "passed. No USB access.")
}
func simulateFixedText() throws { try runText(.success, realtime: true) }

private enum ReverseCase: CaseIterable {
    case match, otherThenMatch, oldOutboundOnly, onlyBeforeLogin, denied, invalid, partial
    case logout, reconnect, unplugged, vendorRestart, noTraffic, duringTimeout
}

private final class ReverseMock: Transport {
    let base: DuplexMock
    let mode: ReverseCase
    let target: [UInt8]
    var now: TimeInterval { base.now }
    var armed: TimeInterval?
    var injected = 0
    var elapsed: TimeInterval { armed.map { now - $0 } ?? 0 }
    init(_ mode: ReverseCase, realtime: Bool) throws {
        self.mode = mode
        base = try DuplexMock(mode == .denied ? .denied60 : .windows60, realtime: realtime, peerFirst: true)
        base.beats.horizon = 136000
        target = try Fragment(serial: 10, message: 10, index: 0, count: 1,
                              payload: PlainText.command(ReverseFixture.text)).encoded()
        if mode == .onlyBeforeLogin { base.frames[1] = target }
    }
    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws {
        if mode == .vendorRestart && elapsed > 1 { throw TrialError.vendorActive }
        try base.ensureVendorStopped()
    }
    func submit(_ slot: OperationSlot) throws {
        if slot.pipe == 2 { precondition(slot.compareFixedText == (armed != nil)) }
        try base.submit(slot)
    }
    func cancel(_ pipe: UInt8) { base.cancel(pipe) }
    func poll() {
        base.poll()
        let delay: TimeInterval = mode == .duringTimeout ? 60 : 2
        guard elapsed >= delay, let slot = base.read, injected == 0 || (mode == .otherThenMatch && injected == 1) else { return }
        var bytes = target
        var status: Int32 = 0
        var length = bytes.count
        switch mode {
        case .onlyBeforeLogin,.noTraffic: return
        case .otherThenMatch:
            if injected == 0 {
                bytes = try! Fragment(serial: 11,message: 11,index: 0,count: 1,
                    payload: PlainText.command("PrivateContent")).encoded()
            }
        case .oldOutboundOnly:
            bytes = try! Fragment(serial: 3,message: 3,index: 0,count: 1,
                payload: PlainText.command(PlainText.fixture)).encoded()
        case .invalid: bytes[bytes.count-1] ^= 1
        case .partial: length -= 1
        case .logout: bytes = try! Fragment(serial: 8,message: 8,index: 0,count: 1,payload: [2,0]).encoded()
        case .reconnect: bytes = base.frames[0]
        case .unplugged: status = -2
        default: break
        }
        bytes.withUnsafeBufferPointer { slot.buffer.update(from: $0.baseAddress!, count: $0.count) }
        slot.callbackTime = now
        slot.result = (status, length)
        injected += 1
        precondition(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity).allSatisfy { $0 == 0 })
        precondition(slot.xmlKind == nil && (slot.frameSummary ?? "").isEmpty)
        base.read = nil
    }
}

private func runReverse(_ mode: ReverseCase, realtime: Bool = false) throws {
    let control = MockControl(.slow)
    var mock: ReverseMock?
    var log = [String]()
    func report(_ line: String) {
        if line == "Ready for Windows copy" { mock?.armed = mock?.now }
        log.append(line)
        if realtime { print(line) }
    }
    do {
        try withReadyControl(control, guardVendor: {}, sleep: {
            control.delays.append($0)
            if realtime { Thread.sleep(forTimeInterval: $0) }
        }, report: report) {
            let link = try ReverseMock(mode, realtime: realtime)
            mock = link
            _ = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true,
                login: LoginProbe(peerFirst: true, status: link.base.status), holdAfterLogin: true,
                receiveFixedText: true, report: report)
            precondition(mode == .match || mode == .otherThenMatch)
            precondition(link.injected == (mode == .match ? 1 : 2))
        }
    } catch FixedTextFailure.noMatch {
        precondition([.oldOutboundOnly,.onlyBeforeLogin,.invalid,.partial,.noTraffic,.duringTimeout].contains(mode))
    } catch HoldFailure.peerLogout { precondition(mode == .logout) }
      catch HoldFailure.newLogin { precondition(mode == .reconnect) }
      catch LoginFailure.rejected(1) { precondition(mode == .denied && mock?.armed == nil) }
      catch TrialError.vendorActive { precondition(mode == .vendorRestart) }
      catch TrialError.usb("pipe 2",-2) { precondition(mode == .unplugged) }
    precondition(mock?.base.cleaned == true && mock?.base.sent == 2 && control.closes == 1)
    precondition(log.contains("Reverse fixed text matched") == (mode == .match || mode == .otherThenMatch))
    for forbidden in ["frame IN", "XML kind", "Private", "NativeKM-WIN", "4E006100"] {
        precondition(!log.joined().contains(forbidden))
    }
}

func reverseTextTests() throws {
    for mode in ReverseCase.allCases { try runReverse(mode) }
    print("Offline reverse:", ReverseCase.allCases.count, "passed. No USB access.")
}
func simulateReverseText() throws {
    try runReverse(.otherThenMatch, realtime: true)
    print("Synthetic reverse test only. No USB or pasteboard access.")
}
