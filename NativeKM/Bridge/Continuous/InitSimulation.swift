import Foundation

enum InitCase: CaseIterable {
    case fast, slow, resume, mismatch, absent, localSleep, remoteSleep, unstable
    case openDenied, shortRead, readFailed, vendorRestart, bodyFailed, closeFailed
}

final class MockControl: StatusControl {
    let scenario: InitCase
    var opened = false, closes = 0, reads = 0
    var delays = [TimeInterval]()
    init(_ scenario: InitCase) { self.scenario = scenario }
    func open() throws {
        precondition(!opened && closes == 0)
        if scenario == .openDenied { throw TrialError.usb("open control", -1) }
        opened = true
    }
    func close() -> Int32 {
        precondition(opened)
        opened = false
        closes += 1
        return scenario == .closeFailed ? -3 : 0
    }
    func read(_ request: inout IOUSBDevRequestTO) -> Int32 {
        precondition(opened && delays.count == reads + 1)
        precondition(delays.last == (reads == 0 ? 1.0 : 0.5))
        precondition(request.bmRequestType == 0xc0 && request.bRequest == 0xf1)
        precondition(request.wLength == 2 && request.wIndex == 0 && request.wValue == 0)
        precondition(request.noDataTimeout == 1000 && request.completionTimeout == 1000)
        reads += 1
        let pair: (UInt8, UInt8)
        switch scenario {
        case .slow: pair = (0,2)
        case .resume: pair = reads == 1 ? (4,14) : (4,6)
        case .mismatch: pair = reads % 2 == 0 ? (0,6) : (4,2)
        case .absent: pair = (0,0)
        case .localSleep: pair = (12,6)
        case .remoteSleep: pair = (4,14)
        case .unstable: pair = reads == 7 ? (0,10) : (0,2)
        case .readFailed: return -2
        default: pair = (4,6)
        }
        let buffer = request.pData!.assumingMemoryBound(to: UInt8.self)
        buffer[0] = pair.0
        buffer[1] = pair.1
        request.wLenDone = scenario == .shortRead ? 1 : 2
        return 0
    }
}

func initializationTests() throws {
    for scenario in InitCase.allCases {
        let control = MockControl(scenario)
        var starts = 0
        let link = DataMock(.mixed)
        do {
            try withReadyControl(control, guardVendor: {
                if scenario == .vendorRestart && control.reads > 0 { throw TrialError.vendorActive }
            }, sleep: { control.delays.append($0) }, report: { _ in }) {
                precondition(control.opened)
                starts += 1
                if scenario == .bodyFailed { throw MonitorFailure.writeTimeout }
                let result = try monitor(link, dataRead: true, outStatus: { 0 }, activityMode: true)
                precondition(result.sent == 75 && result.dataReads == 2 && link.empty)
            }
            switch scenario {
            case .fast: precondition(control.reads == 1)
            case .slow: precondition(control.reads == 8 && control.delays.reduce(0,+) == 4.5)
            case .resume: precondition(control.reads == 2)
            default: fatalError("unexpected success")
            }
        } catch InitFailure.notReady {
            precondition([.mismatch,.absent,.localSleep,.remoteSleep,.unstable].contains(scenario))
            precondition(control.reads == 12 && control.delays.reduce(0,+) == 6.5)
        } catch InitFailure.badLength(1) { precondition(scenario == .shortRead) }
          catch TrialError.usb("open control", -1) { precondition(scenario == .openDenied) }
          catch TrialError.usb("F1", -2) { precondition(scenario == .readFailed) }
          catch TrialError.usb("close control", -3) { precondition(scenario == .closeFailed) }
          catch TrialError.vendorActive { precondition(scenario == .vendorRestart) }
          catch MonitorFailure.writeTimeout { precondition(scenario == .bodyFailed) }
        let shouldStart = [InitCase.fast,.slow,.resume,.bodyFailed,.closeFailed].contains(scenario)
        precondition(starts == (shouldStart ? 1 : 0))
        if !shouldStart { precondition(link.order.isEmpty) }
        precondition(!control.opened && control.closes == (scenario == .openDenied ? 0 : 1))
        print("PASS initialization", scenario)
    }
    print("Offline initialization:", InitCase.allCases.count, "passed. No USB access.")
}

func simulateInitialization() throws {
    let start = ProcessInfo.processInfo.systemUptime
    let control = MockControl(.slow)
    try withReadyControl(control, guardVendor: {}, sleep: {
        control.delays.append($0)
        Thread.sleep(forTimeInterval: $0)
    }) {
        precondition(control.reads == 8 && ProcessInfo.processInfo.systemUptime - start >= 4.5)
        let mock = DataMock(.mixed, realtime: true)
        let result = try monitor(mock, dataRead: true, outStatus: { 0 }, activityMode: true, report: { print($0) })
        precondition(result.elapsed >= 30000 && result.dataReads == 2 && mock.empty)
    }
    precondition(control.closes == 1 && !control.opened)
    print("Wall-clock initialization simulation only. No USB access.")
}
