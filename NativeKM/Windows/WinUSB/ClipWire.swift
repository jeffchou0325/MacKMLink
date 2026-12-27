import Foundation
import CryptoKit

enum ClipError: Error { case invalid, conflict, desktop, fixture, timeout }
struct ClipValue: Equatable {
    let kind: UInt8
    let bytes: [UInt8]
    var hash: [UInt8] { Array(SHA256.hash(data:Data(bytes))) }
    static func allowed(_ k:UInt8,_ n:Int) -> Bool {
        (k == 1 && (1...Fragment.capacity).contains(n)) ||
        (k == 2 && (44...Transfer.chunkSize).contains(n))
    }
    static func text(_ s:String) throws -> Self {
        guard !s.isEmpty, s.utf8.count<=Fragment.capacity else { throw ClipError.invalid }
        _ = try PlainText.command(s)
        let canonical=s.precomposedStringWithCanonicalMapping.replacingOccurrences(of:"\r\n",with:"\n")
            .replacingOccurrences(of:"\r",with:"\n").replacingOccurrences(of:"\n",with:"\r\n")
        guard canonical.utf16.count<=65000 else { throw ClipError.invalid }
        return Self(kind:1,bytes:Array(canonical.utf8))
    }
    func decodedText() throws -> String {
        guard kind==1, Self.allowed(kind,bytes.count), let s=String(validating:bytes,as:UTF8.self),
              !s.utf8.contains(0),s.utf16.count<=65000 else { throw ClipError.invalid }
        _ = try PlainText.command(s)
        return s.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
    }
    func raster() throws -> Raster {
        guard kind==2, Self.allowed(kind,bytes.count), bytes[0]==40, bytes[14]==24 else { throw ClipError.invalid }
        let image=try Bitmap.decode(bytes)
        guard try Bitmap.encode(image,topDown:false,dib:true)==bytes else { throw ClipError.invalid }
        return image
    }
    static func example(win:Bool,image:Bool) throws -> Self {
        if !image { return try text(win ? "NativeKM Win 中文\n🙂":"NativeKM Mac 中文\n🙂") }
        let w=513,h=257
        var pixels=[UInt8](repeating:255,count:w*h*4)
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let sample=(win ? 101 : 17)+x*3+(2-c)+7*(h-1-y)
                    pixels[(y*w+x)*4+c]=UInt8(truncatingIfNeeded:sample)
                }
            }
        }
        return Self(kind:2,bytes:try Bitmap.encode(Raster(w,h,pixels),topDown:false,dib:true))
    }
}

struct ClipMeta: Equatable {
    let kind: UInt8, length: Int, first: UInt32, hash: [UInt8]
    var index: Int
    var count:Int { (length+Fragment.capacity-1)/Fragment.capacity }
    init(_ item:ClipValue,_ seq:UInt32) {
        kind=item.kind; length=item.bytes.count; first=seq; hash=item.hash; index=0
    }
    init(_ b:[UInt8],_ seq:UInt32) throws {
        guard b.count==63 else { throw ClipError.invalid }
        kind=b[12]; length=Int(clipWord(b,13)); first=clipWord(b,17)
        index=Int(clipWord(b,21)); hash=Array(b[25..<57])
        guard ClipValue.allowed(kind,length), first>0,first<=seq,
              index==Int(seq-first),index<count else { throw ClipError.invalid }
    }
}
func clipWord(_ b:[UInt8],_ i:Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(b[i+$1]) << ($1*8) }
}

