import Foundation

// The write callback can arrive well before the validated reply. Neither
// clock may refresh the other or recover a deadline already missed.
struct ResidentClock {
    private(set) var input:Double
    private(set) var output:Double
    init(_ now:Double){input=now;output=now}
    var deadline:Double { min(input,output)+10 }
    mutating func sent(_ at:Double)throws {
        guard at>=output,at<deadline else {throw ClipError.timeout}
        output=at
    }
    mutating func validated(_ at:Double)throws {
        guard at>=input,at<deadline else {throw ClipError.timeout}
        input=at
    }
}

// At most one direction transfers a fragment per pulse. Control and data stay on USB.
func clipLink(_ link:Transport,id:UInt32,test:Bool,desktop:Bool=false,resident:ResidentControl?=nil) throws {
    let layout=try link.layout()
    guard layout.map(\.address)==[8,137,10,139],
          layout.allSatisfy({$0.type==2 && [512,1024].contains($0.maxPacket)}) else { throw TrialError.unexpectedLayout }
    let board=ClipBoard(test:test,desktop:desktop || resident?.physicalTest==true)
    var panel:ClipPanel?
    defer { panel?.close() }
    var live=false
    var stage="login1"
    var previousRoute:UInt8=0
    var progress:UInt32=0
    var complete=false
    defer {
        if resident != nil && !complete {
            print("W6 link stopped stage=\(stage) validated=\(progress)")
            fflush(stdout)
        }
    }
    var last=link.now
    let start=last
    var clock=ResidentClock(start)
    func exchangeSlots(_ operations:[OperationSlot]) throws -> [UInt8] {
        var deadline:Double { resident==nil ? last+10 : clock.deadline }
        let writer=resident==nil ? nil : operations.first(where:{$0.pipe==3})
        var recorded=false
        func checkWrite() throws {
            guard !recorded,let writer,let result=writer.result else {return}
            try writer.check()
            guard result.1==63,let at=writer.callbackTime else {throw TrialError.shortTransfer}
            try clock.sent(at)
            recorded=true
        }
        var data=[UInt8](),pending=[OperationSlot]()
        defer { for op in pending where op.result==nil {link.cancel(op.pipe)} }
        let entry=link.now
        var guardedAt=entry
        defer {
            if resident != nil && (link.now-entry>1 || link.now>=deadline) {
                let rx=operations.first(where:{$0.pipe==4})?.result != nil
                let tx=operations.first(where:{$0.pipe==3})?.result != nil
                print("W6 timing stage=\(stage) guardMs=\(Int((guardedAt-entry)*1000)) totalMs=\(Int((link.now-entry)*1000)) tx=\(tx) rx=\(rx)")
                fflush(stdout)
            }
        }
        try link.ensureVendorStopped()
        guardedAt=link.now
        for op in operations {
            if op.pipe==2 {
                op.classifyReply={ raw in data=Array(raw);return (nil,"clip") }
            }
            guard link.now<deadline else { throw ClipError.timeout }
            try link.submit(op)
            pending.append(op)
        }
        while operations.contains(where:{$0.result==nil}) {
            for op in operations {try op.check()}
            try checkWrite()
            guard link.now<deadline else { throw ClipError.timeout }
            if live {try resident?.owner.pump()}
            link.poll(maxWaitMs:5)
        }
        try checkWrite()
        for op in operations {
            try op.check()
            guard op.result?.1==op.capacity else { throw TrialError.shortTransfer }
            if op.pipe==4 {data=Array(UnsafeBufferPointer(start:op.buffer,count:63))}
            op.classifyReply=nil
        }
        guard link.now<deadline else { throw ClipError.timeout }
        return data
    }
    func control(_ phase:UInt32) throws {
        let tx=try OperationSlot(nativeControl:NativeControl(id:id,phase:phase,windows:false))
        let expected=try NativeControl(id:id,phase:phase,windows:true).bytes
        var got=try exchangeSlots([OperationSlot(dataRead:()),tx])
        for _ in 0..<3 where phase==1 && got != expected {
            let old=try Fragment.parse(got)
            guard old.message != id,
                  try got==NativeControl(id:old.message,phase:old.serial,windows:true).bytes
            else { throw ClipError.invalid }
            print("W4 discarded stale initial control")
            got=try exchangeSlots([OperationSlot(dataRead:())])
        }
        guard got==expected else {throw ClipError.invalid}
    }
    try control(1)
    stage="login2"
    try control(2)
    func activate() throws {
        if !test {panel=ClipPanel(resident:resident != nil)}
        try resident?.owner.pump()
        live=true
        let physical=desktop || resident?.physicalTest==true
        print("W4 connected mode=\(physical ? "synthetic-desktop" : test ? "isolated":"paused")")
        fflush(stdout)
    }
    if resident==nil {try activate()}
    var tx:ClipMeta?,rx:ClipMeta?,outgoing=[UInt8](),incoming=[UInt8]()
    var receivingAt=0,discard=false
    var waiting:UInt32=0,ack:UInt32=0
    var sent=0,applied=0,conflicts=0,skipped=0
    var prior:[UInt8]?
    var active=false,stopped=false
    var next=link.now
    let limit:UInt32=resident != nil && !test ? UInt32.max-1 : 6000
    for seq in UInt32(1)...limit {
        try autoreleasepool {
            while link.now<next {
                if live,let resident {try resident.owner.pump()} else {panel?.pump()}
                link.poll(maxWaitMs:10)
            }
            if live,let resident {try resident.owner.pump()} else {panel?.pump()}
            panel?.update(sent,applied,conflicts,skipped)

            if test && board.revision != board.syntheticRevision {throw ClipError.conflict}
            if desktop && [3,5,10,13,340,342].contains(seq) {
                print("W4 desktop step=\(seq) sent=\(sent) applied=\(applied) conflicts=\(conflicts)")
                fflush(stdout)
            }
            if resident?.injectDrop==true && seq==6 {
                resident?.owner.local()
                throw ResidentDrop()
            }
            let scripted:UInt8 = seq==(desktop ? 346 : 30) ? 2 : (seq==1 || seq==8 ? 0 : 1)
            var state:UInt8 = seq==limit || (resident==nil && link.now-start>=600) ? 2 : (panel?.action ?? (test ? scripted : 0))
            let route:UInt8 = live ? try resident?.owner.request(sequence:seq,last:state==2) ?? 0 : 0
            if resident != nil && route != previousRoute {
                print("W6 route request=\(route) seq=\(seq)");fflush(stdout)
            }
            if route==2 {state=2}
            if state==2 {resident?.fileMode=panel?.fileMode ?? 0}
            if state != 1 || !active {
                tx=nil;rx=nil;incoming=[];outgoing=[];prior=nil
                board.seen=board.revision
                active=state==1
            }
            if test && active && [3,10,18,22,27].contains(seq) {
                guard try board.publish(.example(win:false,image:seq==10 || seq==22),board.seen,source:true)
                else { throw ClipError.fixture }
            }
            let revision=board.revision
            let changed=active && revision != board.seen
            if test && seq==19 {
                guard try board.read(board.seen)==ClipValue.example(win:false,image:false) else {throw ClipError.fixture}
            }
            if test && changed && ![3,10,18,22,27].contains(seq) {throw ClipError.conflict}
            if changed {
                if rx != nil {discard=true}
                tx=nil;outgoing=[]
                do {
                    let a=try board.read(revision)
                    if test, a != (try ClipValue.example(win:false,image:seq==10 || seq==22)) {throw ClipError.fixture}
                    let m=ClipMeta(a,seq)
                    if board.revision==revision && prior != m.hash {
                        tx=m;outgoing=a.bytes;prior=m.hash
                    }
                } catch {if test {throw error};skipped+=1;prior=nil}
                board.seen=revision
            }
            if tx != nil && board.revision != board.seen { tx=nil;outgoing=[];prior=nil }
            var request=ClipNotice(meta:tx,ack:ack).packet(id,seq,state,test,windows:false)
            if resident != nil {
                request[61]=route
                request[62]=0x66
            }
            ack=0
            let now=link.now
            stage=live ? "pulse":"firstPulse"
            var reader=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
            var reply=try exchangeSlots([reader,OperationSlot(pipe:3,bytes:request)])
            if seq==1 {
                for _ in 0..<3 {
                    let oldID=clipWord(reply,2),oldSeq=clipWord(reply,6)
                    if resident != nil && staleResidentNotice(reply,current:id) {
                        print("W6 ignored validated prior notice")
                        reader=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
                        reply=try exchangeSlots([reader])
                        continue
                    }
                    guard oldID != 0, oldID != id, (1...6000).contains(oldSeq) else {break}
                    _=try ClipNotice.parse(reply,id:oldID,seq:oldSeq,state:reply[11],test:reply[10]==0xd4)
                    print("W4 discarded stale initial notice")
                    reader=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
                    reply=try exchangeSlots([reader])
                }
            }
            let grant=reply[61]
            if resident != nil {
                guard reply[62]==0x66 && (grant==route || (route==1 && grant==3)) else {throw ClipError.invalid}
                reply[61]=0;reply[62]=0
            }
            let response=try ClipNotice.parse(reply,id:id,seq:seq,state:state,test:test)
            last=now
            if response.ack != 0 && response.ack != waiting {throw ClipError.invalid}
            if let resident {
                guard let at=reader.callbackTime else {throw ClipError.invalid}
                try clock.validated(at)
                if route != previousRoute || grant==3 {
                    print("W6 route reply=\(grant) seq=\(seq)");fflush(stdout)
                }
                if live {
                    try resident.owner.acknowledge(request:route,response:grant)
                } else {
                    guard seq==1,route==0,grant==0,state==0,response.meta==nil else {throw ClipError.invalid}
                    try activate()
                }
                progress=seq
                if seq%300==0 || state==2 {
                    print("W6 Mac validated=\(seq)")
                    fflush(stdout)
                }
                previousRoute=route
            }
            if waiting != 0 { if response.ack==waiting {sent+=1} else {conflicts+=1};waiting=0 }
            let peer=response.meta
            next=now+((test && !desktop) || tx != nil || peer != nil ? 0.02 : 0.4)
            if desktop && [17,30,150,300].contains(seq) {
                print("W4 fixture tick=\(seq) sent=\(sent) applied=\(applied) conflicts=\(conflicts)")
                fflush(stdout)
            }
            if resident != nil && !test {next=min(next,now+0.15)}
            if state==2 {live=false;stopped=true;return}
            guard active else { return }
            if peer==nil {rx=nil;incoming=[]}
            if tx != nil && peer != nil {
                conflicts+=1;tx=nil;rx=nil;incoming=[];outgoing=[];prior=nil;return
            }
            stage="data"
            if var m=tx {
                guard board.seen==board.revision else {throw ClipError.conflict}
                let packet=try ClipFrame(outgoing,m,id,seq)
                _=try exchangeSlots([OperationSlot(clipFrame:packet)])
                m.index+=1
                if m.index==m.count {waiting=m.first;tx=nil;outgoing=[]} else {tx=m}
            } else if var m=peer {
                if m.index==0 {rx=m;incoming=[];receivingAt=board.seen;discard=changed}
                guard rx==m else {throw ClipError.invalid}
                let frame=try exchangeSlots([OperationSlot(dataRead:())])
                try ClipFrame.append(frame,m,id,seq,to:&incoming)
                m.index+=1;rx=m
                if m.index==m.count {
                    let a=ClipValue(kind:m.kind,bytes:incoming)
                    guard a.hash==m.hash else {throw ClipError.invalid}
                    if test, a != (try ClipValue.example(win:true,image:applied>=1)) {throw ClipError.fixture}
                    if !discard, try board.publish(a,receivingAt) {
                        if test, (try board.read(board.seen)) != a {throw ClipError.fixture}
                        if test && a.kind==2 {
                            try board.verifyImageReader()
                            print("PASS W4 synthetic image native reader and pixel comparison")
                        }
                        prior=m.hash;applied+=1;ack=m.first
                    } else {conflicts+=1}
                    rx=nil;incoming=[]
                }
            }
        }
        if stopped { break }
    }
    guard stopped else { throw ClipError.timeout }
    stage="logout"
    try control(3);try control(4)
    complete=true
    guard !test || (sent==2 && applied==(desktop ? 3 : 2) && conflicts==3 && skipped==0) else {throw ClipError.fixture}
    print("PASS W4 mac logout=confirmed sent=\(sent) applied=\(applied) conflicts=\(conflicts) skipped=\(skipped)")
}
