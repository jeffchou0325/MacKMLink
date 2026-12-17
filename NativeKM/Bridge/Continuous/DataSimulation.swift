import Foundation

enum DataScenario: CaseIterable {
    case mixed, idle, noFirstBeat, invalidFirstBeat, badPipe, rejected, unplugged
    case emptyRead, oversized, lostHeartbeat, vendorRestart, baseline, repeatStall
}

// Compose with the same heartbeat simulator. Data completion cannot unblock pipe 3 or 4.
final class DataMock: Transport {
    let scenario: DataScenario
    let mock: Mock
    private var data: OperationSlot?
    private var nextData = 600
    var order = [UInt8]()
    var empty: Bool { data == nil && mock.pending.isEmpty }
    var now: TimeInterval { mock.now }
    init(_ scenario: DataScenario, realtime: Bool = false) {
        self.scenario = scenario
        let heartbeats: Scenario
        switch scenario {
        case .noFirstBeat: heartbeats = .quiet
        case .invalidFirstBeat: heartbeats = .shortRead
        case .lostHeartbeat: heartbeats = .lostAfterStart
        case .vendorRestart: heartbeats = .relaunched
        case .repeatStall: heartbeats = .secondPending
        default: heartbeats = .different
        }
        mock = Mock(heartbeats, realtime: realtime)
    }
    func ensureVendorStopped() throws { try mock.ensureVendorStopped() }
    func layout() throws -> [Pipe] {
        var pipes = try mock.layout()
        if scenario == .badPipe { pipes[1] = Pipe(address: 137, type: 3, maxPacket: 512) }
        return pipes
    }
    func submit(_ op: OperationSlot) throws {
        order.append(op.pipe)
        if op.pipe != 2 {
            precondition(op.capacity == 63)
            try mock.submit(op)
            return
        }
        precondition(data == nil && op.capacity == 262144)
        if scenario == .rejected { throw TrialError.usb("submit 2", -1) }
        data = op
    }
    func poll() {
        mock.poll()
        guard let op = data, mock.ms >= nextData else { return }
        let length: Int
        switch scenario {
        case .mixed:
            guard nextData <= 800 else { return }
            length = nextData == 600 ? op.capacity : 83
        case .lostHeartbeat: length = 83
        case .emptyRead: length = 0
        case .oversized: length = op.capacity + 1
        case .unplugged: length = 0
        default: return
        }
        nextData += 200
        op.buffer[0] = 99
        op.buffer[op.capacity - 1] = 88
        op.callbackTime = now
        op.result = (scenario == .unplugged ? -2 : 0, length)
        precondition(op.buffer[0] == 0 && op.buffer[op.capacity - 1] == 0)
        data = nil
    }
    func cancel(_ pipe: UInt8) {
        if pipe == 2 {
            precondition(data != nil)
            data = nil
        } else { mock.cancel(pipe) }
    }
}

func dataTests() throws {
    for scenario in DataScenario.allCases {
        let mock = DataMock(scenario)
        var log = [String]()
        do {
            let stats = try monitor(mock, dataRead: scenario != .baseline, report: { log.append($0) })
            precondition(stats.sent == 75 && stats.received == 60 && stats.differing == 60)
            switch scenario {
            case .mixed:
                precondition(stats.dataReads == 2 && stats.dataBytes == 262227 && stats.partialReads == 1)
                precondition(mock.order.filter { $0 == 2 }.count == 3)
            case .idle: precondition(stats.dataReads == 0 && mock.order.filter { $0 == 2 }.count == 1)
            case .baseline: precondition(!mock.order.contains(2))
            default: fatalError("unexpected success")
            }
        } catch let e as TrialError {
            switch scenario {
            case .invalidFirstBeat, .emptyRead, .oversized: precondition(e == .shortTransfer)
            case .rejected: precondition(e == .usb("submit 2",-1))
            case .unplugged: precondition(e == .usb("pipe 2",-2))
            case .vendorRestart: precondition(e == .vendorActive)
            case .badPipe: precondition(e == .unexpectedLayout && mock.order.isEmpty)
            default: throw e
            }
        } catch MonitorFailure.receiveGap {
            precondition([.noFirstBeat,.lostHeartbeat,.repeatStall].contains(scenario))
            if scenario == .lostHeartbeat { precondition(mock.mock.ms == 7020) }
            if scenario == .repeatStall {
                precondition(mock.order == [4,3,2,4,3])
                precondition(log.contains("pipe=3 #2 pendingSince=400 at=2013 cancelRequested"))
            }
        }
        if [.noFirstBeat,.invalidFirstBeat].contains(scenario) { precondition(!mock.order.contains(2)) }
        if let index = mock.order.firstIndex(of: 2) {
            precondition(mock.order[..<index].filter { $0 == 4 }.count == 1)
            if scenario != .rejected { precondition(mock.order[index + 1] == 4) }
        }
        precondition(mock.empty)
        print("PASS data",scenario)
    }
    print("Offline data:", DataScenario.allCases.count, "passed. No USB access.")
}
