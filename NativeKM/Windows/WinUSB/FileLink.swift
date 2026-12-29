import AppKit
import CryptoKit
import UniformTypeIdentifiers

enum W5Error: Error { case metadata, frame, io, integrity, cleanup, consent, fixture }

struct FileOffer: Equatable {
    let name: String
    let size: Int
    static func validSize(_ n: Int) -> Bool {
        n > 0 && (n-1)/Fragment.capacity < Int(UInt32.max)-7
    }
    var count: UInt32 { UInt32((size-1)/Fragment.capacity+1) }
    func length(_ i: UInt32) -> Int { min(Fragment.capacity,size-Int(i)*Fragment.capacity) }

    // The second field uses UTF-16LE and a big endian length. Never send a path.
    func body() throws -> [UInt8] {
        guard Self.validSize(size), SelectedFile.validName(name) else { throw W5Error.metadata }
        let le = (0..<8).map { UInt8(truncatingIfNeeded:size >> ($0*8)) }
        var b = le + [UInt8(name.utf8.count)] + name.utf8
        b += le.reversed()
        for c in name.utf16 { b += [UInt8(truncatingIfNeeded:c),UInt8(c >> 8)] }
        return b
    }
    static func decode(_ b: [UInt8]) throws -> Self {
        guard b.count >= 20, b[8] > 0, b[8] <= 200, b.count >= 19+Int(b[8]), b.count <= 17+3*Int(b[8]),
              let name=String(bytes:b.dropFirst(9).prefix(Int(b[8])),encoding:.utf8),
              let n=Int(exactly:b.prefix(8).reversed().reduce(UInt64(0)) { ($0<<8)|UInt64($1) })
        else { throw W5Error.metadata }
        let offer=Self(name:name,size:n)
        guard try offer.body()==b else { throw W5Error.metadata }
        return offer
    }
}

struct FileFrame {
    let bytes:[UInt8]
    fileprivate init(_ f:Fragment) throws { bytes=try f.encoded() }
    // The digest also terminates each content transfer with a short USB packet.
    fileprivate func sealed() -> FileFrame {
        FileFrame(sealed:bytes + SHA256.hash(data:Data(bytes)))
    }
    private init(sealed:[UInt8]) {bytes=sealed}
}

