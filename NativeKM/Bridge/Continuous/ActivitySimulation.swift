import Foundation

// Replay the 15:37 trace up to the old cutoff, then inject hypothetical outcomes.
private final class Replay: Transport {
    enum Outcome: CaseIterable { case pending, activeData, exact, late, delayedPoll, failedRead }
    let outcome: Outcome
    var ms = 0
    var now: TimeInterval { Double(ms) / 1000 }
    var pending = [UInt8:OperationSlot]()
    var writes = [Int]()
    var cancellations = [UInt8]()
    var times = [0,1,2,9,18,414,1091,2013,2414,2415,2500,3100]
    init(_ outcome: Outcome) { self.outcome = outcome }
    func layout() throws -> [Pipe] { try Mock(.steady).layout() }
    func ensureVendorStopped() throws {}
    func submit(_ slot: OperationSlot) throws {
        precondition(pending[slot.pipe] == nil && [2,3,4].contains(slot.pipe))
        pending[slot.pipe] = slot
        if slot.pipe == 3 { writes.append(ms) }
    }
    func cancel(_ pipe: UInt8) {
        precondition(pending.removeValue(forKey: pipe) != nil)
        cancellations.append(pipe)
    }
    func finish(_ pipe: UInt8, at time: Int? = nil, rc: Int32 = 0) {
        let slot = pending.removeValue(forKey: pipe)!
        slot.callbackTime = Double(time ?? ms) / 1000
        slot.result = (rc, slot.capacity)
    }
    func poll() {
        ms = times.removeFirst()
        switch ms {
        case 0,2: finish(4)
        case 1: finish(3)
        case 9,18,1091: finish(2)
        case 2013:
            if outcome == .activeData { finish(2) }
            if outcome == .failedRead { finish(2, rc: -2) }
        case 2414:
            if outcome == .exact { finish(3) }
            if outcome == .activeData { finish(2) }
        case 2415:
            if outcome == .late { finish(3) }
            if outcome == .delayedPoll { finish(3, at: 2350) }
        default: break
        }
    }
}

func activityTests() throws {
    for outcome in Replay.Outcome.allCases {
        let replay = Replay(outcome)
        var log = [String]()
        do {
            _ = try monitor(replay, dataRead: true, outStatus: { 0 }, activityMode: true,
                            report: { log.append($0) })
            fatalError("expected a stop")
        } catch MonitorFailure.writeTimeout {
            precondition([.pending, .activeData, .late].contains(outcome))
            precondition(replay.ms == 2415 && replay.writes == [0,414])
            precondition(replay.cancellations.contains(3) == (outcome != .late))
            precondition(log.contains { $0.contains("at=2415") && $0.contains("writeAgeMs=2001") })
            if outcome == .activeData { precondition(log.contains { $0.contains("at=2415") && $0.contains("inboundGapMs=1 ") }) }
        } catch MonitorFailure.inboundSilence {
            precondition([.exact,.delayedPoll].contains(outcome) && replay.ms == 3100)
            precondition(log.contains { $0.contains("maxWriteAgeMs=2000") })
        } catch TrialError.usb("pipe 2",-2) {
            precondition(outcome == .failedRead && replay.ms == 2013)
        }
        if outcome == .pending {
            precondition(log.contains { $0.hasPrefix("activity at=2013 beatInGapMs=2011 beatOutGapMs=2012 inboundGapMs=922 overallGapMs=922 writeAgeMs=1599 ") })
            print(log.filter { $0.hasPrefix("activity") }.joined(separator: "\n"))
        }
        precondition(replay.pending.isEmpty)
        print("PASS activity", outcome)
    }
    for scenario in [DataScenario.lostHeartbeat, .noFirstBeat, .vendorRestart, .mixed] {
        let mock = DataMock(scenario)
        do {
            let stats = try monitor(mock, dataRead: true, outStatus: { 0 }, activityMode: true)
            precondition(stats.elapsed == 30000 && stats.sent == 75)
            precondition(scenario == .mixed || (scenario == .lostHeartbeat && stats.maxReceiveGap == 25000))
        } catch MonitorFailure.inboundSilence {
            precondition(scenario == .noFirstBeat && mock.mock.ms == 2020)
        } catch TrialError.vendorActive {
            precondition(scenario == .vendorRestart)
        }
        precondition(mock.empty)
        print("PASS activity", scenario)
    }
    print("Offline activity: 10 passed. No USB access.")
}