struct ClipNotice {
    var meta:ClipMeta?
    var ack:UInt32
    func packet(_ id:UInt32,_ seq:UInt32,_ state:UInt8,_ test:Bool,windows:Bool) -> [UInt8] {
        var b=pulse(id,seq,windows:windows)
        func put(_ i:Int,_ v:UInt32) {
            for j in 0..<4 { b[i+j]=UInt8(truncatingIfNeeded:v>>(j*8)) }
        }
        b[10]=test ? 0xd4 : 0xc4
        b[11]=state
        if let m=meta {
            b[12]=m.kind
            put(13,UInt32(m.length)); put(17,m.first); put(21,UInt32(m.index))
            b.replaceSubrange(25..<57,with:m.hash)
        }
        put(57,ack)
        return b
    }
    static func parse(_ b:[UInt8],id:UInt32,seq:UInt32,state:UInt8,test:Bool) throws -> Self {
        guard b.count==63, state<=2, state==1 || b[12]==0 else { throw ClipError.invalid }
        let m=b[12]==0 ? nil : try ClipMeta(b,seq)
        let notice=Self(meta:m,ack:clipWord(b,57))
        guard notice.ack<seq,notice.packet(id,seq,state,test,windows:true)==b else { throw ClipError.invalid }
        return notice
    }
}
struct ClipFrame {
    let bytes:[UInt8]
    init(_ data:[UInt8],_ m:ClipMeta,_ id:UInt32,_ seq:UInt32) throws {
        let start=m.index*Fragment.capacity
        guard data.count==m.length,start<data.count else { throw ClipError.invalid }
        let end=min(data.count,start+Fragment.capacity)
        bytes=try Fragment(serial:seq,message:id,index:UInt32(m.index),count:UInt32(m.count),
                           payload:Array(data[start..<end])).encoded()
    }
    static func append(_ b:[UInt8],_ m:ClipMeta,_ id:UInt32,_ seq:UInt32,to data:inout [UInt8]) throws {
        let f=try Fragment.parse(b)
        guard f.serial==seq,f.message==id,Int(f.index)==m.index,Int(f.count)==m.count,
              data.count==m.index*Fragment.capacity, data.count<m.length,
              f.payload.count==min(Fragment.capacity,m.length-data.count),
              b[(20+f.payload.count)..<(b.count-20)].allSatisfy({$0==0}) else { throw ClipError.invalid }
        data+=f.payload
    }
}

func clipTests() throws {
    func reject(_ f:() throws -> Void) {
        do {try f();fatalError("W4 invalid case accepted")} catch {}
    }
    let a=try ClipValue.example(win:false,image:true)
    let image=try a.raster()
    precondition(image.width==513 && image.height==257)
    reject { _=try ClipValue.text("") }
    reject { _=try ClipValue.text("a\0b") }
    reject { _=try ClipValue.text(String(repeating:"a",count:65001)) }
    reject { _=try ClipValue(kind:1,bytes:[0xc0,0x80]).decodedText() }
    var bad=a.bytes
    bad[16]=1
    reject { _=try ClipValue(kind:2,bytes:bad).raster() }
    let t=try ClipValue.text("a\r\nb\rc")
    let normalized=try t.decodedText()
    precondition(normalized=="a\nb\nc")
    var m=ClipMeta(a,7)
    let p=ClipNotice(meta:m,ack:0).packet(42,7,1,true,windows:true)
    let checked=try ClipNotice.parse(p,id:42,seq:7,state:1,test:true)
    precondition(checked.meta==m)
    reject { _=try ClipNotice.parse(p,id:42,seq:7,state:1,test:false) }
    reject { _=try ClipNotice.parse(p,id:42,seq:7,state:0,test:true) }
    reject { _=try ClipNotice.parse(p,id:41,seq:7,state:1,test:true) }
    reject { _=try ClipNotice.parse(p,id:42,seq:8,state:1,test:true) }
    for i in [12,16,17,21,60,62] {
        var altered=p
        altered[i]=255
        reject { _=try ClipNotice.parse(altered,id:42,seq:7,state:1,test:true) }
    }
    let first=try ClipFrame(a.bytes,m,42,7).bytes
    var dst=[UInt8]()
    reject { try ClipFrame.append(Array(first.dropLast()),m,42,7,to:&dst) }
    try ClipFrame.append(first,m,42,7,to:&dst)
    reject { try ClipFrame.append(first,m,42,7,to:&dst) }
    m.index+=1
    var second=try ClipFrame(a.bytes,m,42,8).bytes
    second[second.count-21]=1
    reject { try ClipFrame.append(second,m,42,8,to:&dst) }
    second[second.count-21]=0
    second[20]^=1
    try ClipFrame.append(second,m,42,8,to:&dst)
    precondition(ClipValue(kind:2,bytes:dst).hash != m.hash)
    for blocked in ["public.file-url","org.nspasteboard.ConcealedType","org.nspasteboard.TransientType","com.agilebits.onepassword"] {
        precondition(!PlainTextPolicy.permits(["public.utf8-plain-text",blocked]))
        reject { _=try MacScreenshot.select(["public.png",blocked]) }
    }
    print("PASS W4 Mac policy, text, DIB, session, size, order and digest")
}
