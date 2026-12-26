import Foundation

enum OfferFailure: Error, Equatable {
    case invalidRequest, expired, cancelled, repeated, invalidState, shortWrite, writeTimeout
}

// A capability for this invocation only. No API to supply file bytes, URLs or paths.
final class FixedOffer {
    struct Packet {
        let bytes: [UInt8]
        fileprivate init(_ frame: [UInt8]) { bytes = frame }
    }
    let scope = UUID()
    private var images: [ImageKey:[UInt8]] = [:]
    private var queue = [[UInt8]]()
    private var issued: TimeInterval?
    private var advertised: TimeInterval?
    private var responding = false
    private(set) var completed = false
    private(set) var closed = false
    private(set) var submitted = 0
    var waiting: Bool { advertised != nil && !responding && !closed }

    convenience init() throws {
        try self.init(raster:screenshot(517,257))
    }

    init(raster generated: Raster, report: (String)->Void = { _ in }) throws {
        var original = try generated.encoded(as:"public.tiff")
        if original.count > Transfer.chunkSize {
            do { original = try generated.opaqueTIFF() }
            catch ImageProblem.size {
                report("Image capture output=alphaRequired tiffBytes=\(original.count) limit=\(Transfer.chunkSize)")
                throw ImageProblem.size
            }
            report("Image capture tiff=opaqueRGB")
        }
        // Windows LoadImageA needs a positive height for the tested 24-bit BMP.
        let bitmap = try Bitmap.encode(generated,topDown:false)
        let tiff = original.count, bmp = bitmap.count
        let fits = tiff <= Transfer.chunkSize && bmp <= Transfer.chunkSize
        report("Image capture output=\(fits ? "accepted" : "outputLimit") tiffBytes=\(tiff) bmpBytes=\(bmp) limit=\(Transfer.chunkSize)")
        guard fits else { throw ImageProblem.size }
        images = [.macOriginal:original,.macBitmap:bitmap]
        let payload = try ImageNotice.mac.command(scope:scope)
        queue = [try Fragment(serial:3,message:3,index:0,count:1,payload:payload).encoded()]
    }

    func close() {
        images.removeAll()
        queue.removeAll()
        issued = nil
        closed = true
    }

    func next(at now: TimeInterval) throws -> Packet? {
        guard !closed else { return nil }
        if let issued {
            if now - issued >= 10 { close(); throw OfferFailure.writeTimeout }
            return nil
        }
        if let advertised, waiting && now - advertised >= 20 { close(); throw OfferFailure.expired }
        guard !queue.isEmpty else { return nil }
        issued = now
        submitted += 1
        return Packet(queue.removeFirst())
    }

    func written(bytes: Int, at now: TimeInterval) throws {
        guard !closed, let issued else { throw OfferFailure.invalidState }
        guard now - issued < 10 else { close(); throw OfferFailure.writeTimeout }
        guard bytes == Fragment.frameSize else { close(); throw OfferFailure.shortWrite }
        self.issued = nil
        if advertised == nil { advertised = now }
        else if queue.isEmpty { completed = true; close() }
    }

