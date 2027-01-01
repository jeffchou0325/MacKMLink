import Foundation

// No USB, HID, desktop or system clipboard. Hold the first login response.
private final class DelayedLogin:Transport {
    var now=0.0
    var cancelled=[UInt8]()
    var sent=0
    func layout()->[Pipe] {
        [UInt8(8),137,10,139].map{Pipe(address:$0,type:2,maxPacket:512)}
    }
    func ensureVendorStopped(){}
    func submit(_ op:OperationSlot)throws {
        guard op.pipe==1 || op.pipe==2 else {throw TrialError.unexpectedInput}
        if op.pipe==1 {
            sent+=1
            op.result=(0,op.capacity)
        }
    }
    func poll(){now+=0.25}
    func cancel(_ pipe:UInt8){cancelled.append(pipe)}
}
private final class EarlySwitch:SwitchOwner {
    let simulated=true
    var pumps=0
    func pump(){pumps+=1}
    func request(sequence:UInt32,last:Bool)->UInt8 {1}
    func acknowledge(request:UInt8,response:UInt8)throws {throw TrialError.unexpectedInput}
    func local(){}
}
func reconnectTests() throws {
    try lockTests()
    try splitTests()
    try residentSplitTests()
    for answer in UInt8.min...UInt8.max {
        let ok=validDirectAnswer(answer,route:1,edge:false,share:false,pending:true)
        guard ok == (answer==0 || answer==4 || answer==6 || answer==7 || answer==8) else {throw W5Error.fixture}
    }
    for action in [UInt8(4),6,7,8] {
        guard !validDirectAnswer(action,route:1,edge:false,share:false,pending:false),
              !validDirectAnswer(action,route:1,edge:true,share:true,pending:true),
              !validDirectAnswer(action,route:0,edge:false,share:false,pending:true),
              !validDirectAnswer(action,route:2,edge:false,share:false,pending:true)
        else {throw W5Error.fixture}
    }
    print("PASS direct Ctrl+V and shell paste require a pending Mac offer")
    let input=SwitchState {_ in}
    input.toggle() // Received F1 inside the prior route-0 exchange.
    guard !releaseOutbound(route:0,wantsWindows:input.wants),
          !releaseOutbound(route:1,wantsWindows:input.wants) else {throw TrialError.unexpectedInput}
    input.local()
    guard releaseOutbound(route:0,wantsWindows:input.wants) else {throw TrialError.unexpectedInput}
    print("PASS F1 during Mac reply keeps the pending offer until release")
    // Observed 4795 ms round followed by a delayed response. The next write
    // completes while input is still pending. Old request-start accounting
    // would reject the second reply at t=10 despite neither gap reaching 10.
    var clocks=ResidentClock(0)
    try clocks.sent(0.07)
    try clocks.validated(4.795)
    try clocks.sent(4.86)
    guard clocks.deadline>10.7 else {throw TrialError.unexpectedInput}
    try clocks.validated(10.7)
    guard (try? clocks.sent(14.861))==nil else {throw TrialError.unexpectedInput}
    var noInput=ResidentClock(0)
    try noInput.sent(9)
    guard noInput.deadline==10,(try? noInput.validated(10))==nil else {throw TrialError.unexpectedInput}
    var noOutput=ResidentClock(0)
    try noOutput.validated(9)
    guard noOutput.deadline==10,(try? noOutput.sent(10))==nil else {throw TrialError.unexpectedInput}
    print("PASS W6 delayed response, independent receive/write deadlines")
    var stale=ClipNotice(meta:nil,ack:0).packet(21,6501,0,false,windows:true)
    stale[61]=1;stale[62]=0x66
    guard priorReply(stale,current:22),!priorReply(stale,current:21) else {throw TrialError.unexpectedInput}
    for index in [0,1,10,11,12,26,61,62] {
        var bad=stale;bad[index]^=0x80
        guard !priorReply(bad,current:22) else {throw TrialError.unexpectedInput}
    }
    let link=DelayedLogin(),owner=EarlySwitch()
    do {
        try clipLink(link,id:22,test:true,resident:ResidentControl(owner))
        throw TrialError.unexpectedInput
    } catch ClipError.timeout {}
    guard link.now==10,link.sent==1,link.cancelled==[2] else {throw TrialError.unexpectedInput}
    print("W6 login timeout seconds=10 prematureSwitchPumps=\(owner.pumps)")
    guard owner.pumps==0 else {throw TrialError.unexpectedInput}
}

