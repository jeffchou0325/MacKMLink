import Foundation

// The session still stops at the watchdog deadline. Only the local write is known.
enum PostSendTimeout: String, Error {
    case receiveGap, writeTimeout
    static let exitStatus: Int32 = 20
}

// One immutable offer per trial. Only the local chooser can supply a live selection.
final class SampleFileLink {
    struct Packet {
        let bytes: [UInt8]
        fileprivate init(_ bytes: [UInt8]) { self.bytes = bytes }
    }
    struct SelectedPacket {
        let bytes: [UInt8]

        static func matchesPayload(_ payload: [UInt8], first: Bool, expected: [UInt8]) -> Bool {
            let offset = first ? 17 : 0
            guard !expected.isEmpty, payload.count >= offset,
                  payload.count - offset == expected.count else { return false }
            // The header is checked separately. Compare the entire nonempty snapshot range.
            return payload.withUnsafeBytes { source in
                expected.withUnsafeBytes { snapshot in
                    memcmp(source.baseAddress!.advanced(by:offset), snapshot.baseAddress!, snapshot.count) == 0
                }
            }
        }

        fileprivate init(_ bytes: [UInt8], file: SelectedFile, ordinal: Int) throws {
            let part = try Fragment.parse(bytes)
            let layout = FileLayout(size:file.size)
            guard part.serial == 3+ordinal else { throw TrialError.unexpectedLayout }
            let p = part.payload
            switch ordinal {
            case 0:
                let (_,size) = try FileNotice.decode(bytes,expectedName:file.name)
                guard size == file.size else { throw TrialError.unexpectedLayout }
            case 1:
                guard part.message == 4, part.count == 1, p.count == 34, p.starts(with:[161,16,0])
                else { throw TrialError.unexpectedLayout }
            case 2..<(2+layout.frames):
                let frame = ordinal-2, block = frame/FileLayout.fullFrames
                let index = frame%FileLayout.fullFrames
                let expected = try file.read(layout.range(frame))
                guard part.message == 5+block, part.count == layout.pieces(block), part.index == index,
                      index != 0 || (p.count >= 17 && p[0] == 163 &&
                        p[5..<9].elementsEqual(be32(UInt32(layout.blocks))) &&
                        p[9..<13].elementsEqual(be32(UInt32(block+1))) &&
                        p[13..<17].elementsEqual(be32(UInt32(layout.length(block))))),
                      Self.matchesPayload(p,first:index == 0,expected:expected)
                else { throw TrialError.unexpectedLayout }
            case 2+layout.frames:
                guard part.message == 5+layout.blocks, part.count == 1, p.count == 5, p[0] == 167
                else { throw TrialError.unexpectedLayout }
            default: throw TrialError.unexpectedLayout
            }
            self.bytes = bytes
        }
    }
    static let selectedCue = "FILE_PASTE_READY seconds=120"
    static let cue = "SAMPLE_PASTE_READY seconds=120"
    static let limit: TimeInterval = 180
    private let status: () -> Int32
    private let frameGuard: () throws -> Void
    private let offer: TextFileOffer
    private let selected: SelectedFile?
    private var sendingFinish = false
    private var label: String { selected == nil ? "Sample" : "Selected file" }
    var syncSequence: ClipboardSequence?
    var writeInFlight: Bool { pending != nil }
    private var pending: OperationSlot?
    private var submitted: TimeInterval = 0
    private var notice: TimeInterval?
    private var completed: TimeInterval?
    private var accepted = false
    var transferring: Bool { selected != nil && accepted }
    private var writes = 0
    private var completedBytes = 0
    var localWriteComplete: Bool {
        guard let selected else { return false }
        return completed != nil && completedBytes == selected.size
    }

    private var finishSubmit: TimeInterval?
    private var lastPipe2: TimeInterval?
    private var rxBeforeFinish: TimeInterval?
    private var firstRx: TimeInterval?
    private var firstTx: TimeInterval?

