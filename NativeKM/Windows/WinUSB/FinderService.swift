import AppKit

// A single service belongs to the signed NativeKM app, just as in 7.0.9.
// Visibility is a per-user preference; never create an add-on to enable it.
enum FinderService {
    typealias Dictionary = [String:Any]
    enum State { case absent, owned, legacy, conflict }
    static let identifier="local.nativekm.w6"
    static let title="傳送到 Windows…"
    static let message="sendToWindows"
    static let key=identifier+" - "+title+" - "+message
    static let domain="pbs" as CFString
    static let status="NSServicesStatus" as CFString
    static let modes="presentation_modes"
    static let names=[("ContextMenu","enabled_context_menu"),("ServicesMenu","enabled_services_menu")]

    static func valid(_ info:Dictionary)->Bool {
        guard info["CFBundleIdentifier"] as? String==identifier,
              info["CFBundleExecutable"] as? String=="NativeKM",
              let services=info["NSServices"] as? [Dictionary],services.count==1 else {return false}
        let expected:Dictionary=["NSMenuItem":["default":title],"NSMessage":message,
            "NSPortName":"NativeKM","NSSendTypes":["public.file-url"],"NSRequiredContext":[String:String]()]
        return NSDictionary(dictionary:services[0]).isEqual(to:expected)
    }
    private static func dictionary(_ value:Any?)throws -> Dictionary {
        guard let value else {return [:]}
        guard let map=value as? Dictionary else {throw TrialError.unexpectedInput}
        return map
    }
    private static func flag(_ value:Any?)throws -> Bool? {
        guard let value else {return nil}
        guard CFGetTypeID(value as CFTypeRef)==CFBooleanGetTypeID(),let b=value as? Bool
        else {throw TrialError.unexpectedInput}
        return b
    }
    private static func visible(_ all:Dictionary)throws -> Bool {
        let entry=try dictionary(all[key]),display=try dictionary(entry[modes])
        var enabled=true
        for (name,old) in names {
            let current=try flag(display[name]),fallback=try flag(entry[old])
            if (current ?? fallback)==false {enabled=false}
        }
        return enabled
    }
    // Only the two menu surfaces change. Other services, shortcuts and
    // presentation modes (including Finder Preview) remain untouched.
    private static func edit(_ all:Dictionary,enable:Bool)throws -> Dictionary {
        guard try visible(all) != enable else {throw TrialError.unexpectedInput}
        var updated=all,entry=try dictionary(all[key]),display=try dictionary(entry[modes])
        for (name,old) in names {
            display[name]=enable
            if entry[old] != nil {entry[old]=enable}
        }
        entry[modes]=display
        updated[key]=entry
        return updated
    }
    private static func read()throws -> Dictionary {
        guard CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost),
            !CFPreferencesAppValueIsForced(status,domain) else {throw TrialError.unexpectedInput}
        return try dictionary(CFPreferencesCopyValue(status,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost))
    }
    static func state()->State {
        guard valid(Bundle.main.infoDictionary ?? [:]) else {return .conflict}
        switch LegacyFinderService.state() {
        case .owned:return .legacy
        case .conflict:return .conflict
        case .absent:break
        }
        guard let enabled=try? visible(read()) else {return .conflict}
        return enabled ? .owned:.absent
    }
    static func apply(_ expected:State)throws {
        guard expected != .conflict,expected==state() else {throw TrialError.unexpectedInput}
        if expected == .legacy {
            try LegacyFinderService.remove()
        }else{
            let original=try read(),updated=try edit(original,enable:expected == .absent)
            guard NSDictionary(dictionary:original).isEqual(to:try read()) else {throw TrialError.unexpectedInput}
            CFPreferencesSetValue(status,updated as CFDictionary,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
            guard NSDictionary(dictionary:updated).isEqual(to:try read()) else {throw TrialError.unexpectedInput}
        }
        NSUpdateDynamicServices()
    }
    static func test()throws {
        try LegacyFinderService.test()
        if Bundle.main.bundleURL.pathExtension=="app" {
            guard valid(Bundle.main.infoDictionary ?? [:]) else {throw TrialError.unexpectedInput}
        }
        let foreign:Dictionary=["other":["key_equivalent":"test"]]
        let disabled=try edit(foreign,enable:false)
        guard try !visible(disabled),(try? edit(disabled,enable:false))==nil,
              try visible(edit(disabled,enable:true)) else {throw TrialError.unexpectedInput}
        var original=foreign
        original[key]=[modes:["ContextMenu":true,"ServicesMenu":true,"FinderPreview":false],
                       "key_equivalent":"unchanged","enabled_context_menu":true]
        let off=try edit(original,enable:false)
        let on=try edit(off,enable:true)
        guard NSDictionary(dictionary:original).isEqual(to:on),
              (try? edit([key:1],enable:false))==nil,
              (try? edit([key:[modes:["ContextMenu":"invalid"]]],enable:false))==nil
              else {throw TrialError.unexpectedInput}
        print("PASS single Finder service visibility, preferences preserved and malformed state refused")
    }
}