// 9.1.0 offline only. No IOKit, desktop, pasteboard or real HID destination.
// The simulated Windows peer keeps the route sequence separate from bulk I/O.
private final class SplitPeer: Transport {
    enum Fault { case none, notResponding, stalled, corrupt }
    static let noResponse = Int32(bitPattern:0xE00002ED)
    let id:UInt32 = 42
    var now = 0.0
    var recoverAfter=0
    var retryTimes=[Double]()
    var badAck=false
    var mode:UInt8=9
    var unlocked = true, vendor = false, stale = false
    var fault:Fault = .notResponding
    var cancelled = [UInt8]()
    private var reads = [UInt8:OperationSlot]()
    private var hello = 0, round = 0
    private var routeSeq:UInt32 = 1
    func layout() -> [Pipe] {
        [UInt8(8),137,10,139].map { Pipe(address:$0,type:2,maxPacket:512) }
    }
    func ensureVendorStopped() throws { if vendor { throw TrialError.vendorActive } }
    func cancel(_ pipe:UInt8) { reads[pipe]=nil; cancelled.append(pipe) }
    var onPoll:((Double)->Void)?
    func poll() {
        now += 0.25
        onPoll?(now)
    }
    func submit(_ op:OperationSlot) throws {
        try ensureVendorStopped()
        guard unlocked else { throw W5Error.consent }
        if op.pipe==2 || op.pipe==4 {
            guard reads[op.pipe]==nil else { throw TrialError.unexpectedInput }
            reads[op.pipe]=op
            return
        }
        let raw=Array(UnsafeBufferPointer(start:op.buffer,count:op.capacity))
        func reply(_ bytes:[UInt8]) throws {
            guard let rx=reads.removeValue(forKey:op.pipe+1),rx.capacity==bytes.count else {throw W5Error.frame}
            bytes.withUnsafeBufferPointer { rx.buffer.update(from:$0.baseAddress!,count:bytes.count) }
            rx.callbackTime=now
            rx.result=(0,bytes.count)
        }
        let probeID=id+UInt32(retryTimes.count)
        if hello<2 {
            let first=hello==0
            guard op.pipe==3,raw==residentPulse(id,first ? 0:77,0xe6,mode,first ? 0:2,false)
            else {throw TrialError.unexpectedInput}
            if first {try reply(residentPulse(id,77,0xe6,mode,1,true))}
            hello+=1
        } else if op.pipe==3 {
            if mode==11 {
                guard raw[11]<=2,raw[12]<=3,raw==residentPulse(id,routeSeq,0xea,raw[11],raw[12],false)
                else {throw TrialError.unexpectedInput}
                if raw[12]==3 {
                    guard recoverAfter>0,raw[11] != 2 else {throw W5Error.fixture}
                    retryTimes.append(now)
                    round=0
                    if retryTimes.count==recoverAfter {fault = .none}
                }
                let status:UInt8 = raw[12]==3 ? (badAck ? 1:3) : round==6 ? 1 : fault == .notResponding ? 2:0
                try reply(residentPulse(id,stale ? routeSeq-1:routeSeq,0xea,raw[11],status,true))
                routeSeq+=1
            } else if raw==residentPulse(id,1,0xd5,9,0,false) {
                try reply(residentPulse(id,1,0xd5,9,0,true))
            } else {
                guard raw[11]<=1,raw==residentPulse(id,routeSeq,0xe9,raw[11],0,false)
                else {throw TrialError.unexpectedInput}
                try reply(residentPulse(id,stale ? routeSeq-1:routeSeq,0xe9,raw[11],0,true))
                routeSeq+=1
            }
        } else if mode==11 && round>=4 {
            let phase=UInt32(round-3)
            guard op.pipe==1,round<6,raw == (try NativeControl(id:probeID,phase:phase,windows:false).bytes)
            else {throw W5Error.frame}
            try reply(NativeControl(id:probeID,phase:phase,windows:true).bytes)
            round+=1
        } else {
            guard op.pipe==1,round<4 else {throw W5Error.frame}
            let index=[2,0,1,2][round]
            guard raw == (try fixture(probeID,index,reply:false)) else {throw W5Error.frame}
            switch fault {
            case .notResponding: op.result=(Self.noResponse,0);return
            case .stalled: return
            case .none,.corrupt:
                var bytes=try fixture(probeID,index,reply:true)
                if fault == .corrupt {bytes[24]^=1}
                try reply(bytes)
                round+=1
            }
        }
        op.callbackTime=now
        op.result=(0,op.capacity)
    }
}