final class FileChannel {
    let usb:Transport
    let id:UInt32, mode:UInt8
    var deadline:Double, guardAt:Double
    var pump:(() throws -> Void)?
    var seq:UInt32=0
    init(_ usb:Transport,_ id:UInt32,_ mode:UInt8) throws {
        self.usb=usb; self.id=id; self.mode=mode
        guardAt=usb.now; deadline=guardAt+10
        let layout=try usb.layout()
        guard layout.map(\.address)==[8,137,10,139],
              layout.allSatisfy({$0.type==2 && [512,1024].contains($0.maxPacket)}) else {throw TrialError.unexpectedLayout}
    }
    @discardableResult func io(_ ops:[OperationSlot]) throws -> [UInt8] {
        var b=[UInt8](), pending=[OperationSlot]()
        defer { for op in pending where op.result==nil {usb.cancel(op.pipe)} }
        try pump?()
        for op in ops {
            if op.pipe==2 {op.classifyReply={ raw in b=Array(raw); return (nil,"file") }}
            if usb.now>=guardAt { try usb.ensureVendorStopped(); guardAt=usb.now+1 }
            try FileFrameGuard.check()
            guard usb.now<deadline else {throw TrialError.timeout}
            try usb.submit(op);pending.append(op)
        }
        while ops.contains(where:{$0.result==nil}) {
            for op in ops {try op.check()}
            guard usb.now<deadline else {throw TrialError.timeout}
            try pump?()
            usb.poll(maxWaitMs:5)
        }
        for op in ops {
            try op.check()
            guard op.result?.1==op.capacity else {throw TrialError.shortTransfer}
            if op.pipe==4 { b=Array(UnsafeBufferPointer(start:op.buffer,count:63)) }
        }
        guard usb.now<deadline else {throw TrialError.timeout}
        return b
    }
    func control(_ phase:UInt32) throws {
        let rx=OperationSlot(dataRead:())
        let tx=try OperationSlot(nativeControl:NativeControl(id:id,phase:phase,windows:false))
        let expected=try NativeControl(id:id,phase:phase,windows:true).bytes
        var raw=try io([rx,tx])
        for _ in 0..<3 where phase==1 && raw != expected {
            if let f=try? Fragment.parse(raw) {
                guard f.message != id, try f.encoded()==raw else {throw W5Error.frame}
                print("W5 mac discarded prior session")
            } else {
                guard raw.prefix(20).allSatisfy({$0==0}),raw.suffix(20).allSatisfy({$0==0}) else {throw W5Error.frame}
                print("W5 mac discarded zero envelope")
            }
            raw=try io([OperationSlot(dataRead:())])
        }
        guard raw==expected else {throw W5Error.frame}
    }
    func beat() throws {
        seq+=1
        func packet(_ win:Bool)->[UInt8] {
            var b=pulse(id,seq,windows:win); b[10]=0xd5;b[11]=mode;return b
        }
        var rx=OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
        let tx=OperationSlot(pipe:3,bytes:packet(false))
        var raw=try io([rx,tx])
        for _ in 0..<3 where seq==1 && raw != packet(true) {
            guard priorReply(raw,current:id) else {throw W5Error.frame}
            print("W5 mac discarded prior pulse")
            rx=OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
            raw=try io([rx])
        }
        guard raw==packet(true), let a=rx.callbackTime,let b=tx.callbackTime
        else {throw W5Error.frame}
        deadline=min(a,b)+10
    }
    func waitForRead(_ serial:UInt32) throws {
        var expected=pulse(id,serial,windows:true)
        expected[10]=0xd6;expected[11]=mode;expected[12]=1
        let rx=OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
        guard try io([rx])==expected else {throw W5Error.frame}
    }
    func send(_ serial:UInt32,_ body:[UInt8],_ i:UInt32=0,_ n:UInt32=1) throws {
        if serial==6+i && i%8==0 {try waitForRead(serial)}
        let packet=try FileFrame(Fragment(serial:serial,message:id,index:i,count:n,payload:body))
        if serial==6+i {
            let immutable=packet.sealed()
            var ack=pulse(id,serial,windows:true)
            ack[10]=0xd7;ack[11]=mode
            // The next ready signal acknowledges the prior disk write within a group.
            var expected=ack
            if (i+1)%8 != 0 && i+1<n {
                expected=pulse(id,serial+1,windows:true)
                expected[10]=0xd6;expected[11]=mode;expected[12]=1
            }
            for attempt in UInt8(1)...4 {
                let rx=OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
                var reply=try io([rx,OperationSlot(fileFrame:immutable)])
                if reply==expected {return}
                var probe=ack
                probe[10]=0xd8;probe[12]=attempt
                if reply==probe && attempt<4 {
                    let next=OperationSlot(pipe:4,bytes:Array(repeating:0,count:63))
                    let marker=try OperationSlot(syncFrame:fixture(id,2,reply:false))
                    reply=try io([next,marker])
                }
                var retry=ack
                retry[10]=0xd6;retry[12]=attempt+1
                guard attempt<4,reply==retry else {throw W5Error.frame}
            }
            throw W5Error.frame
        } else {
            try io([OperationSlot(fileFrame:packet)])
        }
    }
    func read(_ serial:UInt32,_ i:UInt32=0,_ n:UInt32=1) throws -> [UInt8] {
        let raw=try io([OperationSlot(dataRead:())])
        let f=try Fragment.parse(raw)
        guard f.message==id,f.serial==serial,f.index==i,f.count==n,try f.encoded()==raw
        else {throw W5Error.frame}
        return f.payload
    }
}