    // Called after validation, including the poll that accepts the finish frame.
    func observeCallbacks(data: TimeInterval?, rx: TimeInterval?, tx: TimeInterval?) {
        if let data { lastPipe2 = data }
        if let rx {
            if let completed, rx > completed {
                if firstRx == nil { firstRx = rx }
            } else { rxBeforeFinish = rx }
        }
        guard let completed else { return }
        if firstTx == nil, let tx, tx > completed { firstTx = tx }
    }

    func reportResult(heartbeat: String, start: TimeInterval, report: (String) -> Void) {
        guard selected != nil else { return }
        func ms(_ time: TimeInterval?, from origin: TimeInterval?) -> String {
            guard let time, let origin else { return "none" }
            return String(Int(((time-origin)*1000).rounded()))
        }
        if let finishSubmit {
            // Use the watchdog's rounded trial clock, without modifying either timer.
            let remaining = completed.flatMap { end in rxBeforeFinish.map { last in
                HeartbeatWatch.limit - Int(((end-start)*1000).rounded()) + Int(((last-start)*1000).rounded())
            }}
            report("Selected file timing lastDataMs=\(ms(lastDataWrite,from:start)) finishSubmitMs=\(ms(finishSubmit,from:start))" +
                   " finishCallbackMs=\(ms(completed,from:start)) finishWriteMs=\(ms(completed,from:finishSubmit))" +
                   " rxRemainingMs=\(remaining.map(String.init) ?? "none")" +
                   " lastPipe2Ms=\(ms(lastPipe2,from:start)) firstRxMs=\(ms(firstRx,from:start)) firstTxMs=\(ms(firstTx,from:start))" +
                   " rxAfterFinishMs=\(ms(firstRx,from:completed)) txAfterFinishMs=\(ms(firstTx,from:completed))")
        }
        let state = localWriteComplete ? "complete" : "incomplete"
        report("Selected file result macWrite=\(state) completedBytes=\(completedBytes) windowsPaste=unverified heartbeat=\(heartbeat)")
    }
    // Scheduling only. Never feed local writes into HeartbeatWatch.
    private var lastFileActivityMs: Int?
    private var nextBeatCheckMs = 0

    func allowsHeartbeat(at ms: Int) -> Bool {
        guard let lastFileActivityMs, completed == nil else { return true }
        guard ms >= nextBeatCheckMs else { return false }
        // The next block may already be in flight when the previous activity ages out.
        if pending != nil || ms - lastFileActivityMs < 400 {
            nextBeatCheckMs = ms + 20
            return false
        }
        return true
    }

    private var lastDataWrite: TimeInterval?
    private var blockStart: TimeInterval?, blockEnd: TimeInterval?
    private var gapStartMs: Int?
    enum GapPolicy { case standard, legacySimulation }
    private let gapPolicy: GapPolicy
    private var lastPauseMs: Int?
    private static let pauseLimitMs = 2200

    func pauseRemainingMs(at ms: Int) -> Int? {
        guard let start = lastPauseMs, gapStartMs == start else { return nil }
        return max(0,Self.pauseLimitMs - (ms-start))
    }
    // Let the periodic check use the beginning of a block gap.
    // It never replaces the independent check before the next frame.
    func canRunPeriodicCheck(at ms: Int) -> Bool {
        guard let boundary = gapStartMs else { return false }
        return (0...30).contains(ms - boundary)
    }
    private var guardSeconds: TimeInterval = 0
    private var maxFrameMs = 0, maxPrepareMs = 0
    private var usbStart: TimeInterval = 0

