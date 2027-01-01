import AppKit
import CryptoKit

// A zero name length at byte 8 cannot be a legacy FileOffer. Every record
// carries one component, never a sender-supplied destination path.
struct TreeOffer {
    struct Node {
        let parent:Int, kind:UInt8, file:FileOffer
        var length:Int {kind==1 ? file.size:0}
        var frames:UInt32 {kind==1 ? file.count:0}
    }
    static let magic:[UInt8]=[78,75,77,66,1,0,0,0,0]
    let nodes:[Node], body:[UInt8], count:UInt32, size:Int
    init(_ list:[Node]) throws {
        guard !list.isEmpty else {throw W5Error.metadata}
        var bytes=Self.magic,total=0,frames:UInt32=0
        var seen=[Int:Set<String>]()
        for (i,n) in list.enumerated() {
            guard n.parent>=0,n.parent<=i,n.parent==0 || list[n.parent-1].kind==0,
                  n.kind<=2,n.kind==1 || n.file.size==1,
                  seen[n.parent,default:[]].insert(n.file.name.lowercased()).inserted
            else {throw W5Error.metadata}
            let raw=try n.file.body()
            guard bytes.count+raw.count+5<=Fragment.capacity-64,
                  n.frames<=UInt32.max-9-frames,total<=Int.max-n.length else {throw W5Error.metadata}
            bytes += [UInt8(truncatingIfNeeded:n.parent),UInt8(n.parent>>8),n.kind,
                      UInt8(truncatingIfNeeded:raw.count),UInt8(raw.count>>8)]
            bytes += raw;total+=n.length;frames+=n.frames
        }
        nodes=list;body=bytes;count=frames;size=total
    }
    static func single(_ file:FileOffer)throws->TreeOffer{
        try TreeOffer([Node(parent:0,kind:1,file:file)])
    }
    static func decode(_ bytes:[UInt8]) throws -> Self {
        guard bytes.starts(with:magic),bytes.count<=Fragment.capacity-64 else {throw W5Error.metadata}
        var pos=magic.count,list=[Node]()
        while pos<bytes.count {
            guard bytes.count-pos>=5 else {throw W5Error.metadata}
            let parent=Int(bytes[pos])+256*Int(bytes[pos+1]),kind=bytes[pos+2]
            let len=Int(bytes[pos+3])+256*Int(bytes[pos+4])
            pos+=5
            guard len<=bytes.count-pos else {throw W5Error.metadata}
            let f=try FileOffer.decode(Array(bytes[pos..<pos+len]))
            list.append(Node(parent:parent,kind:kind,file:f));pos+=len
        }
        let result=try Self(list)
        guard result.body==bytes else {throw W5Error.metadata}
        return result
    }
    var marker:FileOffer {FileOffer(name:"NativeKM-Batch",size:max(size,1))}
}

