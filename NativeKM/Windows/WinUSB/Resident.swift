import AppKit
import IOKit

// 61 and 62 are reserved zeroes in W4. Only a negotiated W6 link may use them.
struct ResidentDrop:Error {}
final class ResidentControl {
    let owner:SwitchOwner
    let physicalTest:Bool
    var fileMode:UInt8=0
    var injectDrop=false
    init(_ owner:SwitchOwner,_ physicalTest:Bool=false){
        self.owner=owner;self.physicalTest=physicalTest
    }
}

final class ResidentProbe:SwitchOwner {
    let simulated=true
    var grants=0,returns=0,remote=false
    func pump(){}
    func local(){remote=false}
    func request(sequence:UInt32,last:Bool)->UInt8 {
        last ? 2 : [2,3,10,11].contains(sequence) ? 1 : 0
    }
    func acknowledge(request:UInt8,response:UInt8) throws {
        guard request==response else {throw TrialError.unexpectedInput}
        if !remote && response==1 {grants+=1}
        if remote && response != 1 {returns+=1}
        remote=response==1
    }
}

func residentPulse(_ id:UInt32,_ seq:UInt32,_ kind:UInt8,_ mode:UInt8,_ status:UInt8,_ win:Bool)->[UInt8] {
    var b=pulse(id,seq,windows:win)
    b[10]=kind;b[11]=mode;b[12]=status
    return b
}

// Only exact, non-current startup replies may be consumed before a handshake.
func staleResidentNotice(_ raw:[UInt8],current:UInt32)->Bool {
    guard raw.count==63,raw[62]==0x66,raw[61]<=3,(raw[61]==2)==(raw[11]==2) else {return false}
    let old=clipWord(raw,2),seq=clipWord(raw,6)
    guard old != 0,old != current,seq>0 else {return false}
    var notice=raw
    notice[61]=0;notice[62]=0
    return (try? ClipNotice.parse(notice,id:old,seq:seq,state:raw[11],test:raw[10]==0xd4)) != nil
}

func priorReply(_ raw:[UInt8],current:UInt32)->Bool {
    guard raw.count==63 else {return false}
    if staleResidentNotice(raw,current:current){return true}
    let old=clipWord(raw,2),nonce=clipWord(raw,6),kind=raw[10],mode=raw[11]
    guard old != 0,old != current,nonce != 0 else {return false}
    if kind==0xd5 {
        return mode<=10 && raw==residentPulse(old,nonce,kind,mode,0,true)
    }
    let valid=kind==0xe6 ? [2,6,7].contains(mode) : (kind==0xf6 || kind==0xf7) && mode<=2
    return valid && raw==residentPulse(old,nonce,kind,mode,1,true)
}

func alignResident(_ c:FileChannel) throws {
    try alignDataChannel(c)
    print("W6 data aligned")
}

func residentTests() throws {
    for (kind,mode) in [(0xe6,2),(0xf7,0),(0xf6,1),(0xd5,10)] {
        var b=residentPulse(123,77,UInt8(kind),UInt8(mode),kind==0xd5 ? 0:1,true)
        guard priorReply(b,current:124),!priorReply(b,current:123) else {throw TrialError.unexpectedInput}
        b[62]=1
        guard !priorReply(b,current:124) else {throw TrialError.unexpectedInput}
    }
    print("PASS W6 exact previous startup replies only")
}

func negotiate(_ channel:FileChannel,kind:UInt8,mode:UInt8) throws {
    let id=channel.id
    let hello=residentPulse(id,0,kind,mode,0,false)
    var raw=try channel.io([OperationSlot(pipe:4,bytes:BridgeWire.heartbeat),OperationSlot(pipe:3,bytes:hello)])
    for _ in 0..<3 {
        if clipWord(raw,2)==id {break}
        guard priorReply(raw,current:id) else {throw TrialError.unexpectedInput}
        print("W6 discarded verified previous startup reply")
        raw=try channel.io([OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)])
    }
    let challenge=clipWord(raw,6)
    guard challenge != 0,raw==residentPulse(id,challenge,kind,mode,1,true) else {throw TrialError.unexpectedInput}
    try channel.io([OperationSlot(pipe:3,bytes:residentPulse(id,challenge,kind,mode,2,false))])
    print("W6 negotiated mode=\(mode)");fflush(stdout)
}

// The same F1 lease remains available while the Windows user copies or approves a file.
func prepareResidentFile(_ channel:FileChannel,service:io_service_t,test:Bool) throws {
    let panel:SwitchPanel?
    if test {panel=nil}
    else {
        let hid=try BridgeHID(siblingOf:service)
        panel=SwitchPanel {try hid.send($0)}
    }
    defer {panel?.finish()}
    let limit=channel.usb.now+240
    for seq in UInt32(1)...3000 {
        let next=channel.usb.now+0.12
        try panel?.pump()
        let route=panel?.request(sequence:seq,last:false) ?? 0
        let tx=OperationSlot(pipe:3,bytes:residentPulse(channel.id,seq,0xe7,channel.mode,route,false))
        let rx=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
        let raw=try channel.io([rx,tx])
        let answer=raw[12]
        guard raw==residentPulse(channel.id,seq,0xe7,channel.mode,answer,true),
              channel.usb.now<limit, route != 2, let a=tx.callbackTime,let b=rx.callbackTime else {throw W5Error.consent}
        channel.deadline=min(a,b)+10
        if answer==4 {return}
        guard answer==route else {throw W5Error.consent}
        try panel?.acknowledge(request:route,response:answer)
        while channel.usb.now<next {
            try panel?.pump()
            channel.usb.poll(maxWaitMs:5)
        }
    }
    throw TrialError.timeout
}

