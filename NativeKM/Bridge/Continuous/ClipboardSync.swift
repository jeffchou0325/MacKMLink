import Foundation
import CryptoKit

protocol ImageClipboardPort: TextPort {
    func currentImage() throws -> Raster
    func replaceImage(_ tiff: Data, ifRevision: Int) throws -> UInt64
}

// Assign wire numbers at the single Pipe 1 submission point of each codec.
// The login exchange owns 1 and 2. Continuations advance serial only.
final class ClipboardSequence {
    private var serial: UInt32 = 3
    private var message: UInt32 = 3

    func requireRoom(for count: Int) throws {
        guard count <= Int(UInt32.max - serial), count <= Int(UInt32.max - message)
        else { throw FileStop.sequence }
    }

    func stamp(_ slot: OperationSlot) {
        precondition(slot.pipe == 1 && slot.capacity == Fragment.frameSize)
        let bytes = UnsafeMutableRawBufferPointer(start:slot.buffer,count:slot.capacity)
        for offset in [0,slot.capacity-20] {
            bytes.storeBytes(of:serial.littleEndian,toByteOffset:offset,as:UInt32.self)
            bytes.storeBytes(of:message.littleEndian,toByteOffset:offset+4,as:UInt32.self)
        }
        let i = UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:8,as:UInt32.self))
        let n = UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:12,as:UInt32.self))
        serial &+= 1
        if i+1 == n { message &+= 1 }
    }
}

// Owned by the monitor thread. At most one file offer or download can be active.
final class ClipboardImages {
    private let port: ImageClipboardPort
    private let status: () -> Int32
    private let control: () -> SyncControl
    let sequence = ClipboardSequence()
    private var offeredRevision: UInt64?
    private var sender: FixedImageLink?
    private var receiver: ReverseImageLink?
    private var started: TimeInterval = 0
    private var key: SymmetricKey?
    private var last: HMAC<SHA256>.MAC?
    private var superseded = false
    var busy: Bool { sender != nil || receiver != nil }
    private(set) var sent = 0, applied = 0, duplicates = 0, conflicts = 0, skipped = 0

    init(port: ImageClipboardPort, status: @escaping () -> Int32, control: @escaping () -> SyncControl) {
        self.port = port
        self.status = status
        self.control = control
    }

    func reset() {
        key = nil
        last = nil
    }

    private func fingerprint(_ image: Raster) -> HMAC<SHA256>.MAC {
        if key == nil { key = SymmetricKey(size:.bits256) }
        var mac = HMAC<SHA256>(key:key!)
        mac.update(data:Data("\(image.width)x\(image.height):".utf8))
        mac.update(data:Data(image.rgba))
        return mac.finalize()
    }

    func offerLocal(revision: UInt64, on link: Transport) {
        guard revision == port.revision else { conflicts += 1; return }
        let raster: Raster
        do { raster = try port.currentImage() }
        catch { skipped += 1; reset(); return }
        let digest = fingerprint(raster)
        guard digest != last else { duplicates += 1; return }
        let offer: FixedOffer
        do { offer = try FixedOffer(raster:raster) }
        catch { skipped += 1; return }
        guard control() == .enabled, revision == port.revision else {
            offer.close()
            conflicts += 1
            return
        }
        last = digest
        started = link.now
        let image = FixedImageLink(status:status,timeline:ImageTimeline(start:started,utcStart:Date()),prepared:offer)
        image.syncSequence = sequence
        offeredRevision = revision
        sender = image
    }