final class TreeSource {
    let tree:TreeOffer
    private struct Part {
        let source:FinderSource, info:stat, reader:FinderOffer?
        func check() throws {
            try reader?.check()
            var s=stat()
            guard lstat(source.url.path,&s)==0,s.st_dev==info.st_dev,s.st_ino==info.st_ino,
                  s.st_mode==info.st_mode,s.st_ctimespec.tv_sec==info.st_ctimespec.tv_sec,
                  s.st_ctimespec.tv_nsec==info.st_ctimespec.tv_nsec else {throw W5Error.integrity}
            if s.st_mode&S_IFMT==S_IFREG {try SelectedFile.verifySnapshot(info,s)}
        }
    }
    private let parts:[Part]
    init(single:FinderOffer)throws{
        tree=try TreeOffer.single(single.offer)
        parts=[Part(source:single.source,info:single.initial,reader:single)]
        _=try single.validatePinnedSource()
    }
    init(_ roots:[FinderSource]) throws {
        guard !roots.isEmpty,roots.count<=Fragment.capacity/25 else {throw W5Error.metadata}
        var work=roots.map{(0,$0)},list=[TreeOffer.Node](),files=[Part]()
        var i=0,budget=Fragment.capacity-64-TreeOffer.magic.count
        while i<work.count {
            let (parent,source)=work[i],url=source.url
            var before=stat()
            guard lstat(url.path,&before)==0,
                  before.st_mode&S_IFMT==S_IFDIR || before.st_mode&S_IFMT==S_IFREG else {throw W5Error.metadata}
            let fd=open(url.path,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW_ANY|O_NOCTTY)
            guard fd>=0 else {throw W5Error.io}
            defer {close(fd)}
            var info=stat(),volume=statfs()
            guard fstat(fd,&info)==0,info.st_ino==before.st_ino,info.st_dev==before.st_dev,fstatfs(fd,&volume)==0,volume.f_flags&UInt32(MNT_LOCAL) != 0,
                  parent==0 || files[parent-1].info.st_dev==info.st_dev else {throw W5Error.io}
            try source.verify(fd)
            let isDir=info.st_mode&S_IFMT==S_IFDIR
            guard isDir || (info.st_mode&S_IFMT==S_IFREG && info.st_nlink==1) else {throw W5Error.metadata}
            let n=TreeOffer.Node(parent:parent,kind:isDir ? 0:info.st_size==0 ? 2:1,
                file:FileOffer(name:url.lastPathComponent,size:isDir ? 1:max(1,Int(info.st_size))))
            budget -= try n.file.body().count+5
            guard budget>=0 else {throw W5Error.metadata}
            if isDir {
                let copy=dup(fd)
                guard copy>=0 else {throw W5Error.io}
                guard let dir=fdopendir(copy) else {close(copy);throw W5Error.io}
                defer {closedir(dir)}
                while true {
                    errno=0
                    guard let p=readdir(dir) else {if errno != 0 {throw W5Error.io};break}
                    let nameLength=Int(p.pointee.d_namlen)
                    let name=try withUnsafeBytes(of:&p.pointee.d_name) { raw -> String in
                        guard let name=String(bytes:raw.prefix(nameLength),encoding:.utf8) else {throw W5Error.metadata}
                        return name
                    }
                    if [".","..",".DS_Store"].contains(name){continue}
                    guard SelectedFile.validName(name),work.count-i<=budget/25 else {throw W5Error.metadata}
                    work.append((i+1,FinderSource(batchChild:url.appendingPathComponent(name,isDirectory:false))))
                }
            }
            list.append(n)
            files.append(Part(source:source,info:info,reader:n.kind==1 ? try FinderOffer(source):nil))
            i+=1
        }
        tree=try TreeOffer(list);parts=files
        try check()
    }
    func check() throws {for p in parts {try p.check()}}
    func read(_ index:Int,_ chunk:UInt32)throws->[UInt8]{
        guard let f=parts[index].reader else {throw W5Error.io}
        return try f.read(chunk)
    }
}

enum DirectSource {
    case single(FinderOffer), batch(TreeSource)
    var tree:TreeOffer? {if case .batch(let b)=self {return b.tree};return nil}
    var offer:FileOffer {switch self {case .single(let f):return f.offer;case .batch(let b):return b.tree.marker}}
    func check() throws {switch self {case .single(let f):try f.check();case .batch(let b):try b.check()}}
    func read(_ index:UInt32)throws->[UInt8]{
        guard case .single(let f)=self else {throw W5Error.metadata}
        return try f.read(index)
    }
    func batchSource()throws->TreeSource{
        switch self {case .batch(let b):return b;case .single(let f):return try TreeSource(single:f)}
    }
    func same(_ other:Self?) -> Bool {
        switch (self,other) {case (.single(let a),.single(let b)):return a===b
        case (.batch(let a),.batch(let b)):return a===b
        default:return false}
    }
    @MainActor static func selection(_ board:NSPasteboard)throws->Self{
        try selection(FinderCopy.batch(board))
    }
    static func selection(_ roots:[FinderSource])throws->Self{
        if roots.count==1,let first=roots.first {
            var s=stat()
            guard lstat(first.url.path,&s)==0 else {throw W5Error.io}
            if s.st_mode&S_IFMT==S_IFREG && s.st_size>0 {return .single(try FinderOffer(first))}
        }
        return .batch(try TreeSource(roots))
    }
}

