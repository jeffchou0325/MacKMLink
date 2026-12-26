import Foundation

// No live USB entry point. Test the Mac state machine using synchronous
// completions and a monotonic simulation clock, including a delayed callback.
final class W2Stub: Transport {
    enum Fault: CaseIterable {
        case none, wrongLogin, failedLoginAck, wrongSession, staleFirst, legacyFirst, tooManyStale
        case legacyMiddle, badTail, wrongDirection, wrongSequence, noRead, noWrite, lateBoth
        case shortHeartbeat, truncatedControl, vendorReturn, wrongLogout, failedLogoutAck, lostLogoutAck
    }
    let fault: Fault
    let ticks: Int
    let id: UInt32 = 0x11223344
    var now = 0.0
    var framesRead = 0, framesWritten = 0, beatsRead = 0, beatsWritten = 0
    var cancellations = [UInt8]()
    init(_ fault: Fault, ticks: Int = 3) { self.fault = fault; self.ticks = ticks }
    func layout() -> [Pipe] { [8,137,10,139].map { Pipe(address:$0,type:2,maxPacket:512) } }
    func ensureVendorStopped() throws {
        if fault == .vendorReturn && beatsWritten == 1 { throw TrialError.vendorActive }
    }
    func cancel(_ pipe: UInt8) { cancellations.append(pipe) }
    func poll() { now += 0.01 }
    func poll(maxWaitMs: Int) { now += Double(maxWaitMs)/1000 }
    func submit(_ op: OperationSlot) throws {
        var b = [UInt8]()
        var length = op.capacity
        switch op.pipe {
        case 2:
            framesRead += 1
            if framesRead == 4 && fault == .lostLogoutAck { return }
            b = try NativeControl(id:id,phase:UInt32(framesRead),windows:true).bytes
            switch (framesRead,fault) {
            case (1,.wrongLogin): b[21] ^= 1
            case (2,.failedLoginAck),(4,.failedLogoutAck): b[22] = 1
            case (3,.wrongLogout): b[22] ^= 1
            case (2,.truncatedControl): length -= 1
            default: break
            }
        case 1:
            framesWritten += 1
            if framesWritten >= 3 { precondition(beatsWritten == ticks) }
            let expected = try NativeControl(id:id,phase:UInt32(framesWritten),windows:false).bytes
            precondition(UnsafeBufferPointer(start:op.buffer,count:length).elementsEqual(expected))
        case 4:
            precondition(framesWritten == 2)
            beatsRead += 1
            let retry = fault == .staleFirst || fault == .legacyFirst
            let n = retry && beatsRead > 1 ? beatsRead-1 : beatsRead
            b = pulse(id,UInt32(n),windows:true)
            switch fault {
            case .staleFirst where beatsRead == 1, .tooManyStale: b=pulse(99,1,windows:true)
            case .legacyFirst where beatsRead == 1: b=BridgeWire.heartbeat
            case .legacyMiddle where n == 2: b=BridgeWire.heartbeat
            case .wrongSession where n == 2: b[2] ^= 1
            case .badTail: b[62] ^= 1
            case .wrongDirection: b[1]=0x10
            case .wrongSequence: b[6] ^= 2
            case .shortHeartbeat: length -= 1
            case .noRead: return
            default: break
            }
        case 3:
            beatsWritten += 1
            let sent=UnsafeBufferPointer(start:op.buffer,count:length)
            precondition(sent.elementsEqual(pulse(id,UInt32(beatsWritten),windows:false)))
            if fault == .noWrite { return }
            if fault == .lateBoth { now += 10.0 }
        default: preconditionFailure()
        }
        if !b.isEmpty { op.buffer.update(from:b,count:b.count) }
        op.callbackTime=now
        op.result=(0,length)
    }
}

for fault in W2Stub.Fault.allCases {
    let sim=W2Stub(fault,ticks:fault == .none ? 1500 : 3)
    var failure: TrialError?
    var accepted=false,loggedOut=false
    do {
        try lifecycle(sim,id:sim.id,ticks:sim.ticks) { line in
            if line.contains("login=confirmed") { accepted=true }
            if line.contains("logout=confirmed") { loggedOut=true }
        }
    } catch let e as TrialError { failure=e }
    switch fault {
    case .none, .legacyFirst, .staleFirst:
        precondition(failure == nil && loggedOut && accepted)
        precondition(sim.framesWritten == 4 && sim.beatsWritten == sim.ticks)
        precondition(sim.now >= Double(sim.ticks)*0.4-0.001)
    case .noRead,.noWrite,.lateBoth,.lostLogoutAck:
        precondition(failure == .timeout && !loggedOut)
        if fault == .noRead { precondition(sim.cancellations == [4]) }
        if fault == .noWrite { precondition(sim.cancellations == [3]) }
        if fault == .lostLogoutAck { precondition(sim.cancellations == [2]) }
    case .shortHeartbeat,.truncatedControl: precondition(failure == .shortTransfer)
    case .vendorReturn: precondition(failure == .vendorActive && sim.beatsWritten == 1)
    default: precondition(failure == .unexpectedInput && !loggedOut)
    }
    if fault == .wrongLogin || fault == .failedLoginAck { precondition(!accepted && sim.beatsWritten == 0) }
    if fault == .tooManyStale { precondition(sim.beatsRead == 4 && sim.beatsWritten == 1) }
}
print("PASS W2 Mac simulated scenarios=\(W2Stub.Fault.allCases.count)")
