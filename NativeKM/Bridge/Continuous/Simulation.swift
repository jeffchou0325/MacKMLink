import Foundation

enum Scenario: CaseIterable {
    case steady, different, boundary, quiet, stalled, unplugged, shortRead, shortWrite
    case vendorActive, relaunched, badLayout, rejectWrite, lateWrite, lostAfterStart, pause
    case pollBeforeSecond, secondPending, slowSubmit, lateObservation, secondRejected
}

final class Mock: Transport {
    let scenario: Scenario
    let realtime: Bool
    let start = ProcessInfo.processInfo.systemUptime
    var ms = 0, nextIn = 500, lastWrite = -400
    var now: TimeInterval { realtime ? ProcessInfo.processInfo.systemUptime - start : Double(ms) / 1000 }
    var pending = [UInt8:OperationSlot]()
    var writes = [Int]()
    var cancelled = [UInt8]()
    var horizon = 30000
    init(_ scenario: Scenario, realtime: Bool = false) {
        self.scenario = scenario
        self.realtime = realtime
        if reproducing { nextIn = 0 }
        if scenario == .boundary { nextIn = 2000 }
    }
    var reproducing: Bool {
        [.pollBeforeSecond, .secondPending, .slowSubmit, .lateObservation, .secondRejected].contains(scenario)
    }
    func ensureVendorStopped() throws {
        if scenario == .lateObservation && ms == 1000 { ms = 2013 }
        if scenario == .vendorActive || (scenario == .relaunched && ms >= 3000) { throw TrialError.vendorActive }
    }
    func layout() throws -> [Pipe] {
        let addresses: [UInt8] = scenario == .badLayout ? [8,137,139,10] : [8,137,10,139]
        return addresses.map { Pipe(address: $0, type: 2, maxPacket: 512) }
    }
    func submit(_ op: OperationSlot) throws {
        precondition(pending[op.pipe] == nil)
        if op.pipe == 3 {
            precondition(pending[4] != nil)
            let bytes = UnsafeBufferPointer(start: op.buffer, count: 63)
            precondition(bytes.first == 1 && bytes.dropFirst().allSatisfy { $0 == 0 })
            if scenario == .rejectWrite { throw TrialError.usb("submit", -1) }
            if scenario == .secondRejected && writes.count == 1 { throw TrialError.usb("second", -1) }
            if !realtime { precondition(ms - lastWrite >= 400 && ms < horizon - 200) }
            lastWrite = ms
            writes.append(ms)
            if scenario == .slowSubmit && writes.count == 2 { ms = 2013 }
        } else { precondition(op.pipe == 4) }
        pending[op.pipe] = op
    }
    func poll() {
        if reproducing {
            if writes.count == 1 && ms == 0 && nextIn == 0 {
                for op in pending.values {
                    op.buffer[0] = 9
                    op.callbackTime = now
                    op.result = (0, 63)
                }
                pending.removeAll()
                nextIn = 500
            } else if scenario == .pollBeforeSecond {
                ms = 2013
            } else {
                ms = min(ms + 20, 2013)
                if scenario == .lateObservation && ms == 1000 {
                    for op in pending.values {
                        op.callbackTime = now
                        op.result = (0, 63)
                    }
                    pending.removeAll()
                }
            }
            return
        }
        if realtime {
            Thread.sleep(forTimeInterval: 0.02)
            ms = Int((now * 1000).rounded())
        } else { ms += 20 }
        if scenario == .pause && ms == 1000 { ms += 3000 }
        precondition(ms < horizon + 2000)
        if scenario != .stalled && !(scenario == .lateWrite && ms >= 29600),
           let op = pending.removeValue(forKey: 3) {
            op.callbackTime = now
            op.result = (0, scenario == .shortWrite ? 62 : 63)
        }
        if ms >= nextIn && scenario != .quiet && !(scenario == .lostAfterStart && ms > 5000),
           let op = pending.removeValue(forKey: 4) {
            op.buffer[0] = scenario == .different ? 9 : 1
            op.callbackTime = now
            op.result = (scenario == .unplugged ? -2 : 0, scenario == .shortRead ? 62 : 63)
            nextIn += scenario == .boundary ? 2000 : 500
        }
    }
    func cancel(_ pipe: UInt8) {
        precondition(pending.removeValue(forKey: pipe) != nil)
        cancelled.append(pipe)
    }
}

func tests() throws {
    for scenario in Scenario.allCases {
        let mock = Mock(scenario)
        var log = [String]()
        do {
            let stats = try monitor(mock, report: { log.append($0) })
            precondition([.steady,.different,.boundary].contains(scenario))
            precondition(stats.elapsed == 30000 && stats.sent == 75)
            precondition(stats.received == (scenario == .boundary ? 15 : 60))
            precondition(stats.maxReceiveGap == (scenario == .boundary ? 2000 : 500))
            precondition(stats.differing == (scenario == .different ? 60 : 0))
        } catch let e as MonitorFailure {
            switch scenario {
            case .quiet, .lostAfterStart, .pause: precondition(e == .receiveGap)
            case .pollBeforeSecond, .secondPending, .slowSubmit, .lateObservation:
                precondition(e == .receiveGap)
                precondition(log.contains("gap at=2013 inMs=2013 outMs=2013"))
                precondition(log.last == "Final elapsedMs=2013 out=1 in=1 different=1 maxInGapMs=2013 maxOutGapMs=2013")
                switch scenario {
                case .pollBeforeSecond:
                    precondition(mock.writes == [0] && log.contains("poll=0 duration=2013"))
                case .secondPending:
                    precondition(log.contains("pipe=3 #2 submit=400 queued=400"))
                    precondition(log.contains("pipe=3 #2 pendingSince=400 at=2013 cancelRequested"))
                case .slowSubmit:
                    precondition(log.contains("pipe=3 #2 submit=400 queued=2013"))
                case .lateObservation:
                    precondition(log.contains("vendorCheck=1000 duration=1013"))
                    precondition(log.contains("pipe=3 #2 callback=1000 observed=2013 status=0 bytes=63"))
                    precondition(mock.cancelled.isEmpty)
                default: fatalError()
                }
            case .stalled: precondition(e == .sendGap && mock.writes.count == 1)
            case .lateWrite: precondition(e == .unfinishedWrite && mock.cancelled.contains(3))
            default: throw e
            }
        } catch let e as TrialError {
            switch scenario {
            case .shortRead, .shortWrite: precondition(e == .shortTransfer)
            case .unplugged: precondition(e == .usb("pipe 4",-2))
            case .rejectWrite: precondition(e == .usb("submit",-1) && mock.cancelled == [4])
            case .secondRejected:
                precondition(e == .usb("second",-1) && log.contains("pipe=3 #2 submit=400 rejected=400"))
            case .badLayout: precondition(e == .unexpectedLayout && mock.writes.isEmpty)
            case .vendorActive, .relaunched: precondition(e == .vendorActive && mock.ms <= 3000)
            default: throw e
            }
        }
        precondition(mock.pending.isEmpty)
        if mock.reproducing { print(log.joined(separator: "\n")) }
        print("PASS", scenario)
    }
    print("Offline:", Scenario.allCases.count, "passed. No USB access.")
}