final class Stage {
    let root:String
    let fd:Int32
    var leaf=".part"
    var keep=false
    init() throws {
        var template=Array("/private/tmp/NativeKM-XXXXXXXX".utf8CString)
        guard let p=mkdtemp(&template) else {throw W5Error.io}
        root=String(cString:p)
        fd=open(root+"/.part",O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC|O_NOFOLLOW_ANY,0o600)
        guard fd>=0 else {rmdir(root);throw W5Error.io}
    }
    deinit {
        close(fd)
        if !keep {unlink(root+"/"+leaf);rmdir(root)}
    }
    func append(_ bytes:[UInt8]) throws {
        guard bytes.withUnsafeBytes({write(fd,$0.baseAddress,$0.count)})==bytes.count else {throw W5Error.io}
    }
    func read(_ pos:Int,_ length:Int) throws -> [UInt8] {
        var b=[UInt8](repeating:0,count:length)
        guard b.withUnsafeMutableBytes({pread(fd,$0.baseAddress,length,off_t(pos))})==length else {throw W5Error.io}
        return b
    }
    func finish(_ offer:FileOffer) throws {
        var s=stat(),t=stat()
        guard SelectedFile.validName(offer.name),fsync(fd)==0,fstat(fd,&s)==0,
              s.st_size==offer.size,s.st_nlink==1,s.st_mode&S_IFMT==S_IFREG,
              renamex_np(root+"/"+leaf,root+"/"+offer.name,UInt32(RENAME_EXCL))==0 else {throw W5Error.io}
        leaf=offer.name
        guard lstat(root+"/"+leaf,&t)==0,t.st_ino==s.st_ino,t.st_dev==s.st_dev,
              try FileManager.default.contentsOfDirectory(atPath:root)==[offer.name] else {throw W5Error.integrity}
    }
}

private let modes=["--file-test","--file-back","--file-large","--file-backlarge","--file-drop","--file-backdrop","--file-to-win","--file-to-mac","--file-stress","--file-backstress"]

