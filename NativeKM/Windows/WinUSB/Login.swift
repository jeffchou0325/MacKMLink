import AppKit
import CryptoKit

enum LoginItem {
    static let label="local.nativekm.resident"
    enum State { case absent, enabled, legacy, conflict }
    static var directory:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    }
    // A stable installation replaces the App in place. Retain the old link
    // check only for installations that have not migrated yet.
    static func target(_ executable:URL) throws -> URL {
        let real=executable.resolvingSymlinksInPath()
        let suffix="Mac/NativeKM.app/Contents/MacOS/NativeKM"
        guard real.path.hasSuffix("/"+suffix) else {return real}
        let release=real.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if release.lastPathComponent=="Builds" {
            var info=stat()
            guard lstat(release.path,&info)==0,info.st_uid==getuid(),info.st_mode & 0o022==0
            else {throw TrialError.unexpectedInput}
            return real
        }
        guard !real.path.contains("/Builds/Archive/") else {throw TrialError.unexpectedInput}
        let builds=release.deletingLastPathComponent()
        guard builds.lastPathComponent=="Builds" else {return real}
        let latest=builds.appendingPathComponent("Latest")
        let path=latest.appendingPathComponent(suffix)
        var info=stat()
        guard release.lastPathComponent.hasPrefix("NativeKM-W"),
              lstat(builds.path,&info)==0,info.st_uid==getuid(),info.st_mode & 0o022==0,
              try FileManager.default.destinationOfSymbolicLink(atPath:latest.path)==release.lastPathComponent,
              path.resolvingSymlinksInPath().path==real.path else {throw TrialError.unexpectedInput}
        return path
    }
    static func payload(_ url:URL) throws -> Data {
        let spec:[String:Any]=["Label":label,"ProgramArguments":[url.path,"--resident"],
                              "RunAtLoad":true,"LimitLoadToSessionType":"Aqua"]
        return try PropertyListSerialization.data(fromPropertyList:spec,format:.xml,options:0)
    }
    // nil inspects without creating the directory or modifying the item.
    @discardableResult
    static func change(_ directory:URL,enable:Bool?,executable:URL?=Bundle.main.executableURL) throws -> State {
        guard let executable else {throw TrialError.unexpectedInput}
        let data=try payload(target(executable))
        let legacy=try payload(executable.resolvingSymlinksInPath())
        let folder=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        if folder<0 && errno==ENOENT && enable==nil {return .absent}
        guard folder>=0 else {throw TrialError.unexpectedInput}
        defer {close(folder)}
        var st=stat()
        guard fstat(folder,&st)==0,st.st_uid==getuid(),st.st_mode & 0o022==0 else {throw TrialError.unexpectedInput}
        let leaf=label+".plist"
        let flags=enable==true ? O_WRONLY|O_CREAT|O_EXCL : O_RDONLY
        let fd=openat(folder,leaf,flags|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK,0o600)
        if fd<0 && errno==ENOENT && enable==nil {return .absent}
        guard fd>=0 else {throw TrialError.unexpectedInput}
        defer {close(fd)}
        func sameFile()->Bool {
            var now=stat()
            return fstatat(folder,leaf,&now,AT_SYMLINK_NOFOLLOW)==0 && now.st_ino==st.st_ino &&
                now.st_dev==st.st_dev && now.st_nlink==1
        }
        guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_nlink==1,
              st.st_uid==getuid(),st.st_mode & 0o022==0 else {throw TrialError.unexpectedInput}
        if enable==true {
            guard data.withUnsafeBytes({write(fd,$0.baseAddress,$0.count)})==data.count,fsync(fd)==0,sameFile() else {
                if sameFile(){unlinkat(folder,leaf,0)}
                throw TrialError.unexpectedInput
            }
            return .enabled
        }
        guard st.st_size==data.count || st.st_size==legacy.count else {throw TrialError.unexpectedInput}
        var got=Data(count:Int(st.st_size))
        guard got.withUnsafeMutableBytes({read(fd,$0.baseAddress,$0.count)})==st.st_size,
              got==data || got==legacy,sameFile() else {throw TrialError.unexpectedInput}
        if enable==nil {return got==data ? .enabled : .legacy}
        guard unlinkat(folder,leaf,0)==0 else {throw TrialError.unexpectedInput}
        return .absent
    }
    static func state()->State { (try? change(directory,enable:nil)) ?? .conflict }
    static func apply(_ enable:Bool) throws {
        let dir=directory
        if enable && !FileManager.default.fileExists(atPath:dir.path){
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        try change(dir,enable:enable)
    }
    static func test() throws {
        let dir=URL(fileURLWithPath:"/private/tmp/NativeKM-login-"+UUID().uuidString)
        guard mkdir(dir.path,0o700)==0 else {throw TrialError.unexpectedInput}
        defer {rmdir(dir.path)}
        try change(dir,enable:true)
        guard (try? change(dir,enable:true))==nil else {throw TrialError.unexpectedInput}
        try change(dir,enable:false)
        let file=dir.appendingPathComponent(label+".plist")
        try Data([1]).write(to:file,options:.withoutOverwriting)
        defer {unlink(file.path)}
        guard (try? change(dir,enable:false))==nil, try Data(contentsOf:file)==Data([1]) else {throw TrialError.unexpectedInput}
        try MacVendor.test()
        try testUpdate(dir.appendingPathComponent("Builds"))
        print("PASS W8 Mac login follows Latest, stale target and linked item refused")
        print("PASS W6 Mac isolated login entry, collision and foreign removal refused")
    }
    static func testUpdate(_ builds:URL) throws {
        let fm=FileManager.default
        try fm.createDirectory(at:builds,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:builds)}
        let link=builds.appendingPathComponent("Latest")
        let item=builds.appendingPathComponent(label+".plist")
        let suffix="Mac/NativeKM.app/Contents/MacOS/NativeKM"
        func revision(_ name:String) throws -> URL {
            let url=builds.appendingPathComponent(name+"/"+suffix)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(name.utf8).write(to:url)
            return url
        }
        let stable=builds.appendingPathComponent(suffix)
        try fm.createDirectory(at:stable.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data([1]).write(to:stable)
        try change(builds,enable:true,executable:stable)
        let savedStable=try Data(contentsOf:item)
        try Data([2]).write(to:stable,options:.atomic)
        guard try change(builds,enable:nil,executable:stable) == .enabled,
              try Data(contentsOf:item)==savedStable,
              try payload(stable.resolvingSymlinksInPath())==savedStable,
              try Data(contentsOf:stable)==Data([2]) else {throw TrialError.unexpectedInput}
        try change(builds,enable:false,executable:stable)
        let archived=try revision("Archive/7.0.11")
        guard (try? target(archived))==nil else {throw TrialError.unexpectedInput}
        print("PASS fixed Mac login after in-place update, archived app refused")
        let a=try revision("NativeKM-W7-A"), b=try revision("NativeKM-W8-B")
        try fm.createSymbolicLink(atPath:link.path,withDestinationPath:"NativeKM-W7-A")
        guard try change(builds,enable:nil,executable:a) == .absent else {throw TrialError.unexpectedInput}
        try change(builds,enable:true,executable:a)
        let saved=try Data(contentsOf:item)
        let plist=try PropertyListSerialization.propertyList(from:saved,format:nil) as? [String:Any]
        guard let args=plist?["ProgramArguments"] as? [String],args==[builds.resolvingSymlinksInPath().appendingPathComponent("Latest/"+suffix).path,"--resident"]
        else {throw TrialError.unexpectedInput}
        try fm.removeItem(at:link)
        try fm.createSymbolicLink(atPath:link.path,withDestinationPath:"NativeKM-W8-B")
        guard (try? target(a))==nil,try change(builds,enable:nil,executable:b) == .enabled,
              try Data(contentsOf:item)==saved,try Data(contentsOf:URL(fileURLWithPath:args[0]))==Data("NativeKM-W8-B".utf8)
        else {throw TrialError.unexpectedInput}
        try change(builds,enable:false,executable:b)
        try payload(b.resolvingSymlinksInPath()).write(to:item)
        guard try change(builds,enable:nil,executable:b) == .legacy else {throw TrialError.unexpectedInput}
        try change(builds,enable:false,executable:b)
        try fm.createSymbolicLink(at:item,withDestinationURL:b)
        guard (try? change(builds,enable:false,executable:b))==nil,try Data(contentsOf:b)==Data("NativeKM-W8-B".utf8)
        else {throw TrialError.unexpectedInput}
    }
}