final class TreeDestination {
    private final class Slot {
        let entry:TreeOffer.Node, relative:String, prior:stat?, stage:Stage?
        var directory:FileHandle?
        var created:stat?
        var backup:String?
        init(_ n:TreeOffer.Node,_ relative:String,_ prior:stat?) throws {
            entry=n;self.relative=relative;self.prior=prior
            stage=n.kind==0 ? nil:try Stage()
        }
    }
    private let root:FileHandle
    private var slots=[Slot]()
    private(set) var conflicts=[String]()
    private var committed=false
    private var approved=false
    private static func inspect(_ dir:Int32,_ name:String)throws->stat? {
        var s=stat()
        if fstatat(dir,name,&s,AT_SYMLINK_NOFOLLOW)==0 {return s}
        guard errno==ENOENT else {throw W5Error.io}
        return nil
    }
    private static func same(_ a:stat?,_ b:stat?)->Bool {
        guard let a,let b else {return a==nil && b==nil}
        return a.st_ino==b.st_ino && a.st_dev==b.st_dev && a.st_mode==b.st_mode &&
            a.st_uid==b.st_uid && (a.st_mode&S_IFMT==S_IFDIR ||
                (a.st_nlink==1 && b.st_nlink==1 && a.st_size==b.st_size &&
                 a.st_mtimespec.tv_sec==b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec==b.st_mtimespec.tv_nsec))
    }
    private func parent(_ n:TreeOffer.Node)->Int32? {
        n.parent==0 ? root.fileDescriptor:slots[n.parent-1].directory?.fileDescriptor
    }
    private func pin(_ slot:Slot,_ dir:Int32,_ identity:stat)throws {
        let fd=openat(dir,slot.entry.file.name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else {throw W5Error.io}
        slot.directory=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var s=stat()
        guard fstat(fd,&s)==0,Self.same(identity,s) else {throw W5Error.integrity}
    }
    init(_ tree:TreeOffer,_ root:FileHandle)throws {
        self.root=root
        var base=stat(),volume=statfs()
        guard fstat(root.fileDescriptor,&base)==0,base.st_mode&S_IFMT==S_IFDIR,base.st_uid==getuid(),
              fstatfs(root.fileDescriptor,&volume)==0,volume.f_flags&UInt32(MNT_LOCAL) != 0 else {throw W5Error.io}
        for n in tree.nodes {
            let relative=(n.parent==0 ? "":slots[n.parent-1].relative+"/")+n.file.name
            guard relative.utf8.count<Int(PATH_MAX) else {throw W5Error.metadata}
            let dir=parent(n)
            let old=try dir.flatMap{try Self.inspect($0,n.file.name)}
            if let old {
                guard old.st_dev==base.st_dev,old.st_uid==getuid(),
                      n.kind==0 ? old.st_mode&S_IFMT==S_IFDIR :
                        (old.st_mode&S_IFMT==S_IFREG && old.st_nlink==1) else {throw W5Error.consent}
                if n.kind != 0 {conflicts.append(relative)}
            }
            let slot=try Slot(n,relative,old)
            if let old,let dir,n.kind==0 {try pin(slot,dir,old)}
            slots.append(slot)
        }
    }
    func authorize(_ responses:[String])throws {
        guard responses==conflicts,!committed else {throw W5Error.consent}
        approved=true
    }
    func append(_ index:Int,_ bytes:[UInt8],_ pos:Int)throws->[UInt8]{
        guard approved,let part=slots[index].stage else {throw W5Error.consent}
        try part.append(bytes)
        return try part.read(pos,bytes.count)
    }
    func install(_ live:()throws->Void)throws {
        guard approved,!committed else {throw W5Error.consent}
        approved=false
        do {
            for s in slots {
                try live()
                guard let dir=parent(s.entry) else {throw W5Error.io}
                let name=s.entry.file.name
                let current=try Self.inspect(dir,name)
                guard Self.same(s.prior,current) else {throw W5Error.integrity}
                if let old=s.prior,s.entry.kind != 0 {
                    guard let current,old.st_ctimespec.tv_sec==current.st_ctimespec.tv_sec,
                          old.st_ctimespec.tv_nsec==current.st_ctimespec.tv_nsec else {throw W5Error.integrity}
                }
                if let part=s.stage {
                    var info=stat()
                    guard fsync(part.fd)==0,fstat(part.fd,&info)==0,info.st_nlink==1,
                          info.st_size==s.entry.length else {throw W5Error.integrity}
                    if let old=s.prior {
                        let backup=".NativeKM-"+UUID().uuidString
                        guard renameatx_np(dir,name,dir,backup,UInt32(RENAME_EXCL))==0 else {throw W5Error.io}
                        s.backup=backup
                        guard Self.same(old,try Self.inspect(dir,backup)) else {throw W5Error.integrity}
                    }
                    guard fclonefileat(part.fd,dir,name,UInt32(CLONE_NOFOLLOW_ANY))==0 else {throw W5Error.io}
                    s.created=try Self.inspect(dir,name)
                    guard let made=s.created,made.st_mode&S_IFMT==S_IFREG,made.st_nlink==1,
                          made.st_size==s.entry.length else {throw W5Error.integrity}
                }else if s.prior==nil {
                    guard mkdirat(dir,name,0o700)==0,let made=try Self.inspect(dir,name) else {throw W5Error.io}
                    s.created=made
                    try pin(s,dir,made)
                }
            }
            try live()
            for s in slots {
                guard let dir=parent(s.entry),Self.same(s.created ?? s.prior,try Self.inspect(dir,s.entry.file.name))
                else {throw W5Error.integrity}
            }
        }catch{
            var recovered=true
            for s in slots.reversed(){
                guard let dir=parent(s.entry) else {continue}
                let name=s.entry.file.name
                if let made=s.created {
                    if !Self.same(made,try? Self.inspect(dir,name)) ||
                       unlinkat(dir,name,s.entry.kind==0 ? AT_REMOVEDIR:0) != 0 {recovered=false}
                }
                if let backup=s.backup {
                    if !Self.same(s.prior,try? Self.inspect(dir,backup)) ||
                       renameatx_np(dir,backup,dir,name,UInt32(RENAME_EXCL)) != 0 {recovered=false}
                }
            }
            if !recovered {throw W5Error.cleanup}
            throw error
        }
        committed=true
        for s in slots {
            if let backup=s.backup {
                guard let dir=parent(s.entry),Self.same(s.prior,try Self.inspect(dir,backup)),
                      unlinkat(dir,backup,0)==0 else {throw W5Error.cleanup}
            }
        }
    }
}

// A nonactivating panel leaves Finder frontmost so its destination can be
// checked again. No nested modal loop may block the USB heartbeat.
@MainActor final class TreeQuestion:NSObject {
    private let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:510,height:152),styleMask:[.titled,.nonactivatingPanel],backing:.buffered,defer:false)
    private let text=NSTextView()
    private let names:[String]
    private(set) var approved=[String]()
    private var cancelled=false
    init(_ names:[String]){
        self.names=names;super.init()
        panel.title="NativeKM · 同名檔案";panel.level = .floating;panel.isReleasedWhenClosed=false
        let scroll=NSScrollView(frame:NSRect(x:18,y:56,width:474,height:85))
        scroll.hasVerticalScroller=true
        text.frame=NSRect(x:0,y:0,width:scroll.contentSize.width,height:85)
        text.isEditable=false;text.isVerticallyResizable=true;text.font=NSFont.systemFont(ofSize:14)
        scroll.documentView=text;panel.contentView?.addSubview(scroll)
        for (i,title) in ["取消整批","覆蓋此檔"].enumerated(){
            let b=NSButton(title:title,target:self,action:#selector(choose(_:)))
            b.tag=i;b.frame=NSRect(x:252+120*i,y:12,width:116,height:32)
            panel.contentView?.addSubview(b)
        }
        panel.center()
        showNext()
    }
    func close(){panel.orderOut(nil)}
    func status()->UInt8 {cancelled ? 2:approved.count==names.count ? 1:0}
    private func showNext(){
        if status() != 0 {close();return}
        text.string="已有同名檔案（\(approved.count+1)/\(names.count)）\n"+names[approved.count]
        text.scrollRangeToVisible(NSRange(location:0,length:0))
        panel.orderFrontRegardless()
    }
    @objc private func choose(_ b:NSButton){
        guard status()==0 else {return}
        if b.tag==1 {approved.append(names[approved.count])}else{cancelled=true}
        showNext()
    }
}

