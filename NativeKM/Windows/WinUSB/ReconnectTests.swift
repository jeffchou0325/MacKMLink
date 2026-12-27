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
    for answer in UInt8.min...UInt8.max {
        let ok=validDirectAnswer(answer,route:1,edge:false,share:false,pending:true)
        guard ok == (answer==0 || answer==4 || answer==6) else {throw W5Error.fixture}
    }
    for action in [UInt8(4),6] {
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