// A user action only. Never send a signal to a process matched by basename.
enum MacVendor {
    static let home=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/MacKMLink")
    static let shell="com.oti.U3MacKMLinkShell"
    static let core="com.oti.U3MacKMLinkWithGOBridge"
    static let known=[
        (shell,URL(fileURLWithPath:"/Applications/U3MacKMLink.app"),"U3MacKMLinkShell"),
        (shell,home.appendingPathComponent("U3MacKMLinkShell.app"),"U3MacKMLinkShell"),
        (core,home.appendingPathComponent("U3MacKMLink.app"),"U3MacKMLink")
    ]
    static func matches(_ id:String?,_ bundle:URL?,_ exe:URL?)->Bool {
        guard let bundle,let exe else {return false}
        return known.contains { item in
            id==item.0 && bundle.path==item.1.path &&
            exe.path==item.1.appendingPathComponent("Contents/MacOS/"+item.2).path
        }
    }
    static func canReturn(remote:Bool,busy:Bool,waitingForVendor:Bool)->Bool {
        !remote && !busy && !waitingForVendor
    }
    // The installed vendor App is unsigned. Never launch a different binary
    // or follow a link, and never accept a path supplied by the USB peer.
    static func verifiedApp() throws -> URL {
        let url=home.appendingPathComponent("U3MacKMLink.app")
        guard let bundle=Bundle(url:url),let exe=bundle.executableURL,
              matches(bundle.bundleIdentifier,url,exe),bundle.bundleIdentifier==core,
              exe.resolvingSymlinksInPath().path==exe.path else {throw TrialError.unexpectedInput}
        let fd=open(exe.path,O_RDONLY|O_NOFOLLOW_ANY|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else {throw TrialError.unexpectedInput}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var st=stat()
        guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_nlink==1,
              st.st_mode & 0o022==0,st.st_size==298592,
              let bytes=try file.read(upToCount:298592),bytes.count==298592,
              SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()=="0a1294c17a77cb6df912e4be18d76bd0b085b1ff14b70f33f3c46f08b24b6590"
        else {throw TrialError.unexpectedInput}
        return url
    }
    static func launchAfterRelease() throws {
        try vendorGuard()
        let app=try verifiedApp()
        let openApp=Process()
        openApp.executableURL=URL(fileURLWithPath:"/usr/bin/open")
        openApp.arguments=[app.path]
        try openApp.run()
        openApp.waitUntilExit()
        guard openApp.terminationStatus==0 else {throw TrialError.unexpectedInput}
    }
    static func request()->Bool {
        var requested=false
        for id in [shell,core] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier:id) {
                guard matches(app.bundleIdentifier,app.bundleURL,app.executableURL),
                      let exe=app.executableURL,exe.resolvingSymlinksInPath().path==exe.path,
                      !app.isTerminated else {continue}
                if app.terminate() {requested=true}
            }
        }
        return requested
    }
    static func test() throws {
        for mask in 0..<8 {
            guard canReturn(remote:mask&1 != 0,busy:mask&2 != 0,waitingForVendor:mask&4 != 0)==(mask==0)
            else {throw TrialError.unexpectedInput}
        }
        print("PASS W9 Mac local idle return policy")
        for (id,url,name) in known {
            let exe=url.appendingPathComponent("Contents/MacOS/"+name)
            guard matches(id,url,exe),!matches(id+"x",url,exe),!matches(id,url,nil),
                  !matches(id,url,exe.appendingPathExtension("old")),
                  !matches(id,url.appendingPathExtension("old"),exe)
            else {throw TrialError.unexpectedInput}
        }
        print("PASS W8 Mac handoff three known locations, foreign identity and executable refused")
    }
}