// Older test builds could leave an add-on with the same menu title.
// Only allow explicit removal of the byte-for-byte known bundle.
private enum LegacyFinderService {
    enum State { case absent, owned, conflict }
    static let leaf="NativeKM-SendToWindows.service"
    static var directory:URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services")
    }
    static func payload()throws -> Data {
        let service:[String:Any]=["NSMenuItem":["default":"傳送到 Windows…"],
            "NSMessage":"sendToWindows","NSPortName":"NativeKM",
            "NSSendTypes":["public.file-url"],"NSRequiredContext":[String:String]()]
        let info:[String:Any]=["CFBundleIdentifier":"local.nativekm.send-to-windows",
            "CFBundleName":"NativeKM","CFBundlePackageType":"BNDL",
            "CFBundleVersion":"1","NSServices":[service]]
        return try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
    }
    private static func safe(_ fd:Int32,_ type:mode_t)throws -> stat {
        var st=stat()
        guard fd>=0,fstat(fd,&st)==0,st.st_uid==getuid(),st.st_mode&S_IFMT==type,
              st.st_mode&0o022==0 else {throw TrialError.unexpectedInput}
        return st
    }
    private static func same(_ parent:Int32,_ name:String,_ expected:stat)->Bool {
        var now=stat()
        return fstatat(parent,name,&now,AT_SYMLINK_NOFOLLOW)==0 &&
            now.st_dev==expected.st_dev && now.st_ino==expected.st_ino
    }
    // The only mutation on removal is unlinking the verified plist and two
    // empty directories. A foreign file or a changed directory stops removal.
    private static func inspect(_ directory:URL,remove:Bool=false)throws -> State {
        let root=open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        if root<0 && errno==ENOENT && !remove {return .absent}
        defer {if root>=0 {close(root)}}
        _=try safe(root,S_IFDIR)
        let flags=O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC
        let bundle=openat(root,leaf,flags)
        if bundle<0 && errno==ENOENT && !remove {return .absent}
        defer {if bundle>=0 {close(bundle)}}
        let outer=try safe(bundle,S_IFDIR)
        let contents=openat(bundle,"Contents",flags)
        defer {if contents>=0 {close(contents)}}
        let inner=try safe(contents,S_IFDIR)
        let file=openat(contents,"Info.plist",O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        defer {if file>=0 {close(file)}}
        let st=try safe(file,S_IFREG)
        let data=try payload()
        let path=directory.appendingPathComponent(leaf)
        var bytes=Data(count:data.count)
        guard st.st_nlink==1,st.st_size==data.count,
            bytes.withUnsafeMutableBytes({read(file,$0.baseAddress,$0.count)})==data.count,bytes==data,
            try FileManager.default.contentsOfDirectory(atPath:path.path)==["Contents"],
            try FileManager.default.contentsOfDirectory(atPath:path.appendingPathComponent("Contents").path)==["Info.plist"],
            same(root,leaf,outer),same(bundle,"Contents",inner),same(contents,"Info.plist",st)
            else {throw TrialError.unexpectedInput}
        if !remove {return .owned}
        guard unlinkat(contents,"Info.plist",0)==0,same(bundle,"Contents",inner),
              unlinkat(bundle,"Contents",AT_REMOVEDIR)==0,same(root,leaf,outer),
              unlinkat(root,leaf,AT_REMOVEDIR)==0 else {throw TrialError.unexpectedInput}
        return .absent
    }
    static func state(_ dir:URL=directory)->State {(try? inspect(dir)) ?? .conflict}
    static func remove()throws {_=try inspect(directory,remove:true)}
    private static func createFixture(_ dir:URL)throws {
        if mkdir(dir.path,0o700) != 0 && errno != EEXIST {throw TrialError.unexpectedInput}
        let root=open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        defer {if root>=0 {close(root)}}
        _=try safe(root,S_IFDIR)
        let stage=".nativekm-"+UUID().uuidString
        let inner=stage+"/Contents",file=inner+"/Info.plist"
        guard mkdirat(root,stage,0o700)==0 else {throw TrialError.unexpectedInput}
        var moved=false
        defer {if !moved {unlinkat(root,stage,AT_REMOVEDIR)}}
        guard mkdirat(root,inner,0o700)==0 else {throw TrialError.unexpectedInput}
        defer {if !moved {unlinkat(root,inner,AT_REMOVEDIR)}}
        let fd=openat(root,file,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else {throw TrialError.unexpectedInput}
        defer {close(fd);if !moved {unlinkat(root,file,0)}}
        let data=try payload()
        guard data.withUnsafeBytes({write(fd,$0.baseAddress,$0.count)})==data.count,fsync(fd)==0,
              renameatx_np(root,stage,root,leaf,UInt32(RENAME_EXCL))==0 else {throw TrialError.unexpectedInput}
        moved=true
    }
    static func test()throws {
        let dir=URL(fileURLWithPath:"/private/tmp/NativeKM-service-"+UUID().uuidString)
        guard mkdir(dir.path,0o700)==0 else {throw TrialError.unexpectedInput}
        defer {rmdir(dir.path)}
        let bundle=dir.appendingPathComponent(leaf)
        let extra=bundle.appendingPathComponent("foreign")
        guard state(dir) == .absent else {throw TrialError.unexpectedInput}
        try createFixture(dir)
        guard state(dir) == .owned,(try? createFixture(dir))==nil else {throw TrialError.unexpectedInput}
        try Data([1]).write(to:extra,options:.withoutOverwriting)
        guard state(dir) == .conflict,(try? inspect(dir,remove:true))==nil,try Data(contentsOf:extra)==Data([1]),
              unlink(extra.path)==0 else {throw TrialError.unexpectedInput}
        _=try inspect(dir,remove:true)
        guard state(dir) == .absent,symlink(dir.path,bundle.path)==0 else {throw TrialError.unexpectedInput}
        guard state(dir) == .conflict,(try? inspect(dir,remove:true))==nil,unlink(bundle.path)==0,
              try FileManager.default.contentsOfDirectory(atPath:dir.path).isEmpty else {throw TrialError.unexpectedInput}
        print("PASS Finder service isolated register, conflict, symlink refusal and removal")
    }
}