private final class SplitPrototype {
    enum DataState:Equatable { case blocked, probing, ready, failed(TrialError) }
    let peer:SplitPeer
    let input:SwitchState
    private let control:FileChannel
    private var clocks:ResidentClock
    private var seq:UInt32=0
    private(set) var stopped=false
    private(set) var data=DataState.blocked
    init(_ p:SplitPeer,send:@escaping (HIDReport)throws->Void) throws {
        peer=p
        input=SwitchState(send)
        control=try FileChannel(p,p.id,9)
        try negotiate(control,kind:0xe6,mode:9)
        clocks=ResidentClock(p.now)
    }
    private func stop() {
        stopped=true
        input.local()
        data = .blocked
    }
    func tick(focused:Bool=true) throws {
        do {
            guard !stopped,peer.unlocked,seq<UInt32.max else {throw W5Error.consent}
            input.check(now:peer.now,focused:focused)
            seq+=1
            let route:UInt8=input.wants ? 1:0
            let rx=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
            let tx=OperationSlot(pipe:3,bytes:residentPulse(peer.id,seq,0xe9,route,0,false))
            control.deadline=clocks.deadline
            let reply=try control.io([rx,tx])
            guard peer.unlocked,reply==residentPulse(peer.id,seq,0xe9,route,0,true),
                  let sent=tx.callbackTime,let received=rx.callbackTime else {throw W5Error.frame}
            try clocks.sent(sent)
            try clocks.validated(received)
            input.grant(now:peer.now,accepted:focused && route==1)
        } catch {stop();throw error}
    }
    // Bulk probes use only 1/2. No nested reads on the control pipes.
    func probe() throws {
        guard !stopped,seq>0,data == .blocked else {throw W5Error.consent}
        data = .probing
        let bulk=try FileChannel(peer,peer.id,9)
        bulk.pump={ [unowned self] in try tick() }
        do {
            for i in [2,0,1,2] {
                let tx=try OperationSlot(syncFrame:fixture(peer.id,i,reply:false))
                let raw=try bulk.io([OperationSlot(dataRead:()),tx])
                guard raw == (try fixture(peer.id,i,reply:true)) else {throw W5Error.frame}
            }
            data = .ready
        } catch let e as TrialError where !stopped &&
            (e == .usb("pipe 1",SplitPeer.noResponse) || e == .timeout) {
            data = .failed(e)
        } catch {stop();throw error}
    }
}