extension FileChannel {
    func treeChoice(_ mine:UInt8,send:Bool)throws->UInt8{
        seq+=1
        func signal(_ windows:Bool,_ value:UInt8)->[UInt8]{
            var b=pulse(id,seq,windows:windows)
            b[10]=0xd9;b[11]=mode;b[12]=value
            return b
        }
        let rx=OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
        let tx=OperationSlot(pipe:3,bytes:signal(false,mine))
        let raw=try io([rx,tx])
        guard raw.count==63,raw[12]<=2,raw==signal(true,raw[12]),send || raw[12]==1,
              let a=rx.callbackTime,let b=tx.callbackTime else {throw W5Error.frame}
        deadline=min(a,b)+10
        return send ? raw[12]:mine
    }
}

@MainActor func transferTree(_ tree:TreeOffer,_ data:FileChannel,_ source:TreeSource?,
                             _ root:FileHandle?,_ panel:SwitchPanel?,confirm:()throws->Void,live:()throws->Void)throws->Bool{
    let send=source != nil
    let receiver=try root.map{try TreeDestination(tree,$0)}
    guard send != (receiver != nil) else {throw W5Error.consent}
    let question=receiver.flatMap{$0.conflicts.isEmpty ? nil:TreeQuestion($0.conflicts)}
    defer {question?.close()}
    while true {
        try live()
        let status=try data.treeChoice(question?.status() ?? 1,send:send)
        if status==2 {return false}
        if status==1 {break}
        data.usb.poll(maxWaitMs:40)
    }
    try receiver?.authorize(question?.approved ?? [])
    var proof=SHA256(),index:UInt32=0,total=0
    proof.update(data:Data(tree.body))
    for (i,node) in tree.nodes.enumerated() {
        try live()
        var hash=SHA256()
        for j in 0..<node.frames {
            try live()
            let part:[UInt8]
            if let source {
                part=try source.read(i,j)
                try data.send(6+index,part,index,tree.count)
            }else{
                let raw=try data.read(6+index,index,tree.count)
                guard raw.count==node.file.length(j),let receiver else {throw W5Error.frame}
                part=try receiver.append(i,raw,Int(j)*Fragment.capacity)
            }
            hash.update(data:Data(part));index+=1;total+=part.count
            panel?.progress(total,total:tree.size,send:send)
            if index%8==0 {try data.beat()}
        }
        proof.update(data:Data(hash.finalize()))
    }
    try source?.check();try live();try data.beat()
    let seal=[UInt8(8)]+Array(proof.finalize())
    if send {
        try data.send(8+index,seal)
        guard try data.read(9+index)==seal else {throw W5Error.integrity}
    }else{
        guard try data.read(8+index)==seal,let receiver else {throw W5Error.integrity}
        try confirm()
        try receiver.install(live)
        try data.send(9+index,seal)
    }
    try data.beat()
    return true
}