    // File payload only. The USB callback cannot establish Windows filesystem progress.
    func progress(_ event: String, now: TimeInterval, start: TimeInterval, watch: HeartbeatWatch,
                  beatSubmitted: Int?, report: (String)->Void) {
        guard let selected, accepted else { return }
        func ms(_ t: TimeInterval) -> Int { Int(((t-start)*1000).rounded()) }
        let at = ms(now)
        let layout = FileLayout(size:selected.size)
        let frame = writes-3 // notice and ack precede zero-based data frames
        let isData = frame >= 0 && frame < layout.frames
        let phase = frame < 0 ? "ack" : isData ? "data" : "finish"
        let position: String
        if isData {
            let block = frame/FileLayout.fullFrames
            position = "block=\(block+1) blocks=\(layout.blocks) part=\(frame%FileLayout.fullFrames+1) parts=\(layout.pieces(block))"
        } else { position = "blocks=\(layout.blocks)" }
        let queued = isData ? layout.range(frame).upperBound : completedBytes
        let state: String
        if let pending {
            let age = ms(pending.callbackTime ?? now)-ms(usbStart)
            if let (rc,n) = pending.result {
                state = "callback rc=\(rc) length=\(n) ageMs=\(age)"
            } else { state = "waiting ageMs=\(age)" }
        } else { state = "idle" }
        let idle = lastDataWrite.map { String(at-ms($0)) } ?? "none"
        let duration = blockStart.map { String(ms(blockEnd ?? now)-ms($0)) } ?? "none"
        report("Selected file progress event=\(event) atMs=\(at) phase=\(phase) \(position)" +
               " queuedBytes=\(queued) completedBytes=\(completedBytes) pipe1=\(state)" +
               " dataGapMs=\(idle) blockMs=\(duration) maxFrameMs=\(maxFrameMs) maxPrepareMs=\(maxPrepareMs) " +
               "blockGuardMs=\(Int((guardSeconds*1000).rounded())) " +
               watch.fileTiming(at:at,submitted:beatSubmitted))
    }

    init(status: @escaping () -> Int32, selected: SelectedFile? = nil, gapPolicy: GapPolicy = .standard,
         frameGuard: @escaping () throws -> Void) {
        self.gapPolicy = gapPolicy
        self.frameGuard = frameGuard
        self.status = status
        self.selected = selected
        offer = selected.map { TextFileOffer(selected:$0) } ?? TextFileOffer(.small)
    }

    func finish(_ link: Transport) {
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        offer.stop()
    }