private func splitTests() throws {
    let old=SplitPeer()
    let legacy=try FileChannel(old,old.id,9)
    try negotiate(legacy,kind:0xe6,mode:9)
    do {try alignResident(legacy);throw W5Error.fixture}
    catch TrialError.usb("pipe 1",SplitPeer.noResponse) {}
    guard old.cancelled==[2] else {throw W5Error.fixture}
    print("PASS 9.0.1 alignment reproduces pipe 1 0xE00002ED before F1")
    for fault in [SplitPeer.Fault.notResponding,.stalled,.none] {
        let p=SplitPeer()
        p.fault=fault
        var reports=[HIDReport]()
        let link=try SplitPrototype(p){reports.append($0)}
        try link.tick()
        try link.probe()
        switch fault {
        case .notResponding:
            guard link.data == .failed(.usb("pipe 1",SplitPeer.noResponse)),p.cancelled==[2] else {throw W5Error.fixture}
        case .stalled:
            guard link.data == .failed(.timeout),p.now==10,p.cancelled==[2,1] else {throw W5Error.fixture}
        case .none: guard link.data == .ready else {throw W5Error.fixture}
        case .corrupt: throw W5Error.fixture
        }
        link.input.toggle()
        try link.tick()
        try link.input.key(4,down:true,mods:0)
        try link.input.mouse(nil,1,0,0)
        link.input.toggle()
        try link.tick()
        guard !link.input.active,link.input.grants==1,link.input.returns==1,
              reports == [.keyboard(0,[4]),.mouse(0,1,0,0),.keyboard(0,[]),.mouse(0,0,0,0)]
        else {throw W5Error.fixture}
        print("PASS 9.1 offline F1 HID and release bulk=\(fault)")
    }
    // Inject real state-machine toggles while both bulk slots are outstanding.
    for lock in [false,true] {
        let p=SplitPeer()
        p.fault = .stalled
        let link=try SplitPrototype(p){_ in}
        try link.tick()
        var controlled=false
        p.onPoll={ [unowned link,unowned p] time in
            if time==1 {link.input.toggle()}
            if time==3 {
                controlled=link.input.active
                if lock {p.unlocked=false} else {link.input.toggle()}
            }
        }
        if lock {
            do {try link.probe();throw W5Error.fixture} catch W5Error.consent {}
            guard p.now==3,link.stopped,link.data == .blocked else {throw W5Error.fixture}
        } else {
            try link.probe()
            guard p.now==10,!link.stopped,link.data == .failed(.timeout) else {throw W5Error.fixture}
        }
        guard controlled,!link.input.active,link.input.returns==1,p.cancelled==[2,1]
        else {throw W5Error.fixture}
    }
    print("PASS 9.1 F1 while bulk pending, lock cancels both slots")
    for failure in ["locked","stale","vendor","deadline","corrupt","lease","focus"] {
        let p=SplitPeer()
        let link=try SplitPrototype(p){_ in}
        try link.tick()
        link.input.toggle()
        try link.tick()
        guard link.input.active else {throw W5Error.fixture}
        switch failure {
        case "locked": p.unlocked=false
        case "stale": p.stale=true
        case "vendor": p.vendor=true
        case "deadline": p.now=10
        case "corrupt": p.fault = .corrupt
        default: p.now=1.5
        }
        if failure=="corrupt" {guard (try? link.probe())==nil else {throw W5Error.fixture}}
        else if failure=="lease" || failure=="focus" {
            if failure=="focus" {p.now=0}
            try link.tick(focused:failure != "focus")
        } else {guard (try? link.tick())==nil else {throw W5Error.fixture}}
        guard !link.input.active,!link.input.wants,link.data == .blocked else {throw W5Error.fixture}
    }
    print("PASS 9.1 lock, stale grant, vendor, 10s deadline, corrupt marker, lease and focus")
}

