import Foundation

// One clock sample per trial. USB callback times and all deadlines stay monotonic.
struct ImageTimeline {
    let start: TimeInterval
    let utcStart: Date

    func stamp(_ time: TimeInterval) -> String {
        let elapsed = Int64(((time - start) * 1000).rounded())
        let utc = Int64((utcStart.timeIntervalSince1970 * 1000).rounded()) + elapsed
        return "utcMs=\(utc) trialMs=\(elapsed)"
    }
}

// Serial Pipe 1 writes. Pipe 2 accepts at most one bounded virtual download batch.
final class FixedImageLink {
    private let timeline: ImageTimeline
    private let status: () -> Int32
    private var offer: FixedOffer?
    private var pending: OperationSlot?
    static let observation: TimeInterval = 120
    static let pasteReady = "IMAGE_PASTE_READY seconds=\(Int(observation))"
    private(set) var finished: TimeInterval?
    private var sendingFinish = false
    private var observedFrames = 0

    // Called before OperationSlot clears the buffer. Retain only numeric metadata and allowlisted labels.
    static func classify(_ bytes: UnsafeBufferPointer<UInt8>) -> (result: UInt8?, summary: String) {
        let frame = LoginProbe.classify(bytes)
        guard bytes.count == Fragment.frameSize, bytes.prefix(20).elementsEqual(bytes.suffix(20)) else { return frame }
        func le(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: UnsafeRawBufferPointer(bytes).loadUnaligned(fromByteOffset:offset,as:UInt32.self))
        }
        let length = le(16)
        guard le(0) != 0, le(4) != 0, le(8) == 0, le(12) == 1,
              length > 0, length <= Fragment.capacity else { return frame }
        var detail = frame.summary
        switch bytes[20] {
        case 0xa1:
            guard length >= 3 else { return (nil,detail + " response=truncated") }
            detail += " result=\(bytes[22])"
            if length >= 11 {
                detail += String(format:" sessionLE=%u errorLE=0x%08X",le(23),le(27))
            } else { detail += " error=unavailable" }
        case 0x0f,0x11: detail += " kind=cancel"
        case 0x10,0x0b: detail += " kind=download"
        case 0x39:
            let payload = UnsafeBufferPointer(rebasing:bytes[20..<(20 + Int(length))])
            detail += " kind=XML label=" + FixedImageXML.summary(payload)
        case 0xa7: detail += " kind=downloadFinished"
        case 0x02: detail += " kind=logout"
        default: break
        }
        return (frame.result,detail)
    }

    func observe(_ slot: OperationSlot, now: TimeInterval, report: (String) -> Void) {
        let arrival = slot.callbackTime ?? now
        // Both callbacks can arrive in one poll, before step consumes the final write.
        let start = finished ?? (sendingFinish && pending?.result?.0 == 0 &&
            pending?.result?.1 == Fragment.frameSize ? pending?.callbackTime : nil)
        let phase: String
        if let start, arrival >= start {
            guard arrival - start < Self.observation else { return }
            observedFrames += 1
            phase = "post elapsedMs=\(Int(((arrival-start)*1000).rounded()))"
            slot.discardFrame()
        } else { phase = "transfer" }
        report("Image IN phase=\(phase) \(timeline.stamp(arrival)) " + (slot.frameSummary ?? "incomplete"))
    }

    var syncSequence: ClipboardSequence?
    private var prepared: FixedOffer?

    init(status: @escaping () -> Int32, timeline: ImageTimeline, prepared: FixedOffer? = nil) {
        self.prepared = prepared
        self.status = status
        self.timeline = timeline
    }

    func step(_ link: Transport, incoming: OperationSlot?, ready: Bool,
              report: (String) -> Void) throws -> Bool {
        if let finished {
            guard link.now - finished >= Self.observation else { return false }
            report("Image observation complete seconds=\(Int(Self.observation)) frames=\(observedFrames) \(timeline.stamp(link.now)) Windows paste unverified.")
            return true
        }
        if offer == nil && ready {
            try link.ensureVendorStopped()
            offer = try prepared ?? FixedOffer()
            prepared = nil
        }
        guard let offer else { return false }
        if let slot = pending, let (_,count) = slot.result {
            try slot.check()
            let completedAt = slot.callbackTime ?? link.now
            try offer.written(bytes:count, at:completedAt)
            if offer.completed { finished = completedAt }
            pending = nil
            let event = offer.completed ? "finalWrite" : (offer.submitted == 1 ? "notice" : "write")
            report("Image write completed frame=\(offer.submitted) event=\(event) \(timeline.stamp(completedAt))")
        }
        if offer.completed {
            if syncSequence != nil { return true }
            // Deliver the cue through a pipe immediately, even when stdout is block-buffered.
            report(Self.pasteReady)
            fflush(stdout)
            return false
        }
        if let slot = incoming, slot.downloadReady {
            defer { slot.discardFrame() }
            report("Download control id=\(slot.buffer[20])")
            try offer.receive(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity), at:slot.callbackTime ?? link.now, report:report)
            report("Validated image request")
        }
        if let packet = try offer.next(at:link.now) {
            guard pending == nil else { throw OfferFailure.invalidState }
            let rc = status()
            guard rc == 0 else { throw TrialError.usb("pipe 1 image",rc) }
            let slot = try OperationSlot(imageTrialFrame:packet)
            syncSequence?.stamp(slot)
            try link.submit(slot)
            pending = slot
            let frame = packet.bytes
            let first = frame[8..<12].allSatisfy { $0 == 0 }
            sendingFinish = first && frame[20] == 0xa7
            let label = first ? "command=\(frame[20])" : "continuation"
            report("Image OUT \(label) frame=\(offer.submitted)")
        }
        return false
    }

    func finish(_ link: Transport) {
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        prepared?.close()
        prepared = nil
        offer?.close()
        offer = nil
    }
}