// The platform vector tests exchange only these fixed synthetic entries.
enum TreeFixture {
    static func list()throws->TreeOffer {
        try TreeOffer([
            .init(parent:0,kind:0,file:.init(name:"報告+1",size:1)),
            .init(parent:0,kind:1,file:.init(name:"A.bin",size:Fragment.capacity+7)),
            .init(parent:1,kind:0,file:.init(name:"資料",size:1)),
            .init(parent:1,kind:2,file:.init(name:"Empty",size:1)),
            .init(parent:3,kind:1,file:.init(name:"B.txt",size:3)),
            .init(parent:3,kind:0,file:.init(name:"空目錄",size:1))
        ])
    }
    static func bytes(_ win:Bool,_ index:Int)->[UInt8] {
        if index==1 {return [UInt8](repeating:win ? 55:82,count:Fragment.capacity+7)}
        if index==4 {return [win ? 9:2,0,255]}
        return []
    }
    static func vector(_ id:UInt32,_ win:Bool)throws->Data {
        let tree=try list()
        var output=Data(),proof=SHA256()
        proof.update(data:Data(tree.body))
        output.append(contentsOf:try Fragment(serial:5,message:id,index:0,count:1,payload:tree.body).encoded())
        var k:UInt32=0
        for (i,node) in tree.nodes.enumerated(){
            let data=bytes(win,i)
            proof.update(data:Data(SHA256.hash(data:Data(data))))
            for j in 0..<node.frames {
                let offset=Int(j)*Fragment.capacity
                output.append(contentsOf:try Fragment(serial:6+k,message:id,index:k,count:tree.count,
                    payload:Array(data[offset..<offset+node.file.length(j)])).encoded())
                k+=1
            }
        }
        output.append(contentsOf:try Fragment(serial:8+k,message:id,index:0,count:1,payload:[8]+Array(proof.finalize())).encoded())
        return output
    }
    @MainActor static func test()throws {
        let tree=try list(),raw=tree.body
        let parsed=try TreeOffer.decode(raw)
        guard parsed.size==Fragment.capacity+10,parsed.count==3 else {throw W5Error.fixture}
        for i in raw.indices {
            var bad=raw;bad[i]^=128
            if (try? TreeOffer.decode(bad)) != nil {throw W5Error.fixture}
        }
        let sandbox=try Stage()
        let url=URL(fileURLWithPath:sandbox.root,isDirectory:true).appendingPathComponent("Selection",isDirectory:true)
        let fm=FileManager.default
        try fm.createDirectory(at:url,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:url)}
        let a=url.appendingPathComponent("A.bin"),dir=url.appendingPathComponent("報告+1")
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:dir);try? fm.removeItem(at:a)}
        let old=Data([17]),empty=dir.appendingPathComponent("Empty")
        try old.write(to:a,options:.withoutOverwriting);try old.write(to:empty,options:.withoutOverwriting)
        guard let base=DesktopDirectory(url) else {throw W5Error.fixture}
        func attempt(_ mode:Int)throws{
            let target=try TreeDestination(tree,base.handle)
            guard target.conflicts==["A.bin","報告+1/Empty"] else {throw W5Error.fixture}
            try target.authorize(mode==0 ? ["A.bin"]:target.conflicts)
            for (i,n) in tree.nodes.enumerated(){
                let data=bytes(true,i)
                for j in 0..<n.frames {
                    let offset=Int(j)*Fragment.capacity
                    let part=Array(data[offset..<offset+n.file.length(j)])
                    guard try target.append(i,part,offset)==part else {throw W5Error.fixture}
                }
            }
            if mode==2 {try Data([18]).write(to:empty,options:.atomic)}
            var step=0
            try target.install {
                step+=1
                if mode==1 && step==6 {throw W5Error.consent}
            }
        }
        do {try attempt(0);throw W5Error.fixture}catch W5Error.consent {}
        do {try attempt(1);throw W5Error.fixture}catch W5Error.consent {}
        guard try Data(contentsOf:a)==old,try Data(contentsOf:empty)==old,
              !fm.fileExists(atPath:dir.appendingPathComponent("資料").path) else {throw W5Error.fixture}
        do {try attempt(2);throw W5Error.fixture}catch W5Error.integrity {}
        guard try Data(contentsOf:a)==old,try Data(contentsOf:empty)==Data([18]) else {throw W5Error.fixture}
        try attempt(3)
        guard try Data(contentsOf:a)==Data(bytes(true,1)),try Data(contentsOf:empty).isEmpty,
              try Data(contentsOf:dir.appendingPathComponent("資料/B.txt"))==Data(bytes(true,4)) else {throw W5Error.fixture}
        let roots=[a,dir].map{FinderSource(batchChild:$0)}
        let wrapped=[try FinderCopy.verifiedURL(url.absoluteString)]
        let selected=try FinderAccess.reconcile(wrapped,roots){url.absoluteString}
        guard try TreeSource(wrapped).tree.nodes.count==7,
              try TreeSource(selected).tree.nodes.count==6,
              try FinderAccess.reconcile(roots,roots.reversed(),front:{throw W5Error.fixture}).count==2,
              try FinderAccess.reconcile(wrapped+roots,roots,front:{url.absoluteString}).count==2,
              (try? FinderAccess.reconcile(roots+roots,roots,front:{url.absoluteString}))==nil,
              (try? FinderAccess.reconcile(wrapped,roots,front:{dir.absoluteString}))==nil,
              (try? FinderAccess.reconcile([roots[0]],roots,front:{url.absoluteString}))==nil,
              (try? FinderAccess.directory(dir.absoluteString,matching:base.handle))==nil,
              (try? FinderAccess.directory("file://host/tmp"))==nil,
              (try? FinderAccess.directory("file:///private/tmp/%2E%2E"))==nil,
              try FinderAccess.property(0x73656c65).descriptorType==typeObjectSpecifier
        else {throw W5Error.fixture}
        var notice=PermissionNotice()
        guard !notice.shouldShow([],manual:false),notice.shouldShow([.input,.accessibility],manual:false),
              !notice.shouldShow([.input],manual:false),notice.shouldShow([.finder],manual:false),
              !notice.shouldShow([.finder,.accessibility],manual:false),notice.shouldShow([],manual:true)
        else {throw W5Error.fixture}
        print("PASS Finder selected roots vs wrapper, mismatches, folder identity and permission reminders")
        let one=try TreeOffer.single(FileOffer(name:"A.bin",size:2))
        let standalone=try TreeDestination(one,base.handle)
        guard standalone.conflicts==["A.bin"] else {throw W5Error.fixture}
        do {try standalone.authorize([]);throw W5Error.fixture}catch W5Error.consent {}
        guard try Data(contentsOf:a)==Data(bytes(true,1)) else {throw W5Error.fixture}
        let board=NSPasteboard.withUniqueName()
        defer {board.releaseGlobally()}
        let items=try [a,dir].map{url -> NSPasteboardItem in
            let item=NSPasteboardItem()
            guard item.setString(url.absoluteString,forType:.fileURL) else {throw W5Error.fixture}
            return item
        }
        guard board.writeObjects(items),case .batch(let sender)=try DirectSource.selection(board) else {throw W5Error.fixture}
        try sender.check()
        guard sender.tree.nodes.count==6,try sender.read(0,0)==Array(bytes(true,1).prefix(Fragment.capacity)),
              try sender.read(0,1)==Array(bytes(true,1).suffix(7)) else {throw W5Error.fixture}
        final class SelectionProbe:FinderAccess.Reading {
            let raw:String
            var reads:[[String]]
            init(_ url:URL,_ samples:[[URL]]){
                raw=url.absoluteString
                reads=samples.map{$0.map{$0.absoluteString}}
            }
            func target()throws->FinderAccess.Snapshot{.init(window:1,raw:raw)}
            func selection()throws->[String]{
                guard !reads.isEmpty else {throw FinderAccess.Issue.permission}
                return reads.removeFirst()
            }
        }
        let service=try FinderAccess.service(board,reader:{SelectionProbe(url,[[dir,a],[a,dir]])})
        guard service.1==2,service.0.tree?.nodes.count==6 else {throw W5Error.fixture}
        let parentItem=NSPasteboardItem()
        board.clearContents()
        guard parentItem.setString(url.absoluteString,forType:.fileURL),board.writeObjects([parentItem]) else {throw W5Error.fixture}
        let corrected=try FinderAccess.service(board,reader:{SelectionProbe(url,[[a,dir],[a,dir]])})
        guard corrected.1==2,corrected.0.tree?.nodes.count==6 else {throw W5Error.fixture}
        do {
            _=try FinderAccess.service(board,reader:{SelectionProbe(url,[[a,dir],[dir]])})
            throw W5Error.fixture
        }catch FinderAccess.Issue.selection {}
        do {
            _=try FinderAccess.service(board,reader:{SelectionProbe(url,[])})
            throw W5Error.fixture
        }catch FinderAccess.Issue.permission {}
        print("PASS Finder service private board, exact and enclosing folder, changed selection and denial")
        let ref=try FinderSource.nativeReference(dir)
        let refItem=NSPasteboardItem()
        board.clearContents()
        guard refItem.setString(ref,forType:.fileURL),board.writeObjects([refItem]),
              case .batch(let singleDirectory)=try DirectSource.selection(board),
              singleDirectory.tree.nodes.count==5 else {throw W5Error.fixture}
        let replacement=try TreeDestination(one,base.handle)
        try replacement.authorize(["A.bin"])
        guard try replacement.append(0,[73,74],0)==[73,74] else {throw W5Error.fixture}
        try replacement.install({})
        guard try Data(contentsOf:a)==Data([73,74]) else {throw W5Error.fixture}
        print("PASS Mac standalone conflict, cancel and explicit overwrite")
        let link=dir.appendingPathComponent("Link")
        try fm.createSymbolicLink(at:link,withDestinationURL:a)
        guard (try? TreeSource(roots))==nil else {throw W5Error.fixture}
        try receiveVector(vector(123,true),123)
        print("PASS Mac tree manifest, multi-source, nested, zero, overwrite, cancellation, drift, rollback and link")
    }
}

