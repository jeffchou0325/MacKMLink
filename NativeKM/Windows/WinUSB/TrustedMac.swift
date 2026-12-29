import Foundation
import CryptoKit

// Separate from the app signing identity. Generated only by an explicit KM action.
enum TrustedMac {
    typealias Identity=P256.Signing.PrivateKey
    static let directory=FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/NativeKM")
    static let leaf="pairing-v1.key"
    static func identity(in dir:URL=directory,create:Bool=false) throws -> Identity? {
        if create && !FileManager.default.fileExists(atPath:dir.path) {
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,
                                                     attributes:[.posixPermissions:0o700])
        }
        let folder=open(dir.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW_ANY)
        if folder<0 && errno==ENOENT && !create {return nil}
        guard folder>=0 else {throw TrialError.unexpectedInput}
        defer {close(folder)}
        var st=stat()
        guard fstat(folder,&st)==0,st.st_uid==getuid(),st.st_mode & 0o022==0 else {throw TrialError.unexpectedInput}
        let flags=create ? O_WRONLY|O_CREAT|O_EXCL : O_RDONLY
        let fd=openat(folder,leaf,flags|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK,0o600)
        if fd<0 && errno==ENOENT && !create {return nil}
        guard fd>=0 else {throw TrialError.unexpectedInput}
        defer {close(fd)}
        guard fstat(fd,&st)==0,st.st_uid==getuid(),st.st_nlink==1,st.st_mode&S_IFMT==S_IFREG,
              st.st_mode & 0o077==0 else {throw TrialError.unexpectedInput}
        if create {
            let key=Identity()
            guard key.rawRepresentation.withUnsafeBytes({write(fd,$0.baseAddress,32)})==32,
                  fsync(fd)==0,try identity(in:dir)?.publicKey.rawRepresentation==key.publicKey.rawRepresentation
            else {throw TrialError.unexpectedInput}
            return key
        }
        var data=Data(count:32)
        guard st.st_size==32,data.withUnsafeMutableBytes({read(fd,$0.baseAddress,32)})==32
        else {throw TrialError.unexpectedInput}
        return try Identity(rawRepresentation:data)
    }
    static func code(_ key:Identity)->String {
        let bytes=SHA256.hash(data:key.publicKey.rawRepresentation).prefix(12)
        return bytes.enumerated().map { ($0.offset>0 && $0.offset%2==0 ? " ":"")+String(format:"%02X",$0.element) }.joined()
    }
    static func frames(_ challenge:[UInt8],id:UInt32,key:Identity) throws -> [[UInt8]] {
        guard challenge.count==63,id != 0 else {throw TrialError.unexpectedInput}
        let seq=clipWord(challenge,6)
        var canonical=residentPulse(id,seq,0xe6,9,0x84,true)
        canonical[13..<45]=challenge[13..<45]
        guard seq != 0,canonical==challenge,challenge[13..<45].contains(where:{$0 != 0})
        else {throw TrialError.unexpectedInput}
        let signed=Data("NativeKM-Mac-v1".utf8)+Data(challenge)
        // CryptoKit can return Data starting at index 1 (the X9.63 prefix was sliced off).
        let proof=Array(key.publicKey.rawRepresentation) + Array(try key.signature(for:signed).rawRepresentation)
        guard proof.count==128 else {throw TrialError.unexpectedInput}
        return (0..<4).map { i in
            var frame=residentPulse(id,seq,0xe6,9,0x85+UInt8(i),false)
            frame.replaceSubrange(13..<45,with:proof[(32*i)..<(32*i+32)])
            return frame
        }
    }
    static func respond(_ channel:FileChannel,_ challenge:[UInt8]) throws {
        guard let key=try identity() else {throw TrialError.unexpectedInput}
        let proof=try frames(challenge,id:channel.id,key:key)
        for frame in proof {try channel.io([OperationSlot(pipe:3,bytes:frame)])}
        let reply=try channel.io([OperationSlot(pipe:4,bytes:BridgeWire.heartbeat)])
        guard reply==residentPulse(channel.id,clipWord(challenge,6),0xe6,9,0x89,true)
        else {throw TrialError.unexpectedInput}
    }
    static func vector(_ id:UInt32) throws -> Data {
        let key=Identity()
        var b=residentPulse(id,1,0xe6,9,0x84,true)
        b[13]=1
        let proof=try frames(b,id:id,key:key)
        return Data(proof.flatMap{$0}) + Data(code(key).utf8)
    }
    static func test() throws {
        let dir=URL(fileURLWithPath:"/private/tmp/NativeKM-test-"+UUID().uuidString)
        guard mkdir(dir.path,0o700)==0 else {throw TrialError.unexpectedInput}
        defer {try? FileManager.default.removeItem(at:dir)}
        guard try identity(in:dir)==nil,let key=try identity(in:dir,create:true),
              let again=try identity(in:dir),code(key)==code(again),
              (try? identity(in:dir,create:true))==nil else {throw TrialError.unexpectedInput}
        var challenge=residentPulse(123,1,0xe6,9,0x84,true)
        guard (try? frames(challenge,id:123,key:key))==nil else {throw TrialError.unexpectedInput}
        challenge[13]=1
        guard try frames(challenge,id:123,key:key).count==4,
              (try? frames(challenge,id:124,key:key))==nil else {throw TrialError.unexpectedInput}
        challenge[62]^=1
        guard (try? frames(challenge,id:123,key:key))==nil else {throw TrialError.unexpectedInput}
        let file=dir.appendingPathComponent(leaf)
        guard chmod(file.path,0o644)==0,(try? identity(in:dir))==nil else {throw TrialError.unexpectedInput}
        print("PASS W8 isolated Mac identity, ownership, challenge and session checks")
    }
}