    // Diagnostic only. Never log the peer's XML, command parameters or decoded values.
    func busySummary(_ slot: OperationSlot) -> String {
        let direction = sender == nil ? "receiving" : "sending"
        let prefix = "Sync IN route=imageBusy image=\(direction) kind="
        let raw = Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))
        guard let f = try? Fragment.parse(raw), f.index == 0, f.count == 1,
              f.payload.count <= 8197 else { return prefix + "unknown" }
        if (try? PlainText.decode(raw)) != nil { return prefix + "text" }
        if let fields = try? ImageNotice.fields(f.payload,limit:1044),
           fields["CB_Format_Type"] == "CB_Format_DIB" { return prefix + "imageNotice" }
        let command = f.payload.withUnsafeBufferPointer(FixedImageXML.summary).split(separator:" ").first
        switch command {
        case "Cmd_Transfer_Clipboard": return prefix + "otherClipboard"
        case "Cmd_Check_Bridge_Block_Status", "Cmd_Replay_Bridge_Block_Status",
             "Cmd_Delete_Src_Temp_File": return prefix + "control"
        default: return prefix + "unknown"
        }
    }

    // Only a valid single-frame DIB notice can start an image request. The
    // receiver still verifies the actual pair of references before submitting.
    func beginIfImage(_ slot: OperationSlot, endpoint: SyncEndpoint, canStart: Bool, on link: Transport) -> Bool {
        guard slot.buffer[20] == 0x39,
              let f = try? Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))),
              f.index == 0, f.count == 1, f.payload.count <= 8197,
              let fields = try? ImageNotice.fields(f.payload,limit:1044),
              fields["CB_Format_Type"] == "CB_Format_DIB" else { return false }
        let revision = port.revision
        guard canStart, revision == endpoint.observed else { conflicts += 1; return true }
        let rx = ReverseImageLink(status:status,currentRevision:{ [port] in Int(port.revision) })
        started = link.now
        rx.armSync(at:slot.callbackTime ?? started,revision:Int(revision),sequence:sequence)
        receiver = rx
        superseded = false
        return true
    }

    func advance(_ link: Transport, incoming: OperationSlot?, endpoint: SyncEndpoint) throws {
        guard link.now-started < 60 else { throw OfferFailure.expired }
        let slot = incoming?.receivedGeneration == endpoint.generation ? incoming : nil
        defer { slot?.discardFrame() }
        if let sender {
            // Drop a superseded snapshot before its first notice. Once advertised,
            // finish only that immutable offer, then sample the newest local revision.
            if let offeredRevision, offeredRevision != port.revision {
                sender.finish(link)
                self.sender = nil
                self.offeredRevision = nil
                conflicts += 1
                reset()
                return
            }
            offeredRevision = nil
            if let slot, slot.buffer[20] == 0x39 { conflicts += 1 }
            if try sender.step(link,incoming:slot,ready:true,report:{ _ in }) {
                sender.finish(link)
                self.sender = nil
                sent += 1
            }
            return
        }
        guard let receiver else { return }
        // A new remote copy while downloading invalidates the older image.
        var frame = slot
        if let slot, receiver.hasRequested, slot.buffer[20] == 0x39,
           (8..<12).allSatisfy({ slot.buffer[$0] == 0 }),
           let f = try? Fragment.parse(Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))),
           f.payload.withUnsafeBufferPointer(FixedImageXML.summary).hasPrefix("Cmd_Transfer_Clipboard") {
            superseded = true
            frame = nil
        }
        frame?.reverseImageRead = true
        let done: Bool
        do { done = try receiver.step(link,incoming:frame,ready:false,report:{ _ in }) }
        catch ReceiveImageError.blockedReference { skipped += 1; clear(link); return }
        catch ReceiveImageError.malformedNotice { skipped += 1; clear(link); return }
        if !receiver.hasRequested { skipped += 1; clear(link); return }
        guard done, let raster = receiver.decoded else { return }
        defer { clear(link) }
        guard !superseded, control() == .enabled, port.revision == endpoint.observed else {
            conflicts += 1
            return
        }
        let digest = fingerprint(raster)
        guard digest != last else { duplicates += 1; return }
        do {
            try receiver.publish { tiff, revision in
                guard control() == .enabled else { throw ReceiveImageError.clipboardChanged }
                try link.ensureVendorStopped()
                let next = try port.replaceImage(tiff,ifRevision:revision)
                endpoint.observeImageWrite(next)
                last = digest
                applied += 1
            }
        } catch ReceiveImageError.clipboardChanged { conflicts += 1 }
    }

    private func clear(_ link: Transport) {
        receiver?.finish(link)
        receiver = nil
    }

    func finish(_ link: Transport, report: (String)->Void) {
        sender?.finish(link)
        sender = nil
        clear(link)
        reset()
        report("Clipboard images sent=\(sent) applied=\(applied) duplicates=\(duplicates) conflicts=\(conflicts) skipped=\(skipped)")
    }
}
