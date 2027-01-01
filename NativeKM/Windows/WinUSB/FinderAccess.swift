import AppKit
import ApplicationServices

// Only read Finder properties. Do not launch Finder, resolve titles or
// construct AppleScript source from paths, clipboard or USB data.
enum FinderAccess {
    typealias AE = NSAppleEventDescriptor
    enum Issue: Error {case permission, unavailable, selection, changed}
    static func finder() throws -> NSRunningApplication {
        let apps=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.finder")
        guard apps.count==1, let app=apps.first,app.processIdentifier>0,
              app.bundleURL?.path=="/System/Library/CoreServices/Finder.app" else {throw Issue.unavailable}
        return app
    }
    static func permission(_ pid:pid_t,ask:Bool)->OSStatus {
        let target=AE(processIdentifier:pid)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc,AEEventClass(kAECoreSuite),AEEventID(kAEGetData),ask)
    }
    static func spec(_ type:OSType,_ form:OSType,_ key:AE,_ parent:AE) throws -> AE {
        let record=AE.record()
        record.setDescriptor(AE(typeCode:type),forKeyword:AEKeyword(keyAEDesiredClass))
        record.setDescriptor(AE(enumCode:form),forKeyword:AEKeyword(keyAEKeyForm))
        record.setDescriptor(key,forKeyword:AEKeyword(keyAEKeyData))
        record.setDescriptor(parent,forKeyword:AEKeyword(keyAEContainer))
        guard let obj=record.coerce(toDescriptorType:DescType(typeObjectSpecifier)) else {throw Issue.unavailable}
        return obj
    }
    static func property(_ code:OSType,_ parent:AE = .null())throws->AE{
        try spec(OSType(cProperty),OSType(formPropertyID),AE(typeCode:code),parent)
    }
    protocol Reading {
        func target()throws->Snapshot
        func selection()throws->[String]
    }
    struct Reader:Reading {
        let pid:pid_t
        let until:TimeInterval
        init(_ pid:pid_t)throws{
            self.pid=pid
            until=ProcessInfo.processInfo.systemUptime+1.5
            guard try finder().processIdentifier==pid else {throw Issue.unavailable}
        }
        func read(_ spec:AE)throws->AE{
            let remaining=until-ProcessInfo.processInfo.systemUptime
            guard remaining>0 else {throw Issue.unavailable}
            let event=AE(eventClass:AEEventClass(kAECoreSuite),eventID:AEEventID(kAEGetData),
                         targetDescriptor:AE(processIdentifier:pid),returnID:AEReturnID(kAutoGenerateReturnID),
                         transactionID:AETransactionID(kAnyTransactionID))
            event.setParam(spec,forKeyword:AEKeyword(keyDirectObject))
            let noPrompt=NSAppleEventDescriptor.SendOptions(rawValue:UInt(kAEDoNotPromptForUserConsent))
            do {
                let reply=try event.sendEvent(options:[.waitForReply,.neverInteract,noPrompt],timeout:min(0.6,remaining))
                let status=reply.paramDescriptor(forKeyword:AEKeyword(keyErrorNumber))?.int32Value ?? 0
                if status == -1743 || status == -1744 {throw Issue.permission}
                guard status==0,let value=reply.paramDescriptor(forKeyword:AEKeyword(keyDirectObject)) else {throw Issue.unavailable}
                return value
            }catch let issue as Issue {throw issue}
            catch {
                let code=(error as NSError).code
                throw code == -1743 || code == -1744 ? Issue.permission:Issue.unavailable
            }
        }
        func url(_ item:AE)throws->String {
            guard let text=try read(property(0x7055524c,item)).stringValue else {throw Issue.unavailable} // pURL
            return text
        }
        func target()throws->Snapshot{
            let window=try spec(0x62726f77,OSType(formAbsolutePosition),AE(int32:1),.null()) // brow
            let id=try property(0x49442020,window)
            let before=try read(id).int32Value
            let raw=try url(property(0x66767467,window)) // fvtg
            guard before>0,try read(id).int32Value==before else {throw Issue.changed}
            return Snapshot(window:before,raw:raw)
        }
        func selection()throws->[String]{
            let items=try read(property(0x73656c65)) // sele
            guard items.descriptorType==typeAEList,items.numberOfItems>0,
                  items.numberOfItems<=Fragment.capacity/25 else {throw Issue.selection}
            return try (1...items.numberOfItems).map{ index in
                guard let item=items.atIndex(index) else {throw Issue.selection}
                if item.descriptorType==typeFileURL,let u=item.fileURLValue {return u.absoluteString}
                guard item.descriptorType==typeObjectSpecifier else {throw Issue.selection}
                return try url(item)
            }
        }
    }
    struct Snapshot:Equatable {
        let window:Int32
        let raw:String
    }
}

