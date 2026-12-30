import AppKit
import IOKit
import Carbon.HIToolbox

// The bridge itself exposes a mouse and keyboard on the other computer.
// Bind to the very same parent as W2's open interface. No seize, no driver change.
final class BridgeHID {
    private let device: io_service_t
    private let handle: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface500>?>
    private let api: IOUSBDeviceInterface500

    init(siblingOf service: io_service_t) throws {
        var parent: io_service_t=0
        guard IORegistryEntryGetParentEntry(service,kIOServicePlane,&parent)==0 else { throw TrialError.deviceCount }
        var keep=false
        defer { if !keep { IOObjectRelease(parent) } }
        func number(_ s: io_service_t,_ k: String) -> Int? {
            (IORegistryEntryCreateCFProperty(s,k as CFString,nil,0)?.takeRetainedValue() as? NSNumber)?.intValue
        }
        guard number(parent,"idVendor")==0x0ea0, number(parent,"idProduct")==0x7301,
              number(parent,"bcdDevice")==256 else { throw TrialError.unexpectedLayout }
        var it: io_iterator_t=0
        guard IORegistryEntryGetChildIterator(parent,kIOServicePlane,&it)==0 else { throw TrialError.deviceCount }
        defer { IOObjectRelease(it) }
        var found=Set<Int>()
        while true {
            let child=IOIteratorNext(it)
            if child==0 { break }
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child,"IOUSBHostInterface") != 0,
                  let i=number(child,"bInterfaceNumber"), i==3 || i==4 else { continue }
            guard found.insert(i).inserted, number(child,"bInterfaceClass")==3,
                  number(child,"bInterfaceProtocol")==(i==3 ? 2 : 1) else { throw TrialError.unexpectedLayout }
        }
        guard found==[3,4],IOIteratorIsValid(it) != 0 else { throw TrialError.unexpectedLayout }
        var h: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface500>?>?
        let rc=connectKM(parent,&h)
        guard rc==0,let h,let table=h.pointee?.pointee else { throw TrialError.usb("hid client",rc) }
        device=parent
        handle=h
        api=table
        keep=true
    }

    deinit { _=api.Release(handle); IOObjectRelease(device) }

    func send(_ report: HIDReport) throws {
        guard IORegistryEntryInPlane(device,kIOServicePlane) != 0 else { throw TrialError.deviceCount }
        var b=report.bytes
        try b.withUnsafeMutableBytes { buf in
            var req=IOUSBDevRequestTO()
            req.bmRequestType=0x40
            req.bRequest=9
            req.wIndex=report.index
            req.wLength=UInt16(buf.count)
            req.pData=buf.baseAddress
            req.noDataTimeout=200
            req.completionTimeout=300
            let rc=api.DeviceRequestTO(handle,&req)
            guard rc==0 else { throw TrialError.usb("HID report",rc) }
            guard req.wLenDone==buf.count else { throw TrialError.shortTransfer }
        }
    }
}

// ANSI physical positions to USB HID usage IDs. F1/Escape stay local.
let usages: [UInt16:UInt8] = [
    0:4,1:22,2:7,3:9,4:11,5:10,6:29,7:27,8:6,9:25,11:5,
    12:20,13:26,14:8,15:21,16:28,17:23,18:30,19:31,20:32,21:33,22:35,23:34,
    24:46,25:38,26:36,27:45,28:37,29:39,30:48,31:18,32:24,33:47,34:12,35:19,
    36:40,37:15,38:13,39:52,40:14,41:51,42:49,43:54,44:56,45:17,46:16,47:55,
    48:43,49:44,50:53,51:42,65:99,67:85,69:87,71:83,75:84,76:88,78:86,81:103,
    82:98,83:89,84:90,85:91,86:92,87:93,88:94,89:95,91:96,92:97,
    120:59,99:60,118:61,96:62,97:63,98:64,100:65,101:66,109:67,103:68,111:69,
    114:73,115:74,116:75,117:76,119:77,121:78,124:79,123:80,125:81,126:82
]