    // The peer may select only a generated object advertised in this session.
    // Byte comparisons deliberately do not normalize, decode or log peer path strings.
    func receive(_ bytes: UnsafeBufferPointer<UInt8>, at now: TimeInterval, report: (String) -> Void = { _ in }) throws {
        guard !closed else { throw OfferFailure.invalidState }
        do {
            func reject(_ field: String) -> OfferFailure {
                report("Download rejected field=\(field)")
                return .invalidRequest
            }
            guard bytes.count == Fragment.frameSize else { throw reject("frameSize") }
            guard bytes.prefix(20).elementsEqual(bytes.suffix(20)) else { throw reject("headerMirror") }
            func little(_ n: Int) -> UInt32 {
                UInt32(littleEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset:n, as:UInt32.self))
            }
            guard little(0) != 0 else { throw reject("serial") }
            guard little(4) != 0 else { throw reject("message") }
            guard little(8) == 0 else { throw reject("fragmentIndex") }
            guard little(12) == 1 else { throw reject("fragmentCount") }
            guard (1...1024).contains(little(16)) else { throw reject("payloadLength") }
            if [0x0f,0x11].contains(bytes[20]) { throw OfferFailure.cancelled }
            guard bytes[20] == 0x10 else { throw reject("command") }
            guard !responding, let advertised, now >= advertised else { throw OfferFailure.repeated }
            guard now - advertised < 20 else { throw OfferFailure.expired }
            let end = 20 + Int(little(16))
            var pos = 21
            func number(_ n: Int, _ field: String, le: Bool = false) throws -> UInt32 {
                guard pos+n <= end else { throw reject(field + ".truncated") }
                defer { pos += n }
                let raw = bytes[pos..<(pos+n)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                if !le { return raw }
                return n == 4 ? raw.byteSwapped : UInt32(UInt16(raw).byteSwapped)
            }
            let rawSession = try number(4,"session")
            let rawCount = UInt16(try number(2,"fileCount"))
            // 1 and 2 have disjoint representations in BE and LE. Never retry a rejected entry.
            let windows = (1...2).contains(rawCount.byteSwapped)
            let session = windows ? rawSession.byteSwapped : rawSession
            let count = windows ? rawCount.byteSwapped : rawCount
            report("Download sessionBE=\(rawSession) countBE=\(rawCount) sessionLE=\(rawSession.byteSwapped) countLE=\(rawCount.byteSwapped)")
            guard session != 0 else { throw reject("session") }
            guard (1...2).contains(count) else { throw reject("fileCount") }
            var files = [(ImageKey,UInt32)]()
            for i in 0..<count {
                let field = "file[\(i)]"
                let id = try number(4,field+".id",le:windows)
                let size = Int(try number(2,field+".sourceLength",le:windows))
                report("Download \(field) id=\(id)")
                let key = matchEntry(bytes[pos..<end],size:size,little:windows,last:i+1 == count,report:report)
                guard id != 0 else { throw reject(field+".id") }
                guard pos+size <= end else { throw reject(field+".sourceBounds") }
                pos += size
                guard let key else { throw reject(field+".sourceToken") }
                guard !files.contains(where: { $0.0 == key }) else { throw reject(field+".duplicateToken") }
                guard !files.contains(where: { $0.1 == id }) else { throw reject(field+".duplicateID") }
                if !windows {
                    let dest = Int(try number(2,field+".destinationLength"))
                    guard dest <= end-pos else { throw reject(field+".destinationBounds") }
                    guard dest == 0 else { throw reject(field+".destinationNonempty") }
                }
                files.append((key,id))
            }
            guard pos == end else { throw reject("trailingBytes") }
            // Validate the entire batch before returning even the first acknowledgement.
            responding = true
            func be(_ v: UInt32) -> [UInt8] { [24,16,8,0].map { UInt8(truncatingIfNeeded:v >> $0) } }
            var ack = [UInt8](arrayLiteral:0xa1,0x10,0) + be(session)
            ack += [UInt8](repeating:0,count:34-ack.count)
            queue.append(try Fragment(serial:4,message:4,index:0,count:1,payload:ack).encoded())
            var message: UInt32 = 5
            for (key,id) in files {
                guard let data = images.removeValue(forKey:key), data.count <= Transfer.chunkSize else {
                    throw OfferFailure.invalidState
                }
                queue += try Transfer.encode(data,key:key,fileID:id,firstSerial:UInt32(4+queue.count),firstMessage:message)
                message += 1
            }
            queue.append(try Fragment(serial:UInt32(4+queue.count), message:message, index:0,
                                      count:1,payload:[0xa7] + be(session)).encoded())
            images.removeAll()
        } catch {
            close()
            throw error
        }
    }

    // Metadata only. No path strings, byte dumps or allocations sized by peer fields.
    private func matchEntry(_ tail: Slice<UnsafeBufferPointer<UInt8>>, size: Int,
                               little: Bool, last: Bool, report: (String) -> Void) -> ImageKey? {
        func hint(_ raw: Slice<UnsafeBufferPointer<UInt8>>) -> String {
            if raw.isEmpty { return "empty" }
            guard raw.count.isMultiple(of:2) else { return "unknown" }
            var be = 0, le = 0
            for i in stride(from:raw.startIndex,to:raw.endIndex,by:2) {
                if raw[i] == 0 && raw[i+1] != 0 { be += 1 }
                if raw[i] != 0 && raw[i+1] == 0 { le += 1 }
            }
            return be == le ? "unknown" : (be > le ? "UTF16BE" : "UTF16LE")
        }
        let label = little ? "LE" : "BE"
        guard size <= tail.count else {
            report("Download order=\(label) sourceBytes=\(size) available=\(tail.count) truncated")
            return nil
        }
        let src = tail.prefix(size)
        var match = "none"
        var selected: ImageKey?
        for key in ImageNotice.mac.keys {
            let name = key.locator(scope)
            // Observed Windows BMP request: forward slashes and no UTF-16 terminator.
            // Transform only the local capability, never the received reference.
            if little, key == .macBitmap,
               let windows = name.replacingOccurrences(of:"\\",with:"/").data(using:.utf16LittleEndian),
               src.elementsEqual(windows) {
                match = "LE-bitmap-forward-no-nul"
                selected = key
                break
            }
            for (encoding,tag) in [(String.Encoding.utf16BigEndian,"BE"),(.utf16LittleEndian,"LE")] {
                guard let data = name.data(using:encoding) else { continue }
                if src.elementsEqual(data) { match = tag + "-unterminated" }
                let full = data + Data([0,0])
                if src.elementsEqual(full) {
                    match = tag + "-terminated"
                    if encoding == (little ? .utf16LittleEndian : .utf16BigEndian) { selected = key }
                }
                // Only the generated bitmap has this literal prefix. Never trim peer bytes.
                if little, key == .macBitmap, encoding == .utf16LittleEndian,
                   full.starts(with:[47,0,92,0]), src.elementsEqual(full.dropFirst(2)) {
                    match = "LE-bitmap-no-leading-slash"
                    selected = key
                }
            }
        }
        report("Download order=\(label) sourceBytes=\(size) encodingHint=\(hint(src)) token=\(match)")
        if selected == nil {
            report(tokenDifference(src, little:little))
        }
        let rest = tail.dropFirst(size)
        if little {
            report("Download destination=absent remaining=\(rest.count) last=\(last)")
            return selected
        }
        guard rest.count >= 2 else {
            report(rest.isEmpty ? "Download destination=absent" : "Download destination=truncatedLength")
            return selected
        }
        let n = Int(rest.first!) * 256 + Int(rest[rest.startIndex+1])
        let length = n
        let data = rest.dropFirst(2)
        let kind = length <= data.count ? hint(data.prefix(length)) : "truncated"
        report("Download destinationBytes=\(length) encodingHint=\(kind) remaining=\(data.count) last=\(last)")
        return selected
    }
}

