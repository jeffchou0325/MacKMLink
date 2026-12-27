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
let direct=args.count==6 && args[5]=="direct"
guard args.count==5 || direct, args[1].range(of:"^[0-9a-f]{8}$",options:.regularExpression) != nil,
      ["mac","win"].contains(args[2]),let pid=Int32(args[3]),pid>1,
      ["prepare","copy","consent","paste","verify","quit","switch","directSwitch","directPaste","motion","textOut","textIn","imageOut","imageIn"].contains(args[4]),AXIsProcessTrusted(),
      CGPreflightPostEventAccess() else {fail("preflight")}
let token="W5-"+args[1]
let root="/private/tmp/NativeKM-"+token
let name=token+"+1.bin"
let file=URL(fileURLWithPath:root+"/"+name)
let send=args[2]=="win"
let data=Data((0..<(direct && send && args[4] != "motion" ? 16777233:1048593)).map {UInt8(truncatingIfNeeded:$0*31+(send ? 19:73))})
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
    case "textOut","textIn","imageOut","imageIn":
        guard direct,!send else { fail("mode") }
        let board=NSPasteboard.general
        switch args[4] {
        case "textOut":
            board.prepareForNewContents(with:.currentHostOnly)
            guard board.setString(token+" Mac 中文",forType:.string) else {fail("textWrite")}
        case "textIn":
            guard board.string(forType:.string)==token+" Win 中文" else {fail("textRead")}
        case "imageOut":
            guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:513,pixelsHigh:257,
                bitsPerSample:8,samplesPerPixel:3,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,
                bytesPerRow:0,bitsPerPixel:24),let bytes=rep.bitmapData else {fail("image")}
            for y in 0..<257 {
                for x in 0..<513 {
                    let n=y*rep.bytesPerRow+x*3
                    bytes[n]=255;bytes[n+1]=0;bytes[n+2]=0
                }
            }
            guard let png=rep.representation(using:.png,properties:[:]) else {fail("encode")}
            board.prepareForNewContents(with:.currentHostOnly)
            guard board.setData(png,forType:.png) else {fail("imageWrite")}
        default:
            guard let bytes=board.data(forType:.png),let rep=NSBitmapImageRep(data:bytes),
                  rep.pixelsWide==513,rep.pixelsHigh==257,
                  let pixel=rep.colorAt(x:100,y:100)?.usingColorSpace(.deviceRGB),
                  pixel.blueComponent>0.9,pixel.redComponent<0.1 else {fail("imageRead")}
        }
    case "motion":
        guard direct,send,let peer=NSRunningApplication(processIdentifier:pid),peer.isActive,
              peer.executableURL?.lastPathComponent=="peer",
              let move=CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,mouseCursorPosition:.zero,mouseButton:.left)
        else {fail("motionFocus")}
        move.setIntegerValueField(.mouseEventDeltaX,value:8)
        move.postToPid(pid)
        for down in [true,false] {
            guard let key=CGEvent(keyboardEventSource:nil,virtualKey:59,keyDown:down) else {fail("control")}
            key.type = .flagsChanged
            key.flags=down ? .maskControl:[]
            key.postToPid(pid)
            Thread.sleep(forTimeInterval:0.1)
        }
    case "directSwitch":
        guard let peer=NSRunningApplication(processIdentifier:pid),
              peer.executableURL?.lastPathComponent=="peer",
              peer.isActive || (send && front() != nil) || (!send && folder()) else {fail("switchTarget")}
        if !send && !peer.isActive {
            _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),kAXFrontmostAttribute as CFString,kCFBooleanTrue)
            wait("switchFocus"){peer.isActive}
        }
        for down in [true,false] {
            guard let e=CGEvent(keyboardEventSource:nil,virtualKey:122,keyDown:down) else {fail("event")}
            e.flags = .maskSecondaryFn
            e.post(tap:.cgSessionEventTap)
            Thread.sleep(forTimeInterval:0.08)
        }
    case "directPaste":
        guard !send else {fail("direction")}
        try openFolder()
        wait("folder"){front() != nil}
        Thread.sleep(forTimeInterval:0.45)
        guard !fm.fileExists(atPath:file.path),front() != nil else {fail("conflict")}
        for (code,down) in [(55,true),(9,true),(9,false),(55,false)] {
            guard let e=CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down) else {fail("paste")}
            e.flags = code==55 && !down ? []:.maskCommand
            e.post(tap:.cgSessionEventTap)
            Thread.sleep(forTimeInterval:0.08)
        }
        wait("paste"){verify(file)}
        guard clipboard() else {fail("clipboard")}
    case "quit","switch":
        guard let peer=NSRunningApplication(processIdentifier:pid),
              peer.executableURL?.lastPathComponent=="peer" else {fail("process")}
        let app=AXUIElementCreateApplication(pid)
        guard let bar=attr(app,"AXExtrasMenuBar"),CFGetTypeID(bar)==AXUIElementGetTypeID(),
              let items=attr(bar as! AXUIElement,"AXChildren") as? [AXUIElement],items.count==1 else {fail("statusItem")}
        if args[4]=="switch" {
            if !peer.isActive {
                let list=attr(app,"AXWindows") as? [AXUIElement] ?? []
                guard !list.contains(where:{(attr($0,"AXTitle") as? String)?.hasPrefix("NativeKM")==true}) else {fail("unexpectedWindow")}
                print("PASS status item, no visible control window")
            }
            for down in [true,false] {
                guard let event=CGEvent(keyboardEventSource:nil,virtualKey:122,keyDown:down) else {fail("event")}
                event.flags = .maskSecondaryFn
                event.post(tap:.cgSessionEventTap)
                Thread.sleep(forTimeInterval:0.08)
            }
        } else {
            Thread.sleep(forTimeInterval:0.6)
            guard AXUIElementPerformAction(items[0],kAXPressAction as CFString) == .success else {fail("statusPress")}
            var queries=0
            wait("menuQuit"){
                let views=(attr(app,"AXWindows") as? [AXUIElement] ?? [])+items
                var nodes=views.flatMap({elements($0)})
                for key in ["AXFocusedWindow","AXFocusedUIElement","AXMainWindow"] {
                    if let x=attr(app,key),CFGetTypeID(x)==AXUIElementGetTypeID(){nodes+=elements(x as! AXUIElement)}
                }
                queries+=1
                let children=attr(app,"AXChildren") as? [AXUIElement] ?? []
                for child in children where attr(child,"AXRole") as? String=="AXPopover" {
                    nodes+=elements(child)
                }
                // Popovers aren't always included in the app's AXWindows.
                let windows=CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []
                for w in windows where w[kCGWindowOwnerPID as String] as? Int32==pid {
                    guard let value=w[kCGWindowBounds as String] as? [String:Any],
                          let r=CGRect(dictionaryRepresentation:value as CFDictionary),
                          r.width>=310,r.width<380,r.height>=148,r.height<210 else {continue}
                    var node:AXUIElement?
                    if AXUIElementCopyElementAtPosition(app,Float(r.midX+76),Float(r.maxY-30),&node) == .success,let node {
                        nodes.append(node)
                    }
                }
                if queries==4 {
                    print("status roles",nodes.compactMap{attr($0,"AXRole") as? String}.prefix(24))
                    print("own windows",windows.filter{$0[kCGWindowOwnerPID as String] as? Int32==pid}.count)
                }
                guard let quit=nodes.first(where:{
                    attr($0,"AXRole") as? String=="AXButton" && attr($0,"AXTitle") as? String=="結束 NativeKM"
                }) else {return false}
                let result=AXUIElementPerformAction(quit,kAXPressAction as CFString)
                return result == .success || (result == .cannotComplete && peer.isTerminated)
            }
        }
    case "copy":
        guard send,verify(file) else {fail("source")}
        try openFolder()
        wait("selection"){front() != nil}
        Thread.sleep(forTimeInterval:0.45)
        guard try fm.contentsOfDirectory(atPath:root).filter({!$0.hasPrefix(".")})==[name] else {fail("notSingle")}
        command(0)
        Thread.sleep(forTimeInterval:0.3)
        let before=NSPasteboard.general.changeCount
        command(8)
        if direct {
            wait("copyRevision"){
                let pb=NSPasteboard.general
                guard front() != nil,pb.changeCount != before,
                      let files=pb.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],
                      files.count==1 else {return false}
                return (files[0] as NSURL).filePathURL?.path==file.path
            }
        }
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