    func step(_ link: Transport, incoming: OperationSlot?, ready: Bool,
              start: TimeInterval, watch: HeartbeatWatch, beatSubmitted: Int?,
              report: (String) -> Void) throws -> Bool {
        let now = link.now
        defer { if incoming?.result != nil { incoming?.discardFrame() } }
        if let (_,size) = incoming?.result, size != Fragment.frameSize { throw TrialError.shortTransfer }
        var justAdvertised = false
        if let slot = pending {
            guard (slot.callbackTime ?? now) - submitted < 10 else { throw TrialError.timeout }
            if slot.result != nil {
                try slot.check()
                pending = nil
                let time = slot.callbackTime ?? now
                if let selected, selected.size > Transfer.chunkSize, !sendingFinish {
                    // Include the offer and acknowledgement before the first payload callback.
                    lastFileActivityMs = Int(((time-start)*1000).rounded())
                }
                if writes == 1 {
                    notice = time
                    justAdvertised = true
                } else if sendingFinish {
                    completed = time
                    report("\(label) finalWrite bytes=\(selected?.size ?? 26) Windows paste unverified.")
                    fflush(stdout)
                } else if let selected, writes >= 3 {
                    let layout = FileLayout(size:selected.size)
                    let frame = writes-3
                    completedBytes = layout.range(frame).upperBound
                    lastDataWrite = time
                    maxFrameMs = max(maxFrameMs,Int(((time-usbStart)*1000).rounded()))
                    if frame%FileLayout.fullFrames+1 == layout.pieces(frame/FileLayout.fullFrames) {
                        blockEnd = time
                        if completedBytes < selected.size {
                            let boundary = Int(((now-start)*1000).rounded())
                            gapStartMs = boundary
                            if gapPolicy == .standard {
                                // One attempt per stall. A local data write cannot rearm it.
                                if let prior = lastPauseMs, watch.fileBeats(after:prior) == (true,true) {
                                    lastPauseMs = nil
                                }
                                let age = watch.fileStallMs(at:boundary,submitted:beatSubmitted)
                                if lastPauseMs == nil && age >= 6000 {
                                    lastPauseMs = boundary
                                    report("Selected file pause start afterBlock=\(completedBytes/Transfer.chunkSize) stallMs=\(age)")
                                }
                            }
                        }
                        progress("blockComplete",now:now,start:start,watch:watch,beatSubmitted:beatSubmitted,report:report)
                    }
                }
            }
        }
        if let input = incoming, input.downloadReady {
            guard let notice, let arrival = input.callbackTime, arrival >= notice,
                  arrival - notice < 120 else { throw FileStop.expired }
            let frame = Array(UnsafeBufferPointer(start:input.buffer,count:input.capacity))
            let part = try Fragment.parse(frame)
            report("\(label) control command=\(part.payload[0]) bytes=\(part.payload.count)")
            try offer.receive(frame, at: Int(arrival * 1000))
            accepted = true
            report("\(label) request validated")
        }
        // Do not prompt if a malformed request or cancellation arrived with the notice callback.
        if justAdvertised {
            report(selected == nil ? Self.cue : Self.selectedCue)
            fflush(stdout)
        }
        if let completed { return now - completed >= 5 }
        if let notice, !accepted && now - notice >= 120 { throw FileStop.expired }
        guard pending == nil, (writes == 0 ? ready : accepted) else { return false }
        // Yield only the file writer. Monitor continues polling and handling both
        // heartbeat pipes, vendor rechecks, inbound cancellations and deadlines.
        if let boundary = gapStartMs {
            let elapsed = Int(((now-start)*1000).rounded()) - boundary
            let beats = watch.fileBeats(after:boundary)
            if lastPauseMs == boundary {
                // Keep polling the normal monitor. The cap includes the ordinary gap.
                guard (beats.rx && beats.tx) || elapsed >= Self.pauseLimitMs else { return false }
            }
            // Reserve the first gap for a new heartbeat. Only shorten later gaps
            // while a write from before this boundary is still outstanding.
            let priorBeatPending = completedBytes > Transfer.chunkSize &&
                (beatSubmitted.map { $0 < boundary } ?? false)
            // A second write cannot be queued while the first is outstanding.
            // Still poll for cancellation and recovery before sending the next block.
            let stalled = priorBeatPending && watch.fileWarnings == (true,true) &&
                (beatSubmitted.map { boundary - $0 >= HeartbeatWatch.warning } ?? false)
            guard elapsed >= (stalled ? 20 : 100) && (priorBeatPending || (beats.rx && beats.tx) || elapsed >= 500)
            else { return false }
            if lastPauseMs == boundary {
                report("Selected file pause end waitMs=\(elapsed) rx=\(beats.rx) tx=\(beats.tx)")
            }
            gapStartMs = nil
            report("Selected file gap afterBlock=\(completedBytes/Transfer.chunkSize) waitMs=\(elapsed) rx=\(beats.rx) tx=\(beats.tx)")
        }
        let guardStart = link.now
        try frameGuard()
        let guardDuration = link.now-guardStart
        let rc = status()
        guard rc == 0 else { throw TrialError.usb("pipe 1 sample",rc) }
        let ms = Int(now * 1000)
        let bytes = try writes == 0 ? offer.advertise(at: ms, lifetimeMS: 180000) : offer.next(at: ms)
        let slot: OperationSlot
        if let selected {
            slot = try OperationSlot(selected:SelectedPacket(bytes,file:selected,ordinal:writes))
        } else {
            slot = try OperationSlot(sample:Packet(bytes))
        }
        sendingFinish = offer.cleared
        usbStart = link.now
        syncSequence?.stamp(slot)
        try link.submit(slot)
        if sendingFinish { finishSubmit = usbStart }
        pending = slot
        submitted = now
        writes += 1
        if selected != nil && writes >= 3 && !sendingFinish {
            let first = (writes-3)%FileLayout.fullFrames == 0
            if first {
                blockStart = now
                blockEnd = nil
                maxFrameMs = 0
                maxPrepareMs = 0
                guardSeconds = 0
            }
            guardSeconds += guardDuration
            maxPrepareMs = max(maxPrepareMs,Int(((usbStart-now)*1000).rounded()))
            if first {
                progress("blockStart",now:link.now,start:start,watch:watch,beatSubmitted:beatSubmitted,report:report)
            }
        }
        return false
    }
}
