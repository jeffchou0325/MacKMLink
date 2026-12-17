import Foundation

enum Scenario: CaseIterable {
    case receiveFirst, sendFirst, wrongDirection, wrongType, badCount, wrongOrder
    case unplugged, shortRead, shortWrite, unknownPayload, writeRejected, readRejected
    case noInput, noOutput, silent, vendorActive, zeros, differentMarker
}

final class Simulated: Transport {
    let scenario: Scenario
    var now: TimeInterval = 0
    var submitted = [OperationSlot]()
    var cancelled = [UInt8]()
    init(_ scenario: Scenario) { self.scenario = scenario }

    func ensureVendorStopped() throws {
        if scenario == .vendorActive { throw TrialError.vendorActive }
    }
    func layout() throws -> [Pipe] {
        var addresses: [UInt8] = [8,137,10,139]
        switch scenario {
        case .wrongDirection: addresses[3] = 11
        case .badCount: addresses.removeLast()
        case .wrongOrder: addresses.swapAt(0,2)
        default: break
        }
        return addresses.map { Pipe(address: $0, type: scenario == .wrongType ? 1 : 2, maxPacket: 512) }
    }
    func submit(_ op: OperationSlot) throws {
        precondition(op.pipe == (submitted.isEmpty ? 4 : 3))
        if op.pipe == 3 {
            let bytes = UnsafeBufferPointer(start: op.buffer, count: 63)
            precondition(bytes.first == 1 && bytes.dropFirst().allSatisfy { $0 == 0 })
        }
        if (op.pipe == 3 && scenario == .writeRejected) || (op.pipe == 4 && scenario == .readRejected) {
            throw TrialError.usb("submission", -1)
        }
        submitted.append(op)
    }
    func poll() {
        now += 1
        precondition(now <= 5 && submitted.count == 2)
        let rx = submitted[0], tx = submitted[1]
        if scenario == .silent { return }
        if scenario == .unplugged { rx.result = (-2,0); return }
        if scenario != .noInput && (scenario != .sendFirst || now > 1) {
            rx.buffer[0] = scenario == .zeros ? 0 : 1
            if scenario == .differentMarker { rx.buffer[0] = 2; rx.buffer[1] = 9 }
            if scenario == .unknownPayload { rx.buffer[62] = 7 }
            rx.result = (0, scenario == .shortRead ? 62 : 63)
        }
        if scenario != .noOutput && (scenario != .receiveFirst || now > 1) {
            tx.result = (0, scenario == .shortWrite ? 62 : 63)
        }
    }
    func cancel(_ pipe: UInt8) { cancelled.append(pipe) }
}

func test(_ scenario: Scenario) throws {
    let expected: TrialError?
    var cancelled = [UInt8]()
    var submitted: [UInt8] = [4,3]
    switch scenario {
    case .receiveFirst, .sendFirst: expected = nil
    case .vendorActive: expected = .vendorActive; submitted = []
    case .badCount, .wrongDirection, .wrongOrder, .wrongType:
        expected = .unexpectedLayout; submitted = []
    case .readRejected: expected = .usb("submission",-1); submitted = []
    case .writeRejected: expected = .usb("submission",-1); submitted = [4]; cancelled = [4]
    case .unplugged: expected = .usb("pipe 4",-2); cancelled = [3]
    case .shortRead, .shortWrite: expected = .shortTransfer
    case .unknownPayload, .zeros, .differentMarker: expected = .unexpectedInput
    case .noInput: expected = .timeout; cancelled = [4]
    case .noOutput: expected = .timeout; cancelled = [3]
    case .silent: expected = .timeout; cancelled = [4,3]
    }
    let mock = Simulated(scenario)
    var result: TrialError?
    var summaries = [String]()
    do {
        try exchange(mock) { if $0.hasPrefix("IN mismatch") { summaries.append($0) } }
    } catch let error as TrialError { result = error }
    switch scenario {
    case .unknownPayload: precondition(summaries == ["IN mismatch: count=1 firstOffset=62 allZero=false"])
    case .zeros: precondition(summaries == ["IN mismatch: count=1 firstOffset=0 allZero=true"])
    case .differentMarker: precondition(summaries == ["IN mismatch: count=2 firstOffset=0 allZero=false"])
    default: precondition(summaries.isEmpty)
    }
    precondition(result == expected && mock.cancelled == cancelled && mock.submitted.map(\.pipe) == submitted)
    if expected == .timeout { precondition(mock.now == 5) }
    print("PASS",scenario)
}

do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case [], ["--offline"]:
        for scenario in Scenario.allCases { try test(scenario) }
        print("Offline:", Scenario.allCases.count, "passed. No device access.")
    case ["--live-heartbeat-once"]: try live()
    default: print("Unknown arguments. No device access."); exit(2)
    }
} catch {
    print("Stopped:", error)
    exit(1)
}