final class ResidentWait:NSObject,NSWindowDelegate {
    let window:NSWindow
    let status=NSTextField(labelWithString:"")
    var quit=false
    let handoff=NSButton(title:"請原廠正常退出",target:nil,action:nil)
    override init(){
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:460,height:92),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        super.init()
        window.title="NativeKM · 等待連線";window.isReleasedWhenClosed=false
        window.delegate=self;window.center()
        status.frame=NSRect(x:15,y:10,width:430,height:70)
        status.maximumNumberOfLines=3
        window.contentView?.addSubview(status)
        handoff.frame=NSRect(x:273,y:4,width:175,height:32)
        handoff.target=self;handoff.action=#selector(releaseVendor)
        window.contentView?.addSubview(handoff)
    }
    @objc func releaseVendor(){
        let alert=NSAlert()
        alert.messageText="確認原廠沒有正在傳檔，再請它正常退出。"
        alert.addButton(withTitle:"取消");alert.addButton(withTitle:"請求退出")
        if alert.runModal() == .alertSecondButtonReturn {requestMacHandoff()}
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {quit=true;return false}
    func wait(_ text:String,_ seconds:Double){
        handoff.isHidden = !text.contains("原廠")
        status.stringValue=text+"\n關閉視窗可停止常駐。"
        window.orderFrontRegardless()
        let end=ProcessInfo.processInfo.systemUptime+seconds
        repeat {
            if let e=NSApp.nextEvent(matching:.any,until:Date(timeIntervalSinceNow:0.05),inMode:.default,dequeue:true){NSApp.sendEvent(e)}
            NSApp.updateWindows()
        } while !quit && ProcessInfo.processInfo.systemUptime<end
    }
}

@MainActor func residentLoop(testSeed:UInt32?=nil,desktop:Bool=false) throws {
    let test=testSeed != nil
    let lock=open(Bundle.main.executablePath ?? "",O_RDONLY|O_CLOEXEC)
    guard lock>=0 else {throw TrialError.unexpectedInput}
    defer {close(lock)}
    guard flock(lock,LOCK_EX|LOCK_NB)==0 else {throw TrialError.vendorActive}
    let wait=test ? nil : ResidentWait()
    var inject=test && !desktop
    var phase=0,lastID:UInt32=0,failures=0
    var file:UInt8=0
    let kind:UInt8=test ? (desktop ? 0xf7:0xf6) : 0xe6
    while wait?.quit != true {
        var id=UInt32.random(in:1...UInt32.max)
        if let testSeed,phase==0 && lastID==0 {id=testSeed}
        guard id != lastID else {throw TrialError.unexpectedInput}
        lastID=id
        do {
            try vendorGuard()
            if file != 0 {
                let selected=file
                file=0 // No implicit retry of an approved file.
                wait?.window.orderOut(nil)
                let arg=test ? (selected==6 ? "--file-test":"--file-back") :
                               (selected==6 ? "--file-to-win":"--file-to-mac")
                try runFiles(arg,id,residentKind:kind)
                wait?.wait(selected==6 ? "檔案已送達，請在 Windows 空白資料夾按 Ctrl+V。" : "檔案已收到，請在 Finder 空白資料夾按 ⌘V。",2)
            } else {
                try autoreleasepool { try withDataInterface { link,service in
                    let channel=try FileChannel(link,id,2)
                    try negotiate(channel,kind:kind,mode:2)
                    try alignResident(channel)
                    wait?.window.orderOut(nil)
                    let probe=ResidentProbe()
                    let panel:SwitchPanel?
                    if test { panel=nil }
                    else {
                        let hid=try BridgeHID(siblingOf:service)
                        panel=SwitchPanel {try hid.send($0)}
                    }
                    defer {panel?.finish()}
                    let owner:SwitchOwner=panel.map{$0 as SwitchOwner} ?? probe
                    let controller=ResidentControl(owner,desktop)
                    controller.injectDrop=inject
                    try clipLink(link,id:id,test:test,resident:controller)
                    file=controller.fileMode
                    if test {
                        guard probe.grants==2 && probe.returns==2 && !probe.remote else {throw TrialError.unexpectedInput}
                        print("W6 switch grants=2 returns=2 HID=disabled")
                    } else if file==0 { wait?.quit=true }
                }}
            }
            failures=0
            if test {
                phase+=1
                if phase==4 {print("PASS W6 mac cycles=4 files=2");return}
                file=phase==1 ? 6 : phase==2 ? 7 : 0
                Thread.sleep(forTimeInterval:0.35)
            }
        } catch {
            if inject && error is ResidentDrop {
                inject=false
                print("W6 Mac released interface during active session")
                Thread.sleep(forTimeInterval:11.5)
                continue
            }
            if test {throw error}
            let failure:String
            switch error {
            case let e as TrialError:failure=String(describing:e)
            case let e as ClipError:failure=String(describing:e)
            case let e as WireError:failure=String(describing:e)
            default:failure="other"
            }
            print("W6 reconnect reason=\(failure)");fflush(stdout)
            file=0
            failures=min(4,failures+1)
            let reason:String
            switch error as? TrialError {
            case .vendorActive: reason="請從原廠 KMLink 選單退出，釋放 USB 後會自動接手。"
            case .deviceCount: reason="等待唯一的 Hagibis USB 裝置。"
            default: reason="目前已回到 Mac，正在重新檢查 Windows 和 USB。檔案不會自動重送。"
            }
            wait?.wait(reason,Double(failures))
        }
    }
}
