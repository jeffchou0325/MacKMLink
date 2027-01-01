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
    let valid=kind==0xe6 ? [2,6,7,9,11].contains(mode) : ((kind==0xf6 || kind==0xf7) && mode<=2) || (kind==0xf6 && mode==9)
    return valid && raw==residentPulse(old,nonce,kind,mode,1,true)
}

func alignResident(_ c:FileChannel) throws {
    try alignDataChannel(c)
    print("W6 data aligned")
}

func residentTests() throws {
    try FolderPage.test()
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

// A transient popover keeps the USB loop running even while the menu is open.
final class ResidentStatus:NSObject {
    let item:NSStatusItem
    let popover=NSPopover()
    let status=NSTextField(labelWithString:"")
    let detail=NSTextField(wrappingLabelWithString:"")
    private var connectionHint=""
    private var outbound=""
    private var fileInProgress=false
    let meter=NSProgressIndicator()
    private var progressText=""
    private var progressAt=0.0
    private var clearAt=0.0
    func progress(_ done:Int,total:Int,send:Bool){
        let now=ProcessInfo.processInfo.systemUptime
        guard total>0,done>=0,done<=total,done==0 || done==total || now>=progressAt else {return}
        progressAt=now+0.15
        clearAt=0
        fileInProgress=true
        let percent=Int(Double(done)*100/Double(total))
        let direction=send ? "Mac → Windows":"Windows → Mac"
        let bytes=ByteCountFormatter()
        bytes.countStyle = .file
        let sizes=bytes.string(fromByteCount:Int64(done))+" / "+bytes.string(fromByteCount:Int64(total))
        progressText=direction+" · "+sizes+"\n"+(done==total ? "正在核對內容":"傳輸中，請先不要切換或複製")
        item.button?.title=done==total ? "KM 核對中":"KM \(percent)%"
        meter.isHidden=false
        meter.doubleValue=Double(done)/Double(total)
        refreshDetail()
    }
    func endProgress(_ success:Bool){
        guard !progressText.isEmpty else {return}
        progressText=""
        meter.isHidden=true
        item.button?.title=success ? "KM ✓":"KM !"
        clearAt=ProcessInfo.processInfo.systemUptime+5
        fileInProgress=false
        refreshDetail()
    }
    func tick(){
        if clearAt>0 && ProcessInfo.processInfo.systemUptime>=clearAt {
            clearAt=0
            item.button?.title="KM"
        }
    }
    func transfer(_ status:String,active:Bool=false) {
        outbound="Mac → Windows · "+status
        fileInProgress=active
        refreshDetail()
    }
    func interrupted(_ error:Error) {
        guard fileInProgress else {return}
        let incoming=progressText.hasPrefix("Windows → Mac")
        endProgress(false)
        let reason:String
        switch error {
        case let e as SelectionChange: reason=e.rawValue
        case let e as FinderURLFailure: reason=e.rawValue
        case DirectStop.control:reason="已切換或失去控制權"
        case DirectStop.clipboard:reason="剪貼簿已變更"
        case W5Error.consent: reason="剪貼簿或控制權變更"
        case W5Error.integrity: reason="完整性驗證失敗"
        case W5Error.io: reason="檔案讀取失敗"
        case TrialError.timeout: reason="逾時"
        default: reason="連線中斷"
        }
        if incoming {outbound="Windows → Mac · "+reason;refreshDetail();return}
        transfer(outbound.replacingOccurrences(of:"Mac → Windows · ",with:"")+" / "+reason)
    }
    private func refreshDetail(){
        let detailText=progressText.isEmpty ? (outbound.isEmpty ? connectionHint : outbound+"\n"+connectionHint) : progressText
        detail.stringValue=detailText
        item.button?.toolTip=status.stringValue+"\n"+detailText
    }
    private let loginButton=NSButton(checkboxWithTitle:"登入時自動啟動 NativeKM",target:nil,action:nil)
    private var loginState=LoginItem.State.conflict
    private func updateLogin(){
        loginState=LoginItem.state()
        loginButton.state=loginState == .enabled || loginState == .legacy ? .on : .off
        loginButton.isEnabled=loginState != .conflict && !fileInProgress
        switch loginState {
        case .conflict: loginButton.title="登入項或版本不符，已停用變更"
        case .legacy: loginButton.title="舊版登入項（關閉再開啟可追蹤最新版）"
        default: loginButton.title="登入時自動啟動 NativeKM"
        }
    }
    @objc private func toggleLogin(){
        let enable=loginButton.state == .on
        guard !fileInProgress,loginState != .conflict,LoginItem.state()==loginState,
              enable == (loginState == .absent) else {updateLogin();return}
        do {
            try LoginItem.apply(enable)
            updateLogin()
            guard loginState == (enable ? .enabled : .absent) else {throw TrialError.unexpectedInput}
        } catch {
            updateLogin()
            loginButton.title="登入項變更失敗，請重新開啟 KM 確認"
            loginButton.isEnabled=false
        }
    }
    private let serviceButton=NSButton(title:"",target:nil,action:nil)
    private var serviceState=FinderService.State.conflict
    private func updateServiceButton(){
        serviceState=FinderService.state()
        switch serviceState {
        case .absent: serviceButton.title="註冊 Finder 右鍵選單「傳送到 Windows…」"
        case .owned: serviceButton.title="移除 Finder 右鍵選單「傳送到 Windows…」"
        case .legacy: serviceButton.title="移除舊版重複的 Finder 服務"
        case .conflict: serviceButton.title="Finder 服務設定不符，已停用變更"
        }
        serviceButton.isEnabled=serviceState != .conflict && !fileInProgress
    }
    @objc private func manageService(){
        guard !fileInProgress,serviceState != .conflict else {return}
        let before=serviceState
        do {
            try FinderService.apply(before)
            updateServiceButton()
            guard serviceState != .conflict,serviceState != before else {throw TrialError.unexpectedInput}
        } catch {
            serviceButton.title="變更失敗，請重新開啟 KM 查看狀態"
            serviceButton.isEnabled=false
        }
    }
    let handoff=NSButton(title:"請原廠正常退出…",target:nil,action:nil)
    let exitButton=NSButton(title:"結束 NativeKM",target:nil,action:nil)
    let vendorReturn=NSButton(title:"本機切回原廠 KMLink…",target:nil,action:nil)
    private var remoteControl=false
    private(set) var returning=false
    private var canReturn:Bool {
        MacVendor.canReturn(remote:remoteControl,busy:fileInProgress,waitingForVendor:!handoff.isHidden)
    }
    @objc private func returnLocal(){
        guard canReturn,!quit else {return}
        popover.performClose(nil)
        let alert=NSAlert()
        alert.messageText="要在本機結束 NativeKM 並開啟原廠 KMLink 嗎？另一端須分別切換。"
        alert.addButton(withTitle:"取消");alert.addButton(withTitle:"切回原廠")
        guard alert.runModal() == .alertSecondButtonReturn,canReturn else {return}
        guard (try? MacVendor.verifiedApp()) != nil else {
            let failure=NSAlert()
            failure.messageText="無法確認原廠版本，已取消切換。"
            failure.runModal();return
        }
        returning=true
        quit=true
    }
    var quit=false

    override init(){
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        super.init()
        item.autosaveName="NativeKM"
        item.button?.imagePosition = .imageLeading
        item.button?.title="KM"
        item.button?.target=self
        item.button?.action=#selector(toggle)
        item.button?.setAccessibilityLabel("NativeKM")
        let controller=NSViewController()
        controller.view=NSView(frame:NSRect(x:0,y:0,width:350,height:288))
        let permissions=NSButton(title:"檢查 Mac 權限…",target:self,action:#selector(checkPermissions))
        permissions.frame=NSRect(x:10,y:248,width:330,height:32)
        controller.view.addSubview(permissions)
        status.font = .boldSystemFont(ofSize:14)
        status.frame=NSRect(x:16,y:212,width:318,height:24)
        detail.frame=NSRect(x:16,y:153,width:318,height:55)
        detail.textColor = .secondaryLabelColor
        loginButton.frame=NSRect(x:16,y:117,width:318,height:26)
        loginButton.target=self;loginButton.action=#selector(toggleLogin)
        serviceButton.frame=NSRect(x:10,y:82,width:330,height:32)
        serviceButton.target=self;serviceButton.action=#selector(manageService)
        vendorReturn.frame=NSRect(x:10,y:46,width:330,height:32)
        vendorReturn.target=self;vendorReturn.action=#selector(returnLocal)
        handoff.frame=NSRect(x:10,y:10,width:148,height:32)
        handoff.target=self;handoff.action=#selector(releaseVendor)
        exitButton.frame=NSRect(x:202,y:10,width:138,height:32)
        exitButton.target=self;exitButton.action=#selector(stop)
        meter.frame=NSRect(x:16,y:152,width:318,height:10)
        meter.style = .bar
        meter.isIndeterminate=false
        meter.minValue=0;meter.maxValue=1;meter.isHidden=true
        for view in [status,detail,loginButton,serviceButton,vendorReturn,handoff,exitButton,meter] as [NSView] {controller.view.addSubview(view)}
        popover.behavior = .transient
        popover.animates=false
        popover.contentViewController=controller
        show("正在連線","等待 Windows 和 USB 就緒。")
    }
    func show(_ title:String,_ message:String,remote:Bool=false,vendor:Bool=false){
        let label="NativeKM · "+title
        if status.stringValue != label {
            status.stringValue=label
            let symbol=remote ? "pc" : title=="正在控制 Mac" ? "keyboard":"ellipsis.circle"
            item.button?.image=NSImage(systemSymbolName:symbol,accessibilityDescription:label)
            item.button?.image?.isTemplate=true
        }
        tick()
        connectionHint=message
        refreshDetail()
        if !vendor {handoff.title="請原廠正常退出…";handoff.isEnabled=true}
        remoteControl=remote
        handoff.isHidden = !vendor
        vendorReturn.isEnabled=canReturn
        if vendor {item.button?.title="KM 原廠"}
        else if item.button?.title=="KM 原廠" {item.button?.title="KM"}
    }
    @objc @MainActor private func checkPermissions(){
        popover.performClose(nil)
        MacPermissionReminder.shared.check(manual:true)
    }
    @objc func toggle(){
        guard let button=item.button else {return}
        if popover.isShown {popover.performClose(nil)}
        else {vendorReturn.isEnabled=canReturn;updateLogin();updateServiceButton();popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)}
    }
    @objc func stop(){quit=true;popover.performClose(nil)}
    @objc func releaseVendor(){
        popover.performClose(nil)
        let alert=NSAlert()
        alert.messageText="確認原廠沒有正在傳檔，再請它正常退出。"
        alert.addButton(withTitle:"取消");alert.addButton(withTitle:"請求退出")
        guard alert.runModal() == .alertSecondButtonReturn,!handoff.isHidden,!fileInProgress else {return}
        handoff.title=MacVendor.request() ? "已請求退出" : "請手動退出原廠"
        handoff.isEnabled=false
    }
    func pump() throws {
        for _ in 0..<32 {
            guard let e=NSApp.nextEvent(matching:.any,until:.distantPast,inMode:.default,dequeue:true) else {break}
            NSApp.sendEvent(e)
        }
        NSApp.updateWindows()
        if quit {throw TrialError.unexpectedInput}
    }
    func wait(_ text:String,_ seconds:Double){
        show("等待連線",text,vendor:text.contains("原廠"))
        let end=ProcessInfo.processInfo.systemUptime+seconds
        repeat {
            if let e=NSApp.nextEvent(matching:.any,until:Date(timeIntervalSinceNow:0.05),inMode:.default,dequeue:true){NSApp.sendEvent(e)}
            NSApp.updateWindows()
        } while !quit && ProcessInfo.processInfo.systemUptime<end
    }
    func finish(){
        popover.performClose(nil)
        NSStatusBar.system.removeStatusItem(item)
    }
}

@MainActor func residentLoop(testSeed:UInt32?=nil,desktop:Bool=false,directTest:Bool=false) throws {
    let test=testSeed != nil
    let lock=open(Bundle.main.executablePath ?? "",O_RDONLY|O_CLOEXEC)
    guard lock>=0 else {throw TrialError.unexpectedInput}
    defer {close(lock)}
    guard flock(lock,LOCK_EX|LOCK_NB)==0 else {throw TrialError.vendorActive}
    let wait=test ? nil : ResidentStatus()
    if !test {MacPermissionReminder.shared.check()}
    defer {wait?.finish()}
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
                let arg=test ? (selected==6 ? "--file-test":"--file-back") :
                               (selected==6 ? "--file-to-win":"--file-to-mac")
                try runFiles(arg,id,residentKind:kind)
                wait?.wait(selected==6 ? "檔案已送達，請在 Windows 空白資料夾按 Ctrl+V。" : "檔案已收到，請在 Finder 空白資料夾按 ⌘V。",2)
            } else {
                try autoreleasepool { try withDataInterface { link,service in
                    let direct = !test || directTest
                    let channel=try FileChannel(link,id,test ? (direct ? 9:2):11)
                    if let wait {
                        wait.show("正在連線","等待 Windows 回應。")
                        channel.pump={try wait.pump()}
                    }
                    try negotiate(channel,kind:kind,mode:channel.mode)
                    if test {try alignResident(channel)}
                    let probe=ResidentProbe()
                    let panel:SwitchPanel?
                    if test { panel=nil }
                    else {
                        let hid=try BridgeHID(siblingOf:service)
                        panel=SwitchPanel(menu:wait) {try hid.send($0)}
                    }
                    defer {panel?.finish()}
                    if direct {
                        do {
                            if let panel {
                                try splitStartup(channel,owner:panel){panel.splitHint=$0;panel.note($0)}
                                panel.splitHint=nil
                                panel.note("資料通道已就緒")
                            }
                            try directLink(channel,panel:panel,test:test)
                        } catch SplitEnd.quit {wait?.quit=true;return}
                        catch let notice as LockNotice {
                            guard let panel,!test else {throw TrialError.unexpectedInput}
                            try panel.enterLockedMode()
                            wait?.interrupted(DirectStop.control)

                            try lockedHID(channel,after:notice.seq,owner:panel)
                            if wait?.quit != true {throw LockNotice(seq:notice.seq)}
                        }
                        wait?.quit=true
                        return
                    }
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
            if directTest { return }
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
            wait?.interrupted(error)
            let failure:String
            switch error {
            case let e as TrialError:failure=String(describing:e)
            case let e as ClipError:failure=String(describing:e)
            case let e as W5Error:failure=String(describing:e)
            case let e as SelectionChange:failure=e.rawValue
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
    if wait?.returning==true {
        do {try MacVendor.launchAfterRelease()}
        catch {
            let alert=NSAlert()
            alert.messageText="已釋放 USB，請確認原廠 KMLink 是否已開啟。"
            alert.runModal()
        }
    }
}

// Mode 11: establish the HID lease over 3/4 before probing 1/2.
// A route-only exchange cannot carry clipboard actions (including stale offers).
enum SplitEnd: Error { case quit, invalid }
func splitStartup(_ control:FileChannel, owner:SwitchOwner,
                  note:(String)->Void = {_ in}) throws {
    let usb=control.usb
    var probeID=control.id
    var seq:UInt32=0, phase:UInt8=0, remote:UInt8=0
    var clock=ResidentClock(usb.now)
    var next=usb.now
    var controlFailed=false
    control.pump={try owner.pump()}
    defer {control.pump=nil}
    func tick() throws -> Bool {
        controlFailed=true
        try owner.pump()
        guard seq<UInt32.max else {throw SplitEnd.invalid}
        seq+=1
        let route=try owner.request(sequence:seq,last:false)
        guard route<=2 else {throw SplitEnd.invalid}
        let tx=OperationSlot(pipe:3,bytes:residentPulse(control.id,seq,0xea,route,phase,false))
        let rx=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
        control.deadline=clock.deadline
        let reply=try control.io([rx,tx])
        if route != 2 && reply==residentPulse(control.id,seq,0xeb,0,0,true) {
            guard let sent=tx.callbackTime,let received=rx.callbackTime else {throw SplitEnd.invalid}
            try clock.sent(sent)
            try clock.validated(received)
            control.deadline=clock.deadline
            throw LockNotice(seq:seq)
        }
        guard reply.count==63,phase==3 ? reply[12]==3 : (reply[12]<=2 && (remote==0 || remote==reply[12])),
              reply==residentPulse(control.id,seq,0xea,route,reply[12],true),
              let sent=tx.callbackTime,let received=rx.callbackTime else {throw SplitEnd.invalid}
        try clock.sent(sent)
        try clock.validated(received)
        remote=reply[12]
        if route==2 {throw SplitEnd.quit}
        try owner.acknowledge(request:route,response:route)
        next=usb.now+0.06
        controlFailed=false
        return phase==1 && remote==1 && route==0
    }
    do {
        _=try tick()
        var delay=1.0
        while true {
            note("鍵鼠已就緒，正在驗證資料通道")
            let bulk=try FileChannel(usb,probeID,11)
            bulk.pump={
                try owner.pump()
                if usb.now>=next {_=try tick()}
            }
            do {
                for i in [2,0,1,2] {
                    let tx=try OperationSlot(syncFrame:fixture(probeID,i,reply:false))
                    let expected=try fixture(probeID,i,reply:true)
                    let raw=try bulk.io([OperationSlot(dataRead:()),tx])
                    guard raw==expected else {throw W5Error.frame}
                }
                try bulk.control(1)
                try bulk.control(2)
                phase=1
            } catch let error as TrialError where !controlFailed && splitBulkUnavailable(error) {
                phase=2
            }
            bulk.pump=nil
            var retryAt:Double?
            while true {
                while usb.now<next {try owner.pump();usb.poll(maxWaitMs:5)}
                if try tick() {control.deadline=clock.deadline;return}
                // Both terminal states must have crossed the wire before retry.
                if phase==2 || remote==2 {
                    note("僅鍵鼠可用，資料通道將自動重試")
                    guard remote != 0 else {continue}
                    if retryAt==nil {retryAt=usb.now+delay}
                    if let retryAt,usb.now>=retryAt {break}
                }
            }
            phase=3
            _=try tick()
            phase=0
            remote=0
            probeID=probeID == UInt32.max ? 1 : probeID+1
            delay=min(30,delay*2)
        }
    } catch {owner.local();throw error}
}

func splitBulkUnavailable(_ error:TrialError)->Bool {
    if error == .timeout {return true}
    guard case let .usb(pipe,code)=error else {return false}
    return ["pipe 1","pipe 2","submit 1","submit 2"].contains(pipe)
        && UInt32(bitPattern:code)==0xe00002ed
}

// Dedicated control-only frames. A fresh F1 is required after the neutral
// exchange. Unlock returns to the resident handshake with a new session ID.
func lockedHID(_ c:FileChannel,after:UInt32,owner:SwitchOwner) throws {
    var seq=after
    owner.local()
    defer {owner.local();c.pump=nil}
    c.pump={try owner.pump()}
    while seq<UInt32.max-1 {
        let initial=seq==after
        seq+=1
        if !initial {try owner.pump()}
        let route:UInt8=initial ? 0 : try owner.request(sequence:seq,last:false)
        guard route<=2 else {throw TrialError.unexpectedInput}
        let tx=OperationSlot(pipe:3,bytes:residentPulse(c.id,seq,0xeb,route,0,false))
        let rx=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)
        let reply=try c.io([rx,tx])
        guard let a=rx.callbackTime,let b=tx.callbackTime else {throw TrialError.unexpectedInput}
        if reply==residentPulse(c.id,seq,0xeb,0,1,true) {return}
        guard reply==residentPulse(c.id,seq,0xeb,route,0,true) else {throw TrialError.unexpectedInput}
        c.deadline=min(a,b)+10
        if route==2 {return}
        if !initial {try owner.acknowledge(request:route,response:route)}
        let next=c.usb.now+0.06
        while c.usb.now<next {try owner.pump();c.usb.poll(maxWaitMs:5)}
    }
    throw TrialError.timeout
}
