import AppKit
import CryptoKit
import UniformTypeIdentifiers

// Pin a private copy-on-write reference without reading file data before paste.
// A volume without clone support keeps the strict original ctime check.
final class FinderOffer {
    let source:FinderSource
    let file:FileHandle
    let initial:stat
    private var reference:FileHandle?
    private var reading:stat?
    private static func pin(_ fd:Int32)->FileHandle? {
        var template=Array("/private/tmp/NativeKM-pin-XXXXXXXX".utf8CString)
        guard let directory=mkdtemp(&template) else {return nil}
        let root=String(cString:directory)
        defer {rmdir(root)}
        let dir=open(root,O_DIRECTORY|O_RDONLY|O_CLOEXEC|O_NOFOLLOW_ANY)
        guard dir>=0 else {return nil}
        defer {close(dir)}
        guard fclonefileat(fd,dir,"ref",UInt32(CLONE_NOFOLLOW_ANY))==0 else {return nil}
        let copy=openat(dir,"ref",O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        let removed=unlinkat(dir,"ref",0)==0
        guard copy>=0 else {return nil}
        let handle=FileHandle(fileDescriptor:copy,closeOnDealloc:true)
        var s=stat()
        guard removed,fstat(copy,&s)==0,s.st_mode&S_IFMT==S_IFREG,s.st_nlink==0 else {return nil}
        return handle
    }
    let offer:FileOffer
    init(_ s:FinderSource) throws {
        source=s
        let fd=open(s.url.path,O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK|O_NOCTTY)
        guard fd>=0 else {throw W5Error.io}
        file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode&S_IFMT==S_IFREG else {throw W5Error.io}
        initial=info
        offer=FileOffer(name:s.url.lastPathComponent,size:Int(info.st_size))
        _=try offer.body()
        try source.verify(fd)
        guard info.st_nlink==1 else {throw SelectionChange.fileLinkCount}
        reference=Self.pin(fd)
        _=try validatePinnedSource()
    }
    // Finder can update metadata during the clone itself or before Ctrl+V.
    // Only a pinned reference permits this exception. No content is read
    // until the destination requests it, and every frame must match the pin.
    func validatePinnedSource() throws -> stat {
        let now=try inspect()
        do {try SelectedFile.verifySnapshot(initial,now)}
        catch SelectionChange.fileStatusTime {
            guard reference != nil else {throw SelectionChange.fileStatusTime}
        }
        return now
    }
    private func inspect() throws -> stat {
        try source.verify(file.fileDescriptor)
        var info=stat()
        let fd=open(source.url.path,O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK|O_NOCTTY)
        guard fd>=0 else {throw W5Error.io}
        defer {close(fd)}
        guard fstat(fd,&info)==0,info.st_ino==initial.st_ino,info.st_dev==initial.st_dev else {throw W5Error.integrity}
        guard info.st_mode==initial.st_mode,info.st_uid==initial.st_uid,info.st_gid==initial.st_gid,
              info.st_flags==initial.st_flags else {throw W5Error.integrity}
        return info
    }
    func check() throws {
        try SelectedFile.verifySnapshot(reading ?? initial,inspect())
    }
    func read(_ index:UInt32)throws->[UInt8] {
        if reading==nil {
            guard index==0 else {throw W5Error.frame}
            reading=try validatePinnedSource()
        }
        try check()
        var data=[UInt8](repeating:0,count:offer.length(index))
        let pos=off_t(index)*off_t(Fragment.capacity)
        guard data.withUnsafeMutableBytes({pread(file.fileDescriptor,$0.baseAddress,$0.count,pos)})==data.count else {throw W5Error.io}
        if let reference {
            var original=[UInt8](repeating:0,count:data.count)
            guard original.withUnsafeMutableBytes({pread(reference.fileDescriptor,$0.baseAddress,$0.count,pos)})==data.count,
                  original==data else {throw W5Error.integrity}
        }
        try check()
        return data
    }
}

// Remember a Finder-validated revision, never a path or any file data.
// At F1, both pasteboard representations must pass again and still name
// the very same regular file. A new pasteboard revision invalidates it.
private struct FinderRevision {
    let revision:Int
    let device:dev_t
    let inode:ino_t
    init(_ source:FinderSource,_ revision:Int)throws {
        var info=stat()
        guard lstat(source.url.path,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_nlink==1 else {throw FinderFailure.source}
        self.revision=revision
        device=info.st_dev;inode=info.st_ino
    }
    func confirmed(_ board:NSPasteboard)throws->FinderSource {
        guard board.changeCount==revision else {throw SelectionChange.clipboardAfterURL}
        let value=try FinderCopy.extract(board.pasteboardItems ?? [],types:board.types ?? [],
                                         filenames:{board.propertyList(forType:FinderCopy.legacy)})
        let check=try FinderRevision(value,revision)
        guard board.changeCount==revision,check.device==device,check.inode==inode else {throw FinderURLFailure.referenceIdentity}
        return value
    }
}

struct LockNotice:Error {let seq:UInt32}
enum DirectStop:Error {case control,clipboard}

final class DesktopDirectory {
    let handle:FileHandle
    let identity:stat
    init?(_ url:URL) {
        let fd=open(url.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY)
        guard fd>=0 else {return nil}
        handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var s=stat()
        guard fstat(fd,&s)==0,s.st_mode&S_IFMT==S_IFDIR,s.st_uid==getuid() else {return nil}
        identity=s
    }
    func install(_ stage:Stage,matching current:DesktopDirectory)throws {
        guard identity.st_dev==current.identity.st_dev,identity.st_ino==current.identity.st_ino,
              SelectedFile.validName(stage.leaf) else {throw W5Error.consent}
        // Publish only the verified, private, regular file. clonefile never
        // overwrites an existing entry or follows a destination link.
        guard fclonefileat(stage.fd,handle.fileDescriptor,stage.leaf,UInt32(CLONE_NOFOLLOW_ANY))==0
        else {throw W5Error.io}
    }
}

func desktopCopyTest() throws {
    let stage=try Stage()
    let item=FileOffer(name:"Desktop+1.bin",size:3)
    try stage.append([1,2,3]);try stage.finish(item)
    let fileItem=NSPasteboardItem()
    let testURL=URL(fileURLWithPath:stage.root+"/"+stage.leaf)
    guard fileItem.setString(testURL.absoluteString,forType:.fileURL) else {throw W5Error.fixture}
    let source=try FinderCopy.extract([fileItem],types:[.fileURL],filenames:{nil})
    let isolated=NSPasteboard.withUniqueName()
    defer {isolated.releaseGlobally()}
    guard isolated.writeObjects([fileItem]) else {throw W5Error.fixture}
    let bound=try FinderRevision(source,isolated.changeCount)
    _=try bound.confirmed(isolated)
    isolated.clearContents()
    do {_=try bound.confirmed(isolated);throw W5Error.fixture} catch SelectionChange.clipboardAfterURL {}
    let pinned=try FinderOffer(source)
    func metadata() throws {
        var value:UInt8=1
        guard fsetxattr(stage.fd,"com.nativekm.fixture",&value,1,0,0)==0 else {throw W5Error.fixture}
    }
    try metadata()
    do {try pinned.check();throw W5Error.fixture} catch SelectionChange.fileStatusTime {}
    _=try pinned.validatePinnedSource()
    guard try pinned.read(0)==[1,2,3] else {throw W5Error.fixture}
    let modified=try FinderOffer(source)
    var value:UInt8=4
    var times=[modified.initial.st_atimespec,modified.initial.st_mtimespec]
    guard pwrite(stage.fd,&value,1,0)==1,futimens(stage.fd,&times)==0 else {throw W5Error.fixture}
    do {_=try modified.read(0);throw W5Error.fixture} catch W5Error.integrity {}
    value=1
    guard pwrite(stage.fd,&value,1,0)==1 else {throw W5Error.fixture}
    print("PASS metadata drift and same-size modified contents with restored mtime")
    let folder=try Stage()
    let url=URL(fileURLWithPath:folder.root,isDirectory:true)
    guard let dir=DesktopDirectory(url) else {throw W5Error.fixture}
    let file=url.appendingPathComponent(item.name)
    try dir.install(stage,matching:dir)
    defer {unlink(file.path)}
    do {try dir.install(stage,matching:dir);throw W5Error.fixture} catch W5Error.io {}
    guard try Data(contentsOf:file)==Data([1,2,3]) else {throw W5Error.fixture}
    print("PASS desktop exclusive clone and collision")
}

private struct FinderTarget {
    let pid:pid_t
    let window:AXUIElement
    let document:String?
    let title:String
    let proxy:AXUIElement
    let desktop:DesktopDirectory?
    var snapshot:FinderAccess.Snapshot?
    var pinned:FileHandle?
    static func current()->Self? {
        func get(_ e:AXUIElement,_ k:String)->CFTypeRef? {
            var v:CFTypeRef?
            guard AXUIElementCopyAttributeValue(e,k as CFString,&v) == .success else {return nil}
            return v
        }
        guard let app=NSWorkspace.shared.frontmostApplication,app.bundleIdentifier=="com.apple.finder",
              AXIsProcessTrusted() else {return nil}
        let finder=AXUIElementCreateApplication(app.processIdentifier)
        var focused:CFTypeRef?
        let result=AXUIElementCopyAttributeValue(finder,"AXFocusedWindow" as CFString,&focused)
        if result == .noValue {
            // A desktop has no folder proxy. Require the active Finder, no
            // active document or sheet and a local desktop. Never select a
            // destination path for Finder or treat an AX error as a desktop.
            guard get(finder,"AXFrontmost") as? Bool == true,
                  let windows=get(finder,"AXWindows") as? [AXUIElement],
                  windows.allSatisfy({get($0,"AXMinimized") as? Bool == true}),
                  let url=FileManager.default.urls(for:.desktopDirectory,in:.userDomainMask).first,
                  (try? url.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal)==true else {return nil}
            guard let directory=DesktopDirectory(url) else {return nil}
            return Self(pid:app.processIdentifier,window:finder,document:nil,title:"",proxy:finder,desktop:directory)
        }
        guard CGPreflightPostEventAccess(),result == .success,let front=focused,CFGetTypeID(front)==AXUIElementGetTypeID() else {return nil}
        let w=front as! AXUIElement
        // Finder can omit AXDocument for a real folder. Never construct a path
        // from the title. Bind to Finder's own window and folder proxy instead.
        guard let label=get(w,"AXTitle") as? String,!label.isEmpty,
              let proxy=get(w,"AXProxy"),CFGetTypeID(proxy)==AXUIElementGetTypeID() else {return nil}
        let value=get(w,"AXDocument")
        let doc=(value as? String) ?? (value as? URL)?.absoluteString
        guard value==nil || doc != nil else {return nil}
        if let doc {
            guard let url=URL(string:doc),url.isFileURL,
                  (try? url.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal)==true else {return nil}
        }
        return Self(pid:app.processIdentifier,window:w,document:doc,title:label,proxy:proxy as! AXUIElement,desktop:nil)
    }
    mutating func prepare()throws->FileHandle {
        if desktop==nil && document==nil {
            snapshot=try FinderAccess.Reader(pid).target()
        }
        let handle=try batchDirectory()
        pinned=handle
        return handle
    }
    func batchDirectory(confirmWindow:Bool=false)throws->FileHandle {
        if confirmWindow,let snapshot {
            guard try FinderAccess.Reader(pid).target()==snapshot else {throw FinderAccess.Issue.changed}
        }
        guard let now=Self.current(),now.pid==pid,CFEqual(window,now.window),CFEqual(proxy,now.proxy),
              now.title==title,now.document==document else {throw W5Error.consent}
        if let current=now.desktop,let desktop {
            guard current.identity.st_dev==desktop.identity.st_dev,current.identity.st_ino==desktop.identity.st_ino else {throw W5Error.consent}
            return current.handle
        }
        guard let raw=document ?? snapshot?.raw else {throw W5Error.consent}
        return try FinderAccess.directory(raw,matching:pinned)
    }
    func paste(_ stage:Stage) throws {
        guard let now=Self.current(),now.pid==pid,CFEqual(window,now.window),CFEqual(proxy,now.proxy),title==now.title,document==now.document else {throw W5Error.consent}
        if let desktop {
            guard let current=now.desktop else {throw W5Error.consent}
            try desktop.install(stage,matching:current)
            return
        }
        for down in [true,false] {
            guard let e=CGEvent(keyboardEventSource:nil,virtualKey:9,keyDown:down) else {throw W5Error.io}
            e.flags = .maskCommand
            e.postToPid(pid)
        }
    }
}

private func publishDirect(_ stage:Stage,_ board:ClipBoard)throws {
    let item=NSPasteboardItem()
    let url=URL(fileURLWithPath:stage.root+"/"+stage.leaf).absoluteString
    guard let marker=UTType(tag:"NSPboardTypeSKM",tagClass:.init(rawValue:"com.apple.nspboard-type"),conformingTo:.data),
          item.setString(url,forType:.fileURL),item.setData(Data(),forType:.init(marker.identifier)),
          board.revision==board.seen else {throw W5Error.consent}
    let own=board.board.prepareForNewContents(with:.currentHostOnly)
    guard board.revision==own,board.board.writeObjects([item]),board.revision==own,
          board.board.pasteboardItems?.first?.string(forType:.fileURL)==url else {throw W5Error.io}
    board.seen=own
    stage.keep=true
}

// An F1 event can be pumped during the preceding Mac-side USB reply.
// Only discard the old source when there is no newer switch to Windows.
func releaseOutbound(route:UInt8,wantsWindows:Bool)->Bool {
    route==0 && !wantsWindows
}

// 4 = NativeKM commits the file, 6 = verified stage for the Windows shell.
// Accept either only while the matching Mac offer is still live.
func validDirectAnswer(_ answer:UInt8,route:UInt8,edge:Bool,share:Bool,pending:Bool)->Bool {
    answer==0 || (share && route==0 && answer<=3) ||
        (!edge && !share && route==1 && pending && (answer==4 || answer==6 || answer==7 || answer==8))
}

// 1/2 = text/DIB on F1, 3 = metadata only, 5 = folder browser.
// The outer pulse serial binds each exchange to this route and session.
@MainActor func directLink(_ c:FileChannel,panel:SwitchPanel?,test:Bool)throws {
    let board=ClipBoard(test:test)
    var source:DirectSource?,pending:FileOffer?,returning=false
    var tree:TreeOffer?
    var previous:UInt8=0,files=0,clips=0
    var offeredRevision:Int?
    var finderRevision:FinderRevision?
    var lastChecked=board.seen
    func observeFinder(){
        guard !test,previous==0,panel?.state.wants==false else {return}
        let rev=board.revision
        guard lastChecked != rev else {return}
        lastChecked=rev
        finderRevision=nil
        guard rev != board.seen,board.board.types?.contains(.fileURL)==true,
              let value=try? FinderCopy.syncSource(revision:rev) else {return}
        finderRevision=try? FinderRevision(value,rev)
    }
    let fixture=FileOffer(name:"Direct+Test.bin",size:16*1048576+17)
    if c.mode != 11 {try c.control(1);try c.control(2)}
    let browser=test ? nil:FolderBrowser()
    if let browser {NSApp.servicesProvider=browser;browser.available=true}
    defer {if let browser {browser.cancel();NSApp.servicesProvider=nil}}
    panel?.beforeSwitch={
        browser?.available=false
        browser?.cancel()
        source=nil
        offeredRevision=nil
        guard board.board.types?.contains(.fileURL)==true else {
            panel?.transfer("F1 時沒有檔案格式")
            return
        }
        let revision=board.revision
        guard revision != board.seen else {
            panel?.transfer("未偵測到新複製的檔案")
            return
        }
        do {
            if let verified=finderRevision,verified.revision==revision {
                let opened=try FinderOffer(verified.confirmed(board.board))
                guard opened.initial.st_ino==verified.inode,opened.initial.st_dev==verified.device else {throw FinderURLFailure.referenceIdentity}
                source = .single(opened)
            }else{
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier=="com.apple.finder" else {throw FinderFailure.source}
                let selected=try DirectSource.selection(board.board)
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier=="com.apple.finder",
                      board.revision==revision else {throw FinderFailure.source}
                source=selected
            }
            offeredRevision=revision
            panel?.transfer("來源已核對",active:true)
        } catch let e as FinderURLFailure {
            panel?.transfer("網址驗證失敗 · "+e.rawValue)
        } catch let e as FinderFailure {
            panel?.transfer("Finder 拒收 · "+String(describing:e))
        } catch let e as SelectionChange {
            panel?.transfer("來源變更 · "+e.rawValue)
        } catch W5Error.io {
            panel?.transfer("無法開啟檔案，請檢查讀取權限")
        } catch {
            panel?.transfer("來源檔案屬性不符")
        }
    }
    panel?.onReturn={returning=true}
    defer {panel?.beforeSwitch=nil;panel?.onReturn=nil;c.pump=nil}
    c.pump={observeFinder();try panel?.pump()}
    var next=c.usb.now
    for seq in UInt32(1)..<UInt32.max {
        let stop:Bool=try autoreleasepool {
            while c.usb.now<next {
                observeFinder()
                try panel?.pump()
                if !test && panel?.state.wants != (previous==1) {break}
                c.usb.poll(maxWaitMs:5)
            }
            try panel?.pump()
            let route:UInt8=test ? [0,1,0,1,0,1,1,1,0,0,0,2][Int(seq-1)] : panel!.request(sequence:seq,last:false)
            let edge=route != previous && route != 2
            let share=edge && (route==1 || returning || test)
            returning=false
            var action:UInt8=0,item:ClipValue?,target:FinderTarget?
            if test && [2,4].contains(seq) {
                guard try board.publish(.example(win:false,image:seq==4),board.seen,source:true) else {throw ClipError.fixture}
            }
            if edge {
                if route==0 && pending != nil && source != nil {panel?.transfer("已切回 Mac，未收到貼上要求")}
                print("W7 edge route=\(route) share=\(share)");fflush(stdout)
                pending=nil;tree=nil
                finderRevision=nil
                try panel?.watchPaste(false)
                if share && route==1 {
                    if test && seq==6 {action=3}
                    else if board.revision != board.seen {
                        if source != nil && offeredRevision==board.revision {action=3}
                        else if source != nil {panel?.transfer("複製後剪貼簿已變更");source=nil}
                        else if let v=try? board.read(board.revision) {item=v;action=v.kind}
                    }
                }
                board.seen=board.revision
            } else if pending != nil && route==0 {
                if test {if seq==11 {action=4}}
                else {
                    if board.revision != board.seen {pending=nil}
                    let finder=NSWorkspace.shared.frontmostApplication?.bundleIdentifier=="com.apple.finder"
                    if pending == nil {panel?.note("已取消貼上，剪貼簿已變更")}
                    try panel?.watchPaste(pending != nil && finder)
                    if pending != nil && finder && (!AXIsProcessTrusted() || !CGPreflightPostEventAccess()) {
                        panel?.note("貼上檔案需要 NativeKM 的輔助使用與送出按鍵權限")
                    }
                    if panel?.consumePaste()==true {
                        print("W7 finder paste gesture");fflush(stdout)
                        do {
                            guard var destination=FinderTarget.current(),let file=pending else {throw W5Error.consent}
                            let root=try destination.prepare()
                            guard board.revision==board.seen else {throw W5Error.consent}
                            var replace=false
                            if tree==nil {
                                var info=stat()
                                replace=fstatat(root.fileDescriptor,file.name,&info,AT_SYMLINK_NOFOLLOW)==0
                                if replace {tree=try TreeOffer.single(file)}
                                else if errno != ENOENT {throw W5Error.consent}
                            }
                            target=destination;action=replace ? 8:4
                        } catch FinderAccess.Issue.permission {
                            panel?.note("請在 KM 檢查 Finder 自動化權限後重試")
                            MacPermissionReminder.shared.check()
                        } catch {
                            panel?.note("無法確認 Finder 目的資料夾，請檢查權限後重試")
                            if !AXIsProcessTrusted() || !CGPreflightPostEventAccess(){MacPermissionReminder.shared.check()}
                        }
                        try panel?.watchPaste(false)
                    }
                }
            }
            browser?.available = route==0 && !edge && pending==nil && panel?.state.wants==false
            let cmd=browser?.available==true ? browser?.take():nil
            let selected=cmd?.first==4 ? browser?.source:nil
            if cmd != nil {action=5}
            var request=residentPulse(c.id,seq,0xe9,route,action,false)
            request[13]=share ? 1:0
            let rx=OperationSlot(pipe:4,bytes:BridgeWire.heartbeat),tx=OperationSlot(pipe:3,bytes:request)
            let reply=try c.io([rx,tx])
            if !test && c.mode==11 && route != 2 &&
                reply==residentPulse(c.id,seq,0xeb,0,0,true) {
                guard let a=rx.callbackTime,let b=tx.callbackTime else {throw ClipError.invalid}
                c.deadline=min(a,b)+10
                throw LockNotice(seq:seq)
            }
            let answer=reply[12]
            guard reply==residentPulse(c.id,seq,0xe9,route,answer,true),
                  let a=rx.callbackTime,let b=tx.callbackTime,
                  validDirectAnswer(answer,route:route,edge:edge,share:share,pending:pending != nil)
            else {throw ClipError.invalid}
            c.deadline=min(a,b)+10
            if route==2 {return true}
            if seq==1 {try panel?.pump();print("W7 ready");fflush(stdout)}
            let nativePaste=answer==6
            var shellMove=answer==7
            if answer==8 {
                guard !test,tree==nil,let pending else {throw W5Error.frame}
                tree=try TreeOffer.single(pending)
            }
            var kind=(nativePaste || shellMove || action==8 || answer==8) ? UInt8(4):max(action,answer)
            if kind != 0 {
                let send=route==1 || cmd != nil
                let key=(UInt64(c.id)-1+UInt64(seq))%UInt64(UInt32.max)+1
                let data=try FileChannel(c.usb,UInt32(key),send ? 6:7)
                data.deadline=c.deadline
                data.pump=c.pump
                let originalRevision=board.revision
                if var cmd,let browser {
                    if let selected {cmd += try selected.tree?.body ?? selected.offer.body()}
                    try data.send(5,FolderFrame.seal(cmd,data.id,false))
                    let result=try FolderFrame.open(data.read(5),data.id,true)
                    shellMove = result == [7]
                    guard !shellMove || cmd.prefix(2)==[4,2] else {throw W5Error.frame}
                    guard result != [4] || cmd.prefix(2) != [4,2] else {throw W5Error.frame}
                    if result==[8] && (selected==nil || cmd[1]==2) {throw W5Error.frame}
                    if !shellMove && result != [4] && result != [8] {
                        try browser.display(result,seq,cmd)
                        try data.beat()
                        c.deadline=data.deadline
                        next=c.usb.now+0.06
                        return false
                    }
                    guard let selected,selected.same(browser.source),(selected.tree==nil || result==[8]),panel?.state.wants==false else {throw W5Error.consent}
                    browser.available=false;browser.cancel()
                    pending=selected.offer;tree=selected.tree
                    if result==[8] && tree==nil {tree=try TreeOffer.single(selected.offer)}
                    kind=4
                }
                func beat() throws {
                    try data.beat()
                    if kind==4 && send && selected==nil {
                        guard test || panel?.state.active==true else {throw DirectStop.control}
                        try panel?.acknowledge(request:1,response:1)
                    }
                }
                if kind==3 {
                    if send {
                        pending=test ? fixture:source?.offer
                        guard let pending else {throw W5Error.consent}
                        tree=source?.tree
                        try data.send(5,tree?.body ?? pending.body())
                    } else {
                        let raw=try data.read(5)
                        tree=raw.starts(with:TreeOffer.magic) ? try TreeOffer.decode(raw):nil
                        pending=try tree?.marker ?? FileOffer.decode(raw)
                        if test && pending != fixture {throw W5Error.fixture}
                    }
                    try beat()
                    if send {panel?.transfer("已送檔案資訊，等候 Ctrl+V 或 NativeKM 右鍵貼上",active:true)}
                    print("W7 offer only");fflush(stdout)
                } else if kind==4,let group=tree {
                    guard !nativePaste,!shellMove,!test,let panel else {throw W5Error.frame}
                    var sender:TreeSource?
                    if send {
                        guard let batch=try (selected ?? source)?.batchSource(),batch.tree.body==group.body else {throw W5Error.consent}
                        sender=batch
                    }
                    let root=target?.pinned
                    let expectedRevision=selected==nil ? board.seen:originalRevision
                    try data.beat()
                    let done=try transferTree(group,data,sender,root,panel,confirm:{
                        _=try target?.batchDirectory(confirmWindow:true)
                    }){
                        guard board.revision==expectedRevision,panel.state.wants==(route==1),
                              data.usb.now<data.deadline else {throw W5Error.consent}
                        if route==1 {
                            guard panel.state.active else {throw W5Error.consent}
                            try panel.acknowledge(request:1,response:1)
                        }
                        _=try target?.batchDirectory()
                    }
                    panel.endProgress()
                    panel.transfer(done ? "已驗證並寫入目的地":"已取消傳送")
                    pending=nil;tree=nil;source=nil
                } else {
                    let offer:FileOffer
                    if kind==4 {
                        if send {panel?.transfer(selected==nil ? "已收到貼上要求":"已選擇 Windows 目的資料夾",active:true)}
                        guard let pending,board.revision==(selected==nil ? board.seen:originalRevision) else {throw W5Error.consent}
                        offer=pending
                        panel?.progress(0,total:offer.size,send:send)
                        print("W7 paste requested");fflush(stdout)
                    } else if let item {
                        offer=FileOffer(name:"Clipboard",size:item.bytes.count)
                        try data.send(5,offer.body())
                    } else {
                        offer=try FileOffer.decode(data.read(5))
                        guard offer.name=="Clipboard",ClipValue.allowed(kind,offer.size) else {throw ClipError.invalid}
                    }
                    try beat()
                    let stage=kind==4 && !send ? try Stage():nil
                    var incoming=[UInt8](),hash=SHA256()
                    for i in 0..<offer.count {
                        let n=offer.length(i),pos=Int(i)*Fragment.capacity
                        let chunk:[UInt8]
                        guard board.revision==(selected==nil ? board.seen:originalRevision) else {throw DirectStop.clipboard}
                        if selected != nil && panel?.state.wants != false {throw DirectStop.control}
                        if send {
                            if let item {chunk=Array(item.bytes[pos..<pos+n])}
                            else if test {chunk=Array(repeating:UInt8(truncatingIfNeeded:i),count:n)}
                            else if let file=selected ?? source {chunk=try file.read(i)}
                            else {throw W5Error.consent}
                            if kind==4 && i==0 {panel?.transfer("檔案傳輸中",active:true)}
                            try data.send(6+i,chunk,i,offer.count)
                        } else {
                            let raw=try data.read(6+i,i,offer.count)
                            guard raw.count==n else {throw W5Error.frame}
                            if let stage {try stage.append(raw);chunk=try stage.read(pos,n)}
                            else {incoming+=raw;chunk=raw}
                            if test && kind==4 && chunk != Array(repeating:UInt8(truncatingIfNeeded:i+1),count:n){throw W5Error.fixture}
                        }
                        hash.update(data:Data(chunk))
                        if kind==4 {panel?.progress(pos+n,total:offer.size,send:send)}
                        if (i+1)%8==0 {try beat()}
                    }
                    if kind==4 && send {try (selected ?? source)?.check()}
                    try beat()
                    let proof=try [shellMove ? UInt8(7):nativePaste ? UInt8(6):kind]+offer.body()+Array(hash.finalize())
                    if send {
                        try data.send(6+offer.count,proof)
                        if kind==4 {panel?.transfer("等候 Windows 確認",active:true)}
                        guard try data.read(7+offer.count)==proof else {throw W5Error.integrity}
                    } else {
                        guard try data.read(6+offer.count)==proof else {throw W5Error.integrity}
                        if let stage {
                            try stage.finish(offer)
                            if let target {
                                _=try target.batchDirectory(confirmWindow:true)
                                try publishDirect(stage,board);try target.paste(stage)
                            }
                        } else {
                            let v=ClipValue(kind:kind,bytes:incoming)
                            guard try board.publish(v,board.seen) else {throw ClipError.conflict}
                            if test, try board.read(board.seen) != (try ClipValue.example(win:true,image:kind==2)){throw ClipError.fixture}
                        }
                        try data.send(7+offer.count,proof)
                    }
                    try beat()
                    if kind==4 {
                        if send {panel?.transfer(shellMove ? "暫存已驗證，請在 Windows 確認權限與寫入結果":nativePaste ? "Windows 暫存已驗證，請確認檔案總管結果":"Windows 已驗證並寫入目的檔")}
                        panel?.endProgress()
                        files+=1;pending=nil;source=nil
                    }
                    else {clips+=1}
                    print("W7 completed kind=\(kind)");fflush(stdout)
                }
                c.deadline=data.deadline
            }
            if releaseOutbound(route:route,wantsWindows:panel?.state.wants==true) {
                source=nil
                offeredRevision=nil
                panel?.restoreAfterSwitch()
            }
            try panel?.acknowledge(request:route,response:route)
            if pending != nil && route==0 && edge {
                panel?.note(tree==nil ? "已收到單檔資訊，請到 Finder 或桌面按 ⌘V":"已收到整批清單，請到 Finder 或桌面按 ⌘V")
            }
            previous=route
            next=c.usb.now+(pending == nil ? 0.06:0.02)
            return false
        }
        if stop {break}
    }
    try c.control(3);try c.control(4)
    if test {guard files==2 && clips==4 else {throw W5Error.fixture};print("PASS W7 mac direct")}
}