extension FinderAccess {
    static func directory(_ raw:String,matching prior:FileHandle?=nil)throws->FileHandle {
        let source=try FinderCopy.verifiedURL(raw)
        let fd=open(source.url.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY)
        guard fd>=0 else {throw Issue.unavailable}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var now=stat(),old=stat(),volume=statfs()
        guard fstat(fd,&now)==0,now.st_uid==getuid(),fstatfs(fd,&volume)==0,
              volume.f_flags&UInt32(MNT_LOCAL) != 0 else {throw Issue.unavailable}
        try source.verify(fd)
        if let prior {
            guard fstat(prior.fileDescriptor,&old)==0,old.st_ino==now.st_ino,old.st_dev==now.st_dev else {throw Issue.changed}
        }
        return handle
    }

    // A Services request can describe the enclosing folder. Never expand
    // that folder when Finder independently identifies selected children.
    static func reconcile(_ roots:[FinderSource],_ selected:[FinderSource],
                          front:()throws->String)throws->[FinderSource] {
        func keys(_ sources:[FinderSource])throws->Set<Data>{
            let paths=Set(sources.map{Data($0.url.path.utf8)})
            guard !paths.isEmpty,paths.count==sources.count else {throw Issue.selection}
            return paths
        }
        let offered=try keys(roots),actual=try keys(selected)
        if offered==actual {return roots}
        guard actual.count>1 else {throw Issue.selection}
        let raw=try front(),parent=try FinderCopy.verifiedURL(raw)
        let key=Data(parent.url.path.utf8)
        guard offered==[key] || offered==actual.union([key]),
              selected.allSatisfy({Data($0.url.deletingLastPathComponent().path.utf8)==key}),
              let wrapper=roots.first(where:{Data($0.url.path.utf8)==key}) else {throw Issue.selection}
        let dir=try directory(raw)
        try wrapper.verify(dir.fileDescriptor)
        return offered.count==1 ? selected:roots.filter{Data($0.url.path.utf8) != key}
    }

    @MainActor static func service(_ board:NSPasteboard,reader makeReader:()throws->Reading = {try Reader(finder().processIdentifier)})throws->(DirectSource,Int) {
        let revision=board.changeCount,roots=try FinderCopy.batch(board)
        var info=stat()
        if roots.count==1,lstat(roots[0].url.path,&info)==0,info.st_mode&S_IFMT==S_IFREG {
            return (try DirectSource.selection(roots),1)
        }
        let reader=try makeReader()
        let first=try reader.selection().map(FinderCopy.verifiedURL)
        let checked=try reconcile(roots,first){try reader.target().raw}
        let second=try reader.selection().map(FinderCopy.verifiedURL)
        _=try reconcile(first,second){throw Issue.changed}
        guard board.changeCount==revision else {throw Issue.changed}
        let source=try DirectSource.selection(checked)
        try source.check()
        guard board.changeCount==revision else {throw Issue.changed}
        return (source,checked.count)
    }
}