// Replays the synthetic Windows vector through the resident receiver, including
// its choice pulse, disk staging, per-file hashes and final acknowledgement.
private final class TreePeer:Transport {
    let id:UInt32
    var now=0.0,rx:OperationSlot?
    var frames:Data
    var step:UInt32=0
    var acknowledged=false
    init(_ vector:Data,_ id:UInt32) {frames=vector;self.id=id}
    func layout()->[Pipe]{[UInt8(8),137,10,139].map{Pipe(address:$0,type:2,maxPacket:512)}}
    func ensureVendorStopped()throws{}
    func cancel(_ pipe:UInt8){rx=nil}
    func poll(){now+=0.01}
    func submit(_ op:OperationSlot)throws{
        func fill(_ slot:OperationSlot,_ bytes:[UInt8])throws {
            guard slot.capacity==bytes.count else {throw W5Error.frame}
            bytes.withUnsafeBufferPointer{slot.buffer.update(from:$0.baseAddress!,count:bytes.count)}
            slot.callbackTime=now;slot.result=(0,bytes.count)
        }
        switch op.pipe {
        case 4:rx=op;return
        case 3:
            step+=1
            let status:UInt8=step==1 ? 1:0
            let kind:UInt8=step==1 ? 0xd9:0xd5
            let bytes=Array(UnsafeBufferPointer(start:op.buffer,count:op.capacity))
            guard let slot=rx,bytes==residentPulse(id,step,kind,7,status,false) else {throw W5Error.frame}
            try fill(slot,residentPulse(id,step,kind,7,status,true));rx=nil
        case 2:
            guard frames.count>=Fragment.frameSize else {throw W5Error.frame}
            try fill(op,Array(frames.prefix(Fragment.frameSize)));frames.removeFirst(Fragment.frameSize)
            return
        case 1:
            let ack=try Fragment.parse(Array(UnsafeBufferPointer(start:op.buffer,count:op.capacity)))
            guard ack.serial==12,ack.message==id,ack.payload.count==33,ack.payload.first==8 else {throw W5Error.frame}
            acknowledged=true
        default:throw W5Error.frame
        }
        op.callbackTime=now;op.result=(0,op.capacity)
    }
}

