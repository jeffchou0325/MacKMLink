import AppKit

enum LoginItem {
    static let label="local.nativekm.resident"
    static func payload() throws -> Data {
        guard let url=Bundle.main.executableURL else {throw TrialError.unexpectedInput}
        let spec:[String:Any]=["Label":label,"ProgramArguments":[url.resolvingSymlinksInPath().path,"--resident"],
                              "RunAtLoad":true,"LimitLoadToSessionType":"Aqua"]
        return try PropertyListSerialization.data(fromPropertyList:spec,format:.xml,options:0)
    }
    static func change(_ directory:URL,enable:Bool) throws {
        let path=directory.appendingPathComponent(label+".plist").path
        let data=try payload()
        let folder=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard folder>=0 else { throw TrialError.unexpectedInput }
        defer {close(folder)}
        var st=stat()
        guard fstat(folder,&st)==0,st.st_uid==getuid(),st.st_mode & 0o022==0 else {throw TrialError.unexpectedInput}
        let leaf=URL(fileURLWithPath:path).lastPathComponent
        let fd=openat(folder,leaf,(enable ? O_WRONLY|O_CREAT|O_EXCL:O_RDONLY)|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK,0o600)
        guard fd>=0 else {throw TrialError.unexpectedInput}
        defer {close(fd)}
        if enable {
            guard data.withUnsafeBytes({write(fd,$0.baseAddress,$0.count)})==data.count,fsync(fd)==0 else {
                unlinkat(folder,leaf,0);throw TrialError.unexpectedInput
            }
        } else {
            guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_nlink==1,
                  st.st_uid==getuid(),st.st_size==data.count else {throw TrialError.unexpectedInput}
            var got=Data(count:data.count)
            var now=stat()
            guard got.withUnsafeMutableBytes({read(fd,$0.baseAddress,$0.count)})==data.count,
                  got==data,fstatat(folder,leaf,&now,AT_SYMLINK_NOFOLLOW)==0,now.st_ino==st.st_ino,
                  now.st_dev==st.st_dev,unlinkat(folder,leaf,0)==0 else {throw TrialError.unexpectedInput}
        }
    }
    static func apply(_ enable:Bool) throws {
        let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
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
        print("PASS W6 Mac isolated login entry, collision and foreign removal refused")
    }
}

// A user action only. Never send a signal to a process matched by basename.
func requestMacHandoff(){
    let home=FileManager.default.homeDirectoryForCurrentUser
    let apps=[("com.oti.U3MacKMLinkWithGOBridge",home.appendingPathComponent("Library/MacKMLink/U3MacKMLink.app")),
              ("com.oti.U3MacKMLinkShell",URL(fileURLWithPath:"/Applications/U3MacKMLink.app"))]
    for (id,path) in apps {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier:id)
            where app.bundleURL?.standardizedFileURL.path==path.standardizedFileURL.path {
            _=app.terminate()
        }
    }
}