private final class SplitOwner:SwitchOwner {
    let simulated=true
    let state=SwitchState {_ in}
    var failed=false
    var retry=false
    func pump(){}
    func local(){state.local()}
    func request(sequence:UInt32,last:Bool) throws ->UInt8 {
        if sequence==2 || sequence==(retry ? 50:3) {state.toggle()}
        if retry && sequence>500 {throw W5Error.fixture}
        if !retry && failed && sequence>3 {return 2}
        return state.wants ? 1:0
    }
    func acknowledge(request:UInt8,response:UInt8) {
        state.grant(now:0,accepted:response==1)
    }
}
private func residentSplitTests() throws {
    for fault in [SplitPeer.Fault.none,.notResponding,.stalled,.corrupt] {
        let p=SplitPeer(),owner=SplitOwner()
        p.mode=11;p.fault=fault
        let c=try FileChannel(p,p.id,11)
        try negotiate(c,kind:0xe6,mode:11)
        do {
            try splitStartup(c,owner:owner){owner.failed=$0.hasPrefix("僅鍵鼠")}
            guard fault == .none else {throw W5Error.fixture}
        } catch SplitEnd.quit {
            guard owner.failed && (fault == .notResponding || fault == .stalled),
                  fault != .stalled || p.now>=10 else {throw W5Error.fixture}
        } catch W5Error.frame {
            guard fault == .corrupt else {throw W5Error.fixture}
            continue
        }
        guard owner.state.grants==1,owner.state.returns==1,!owner.state.active else {throw W5Error.fixture}
    }
    for badAck in [false,true] {
        let p=SplitPeer(),owner=SplitOwner()
        p.mode=11;p.recoverAfter=3;p.badAck=badAck;owner.retry=true
        let c=try FileChannel(p,p.id,11)
        try negotiate(c,kind:0xe6,mode:11)
        do {
            try splitStartup(c,owner:owner)
            guard !badAck,p.retryTimes.count==3,p.retryTimes[0]>=1,
                  p.retryTimes[1]-p.retryTimes[0]>=2,p.retryTimes[2]-p.retryTimes[1]>=4,
                  p.cancelled==[2,2,2],owner.state.grants==1,owner.state.returns==1
            else {throw W5Error.fixture}
        } catch SplitEnd.invalid {
            guard badAck,p.retryTimes.count==1,!owner.state.active else {throw W5Error.fixture}
        }
    }
    print("PASS 9.1 retry backoff, fresh markers, F1, restored data and invalid ACK refusal")
    print("PASS 9.1 resident split startup: ready, pipe 1 failure, stalled, malformed")
}

// Offline transport rejects every non-control endpoint. Test inputs never
// leave this process or open a real desktop, keyboard or USB interface.
private final class LockPeer:Transport {
    var now=0.0
    var seq:UInt32=10
    var pending:OperationSlot?
    var fault=0
    var cancelled=false
    func layout()->[Pipe]{[UInt8(8),137,10,139].map{Pipe(address:$0,type:2,maxPacket:512)}}
    func ensureVendorStopped(){}
    func cancel(_ pipe:UInt8){cancelled=pipe==4;pending=nil}
    func poll(){now+=0.25}
    func submit(_ op:OperationSlot)throws {
        if op.pipe==4 {pending=op;return}
        guard op.pipe==3,let rx=pending,seq<=13 else {throw W5Error.fixture}
        let route:UInt8=seq==10 ? 0:1
        guard Array(UnsafeBufferPointer(start:op.buffer,count:63))==residentPulse(71,seq,0xeb,route,0,false)
        else {throw W5Error.fixture}
        op.callbackTime=now;op.result=(0,63)
        if fault==1 && seq==12 {return}
        var reply=residentPulse(71,seq,0xeb,seq==13 ? 0:route,seq==13 ? 1:0,true)
        if seq==12 && fault>=2 {reply[fault]^=1}
        reply.withUnsafeBufferPointer{rx.buffer.update(from:$0.baseAddress!,count:63)}
        rx.callbackTime=now;rx.result=(0,63);pending=nil;seq+=1
    }
}
private final class LockOwner:SwitchOwner {
    let simulated=true
    let state=SwitchState{_ in}
    func local(){state.local()}
    func pump(){}
    func request(sequence:UInt32,last:Bool)->UInt8 {
        if sequence==11 {state.toggle()}
        return state.wants ? 1:0
    }
    func acknowledge(request:UInt8,response:UInt8){
        state.grant(now:0,accepted:request==1 && response==1)
    }
}
func lockTests() throws {
    for fault in [0,1,2,6,10,11,12,13,62] {
        let p=LockPeer(),owner=LockOwner()
        p.fault=fault
        let c=try FileChannel(p,71,11)
        do {
            try lockedHID(c,after:9,owner:owner)
            guard fault==0,p.seq==14 else {throw W5Error.fixture}
        } catch TrialError.timeout {
            guard fault==1,p.cancelled,p.now==10.25 else {throw W5Error.fixture}
        } catch TrialError.unexpectedInput {
            guard fault>=2 else {throw W5Error.fixture}
        }
        guard !owner.state.active,!owner.state.wants,owner.state.grants==1,owner.state.returns==1
        else {throw W5Error.fixture}
    }
    print("PASS locked Mac neutral, F1, unlock, 10s expiry and invalid control refusal")
}
