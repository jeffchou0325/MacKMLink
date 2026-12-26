import Foundation

struct NativeControl {
    let bytes: [UInt8]
    init(id: UInt32, phase: UInt32, windows: Bool) throws {
        let name = windows ? "NativeKM-Win" : "NativeKM-Mac"
        let os: UInt8 = windows ? 0x20 : 0x10
        var body: [UInt8]
        switch phase {
        case 1: body = try Login(os:os,codePage:0,name:name).encoded()
        case 2:
            body = [0xa1,1,0] + [UInt8](repeating:0,count:16)
            body += [3,0,0,0,0] + "OSVERSION".utf8 + [os]
            body += [UInt8](repeating:0,count:10)
        case 3: body = [2,UInt8(name.utf8.count)] + name.utf8
        case 4: body = [0xa1,2] + [UInt8](repeating:0,count:32)
        default: throw WireError.invalidSequence
        }
        bytes = try Fragment(serial:phase,message:id,index:0,count:1,payload:body).encoded()
    }
}

func pulse(_ id: UInt32, _ sequence: UInt32, windows: Bool) -> [UInt8] {
    var b = BridgeWire.heartbeat
    b[1] = windows ? 0x20 : 0x10
    for i in 0..<4 {
        b[2+i] = UInt8(truncatingIfNeeded:id >> (8*i))
        b[6+i] = UInt8(truncatingIfNeeded:sequence >> (8*i))
    }
    return b
}

protocol SwitchOwner: AnyObject {
    var simulated: Bool { get }
    func pump() throws
    func request(sequence: UInt32, last: Bool) throws -> UInt8
    func acknowledge(request: UInt8, response: UInt8) throws
    func local()
}

func lifecycle(_ link: Transport, id: UInt32, ticks: Int, owner: SwitchOwner? = nil, report: (String)->Void) throws {
    guard id != 0, (3...1500).contains(ticks) else { throw TrialError.unexpectedInput }
    let layout = try link.layout()
    guard layout.map(\.address) == [8,137,10,139],
          layout.allSatisfy({ $0.type == 2 && [512,1024].contains($0.maxPacket) })
    else { throw TrialError.unexpectedLayout }
    var inbound = link.now, outbound = inbound
    var maxIn = 0.0, maxOut = 0.0
    defer { owner?.local() }
    func round(_ phase: UInt32, _ sequence: UInt32 = 0, state: UInt8 = 0) throws {
        func packet(_ windows: Bool,_ status: UInt8) -> [UInt8] {
            var b = pulse(id,sequence,windows:windows)
            if let owner { b[10] = owner.simulated ? 0x53 : 0x4b; b[11] = status }
            return b
        }
        let beat = phase == 0
        var rx: OperationSlot
        let tx: OperationSlot
        var matched = false
        if beat {
            rx = OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
            tx = OperationSlot(pipe:3,bytes:packet(false,state))
        } else {
            rx = OperationSlot(dataRead:())
            tx = try OperationSlot(nativeControl:NativeControl(id:id,phase:phase,windows:false))
            let expected = try NativeControl(id:id,phase:phase,windows:true).bytes
            rx.classifyReply = { b in
                matched = b.elementsEqual(expected)
                return (nil,"nativeControl")
            }
        }
        var pending = [OperationSlot]()
        defer { for op in pending where op.result == nil { link.cancel(op.pipe) } }
        let deadline = min(inbound,outbound)+10
        try link.ensureVendorStopped()
        for op in [rx,tx] {
            guard link.now < deadline else { throw TrialError.timeout }
            try link.submit(op)
            pending.append(op)
        }
        for attempt in 0...3 {
            while rx.result == nil || tx.result == nil {
                try rx.check()
                try tx.check()
                guard link.now < deadline else { throw TrialError.timeout }
                try owner?.pump()
                link.poll()
            }
            try rx.check()
            try tx.check()
            guard link.now < deadline else { throw TrialError.timeout }
            guard rx.result?.1 == rx.capacity else { throw TrialError.shortTransfer }
            if !beat {
                guard matched else { throw TrialError.unexpectedInput }
                return
            }
            let got = Array(UnsafeBufferPointer(start:rx.buffer,count:63))
            let expected = packet(true,state)
            let denied = owner != nil && state == 1 && got == packet(true,3)
            if got == expected || denied {
                try owner?.acknowledge(request:state,response:got[11])
                let r = rx.callbackTime ?? link.now, w = tx.callbackTime ?? link.now
                maxIn = max(maxIn,r-inbound)
                maxOut = max(maxOut,w-outbound)
                inbound = r
                outbound = w
                return
            }
            // A previous process may have left one reply queued. Never credit it
            // or resend the request. Keep the original absolute deadline.
            let prior = got[2..<6].enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << (8*$1.offset)) }
            let stale = prior != 0 && prior != id && got == pulse(prior,1,windows:true)
            guard sequence == 1, attempt < 3, stale || got == BridgeWire.heartbeat else {
                report("pulse mismatch seq=\(sequence) role=\(got[1]==expected[1]) session=\(got[2..<6].elementsEqual(expected[2..<6])) index=\(got[6..<10].elementsEqual(expected[6..<10]))")
                throw TrialError.unexpectedInput
            }
            report("W2 discarded initial heartbeat attempt=\(attempt+1)")
            try link.ensureVendorStopped()
            guard link.now < deadline else { throw TrialError.timeout }
            rx = OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
            try link.submit(rx)
            pending.append(rx)
        }
        throw TrialError.unexpectedInput
    }
    try round(1)
    try round(2)
    report("W2 mac login=confirmed")
    let start = link.now
    var next = start + 0.4
    for n in 1...ticks {
        while link.now < next {
            guard link.now < min(inbound,outbound)+10 else { throw TrialError.timeout }
            try owner?.pump()
            link.poll(maxWaitMs:max(1,min(20,Int((next-link.now)*1000))))
        }
        let sent = link.now
        let state = try owner?.request(sequence:UInt32(n),last:n == ticks) ?? 0
        try round(0,UInt32(n),state:state)
        if state == 2 { break }
        next = max(next+0.4,sent+0.39,link.now)
        if n%150 == 0 { report("W2 mac active pulses=\(n) elapsedMs=\(Int((link.now-start)*1000))") }
    }
    let elapsed = Int((link.now-start)*1000)
    owner?.local()
    try round(3)
    try round(4)
    if owner != nil { report("PASS W3 mac logout=confirmed"); return }
    report("PASS W2 mac logout=confirmed pulses=\(ticks) elapsedMs=\(elapsed) maxInMs=\(Int(maxIn*1000)) maxOutMs=\(Int(maxOut*1000))")
}
