import AppKit
import CryptoKit
import ApplicationServices

func fail(_ label:String)->Never {print("Finder probe failed \(label)");exit(1)}
func wait(_ label:String,_ done:()->Bool) {
    for _ in 0..<160 {
        if done(){return}
        Thread.sleep(forTimeInterval:0.125)
    }
    fail(label)
}
func attr(_ e:AXUIElement,_ key:String)->CFTypeRef? {
    var v:CFTypeRef?
    guard AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success else {return nil}
    return v
}
func elements(_ e:AXUIElement,_ depth:Int=0)->[AXUIElement] {
    guard depth<6 else {return []}
    let children=attr(e,"AXChildren") as? [AXUIElement] ?? []
    return [e]+children.flatMap {elements($0,depth+1)}
}
let args=CommandLine.arguments
guard args.count==5, args[1].range(of:"^[0-9a-f]{8}$",options:.regularExpression) != nil,
      ["mac","win"].contains(args[2]),let pid=Int32(args[3]),pid>1,
      ["prepare","copy","consent","paste","verify","file","quit","switch"].contains(args[4]),AXIsProcessTrusted(),
      CGPreflightPostEventAccess() else {fail("preflight")}
let token="W5-"+args[1]
let root="/private/tmp/NativeKM-"+token
let name=token+"+1.bin"
let file=URL(fileURLWithPath:root+"/"+name)
let send=args[2]=="win"
let data=Data((0..<1048593).map {UInt8(truncatingIfNeeded:$0*31+(send ? 19:73))})
let fm=FileManager.default
func verify(_ url:URL)->Bool {
    var s=stat()
    let fd=open(url.path,O_NOFOLLOW_ANY|O_RDONLY|O_NONBLOCK)
    guard fd>=0 else {return false}
    let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    guard fstat(fd,&s)==0,s.st_mode&S_IFMT==S_IFREG,s.st_nlink==1,s.st_uid==getuid(),
          s.st_size==data.count,let actual=try? handle.read(upToCount:data.count) else {return false}
    return SHA256.hash(data:actual)==SHA256.hash(data:data)
}
func folder()->Bool {
    var s=stat()
    return lstat(root,&s)==0 && s.st_mode&S_IFMT==S_IFDIR && s.st_uid==getuid() && s.st_mode&0o077==0
}
func openFolder() throws {
    let p=Process()
    p.executableURL=URL(fileURLWithPath:"/usr/bin/open")
    p.arguments=["-b","com.apple.finder",root]
    p.standardError=FileHandle.nullDevice
    try p.run();p.waitUntilExit()
    guard p.terminationStatus==0 else {fail("open")}
}
func front()->NSRunningApplication? {
    guard let app=NSWorkspace.shared.frontmostApplication,app.bundleIdentifier=="com.apple.finder",
          let w=(attr(AXUIElementCreateApplication(app.processIdentifier),"AXWindows") as? [AXUIElement])?.first,
          (attr(w,"AXTitle") as? String)=="NativeKM-"+token else {return nil}
    if let doc=attr(w,"AXDocument") as? String,let u=URL(string:doc),u.resolvingSymlinksInPath().path != root {return nil}
    return app
}
func clipboard()->Bool {
    let board=NSPasteboard.general
    let rev=board.changeCount
    guard let items=board.pasteboardItems,items.count==1 else {fail("itemCount")}
    guard let raw=items[0].string(forType:.fileURL) else {fail("missingFileURL")}
    guard let u=URL(string:raw),u.isFileURL,u.host==nil || u.host=="" else {fail("scheme")}
    guard u.lastPathComponent==name else {fail(u.path.hasPrefix("/.file/") ? "fileReference":"name")}
    guard u.deletingLastPathComponent().path.hasPrefix("/private/tmp/NativeKM-") else {fail("location")}
    guard verify(u) else {fail("digest")}
    return board.changeCount==rev
}
func command(_ key:CGKeyCode) {
    guard folder(),let app=front(),let down=CGEvent(keyboardEventSource:nil,virtualKey:key,keyDown:true),
          let up=CGEvent(keyboardEventSource:nil,virtualKey:key,keyDown:false) else {fail("focus")}
    down.flags = .maskCommand;up.flags = .maskCommand
    down.postToPid(app.processIdentifier);up.postToPid(app.processIdentifier)
}
do {
    if args[4]=="prepare" {
        guard mkdir(root,0o700)==0 else {fail("exclusive")}
        if send {try data.write(to:file,options:.withoutOverwriting)}
        exit(0)
    }
    guard folder() else {fail("destination")}
    switch args[4] {
    case "file","quit","switch":
        let app=AXUIElementCreateApplication(pid)
        wait("residentPanel"){
            guard let list=attr(app,"AXWindows") as? [AXUIElement],
                  let w=list.first(where:{attr($0,"AXTitle") as? String=="NativeKM · 剪貼簿與單檔"}) else {return false}
            if args[4]=="quit" {
                guard let close=attr(w,"AXCloseButton") else {return false}
                return AXUIElementPerformAction(close as! AXUIElement,kAXPressAction as CFString) == .success
            }
            if args[4]=="switch"{
                guard let peer=NSRunningApplication(processIdentifier:pid),
                      peer.executableURL?.lastPathComponent=="peer" else {fail("process")}
                guard let keys=list.first(where:{attr($0,"AXTitle") as? String=="NativeKM · Mac ⇄ Windows"}),
                      elements(keys).contains(where:{(attr($0,"AXValue") as? String)?.contains("F1")==true}) else {return false}
                if !peer.isActive {
                    peer.activate(options:[])
                    return false
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid else {return false}
                for down in [true,false] {
                    guard let event=CGEvent(keyboardEventSource:nil,virtualKey:122,keyDown:down) else {fail("event")}
                    event.flags=[]
                    event.post(tap:.cghidEventTap)
                    Thread.sleep(forTimeInterval:0.08)
                }
                return true
            }
            let title=send ? "送檔至 Windows":"從 Windows 收檔"
            guard let button=elements(w).first(where:{attr($0,"AXTitle") as? String==title}) else {return false}
            return AXUIElementPerformAction(button,kAXPressAction as CFString) == .success
        }
    case "copy":
        guard send,verify(file) else {fail("source")}
        try openFolder()
        wait("selection"){front() != nil}
        Thread.sleep(forTimeInterval:0.45)
        guard try fm.contentsOfDirectory(atPath:root).filter({!$0.hasPrefix(".")})==[name] else {fail("notSingle")}
        command(0)
        Thread.sleep(forTimeInterval:0.3)
        command(8)
    case "consent":
        let app=AXUIElementCreateApplication(pid)
        wait("confirmation"){
            guard let w=(attr(app,"AXWindows") as? [AXUIElement])?.first else {return false}
            let controls=elements(w)
            let labels=controls.compactMap {attr($0,"AXValue") as? String}
            let expected=send ? "將這個檔案傳送至 Windows 嗎？":"允許從 Windows 接收一個檔案並放入剪貼簿？"
            guard labels.contains(expected), !send || (verify(file) && labels.contains(where:{$0.hasPrefix(file.path+"\n1048593 bytes")})),
                  let button=controls.first(where:{attr($0,"AXRole") as? String=="AXButton" &&
                      attr($0,"AXTitle") as? String==(send ? "傳送至 Windows":"接收")}) else {return false}
            return AXUIElementPerformAction(button,kAXPressAction as CFString) == .success
        }
    case "paste":
        guard !send,clipboard() else {fail("clipboard")}
        try openFolder()
        wait("folder"){front() != nil}
        Thread.sleep(forTimeInterval:0.45)
        guard !fm.fileExists(atPath:file.path),clipboard() else {fail("conflict")}
        command(9)
        wait("paste"){verify(file)}
    case "verify":
        guard try fm.contentsOfDirectory(atPath:root).filter({!$0.hasPrefix(".")})==[name],verify(file) else {fail("disk")}
        if front() != nil { command(13) }
    default:fail("operation")
    }
} catch {fail("io")}