// Read only the bounded request slice. The result has no role in selecting an image.
private extension FixedOffer {
    func tokenDifference(_ src: Slice<UnsafeBufferPointer<UInt8>>, little: Bool) -> String {
        let label = "Download diff"
        guard src.count.isMultiple(of:2) else { return label + " layout=oddBytes" }
        func unit(_ index: Int) -> Int {
            let i = src.startIndex + 2 * index
            let a = Int(src[i]), b = Int(src[i+1])
            return little ? a + 256*b : 256*a + b
        }
        func fold(_ c: Int) -> Int { (65...90).contains(c) ? c+32 : c }
        func slash(_ c: Int) -> Bool { c == 47 || c == 92 }
        var end = src.count / 2
        while end > 0 && unit(end-1) == 0 { end -= 1 }
        let zeros = src.count / 2 - end
        let base = label + " trailingNUL=\(zeros)"
        guard !(0..<end).contains(where:{ unit($0) == 0 }) else { return base + " layout=embeddedNUL" }
        guard !(0..<end).contains(where:{ unit($0) > 127 }) else { return base + " layout=nonASCII" }

        // Only compare against local constants. Never construct a string from peer data.
        func compare(_ start: Int, _ expected: String) -> String {
            guard start + expected.utf8.count <= end else { return "short" }
            var exact = true
            for (offset, byte) in expected.utf8.enumerated() {
                let c = unit(start+offset)
                if fold(c) != fold(Int(byte)) { return "different" }
                if c != Int(byte) { exact = false }
            }
            return exact ? "exact" : "caseOnly"
        }
        var start = 0
        while start < end && slash(unit(start)) { start += 1 }
        let leading: String
        switch start {
        case 0: leading = "none"
        case 1: leading = unit(0) == 47 ? "forward" : "back"
        case 2: leading = (unit(0) == 47 ? "forward" : "back") + (unit(1) == 47 ? "Forward" : "Back")
        default: leading = "multiple"
        }
        let marker = compare(start,"KM-")
        let prefix = base + " leading=\(leading) marker=\(marker)"
        guard marker == "exact" || marker == "caseOnly" else { return prefix + " uuid=unknown" }
        let idStart = start + 3
        var sep = idStart
        while sep < end && !slash(unit(sep)) { sep += 1 }
        let uuid = scope.uuidString.replacingOccurrences(of:"-",with:"")
        let status: String
        if sep-idStart != uuid.utf8.count { status = "lengthMismatch" }
        else if !(idStart..<sep).allSatisfy({ (48...57).contains(unit($0)) || (97...102).contains(fold(unit($0))) }) {
            status = "invalidHex"
        } else { status = compare(idStart,uuid) }
        let result = prefix + " uuid=\(status)"
        guard sep < end else { return result + " separator=missing" }
        let direction = unit(sep) == 47 ? "forward" : "back"
        func filename(_ key: ImageKey) -> String {
            let expected = String(key.token.split(separator:"\\").last!)
            guard end-sep-1 == expected.utf8.count else { return "lengthMismatch" }
            return compare(sep+1,expected)
        }
        return result + " separator=\(direction) bitmap=\(filename(.macBitmap)) original=\(filename(.macOriginal))"
    }
}