@MainActor func runFiles(_ arg:String,_ id:UInt32,residentKind:UInt8?=nil) throws {
    guard let mode=modes.firstIndex(of:arg) else {throw W5Error.fixture}
    let send=mode%2==0, test=mode<6 || mode>=8, drop=mode==4 || mode==5
    let fixture=FileOffer(name:send ? "Mac+Test (1).bin":"Win+Test (2).zip",
                          size:mode>=8 ? 546485183 : (mode==2 || mode==3 ? 64:8)*1048576+17)
    let source = !test && send ? try FinderCopy.capture() : nil
    var stage:Stage? = source==nil ? try Stage() : nil
    let revision=test ? 0:NSPasteboard.general.changeCount
    if !test && !send {
        let app=NSApplication.shared
        app.setActivationPolicy(.regular); app.finishLaunching(); app.activate(ignoringOtherApps:true)
        let alert=NSAlert()
        alert.messageText="允許從 Windows 接收一個檔案並放入剪貼簿？"
        alert.addButton(withTitle:"取消");alert.addButton(withTitle:"接收")
        guard alert.runModal() == .alertSecondButtonReturn else {throw W5Error.consent}
    }
    if test && send,let stage {
        for i in 0..<fixture.count {
            var b=[UInt8](repeating:0,count:fixture.length(i))
            b.withUnsafeMutableBytes { arc4random_buf($0.baseAddress,$0.count) }
            try stage.append(b)
        }
        try stage.finish(fixture)
    }
    if !test && residentKind==nil {
        print("W5 local consent");fflush(stdout)
        guard readLine()=="go",NSPasteboard.general.changeCount==revision else {throw W5Error.consent}
    }
    var interrupted=false,frames=0,waitingForData=false
    let root=stage?.root
    let began=ProcessInfo.processInfo.systemUptime
    do {
        try withDataInterface { usb,service in
            let c=try FileChannel(usb,id,UInt8(mode))
            if let kind=residentKind {
                try negotiate(c,kind:kind,mode:UInt8(mode))
                try prepareResidentFile(c,service:service,test:test)
                guard test || NSPasteboard.general.changeCount==revision else {throw W5Error.consent}
            }
            try c.beat() // Confirm peer and direction before the first data-pipe write.
            try c.control(1);try c.control(2);try c.beat()
            let offer:FileOffer
            if send {
                offer=source.map { FileOffer(name:$0.name,size:$0.size) } ?? fixture
                try c.send(5,offer.body())
            } else {
                offer=try FileOffer.decode(c.read(5))
                if test && offer != fixture {throw W5Error.fixture}
            }
            try c.beat()
            var hash=SHA256()
            let start=usb.now
            for i in 0..<offer.count {
                let pos=Int(i)*Fragment.capacity, len=offer.length(i)
                let b:[UInt8]
                if send {
                    b=try source?.read(pos..<pos+len) ?? stage!.read(pos,len)
                    try c.send(6+i,b,i,offer.count)
                } else {
                    waitingForData=true
                    let data=try c.read(6+i,i,offer.count)
                    waitingForData=false
                    guard data.count==len else {throw W5Error.frame}
                    try stage!.append(data)
                    b=try stage!.read(pos,len)
                }
                hash.update(data:Data(b))
                frames+=1
                // WinUSB acknowledges only after a full, validated frame was read back.
                if frames%8==0 {try c.beat()}
                if drop && send && frames==8 {try c.waitForRead(6+i+1);interrupted=true;return}
            }
            try c.beat()
            let proof=try offer.body()+Array(hash.finalize())
            if send {
                try c.send(6+offer.count,proof)
                guard try c.read(7+offer.count)==proof else {throw W5Error.integrity}
            } else {
                guard try c.read(6+offer.count)==proof else {throw W5Error.integrity}
                try stage!.finish(offer)
                try c.send(7+offer.count,proof)
            }
            let elapsed=usb.now-start
            try c.beat();try c.control(3);try c.control(4)
            try usb.ensureVendorStopped()
            if test {
                print("W5 bytes=\(offer.size) frames=\(frames) seconds=\(elapsed) MiBps=\(Double(offer.size)/1048576/elapsed)")
            }
        }
    } catch {
        if test {
            print("W5 mac stopped frames=\(frames) receive=\(waitingForData) seconds=\(ProcessInfo.processInfo.systemUptime-began)")
        }
        guard (error as? TrialError) == .timeout,drop,!send,frames==8,waitingForData else {throw error}
        interrupted=true
    }
    if !test && !send,let stage {
        let board=NSPasteboard.general
        let item=NSPasteboardItem()
        let url=URL(fileURLWithPath:stage.root+"/"+stage.leaf).absoluteString
        guard let marker=UTType(tag:"NSPboardTypeSKM",tagClass:.init(rawValue:"com.apple.nspboard-type"),conformingTo:.data),
              item.setString(url,forType:.fileURL),item.setData(Data(),forType:.init(marker.identifier))
        else {throw W5Error.io}
        guard board.changeCount==revision else {throw W5Error.consent}
        let own=board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount==own,board.writeObjects([item]) else {throw W5Error.io}
        stage.keep=true
        guard let written=board.pasteboardItems,written.count==1,
              written[0].string(forType:.fileURL)==url else {throw W5Error.io}
    }
    stage=nil
    if test,let root {
        guard access(root,F_OK) != 0,errno==ENOENT else {throw W5Error.cleanup}
    }
    guard interrupted==drop else {throw W5Error.fixture}
    print(drop ? "PASS W5 mac interrupted cleanup":"PASS W5 mac name size sha256 logout")
}