struct PermissionNotice {
    enum Need:Int,CaseIterable {case input,accessibility,finder}
    private var shown=Set<Need>()
    mutating func shouldShow(_ missing:Set<Need>,manual:Bool)->Bool {
        let changed = !missing.isSubset(of:shown)
        shown.formUnion(missing)
        return manual || changed
    }
}

@MainActor final class MacPermissionReminder:NSObject {
    static let shared=MacPermissionReminder()
    private var notice=PermissionNotice()
    private var panel:NSPanel?
    private var checking=false
    func check(manual:Bool=false) {
        guard !checking,Bundle.main.bundleIdentifier=="local.nativekm.w6" else {return}
        checking=true
        let pid=try? FinderAccess.finder().processIdentifier
        DispatchQueue.global(qos:.userInitiated).async {
            let result=pid.map{FinderAccess.permission($0,ask:false)}
            DispatchQueue.main.async {
                self.checking=false
                self.show(result,manual:manual)
            }
        }
    }
    private func show(_ result:OSStatus?,manual:Bool){
        var missing=Set<PermissionNotice.Need>()
        if CapsGesture.accessStatus() != "granted" {missing.insert(.input)}
        if !AXIsProcessTrusted() || !CGPreflightPostEventAccess() {missing.insert(.accessibility)}
        if result == -1743 || result == -1744 {missing.insert(.finder)}
        let visible=panel?.isVisible==true
        if missing.isEmpty && !manual {panel?.orderOut(nil);return}
        guard notice.shouldShow(missing,manual:manual) || visible else {return}
        let height=CGFloat(88+missing.count*44)
        let p=NSPanel(contentRect:NSRect(x:0,y:0,width:445,height:height),styleMask:[.titled,.closable,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isReleasedWhenClosed=false;p.hidesOnDeactivate=false;p.level = .floating
        p.title="NativeKM · Mac 權限"
        let status=missing.isEmpty ? "所需權限已啟用":"請開啟所需權限，完成後再檢查一次。"
        let message=NSTextField(labelWithString:result==0 || missing.contains(.finder) ? status:"暫時無法確認 Finder 授權，請稍後再檢查。")
        message.frame=NSRect(x:16,y:height-34,width:415,height:22)
        p.contentView?.addSubview(message)
        let titles=["輸入監控","輔助使用","Finder 自動化"]
        let uses=["辨識 Caps Lock 的短按與長按","確認 Finder 焦點及貼上檔案","核對右鍵選取項目及貼上位置"]
        var y=height-77
        for need in PermissionNotice.Need.allCases where missing.contains(need){
            let i=need.rawValue
            let label=NSTextField(labelWithString:uses[i])
            label.frame=NSRect(x:16,y:y+4,width:260,height:22)
            let b=NSButton(title:titles[i],target:self,action:#selector(openSetting(_:)))
            b.tag=i;b.frame=NSRect(x:280,y:y,width:150,height:32)
            p.contentView?.addSubview(label);p.contentView?.addSubview(b);y-=44
        }
        let refresh=NSButton(title:"重新檢查",target:self,action:#selector(refreshStatus))
        refresh.frame=NSRect(x:280,y:8,width:150,height:32)
        p.contentView?.addSubview(refresh)
        panel?.orderOut(nil);panel=p;p.center();p.orderFrontRegardless()
    }
    @objc private func refreshStatus(){check(manual:true)}
    @objc private func openSetting(_ button:NSButton){
        guard let need=PermissionNotice.Need(rawValue:button.tag) else {return}
        if need == .finder {
            guard let pid=try? FinderAccess.finder().processIdentifier else {return}
            button.isEnabled=false
            DispatchQueue.global(qos:.userInitiated).async {
                let result=FinderAccess.permission(pid,ask:true)
                DispatchQueue.main.async {
                    if result == -1743 {self.openPrivacy("Automation")}
                    self.check(manual:true)
                }
            }
        } else {openPrivacy(need == .input ? "ListenEvent":"Accessibility")}
    }
    private func openPrivacy(_ page:String){
        if let u=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+page){
            NSWorkspace.shared.open(u)
        }
    }
}