extension TreeFixture {
    @MainActor static func receiveVector(_ vector:Data,_ id:UInt32)throws{
        guard vector==((try Self.vector(id,true))) else {throw W5Error.integrity}
        for (corrupt,moved) in [(true,false),(false,true),(false,false)] {
            let peer=TreePeer(vector,id)
            if corrupt {peer.frames[Fragment.frameSize+20]^=1}
            let c=try FileChannel(peer,id,7)
            let tree=try TreeOffer.decode(c.read(5))
            let sandbox=try Stage(),url=URL(fileURLWithPath:sandbox.root,isDirectory:true)
            guard let dir=DesktopDirectory(url) else {throw W5Error.fixture}
            let a=url.appendingPathComponent("A.bin"),folder=url.appendingPathComponent("報告+1")
            defer {try? FileManager.default.removeItem(at:folder);try? FileManager.default.removeItem(at:a)}
            do {
                guard try transferTree(tree,c,nil,dir.handle,nil,confirm:{
                    if moved {throw FinderAccess.Issue.changed}
                    _=try FinderAccess.directory(url.absoluteString,matching:dir.handle)
                },live:{}),!corrupt,!moved,peer.acknowledged,
                      peer.step==3,peer.frames.isEmpty,try Data(contentsOf:a)==Data(bytes(true,1)),
                      try Data(contentsOf:folder.appendingPathComponent("資料/B.txt"))==Data(bytes(true,4))
                else {throw W5Error.fixture}
            }catch FinderAccess.Issue.changed where moved {
                guard !peer.acknowledged,!FileManager.default.fileExists(atPath:a.path),
                      !FileManager.default.fileExists(atPath:folder.path) else {throw W5Error.fixture}
            }catch W5Error.integrity where corrupt {
                guard !peer.acknowledged,!FileManager.default.fileExists(atPath:a.path),
                      !FileManager.default.fileExists(atPath:folder.path) else {throw W5Error.fixture}
            }
        }
        print("PASS Mac resident batch receive and corrupt stream refusal")
    }
}