func fileTests() throws {
    try desktopCopyTest()
    guard !FileOffer.validSize(0),!FileOffer.validSize((Int(UInt32.max)-7)*Fragment.capacity+1),
          FileOffer.validSize((Int(UInt32.max)-7)*Fragment.capacity) else {throw W5Error.fixture}
    let frame=try FileFrame(Fragment.parse(fixture(123,2,reply:false)))
    let op=OperationSlot(fileFrame:frame.sealed())
    let joined=Array(UnsafeBufferPointer(start:op.buffer,count:op.capacity))
    guard op.pipe==1,op.capacity==Fragment.frameSize+32,
          joined.prefix(Fragment.frameSize).elementsEqual(frame.bytes),
          joined.suffix(32).elementsEqual(SHA256.hash(data:Data(frame.bytes))) else {throw W5Error.fixture}
    let han=FileOffer(name:"中",size:1)
    let expected:[UInt8]=[1,0,0,0,0,0,0,0,3,0xE4,0xB8,0xAD,0,0,0,0,0,0,0,1,0x2D,0x4E]
    let limit=String(repeating:"文",count:66)+"ab"
    guard try han.body()==expected, try FileOffer.decode(expected)==han,
          SelectedFile.validName(limit), !SelectedFile.validName(limit+"a") else {throw W5Error.fixture}
    for i in expected.indices {
        var bad=expected;bad[i]^=1
        if (try? FileOffer.decode(bad)) != nil {throw W5Error.fixture}
    }
    for name in ["中/文","中\\文","中:文","中\u{202E}文","中\0文","CON.中文","中文."] {
        guard !SelectedFile.validName(name) else {throw W5Error.fixture}
    }
    let chinese=FileOffer(name:"報告+测试 (1).pdf",size:1)
    let staged=try Stage()
    try staged.append([1])
    try staged.finish(FileOffer.decode(chinese.body()))
    guard staged.leaf==chinese.name, try staged.read(0,1)==[1] else {throw W5Error.fixture}
    print("PASS W5 mac Han filename, dual encoding and disk")
    let a=FileOffer(name:"A+1.exe",size:4294967313)
    let b=try a.body()
    guard try FileOffer.decode(b)==a else {throw W5Error.fixture}
    for i in b.indices {
        var bad=b;bad[i]^=1
        if (try? FileOffer.decode(bad)) != nil {throw W5Error.fixture}
    }
    for name in ["../bad","a:b","CON.bin","LPT1","x.","a\\b",""] where SelectedFile.validName(name) {throw W5Error.fixture}
    let stage=try Stage()
    try stage.append([1])
    guard (try? stage.finish(a))==nil else {throw W5Error.fixture}
    let collision=stage.root+"/A.bin"
    try Data([42]).write(to:URL(fileURLWithPath:collision),options:.withoutOverwriting)
    defer { unlink(collision) }
    guard (try? stage.finish(FileOffer(name:"A.bin",size:1)))==nil,
          try Data(contentsOf:URL(fileURLWithPath:collision))==Data([42]) else {throw W5Error.fixture}
    print("PASS W5 mac metadata and size refusal")
}

// Read only whole frames. A disposable probe is followed by three strict full-frame rounds.
func fileResync(_ id:UInt32) throws {
    try withHeartbeatUSB { usb in
        let c=try FileChannel(usb,id,10)
        try alignDataChannel(c)
    }
    print("PASS W5 mac synchronized")
}

func alignDataChannel(_ c:FileChannel) throws {
    let id=c.id
    try c.beat()
    for (round,i) in [2,0,1,2].enumerated() {
        let tx=try OperationSlot(syncFrame:fixture(id,i,reply:false))
        let expected=try fixture(id,i,reply:true)
        var raw=try c.io([OperationSlot(dataRead:()),tx])
        for _ in 0..<7 where round==0 && raw != expected {
            print("W5 mac rejected marker")
            raw=try c.io([OperationSlot(dataRead:())])
        }
        guard raw==expected else {throw W5Error.frame}
        try c.beat()
    }
}
