import Foundation

// Drive the same callback, zeroing and validation code as the USB adapter.
private final class Sim: Transport {
    enum Case: CaseIterable {
        case clean, zeroThenGood, staleThenGood, repeatedZero, shortFrame, damaged, wrongOrder
        case vendor, timeout, wrongEndpoint, badBeat, staleMiddle
    }
    let scenario: Case
    var now = 0.0
    var reads = 0, writes = 0, beats = 0, cancellations = 0
    init(_ scenario: Case) { self.scenario = scenario }
    func layout() -> [Pipe] {
        let addresses: [UInt8] = [8,137,10,scenario == .wrongEndpoint ? 140 : 139]
        return addresses.map { Pipe(address:$0,type:2,maxPacket:512) }
    }
    func ensureVendorStopped() throws {
        if scenario == .vendor && writes == 1 { throw TrialError.vendorActive }
    }
    func cancel(_ pipe: UInt8) { precondition(pipe == 2); cancellations += 1 }
    func poll() { now += 0.25 }
    func submit(_ op: OperationSlot) throws {
        var bytes = [UInt8]()
        switch op.pipe {
        case 1:
            let expected = try fixture(123,writes,reply:false)
            precondition(UnsafeBufferPointer(start:op.buffer,count:op.capacity).elementsEqual(expected))
            writes += 1
        case 2:
            reads += 1
            if scenario == .timeout { return }
            if scenario == .repeatedZero || (scenario == .zeroThenGood && reads == 1) {
                bytes = [UInt8](repeating:0,count:Fragment.frameSize)
                bytes[26] = 1
            } else if scenario == .staleThenGood && reads == 1 {
                bytes = try fixture(321,0,reply:true)
            } else {
                let index = scenario == .wrongOrder ? 1 : reads - ((scenario == .staleThenGood || scenario == .zeroThenGood) ? 2 : 1)
                bytes = try fixture(scenario == .staleMiddle && reads == 2 ? 321 : 123,index,reply:true)
                if scenario == .damaged { bytes[22] ^= 1 }
                if scenario == .shortFrame { bytes.removeLast() }
            }
        case 3: beats += 1
        case 4:
            bytes = BridgeWire.heartbeat
            if scenario == .badBeat { bytes[2] ^= 1 }
        default: preconditionFailure()
        }
        if !bytes.isEmpty { op.buffer.update(from:bytes,count:bytes.count) }
        op.result = (0,bytes.isEmpty ? op.capacity : bytes.count)
    }
}

func simulations() throws {
    for scenario in Sim.Case.allCases {
        let sim = Sim(scenario)
        var failure: TrialError?
        do { try runUSB(sim,123) } catch let e as TrialError { failure = e }
        switch scenario {
        case .clean,.zeroThenGood,.staleThenGood:
            precondition(failure == nil && sim.writes == 3 && sim.beats == 2)
            precondition(sim.reads == (scenario == .clean ? 3 : 4))
        case .timeout: precondition(failure == .timeout && sim.cancellations == 1)
        case .shortFrame: precondition(failure == .shortTransfer)
        case .wrongEndpoint: precondition(failure == .unexpectedLayout && sim.beats == 0)
        case .vendor: precondition(failure == .vendorActive && sim.writes == 1)
        case .repeatedZero: precondition(failure == .unexpectedInput && sim.writes == 1 && sim.reads == 8)
        case .badBeat: precondition(failure == .unexpectedInput && sim.writes == 0)
        case .damaged,.wrongOrder,.staleMiddle: precondition(failure == .unexpectedInput)
        }
    }
    print("PASS Mac simulated adapter scenarios=\(Sim.Case.allCases.count)")
}