private var finderPaste=false
private var hotPressed=false
private var hotPending=false
private let f1Callback: EventHandlerUPP = { _,event,_ in
    guard let event else { return OSStatus(eventNotHandledErr) }
    var key=EventHotKeyID()
    guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
        nil,MemoryLayout<EventHotKeyID>.size,nil,&key)==noErr,key.signature==0x4e4b4d33,(key.id==1 || key.id==2)
    else { return OSStatus(eventNotHandledErr) }
    if key.id==2 {if GetEventKind(event)==UInt32(kEventHotKeyPressed){finderPaste=true};return noErr}
    if GetEventKind(event)==UInt32(kEventHotKeyPressed) {
        if !hotPressed { hotPending=true }
        hotPressed=true
    } else { hotPressed=false }
    return noErr
}

// Keep detached mouse events in our own key window only during F1 control.
private final class InputSurface:NSWindow {
    override var canBecomeKey:Bool {true}
}

final class SwitchPanel: NSObject, SwitchOwner, NSWindowDelegate {
    let simulated=false
    let state: SwitchState
    private let window: NSWindow
    private let status=NSTextField(labelWithString:"")
    private let hint=NSTextField(labelWithString:"")
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var stopped=false
    private var captured=false
    private var revision=0, sentRevision=0
    private var dx=0.0,dy=0.0
    private var scroll=0.0
    private var f1Held=false
    private var initialized=false
    private var previous: NSRunningApplication?
    private var capsAvailable=false
    private var capsFailed=false
    private lazy var caps=CapsGesture { [weak self] down,device,nanos in
        guard let self, self.captured, self.state.active, NSApp.isActive,
              self.window.isKeyWindow, !self.capsFailed else { return }
        self.state.check(now:self.now,focused:true)
        do {
            try self.state.caps(down:down,device:device,nanos:nanos)
            if !down {
                print("W3 Caps completed short=\(self.state.shortSent) long=\(self.state.longSent)")
                fflush(stdout)
            }
        }
        catch { self.capsFailed=true }
    }
    private var savedPointer: CGPoint?
    private var registered=false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private let menu:ResidentStatus?
    init(menu:ResidentStatus?=nil,send:@escaping (HIDReport)throws->Void) {
        self.menu=menu
        state=SwitchState(hold:{ Thread.sleep(forTimeInterval:0.060) },send)
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        if menu == nil {NSApp.finishLaunching()}
        if menu != nil {
            window=InputSurface(contentRect:NSRect(x:0,y:0,width:64,height:64),
                                styleMask:.borderless,backing:.buffered,defer:false)
            window.isOpaque=false
            window.hasShadow=false
            window.backgroundColor=NSColor.black.withAlphaComponent(1.0/255)
            window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        } else {
            window=NSWindow(contentRect:NSRect(x:0,y:0,width:500,height:128),
                            styleMask:[.titled,.closable],backing:.buffered,defer:false)
        }
        super.init()
        window.isReleasedWhenClosed=false
        window.title="NativeKM · Mac ⇄ Windows"
        window.level = .floating
        window.delegate=self
        window.acceptsMouseMovedEvents=true
        window.center()
        if menu != nil {return}
        status.frame=NSRect(x:16,y:73,width:468,height:36)
        status.font = .boldSystemFont(ofSize:23)
        hint.frame=NSRect(x:16,y:12,width:468,height:56)
        hint.maximumNumberOfLines=3
        for label in [status,hint] {
            label.alignment = .center
            window.contentView?.addSubview(label)
        }
    }
    func windowShouldClose(_ sender: NSWindow)->Bool {
        stopped=true
        local()
        return false
    }
    func windowDidResignKey(_ notification: Notification) { if state.active || state.wants { local() } }
    func checkMenuMode() throws {
        guard let menu else {throw TrialError.unexpectedInput}
        let active=NSWorkspace.shared.frontmostApplication?.processIdentifier
        setup()
        defer {finish()}
        guard !window.isVisible,!menu.popover.isShown,menu.item.isVisible,
              menu.item.button?.title=="KM",menu.item.button?.image != nil,
              menu.item.button?.window != nil,
              menu.status.stringValue.contains("控制 Mac"),
              NSWorkspace.shared.frontmostApplication?.processIdentifier==active else {throw TrialError.unexpectedInput}
        menu.progress(0,total:200,send:true)
        guard menu.item.button?.title=="KM 0%",!menu.meter.isHidden else {throw TrialError.unexpectedInput}
        menu.progress(200,total:200,send:true)
        guard menu.item.button?.title=="KM 核對中",menu.meter.doubleValue==1 else {throw TrialError.unexpectedInput}
        menu.endProgress(true)
        guard menu.item.button?.title=="KM ✓",menu.meter.isHidden else {throw TrialError.unexpectedInput}
        menu.transfer("等待貼上",active:true)
        menu.interrupted(SelectionChange.fileStatusTime)
        menu.show("正在控制 Mac","ready")
        menu.interrupted(TrialError.timeout)
        guard menu.detail.stringValue.contains("fileStatusTime"),
              menu.item.button?.toolTip?.contains("fileStatusTime")==true else {throw TrialError.unexpectedInput}
        menu.toggle()
        guard menu.popover.isShown,!window.isVisible else {throw TrialError.unexpectedInput}
        menu.exitButton.performClick(nil)
        guard !menu.popover.isShown,menu.quit,request(sequence:1,last:false)==2 else {throw TrialError.unexpectedInput}
        print("PASS status item, no startup window, focus preserved, popover quit")
    }
    private func setup() {
        initialized=true
        let target=GetApplicationEventTarget()
        var events=[EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed)),
                    EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyReleased))]
        if InstallEventHandler(target,f1Callback,2,&events,nil,&handler)==noErr {
            _=RegisterEventHotKey(UInt32(kVK_F1),0,EventHotKeyID(signature:0x4e4b4d33,id:1),target,0,&hotKey)
        }
        registered=hotKey != nil
        if menu == nil {window.orderFrontRegardless()}
        paint()
        print("W3 ready hotkey=\(hotKey != nil ? "F1":"panel-only")")
        fflush(stdout)
    }
    func capsPreview() throws {
        // No USB sender and no F1 registration. Only the filtered Caps Lock usage.
        var short=0, long=0, flags=0
        let model=SwitchState { report in
            if report == .keyboard(2,[]) { short += 1 }
            if report == .keyboard(0,[57]) { long += 1 }
        }
        var observing=false
        let sensor=CapsGesture { [weak self] down,device,ns in
            guard let self, self.window.isKeyWindow, NSApp.isActive else { return }
            try? model.caps(down:down,device:device,nanos:ns)
        }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        hint.stringValue="僅測本機 Caps Lock，短按一次、再長按一秒放開。\n不轉送按鍵，完成後關閉視窗。"
        defer {
            sensor.stop()
            window.orderOut(nil)
            print("Caps only downs=\(sensor.downs) ups=\(sensor.ups) filtered=\(sensor.filtered) appKit=\(flags) short=\(short) long=\(long)")
        }
        let end=now+75
        var last=""
        while !stopped && now<end {
            let focus=NSApp.isActive && window.isKeyWindow
            if focus && !observing {
                guard sensor.start() else { throw TrialError.unexpectedInput }
                model.toggle();model.grant(now:now,accepted:true)
                observing=true
            } else if !focus && observing {
                model.local()
                sensor.stop()
                observing=false
            }
            let line=focus ? "按下 \(sensor.downs)　放開 \(sensor.ups)　短按 \(short)　長按 \(long)" : "請點選此視窗"
            if last != line {
                status.stringValue=line
                print("Caps preview focus=\(focus) downs=\(sensor.downs) ups=\(sensor.ups) short=\(short) long=\(long)")
                fflush(stdout)
                last=line
            }
            if let event=NSApp.nextEvent(matching:.any,until:Date(timeIntervalSinceNow:0.03),inMode:.default,dequeue:true) {
                if event.type == .flagsChanged && event.keyCode == UInt16(kVK_CapsLock) { flags += 1 }
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        }
    }
    func preview() throws {
        setup()
        status.stringValue="本機預檢 · 不轉送鍵鼠"
        hint.stringValue="僅驗證控制窗及熱鍵註冊，視窗會自動關閉"
        defer { finish() }
        let until=now+3
        while now<until && !stopped {
            if let e=NSApp.nextEvent(matching:.any,until:Date(timeIntervalSinceNow:0.02),inMode:.default,dequeue:true) {
                NSApp.sendEvent(e)
            }
            NSApp.updateWindows()
        }
        guard !state.active && !state.wants && state.grants==0 else { throw TrialError.unexpectedInput }
        print("PASS W3 panel hotkeyRegistered=\(registered) HID=disabled")
    }
    func finish(){
        deferRestore=false
        try? watchPaste(false)
        hotPending=false;hotPressed=false
        local()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        window.orderOut(nil)
        print("W3 mac grants=\(state.grants) returns=\(state.returns)")
    }
    private func paint() {
        status.stringValue=state.active ? "正在控制 Windows" : state.wants ? "等待 Windows 確認" : "正在控制 Mac"
        status.textColor=state.active ? .systemOrange : .labelColor
        hint.stringValue=state.active ? "F1 或 Esc 回到 Mac　·　失去焦點自動返回" :
            (hotKey == nil ? "點選此視窗後按 F1 或 fn + F1" : "F1 或 fn + F1 切到 Windows") + "　·　關閉視窗結束連線"
        if state.active {
            hint.stringValue=lockedOnly ? "Windows 鎖定中，僅鍵鼠 · F1 或 Esc 返回" : capsAvailable ? "Caps Lock 短按切換中英、長按切換大小寫\nF1 或 Esc 回到 Mac" : "Caps Lock 偵測不可用 · F1 或 Esc 回到 Mac"
        }
        if let menu {
            menu.show(status.stringValue,hotKey == nil ? "F1 註冊失敗，請檢查快捷鍵衝突。":
                state.active ? hint.stringValue:(splitHint ?? "複製文字、截圖或單檔後按 F1 切換。"),remote:state.active)
        } else {window.displayIfNeeded()}
    }
    private var lockedOnly=false
    func enterLockedMode() throws {
        local()
        hotPending=false
        try watchPaste(false)
        lockedOnly=true
        let message="Windows 已鎖定，按 F1 手動操作，資料同步暫停"
        splitHint=message
        note(message)
    }
    var splitHint:String?
    var beforeSwitch:(()->Void)?
    var onReturn:(()->Void)?
    private var deferRestore=false
    private var pasteKey:EventHotKeyRef?
    func watchPaste(_ enable:Bool) throws {
        if !enable {
            if let pasteKey {UnregisterEventHotKey(pasteKey)}
            pasteKey=nil;finderPaste=false
        } else if pasteKey==nil {
            guard handler != nil,RegisterEventHotKey(UInt32(kVK_ANSI_V),UInt32(cmdKey),
                EventHotKeyID(signature:0x4e4b4d33,id:2),GetApplicationEventTarget(),0,&pasteKey)==noErr
            else {throw W5Error.consent}
        }
    }
    func consumePaste()->Bool {defer{finderPaste=false};return finderPaste}
    func progress(_ done:Int,total:Int,send:Bool){menu?.progress(done,total:total,send:send)}
    func endProgress(){menu?.endProgress(true)}
    func transfer(_ status:String,active:Bool=false){menu?.transfer(status,active:active)}
    func note(_ message:String){hint.stringValue=message;menu?.show(status.stringValue,message,remote:state.active)}
    private func toggle() {
        if stopped { return }
        print("W7 F1 active=\(state.active)");fflush(stdout)
        if state.active || state.wants { if state.active,let onReturn {deferRestore=true;onReturn()};local();return }
        menu?.popover.performClose(nil)
        beforeSwitch?()
        previous=NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        revision += 1
        state.toggle()
        paint()
    }
    func local(){
        revision += 1
        let returning=state.active
        if capsAvailable {
            caps.stop()
            print("W3 Caps input downs=\(caps.downs) ups=\(caps.ups) filtered=\(caps.filtered)")
            capsAvailable=false
        }
        state.local()
        if returning { print("W3 returned to Mac"); fflush(stdout) }
        if captured {
            CGAssociateMouseAndMouseCursorPosition(1)
            if let savedPointer { CGWarpMouseCursorPosition(savedPointer) }
            savedPointer=nil
            NSCursor.unhide()
            captured=false
        }
        dx=0; dy=0; scroll=0
        if initialized { paint() }
        if !deferRestore {restoreAfterSwitch()}
    }
    func restoreAfterSwitch(){
        guard !state.wants else {return}
        deferRestore=false
        if menu != nil && window.isVisible {window.orderOut(nil)}
        if let previous,NSApp.isActive,previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous.activate(options:[])
        }
        previous=nil
    }
    func request(sequence:UInt32,last:Bool)->UInt8 {
        if last || stopped || menu?.quit==true { local();return 2 }
        sentRevision=revision
        return state.wants ? 1 : 0
    }
    func acknowledge(request:UInt8,response:UInt8) throws {
        guard request==1,revision==sentRevision,state.wants else { return }
        guard response==1 && NSApp.isActive && window.isKeyWindow else {
            print("W7 denied active=\(NSApp.isActive) key=\(window.isKeyWindow)");fflush(stdout)
            local(); return
        }
        if !captured {
            // Keep native clicks inside our own foreground window while detached.
            guard let original=CGEvent(source:nil)?.location, let screen=NSScreen.screens.first else {
                local(); return
            }
            let center=CGPoint(x:window.frame.midX,y:screen.frame.maxY-window.frame.midY)
            guard CGWarpMouseCursorPosition(center) == .success else { local(); return }
            guard CGAssociateMouseAndMouseCursorPosition(0) == .success else {
                CGWarpMouseCursorPosition(original)
                local(); return
            }
            savedPointer=original
            NSCursor.hide()
            captured=true
            print("W3 controlling Windows");fflush(stdout)
        }
        if !state.active {
            capsAvailable = !lockedOnly && caps.start()
            print("W3 Caps gesture available=\(capsAvailable)")
            fflush(stdout)
        }
        state.grant(now:now,accepted:true)
        paint()
    }
    private func flush() throws {
        let x=Int(dx),y=Int(dy),z=Int(scroll)
        if x != 0 || y != 0 || z != 0 {
            dx-=Double(x);dy-=Double(y);scroll-=Double(z)
            try state.mouse(nil,x,y,z)
        }
    }
    private func route(_ e:NSEvent) throws {
        if e.type == .keyDown || e.type == .keyUp {
            if e.keyCode==122 && hotKey==nil {
                if e.type == .keyDown && !e.isARepeat && !f1Held { f1Held=true;toggle() }
                if e.type == .keyUp { f1Held=false }
                return
            }
            if e.keyCode==53 && (state.wants || state.active) { local();return }
        }
        guard state.active && NSApp.isActive && window.isKeyWindow else { NSApp.sendEvent(e);return }
        switch e.type {
        case .keyDown,.keyUp,.flagsChanged:
            if e.type == .keyDown && e.isARepeat { return }
            let flags=e.modifierFlags
            if flags.contains([.control,.option,.command]) { local();return }
            var mods:UInt8=0
            if flags.contains(.control) { mods |= 1 }
            if flags.contains(.shift) { mods |= 2 }
            if flags.contains(.option) { mods |= 4 }
            if flags.contains(.command) { mods |= 8 }
            if e.keyCode == UInt16(kVK_CapsLock) {
                return
            }
            let code = e.type == .flagsChanged ? nil : usages[e.keyCode]
            if code != nil || e.type == .flagsChanged { try state.key(code,down:e.type == .keyDown,mods:mods) }
        case .mouseMoved,.leftMouseDragged,.rightMouseDragged,.otherMouseDragged:
            dx+=e.deltaX; dy+=e.deltaY
        case .scrollWheel:
            scroll+=e.scrollingDeltaY/(e.hasPreciseScrollingDeltas ? 10 : 1)
        case .leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp,.otherMouseDown,.otherMouseUp:
            try flush()
            try state.button(e.buttonNumber,down:[NSEvent.EventType.leftMouseDown,.rightMouseDown,.otherMouseDown].contains(e.type))
        default: NSApp.sendEvent(e)
        }
    }
    func pump() throws {
        if !initialized { setup() }
        menu?.tick()
        do {
            try autoreleasepool {
                for _ in 0..<64 {
                    if menu?.quit==true {stopped=true;local();return}
                    if capsFailed { throw TrialError.unexpectedInput }
                    if captured {
                        state.check(now:now,focused:NSApp.isActive && window.isKeyWindow)
                        if !state.active { local() }
                    }
                    if pasteKey != nil && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.finder" {
                        try watchPaste(false)
                    }
                    if hotPending { hotPending=false;toggle() }
                    guard let event=NSApp.nextEvent(matching:.any,until:.distantPast,inMode:.default,dequeue:true) else { break }
                    try route(event)
                }
                try flush()
                NSApp.updateWindows()
            }
        } catch { local();throw error }
    }
}
