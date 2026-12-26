import Foundation

private enum SampleScenario: CaseIterable {
    case immediate, latePaste, noPaste, traversal, extra, replay, cancelled, partial, stalled, refused, badNoticeWrite, badFinish
}

private enum FileFault: CaseIterable {
    case healthy, guardDelay, bothStalled, beatsStalled, beatsPending, dataStalled, dataShort, recovered
}

private enum GapCase: CaseIterable { case needsIdle, silent, cancelDuringGap }

private enum PendingBeatCase: CaseIterable { case afterFinish, permanent, writeStalled, recover, cancelSecond }

private enum PauseCase: CaseIterable {
    case original, idle, slowRecovery, silent, onlyRx, onlyTx, cancel, vendor, deadline
}

private final class SamplePeer: Transport {
    var pauseCase: PauseCase?
    private(set) var verifiedBytes = 0
    private var receivedCount: Int { pauseCase == nil ? received.count : verifiedBytes }
    var pendingBeatCase: PendingBeatCase?
    var cancelFastGap = false
    var recoveryDelayMS: Int?
    var gapWriteAges = [Int]()
    var periodicCost = 0
    var rejectGapCheck = false
    var periodicStarts = [Int]()
    var gapChecks = 0
    var firstDataMS: Int?
    var gapCase: GapCase?
    // Hypothesis only: a heartbeat submitted during a payload write wedges both heartbeat pipes.
    var latchOverlap = false
    var overlap = false
    var activityAges = [Int]()
    private var retryMS = 0

    func activityAllowsBeat(recheckMS: Int) -> Bool {
        guard let lastDataMS, finished == nil else { return true }
        let now = base.beats.ms
        guard now >= retryMS else { return false }
        if now - lastDataMS < 400 {
            retryMS = now + recheckMS
            return false
        }
        return true
    }
    private var lastDataMS: Int?
    private var nextBlockAt: Int?
    var observedGaps = [Int]()
    var alignReceive = false
    var fault = FileFault.healthy
    var boundaryMS: Int?
    var submittedMS = 0
    let base: DuplexMock
    let mode: SampleScenario
    var now: TimeInterval { base.now }
    var expected: SelectedFile?
    var received = [UInt8]()
    var pending: OperationSlot?
    var request = [UInt8]()
    var writes = 0, reads = 0, frameChecks = 0
    func checkFrame() throws {
        precondition(frameChecks == writes, "duplicate file check")
        frameChecks += 1
        try ensureVendorStopped()
    }
    var advertised: TimeInterval?
    var finished: TimeInterval?
    var cancelled = false

    init(_ mode: SampleScenario) throws {
        self.mode = mode
        base = try DuplexMock(.windows60,realtime:false,peerFirst:true)
        base.beats.horizon = 200000
    }

    func layout() throws -> [Pipe] { try base.layout() }
    func ensureVendorStopped() throws {
        try base.ensureVendorStopped()
        if periodicCost > 0 && frameChecks == writes && writes >= 3 && finished == nil {
            periodicStarts.append(base.beats.ms)
            if let nextBlockAt {
                gapChecks += 1
                if rejectGapCheck || (pauseCase == .vendor && base.beats.ms - nextBlockAt >= 600) {
                    throw TrialError.vendorActive
                }
            }
            base.beats.ms += periodicCost
        }
        if fault == .guardDelay && writes >= 2 { base.beats.ms += 64 }
    }
    func cancel(_ pipe: UInt8) {
        if pipe == 1 && pending != nil { pending = nil; cancelled = true }
        else { base.cancel(pipe) }
    }

    func submit(_ slot: OperationSlot) throws {
        if slot.pipe == 3 && writes >= 3 && finished == nil && alignReceive {
            precondition(pending == nil, "new heartbeat during a slow file write")
        }
        if slot.pipe == 3, writes >= 3, finished == nil, gapCase != nil {
            if pending != nil { overlap = true }
            activityAges.append(base.beats.ms - (lastDataMS ?? submittedMS))
        }
        guard slot.pipe == 1 && base.sent == 2 else { try base.submit(slot); return }
        precondition(frameChecks == writes+1,"file frame submitted without fresh check")
        precondition(pending == nil && base.received == 3)
        let wire = Array(UnsafeBufferPointer(start:slot.buffer,count:slot.capacity))
        let frame = try Fragment.parse(wire)
        precondition(frame.serial == 3+writes && (writes >= 2 || (frame.message == frame.serial && frame.count == 1)))
        if gapCase != nil, let ended = nextBlockAt {
            gapWriteAges.append(ended - base.beats.lastWrite)
            observedGaps.append(base.beats.ms-ended)
            nextBlockAt = nil
        }
        let p = frame.payload
        let size = expected?.size ?? 26
        let layout = FileLayout(size:size)
        switch writes {
        case 0:
            let (name,length) = try FileNotice.decode(wire,expectedName:expected?.name ?? "Sample.txt")
            precondition(size == length)
            let ref = name.replacingOccurrences(of:"\\",with:"/")
            var bytes = Array(ref.data(using:.utf16LittleEndian)!)
            if mode == .traversal { bytes[4...9] = [46,0,46,0,47,0] }
            request = [16,4,3,2,1,1,0,8,7,6,5,UInt8(truncatingIfNeeded:bytes.count),UInt8(bytes.count >> 8)] + bytes
            if mode == .extra { request += [2,0,65,0] }
        case 1:
            precondition(reads == 1 && p == [161,16,0,1,2,3,4] + [UInt8](repeating:0,count:27))
        case 2..<(2+layout.frames):
            let block = receivedCount / Transfer.chunkSize
            let within = receivedCount % Transfer.chunkSize
            let index = within == 0 ? 0 : (within+17)/Fragment.capacity
            precondition(frame.message == 5+block && frame.index == index && frame.count == layout.pieces(block))
            if frame.index == 0 {
                var header: [UInt8] = [163,5,6,7,8] + be32(UInt32(layout.blocks))
                header += be32(UInt32(block+1)) + be32(UInt32(layout.length(block)))
                precondition(p.starts(with:header))
            }
            if pauseCase != nil, let expected {
                // Check the entire 524 MiB fixture incrementally instead of retaining it twice.
                let bytes = Array(p.dropFirst(index == 0 ? 17 : 0))
                let end = verifiedBytes + bytes.count
                let original = try expected.read(verifiedBytes..<end)
                precondition(!bytes.isEmpty && bytes == original)
                verifiedBytes = end
            } else if index == 0 {
                received += p.dropFirst(17)
            } else { received += p }
        case 2+layout.frames:
            precondition(frame.message == 5+layout.blocks && p == [167,1,2,3,4])
            if pauseCase != nil {
                precondition(verifiedBytes == size)
            } else {
                let original = try expected?.read(0..<size)
                precondition(received == (original ?? Array("NativeKM 中文 🙂 e\u{301}\r\n".utf8)))
            }
        default: fatalError("extra sample write")
        }
        writes += 1
        submittedMS = base.beats.ms
        if writes == 3 { firstDataMS = submittedMS }
        if fault != .healthy && writes == 3 + 2*FileLayout.fullFrames {
            precondition(received.count == 16*1024*1024+Fragment.capacity-17)
            boundaryMS = submittedMS
        }
        pending = slot
    }

    // The peer only sees Pipe 1 idle time, never the sender's pause state.
    private func pollPausePeer(_ scenario: PauseCase, maxWaitMs: Int) {
        let frameCost = scenario == .deadline ? 250 : 10
        base.beats.ms += pending == nil ? maxWaitMs : frameCost
        let ms = base.beats.ms
        let idle = pending == nil ? ms - (lastDataMS ?? ms) : 0
        let delay = scenario == .slowRecovery ? 2100 : 1700
        if scenario != .silent && scenario != .onlyTx && idle >= delay && ms >= base.beats.nextIn,
           let rx = base.beats.pending.removeValue(forKey:4) {
            rx.buffer[0] = 1
            rx.callbackTime = now
            rx.result = (0,rx.capacity)
            base.beats.nextIn = ms + 200
        }
        // The first OUT completed in the observed 66-block run.
        if activityAges.count == 1 || (scenario != .silent && scenario != .onlyRx && idle >= delay-200),
           let tx = base.beats.pending.removeValue(forKey:3) {
            tx.callbackTime = now
            tx.result = (0,tx.capacity)
        }
    }

    func poll() { poll(maxWaitMs:20) }

    func poll(maxWaitMs: Int) {
        // Freeze heartbeat callbacks only, preserving the simulator clock and Pipe 1.
        // A busy simulated bridge needs 80 ms without new data before servicing heartbeats.
        // Advance the clock even while both heartbeat operations are outstanding.
        if let pauseCase, writes >= 3 {
            pollPausePeer(pauseCase,maxWaitMs:maxWaitMs)
        } else if let delay = recoveryDelayMS, let finished, base.beats.ms < Int((finished*1000).rounded()) + delay {
            // TX completes 200 ms before RX. Do not backdate a callback or change watchdog state.
            base.beats.ms += 20
            let elapsed = base.beats.ms - Int((finished*1000).rounded())
            if elapsed == delay-200, let tx = base.beats.pending.removeValue(forKey:3) {
                tx.callbackTime = now
                tx.result = (0,tx.capacity)
            }
            if elapsed == delay, let rx = base.beats.pending.removeValue(forKey:4) {
                rx.buffer[0] = 1
                rx.callbackTime = now
                rx.result = (0,rx.capacity)
                base.beats.nextIn = base.beats.ms + 200
            }
        } else if let gapCase, writes >= 3, finished == nil || pendingBeatCase == .permanent || pendingBeatCase == .writeStalled,
           gapCase == .silent || (latchOverlap && overlap) || pending != nil || base.beats.ms-(lastDataMS ?? 0) < 80 {
            let frameMS = periodicCost > 0 ? 9 : (pendingBeatCase == nil ? 40 : 10)
            base.beats.ms += pending == nil ? 20 : frameMS
            if pendingBeatCase == .writeStalled && base.beats.ms >= base.beats.nextIn,
               let rx = base.beats.pending.removeValue(forKey:4) {
                rx.buffer[0] = 1
                rx.callbackTime = now
                rx.result = (0,rx.capacity)
                base.beats.nextIn = base.beats.ms + 200
            }
            // Replay one successful OUT, then no heartbeat callbacks until finish.
            if periodicCost > 0 && activityAges.count == 1, let tx = base.beats.pending.removeValue(forKey:3) {
                tx.callbackTime = now
                tx.result = (0,tx.capacity)
            }
        } else if let boundaryMS, fault == .bothStalled || fault == .beatsStalled || fault == .beatsPending ||
            (fault == .recovered && base.beats.ms-boundaryMS < 3000) {
            base.beats.ms += 20
        } else { base.poll() }
        if let op = pending {
            if boundaryMS != nil {
                if fault == .bothStalled || fault == .dataStalled { return }
                // At 400 ms per write the last callback lands on the watchdog deadline.
                // Also exercise the outstanding-write cleanup with a 20 ms phase offset.
                let latency = fault == .beatsPending && submittedMS == boundaryMS ? 380 : 400
                if (fault == .beatsStalled || fault == .beatsPending || fault == .recovered) &&
                    base.beats.ms-submittedMS < latency { return }
            }
            if mode == .stalled && writes == 3 { return }
            let short = (boundaryMS != nil && fault == .dataShort) || (mode == .badNoticeWrite && writes == 1) || (mode == .badFinish && writes == 3 + FileLayout(size:expected?.size ?? 26).frames)
            op.callbackTime = now
            op.result = (0,short ? 8 : op.capacity)
            if writes == 1 && !short { advertised = now }
            // Make the last inbound heartbeat coincide with the start of block 3.
            // The 400 ms data callback then lands exactly on the 10 s deadline.
            if alignReceive && writes == 2 + 2*FileLayout.fullFrames {
                base.beats.nextIn = base.beats.ms + 420
            }
            // Pipe 1 also carries the notice and request acknowledgement before payload.
            if latchOverlap && writes <= 2 && !short { lastDataMS = base.beats.ms }
            if gapCase != nil, let expected, writes >= 3, writes < 3+FileLayout(size:expected.size).frames {
                lastDataMS = base.beats.ms
                if receivedCount < expected.size && receivedCount % Transfer.chunkSize == 0 {
                    nextBlockAt = lastDataMS
                    if pendingBeatCase == .recover && observedGaps.count == 2 { gapCase = .needsIdle }
                }
            }
            if writes == 3 + FileLayout(size:expected?.size ?? 26).frames && !short { finished = now }
            pending = nil
        }
        guard let read = base.read, let advertised, mode != .noPaste else { return }
        if mode == .latePaste && now-advertised < 119 { return }
        var body = request
        let cancelGap = gapCase == .cancelDuringGap || (pendingBeatCase == .cancelSecond && observedGaps.count == 1)
        let fastCancel = cancelFastGap && observedGaps.count == 5
        if reads == 1 && (cancelGap || fastCancel || pauseCase == .cancel), let ended = nextBlockAt,
           base.beats.ms-ended >= (pauseCase == .cancel ? 800 : (fastCancel ? 20 : 40)) {
            body = [0x11,4,3,2,1]
        } else if reads == 1 && mode == .cancelled { body = [0x11,4,3,2,1] }
        else if reads > 0 && !(reads == 1 && mode == .replay) { return }
        precondition(read.watchDownload)
        let wire = try! Fragment(serial:UInt32(9+reads),message:UInt32(9+reads),index:0,count:1,payload:body).encoded()
        wire.withUnsafeBufferPointer { read.buffer.update(from:$0.baseAddress!, count:$0.count) }
        read.callbackTime = now
        read.result = (0,mode == .partial ? 24 : read.capacity)
        base.read = nil
        reads += 1
    }
}

func sampleFileTests() throws {
    for mode in SampleScenario.allCases {
        let control = MockControl(.slow)
        let peer = try SamplePeer(mode)
        let sample = SampleFileLink(status:{ mode == .refused ? -1 : 0 },frameGuard:peer.checkFrame)
        var lines = [String]()
        func log(_ line: String) {
            if line == SampleFileLink.cue { precondition(peer.advertised == peer.now) }
            if line.hasPrefix("Sample finalWrite") { precondition(peer.finished == peer.now) }
            lines.append(line)
        }
        do {
            try withReadyControl(control,guardVendor:{},sleep:{ control.delays.append($0) },report:log) {
                _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                                login:LoginProbe(peerFirst:true,status:peer.base.status),
                                holdAfterLogin:true,sample:sample,report:log)
            }
            precondition(mode == .immediate || mode == .latePaste)
            precondition(peer.writes == 4 && peer.reads == 1 && peer.now-peer.finished! >= 5)
        } catch FileStop.expired { precondition(mode == .noPaste && peer.now-peer.advertised! >= 120 && peer.writes == 1) }
          catch FileStop.reference { precondition((mode == .traversal || mode == .extra) && peer.writes == 1) }
          catch FileStop.closed { precondition(mode == .replay && peer.writes == 2) }
          catch FileStop.cancelled { precondition(mode == .cancelled && peer.writes == 2) }
          catch TrialError.timeout { precondition(mode == .stalled && peer.cancelled && peer.writes == 3) }
          catch TrialError.usb("pipe 1 sample",-1) { precondition(mode == .refused && peer.writes == 0) }
          catch TrialError.shortTransfer {
            precondition((mode == .partial || mode == .badNoticeWrite) && peer.writes == 1 ||
                         mode == .badFinish && peer.writes == 4)
          }
        precondition(control.closes == 1 && peer.pending == nil && peer.base.cleaned)
        precondition(!lines.contains { $0.hasPrefix("Selected file result ") })
        let cueExpected = ![SampleScenario.partial,.traversal,.extra,.refused,.badNoticeWrite].contains(mode)
        precondition(lines.filter { $0 == SampleFileLink.cue }.count == (cueExpected ? 1 : 0), "cue: \(mode)")
        precondition(lines.filter { $0.hasPrefix("Sample finalWrite") }.count == (peer.finished == nil ? 0 : 1))
        for forbidden in ["Sample.txt","KM-","NodeInfo","PrivateText","中文","frame IN"] {
            precondition(!lines.joined().contains(forbidden))
        }
        print("PASS sample",mode,"writes",peer.writes)
    }
    print("Offline sample file:", SampleScenario.allCases.count, "passed. No USB, Finder or clipboard access.")
}

func runSelectedPeer(_ file: SelectedFile, rejectPath: Bool = false) throws {
    let peer = try SamplePeer(rejectPath ? .traversal : .latePaste)
    peer.expected = file
    let link = SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
    var lines = [String]()
    do {
        _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                        login:LoginProbe(peerFirst:true,status:peer.base.status),
                        holdAfterLogin:true,sample:link,report:{lines.append($0)})
        precondition(!rejectPath && peer.finished != nil && peer.received == (try? file.read(0..<file.size)))
    } catch FileStop.reference {
        precondition(rejectPath && peer.writes == 1 && peer.received.isEmpty)
    }
    precondition(peer.pending == nil && peer.base.cleaned)
    precondition(lines.filter { $0 == SampleFileLink.selectedCue }.count == (rejectPath ? 0 : 1))
    precondition(lines.filter { $0.hasPrefix("Selected file finalWrite") }.count == (rejectPath ? 0 : 1))
    checkSelectedResult(lines,complete:!rejectPath,bytes:rejectPath ? 0 : file.size,
                        heartbeat:rejectPath ? "observationInterrupted" : "observationEnded")
    precondition(!lines.contains(SampleFileLink.cue))
    for marker in [file.name, "PrivateCanary", "NodeInfo", "KM-", "frame IN"] {
        precondition(!lines.joined().contains(marker))
    }
}


private func checkSelectedResult(_ lines: [String], complete: Bool, bytes: Int, heartbeat: String) {
    let state = complete ? "complete" : "incomplete"
    let results = lines.filter { $0.hasPrefix("Selected file result ") }
    precondition(results == ["Selected file result macWrite=\(state) completedBytes=\(bytes) windowsPaste=unverified heartbeat=\(heartbeat)"],"unexpected result: \(results)")
}

private func shortFinishTest(_ file: SelectedFile) throws {
    let peer = try SamplePeer(.badFinish)
    peer.expected = file
    let sender = SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
    var lines = [String]()
    do {
        _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                        login:LoginProbe(peerFirst:true,status:peer.base.status),
                        holdAfterLogin:true,sample:sender,report:{lines.append($0)})
        fatalError("short finish accepted")
    } catch TrialError.shortTransfer {}
    precondition(peer.base.cleaned && peer.finished == nil && peer.received.count == file.size)
    precondition(!lines.contains { $0.contains("finalWrite") })
    precondition(lines.contains { $0.hasPrefix("Selected file timing ") && $0.contains("finishCallbackMs=none finishWriteMs=none") })
    checkSelectedResult(lines,complete:false,bytes:file.size,heartbeat:"observationInterrupted")
    print("PASS selected short finish: all data written, local finish incomplete")
}

private func payloadComparisonTests() {
    for first in [true,false] {
        let header = [UInt8](repeating:0xa3,count:first ? 17 : 0)
        func matches(_ data: [UInt8], _ expected: [UInt8]) -> Bool {
            SampleFileLink.SelectedPacket.matchesPayload(data,first:first,expected:expected)
        }
        precondition(!matches(header,[]))
        precondition(!matches([], [1]))
        for length in [1, 257, Fragment.capacity-header.count] {
            let expected = (0..<length).map { UInt8(truncatingIfNeeded:$0) }
            let payload = header + expected
            precondition(matches(payload,expected))
            precondition(!matches(Array(payload.dropLast()),expected))
            precondition(!matches(payload+[0],expected))
            for position in [0,length/2,length-1] {
                var altered = payload
                altered[header.count+position] ^= 1
                precondition(!matches(altered,expected))
            }
        }
    }
    print("PASS selected contiguous payload: full, tail, empty, length and first/middle/last corruption")
}

func fileProgressTests(_ file: SelectedFile) throws {
    payloadComparisonTests()
    try shortFinishTest(file)
    try frameGuardTests(file)
    precondition(file.size == 3*Transfer.chunkSize+1)
    try checkFileProgress(file, legacy:true)
    try checkFileProgress(file, legacy:false)
}

private func checkFileProgress(_ file: SelectedFile, legacy: Bool) throws {
    for fault in FileFault.allCases {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.fault = fault
        peer.alignReceive = !legacy && (fault == .beatsStalled || fault == .beatsPending)
        let sender = SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
        var lines = [String]()
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,simulationHeartbeat:legacy ? {true} : nil,report:{lines.append($0)})
            precondition(fault == .healthy || fault == .recovered || fault == .guardDelay)
            precondition(peer.finished != nil && peer.received == (try? file.read(0..<file.size)))
        } catch MonitorFailure.receiveGap {
            precondition(fault == .beatsStalled || fault == .beatsPending || fault == .bothStalled)
            precondition(lines.filter { $0.hasPrefix("Selected file result macWrite=incomplete ") &&
                $0.hasSuffix("windowsPaste=unverified heartbeat=receiveGap") }.count == 1)
            // A pending data frame also defers new beats, never the receive deadline.
            let stalled = legacy ? "both" : "receive"
            precondition(lines.contains { $0.hasPrefix("Heartbeat timeout stalled=\(stalled) ") },lines.filter { $0.hasPrefix("Heartbeat timeout") }.joined())
        } catch TrialError.timeout {
            precondition(fault == .dataStalled && peer.base.beats.ms-peer.submittedMS >= 10000)
        } catch TrialError.shortTransfer { precondition(fault == .dataShort) }
        precondition(peer.base.cleaned && peer.pending == nil)
        let events = lines.filter { $0.hasPrefix("Selected file progress ") }
        let done = events.filter { $0.contains("event=blockComplete ") }
        let began = events.filter { $0.contains("event=blockStart ") }
        let final = events.last!
        let success = fault == .healthy || fault == .recovered || fault == .guardDelay
        precondition(done.count == (success ? 4 : 2) && began.count == (success ? 4 : 3))
        precondition(done[1].contains("block=2 blocks=4 part=33 parts=33 queuedBytes=16777216 completedBytes=16777216 pipe1=idle"))
        precondition(final.contains("event=stop ") && final.contains("beatInGapMs=") && final.contains("beatPendingMs="))
        precondition(!lines.joined().contains(file.name) && !lines.joined().contains("PrivateCanary"))
        if success {
            precondition(final.contains("phase=finish blocks=4 queuedBytes=25165825 completedBytes=25165825 pipe1=idle"))
        } else {
            precondition(peer.finished == nil && !lines.contains { $0.contains("finalWrite") })
            precondition(final.contains("phase=data block=3 blocks=4 "))
            if fault == .beatsStalled || fault == .beatsPending {
                precondition(!final.contains("completedBytes=16777216 ") && final.contains("maxFrameMs=400"))
            } else {
                precondition(final.contains("part=1 parts=33 queuedBytes=17039303 completedBytes=16777216 "))
                precondition(final.contains(fault == .dataShort ? "pipe1=callback rc=0 length=8" : "pipe1=waiting"))
            }
            if fault == .beatsStalled {
                precondition(final.contains("pipe1=callback rc=0 length=262144 ageMs=400") && !peer.cancelled,final)
                precondition(final.contains("part=25 ") && final.contains("completedBytes=23067695 "))
            } else if fault != .dataShort {
                precondition(peer.cancelled && final.contains("pipe1=waiting"))
            }
        }
        if fault == .guardDelay {
            precondition(done[1].contains("maxPrepareMs=64 blockGuardMs=2112 "))
            precondition(!lines.contains { $0.hasPrefix("Heartbeat timeout") })
        }
        if fault == .recovered {
            precondition(lines.contains { $0.hasPrefix("recovered pipe=4") })
        }
        if [.recovered,.bothStalled,.beatsStalled,.beatsPending].contains(fault) {
            precondition(events.contains { $0.contains("event=heartbeatChange ") })
        }
        print("PASS selected progress",legacy ? "baseline" : "20ms",fault,final)
    }
}

// The synthetic process table is local to each call. No sysctl, USB, or user session.
func simulatedFrameGuard(_ name: String, ownPID: pid_t = getpid()) throws {
    var rows = [kinfo_proc(),kinfo_proc()]
    rows[0].kp_proc.p_pid = ownPID
    rows[1].kp_proc.p_pid = ownPID + 1
    withUnsafeMutableBytes(of:&rows[0].kp_proc.p_comm) { $0.copyBytes(from:"Heartbeat30".utf8) }
    withUnsafeMutableBytes(of:&rows[1].kp_proc.p_comm) { raw in
        precondition(name.utf8.count <= raw.count)
        raw.copyBytes(from:name.utf8)
    }
    try FileFrameGuard.inspect { out,n in
        rows.withUnsafeBytes { raw in
            if let out {
                precondition(n >= raw.count)
                out.copyMemory(from:raw.baseAddress!,byteCount:raw.count)
            }
            n = raw.count
        }
        return 0
    }
}

private func frameGuardTests(_ file: SelectedFile) throws {
    for name in ["U3MacKMLink","u3mackmlinkshell","GoBRIDGEDemonU3","U3MacKMLinkShell"] {
        do { try simulatedFrameGuard(name); fatalError("missed vendor name") }
        catch TrialError.vendorActive {}
    }
    for name in ["U3MacKMLink2","XGoBridgeDemonU3","Heartbeat30"] { try simulatedFrameGuard(name) }
    do { try simulatedFrameGuard("Other",ownPID:-2); fatalError("accepted partial process list") }
    catch FileFrameGuard.Failure.incomplete {}
    do { try simulatedFrameGuard(String(repeating:"X",count:17)); fatalError("unterminated command") }
    catch FileFrameGuard.Failure.incomplete {}
    for fault in 0...5 {
        do {
            try FileFrameGuard.inspect { ptr,n in
                if ptr == nil {
                    n = fault == 1 ? Int.max : MemoryLayout<kinfo_proc>.stride
                    return fault == 0 ? -1 : 0
                }
                switch fault {
                case 2: return -1
                case 3: n = 0
                case 4: n -= 1
                case 5: n += MemoryLayout<kinfo_proc>.stride
                default: fatalError("unexpected table read")
                }
                return 0
            }
            fatalError("unsafe process lookup accepted")
        } catch is FileFrameGuard.Failure {}
    }
    // First notice, ACK, first data, first frame of block three, and finish.
    let finish = 2 + FileLayout(size:file.size).frames
    for stop in [0,1,2,68,finish,finish+1] {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        let sender = SampleFileLink(status:{0},selected:file,frameGuard:{
            try peer.checkFrame()
            try simulatedFrameGuard(peer.writes == stop ? "GoBridgeDemonU3" : "Other")
        })
        var lines = [String]()
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,report:{lines.append($0)})
            precondition(stop == finish+1 && peer.finished != nil)
            precondition(peer.frameChecks == peer.writes)
        } catch TrialError.vendorActive {
            precondition(stop <= finish && peer.frameChecks == stop+1 && peer.finished == nil)
            precondition(!lines.contains { $0.contains("finalWrite") })
        }
        precondition(peer.writes == stop && peer.base.cleaned && peer.pending == nil)
        if stop == 68 { precondition(peer.received.count == 16*1024*1024) }
        precondition(!lines.joined().contains(file.name) && !lines.joined().contains("GoBridgeDemonU3"))
    }
    print("PASS selected per-frame identity, partial table, reappearance before notice/ack/data/block 3/finish and cleanup")
}


func fileGapTests(_ file: SelectedFile) throws {
    let layout = FileLayout(size:file.size)
    precondition(layout.blocks == 19)
    for scenario in GapCase.allCases {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.gapCase = scenario
        let sender = SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
        var lines = [String]()
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,report:{lines.append($0)})
            precondition(scenario == .needsIdle && peer.finished != nil)
            precondition(peer.received == (try? file.read(0..<file.size)))
            precondition(peer.observedGaps.count == layout.blocks-1)
            precondition(peer.observedGaps.allSatisfy { (100...500).contains($0) })
        } catch MonitorFailure.receiveGap {
            guard scenario == .silent else {
                print("FAIL continuous data starved heartbeats",scenario,"completed blocks",lines.filter{$0.contains("event=blockComplete ")}.count)
                throw MonitorFailure.receiveGap
            }
            let timeout = lines.first { $0.hasPrefix("Heartbeat timeout stalled=both receiveGapMs=") }!
            let gap = Int(timeout.split(separator:" ")[3].split(separator:"=")[1])!
            precondition((10000..<10040).contains(gap), "must stop on the first poll reaching 10 seconds")
            checkPendingGaps(peer, recoveryAtFourthBlock:true)
        } catch FileStop.cancelled {
            precondition(scenario == .cancelDuringGap && peer.received.count == Transfer.chunkSize)
            precondition(peer.observedGaps.isEmpty && peer.reads == 2)
        }
        let gaps = lines.filter { $0.hasPrefix("Selected file gap ") }
        precondition(gaps.count == peer.observedGaps.count)
        if scenario == .needsIdle { precondition(gaps.allSatisfy { $0.hasSuffix("rx=true tx=true") }) }
        if scenario == .silent { precondition(gaps.allSatisfy { $0.hasSuffix("rx=false tx=false") }) }
        if scenario != .needsIdle { precondition(peer.finished == nil && !lines.contains { $0.contains("finalWrite") }) }
        precondition(peer.base.cleaned && peer.pending == nil && peer.frameChecks == peer.writes)
        precondition(!lines.joined().contains(file.name))
        print("PASS selected block gap",scenario,"gaps",gaps.count,"maxMs",peer.observedGaps.max() ?? 0)
    }
}

// Keep the real monitor, watchdog, file framing and cancellation path. Only the
// new Pipe 3 submission decision changes. No callback is synthesized by the gate.
func fileActivityTests(_ file: SelectedFile) throws {
    for (scenario, retry) in [(GapCase.needsIdle,0),(.needsIdle,200),(.needsIdle,20),
                              (.silent,200),(.silent,20),(.cancelDuringGap,20)] {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.gapCase = scenario
        peer.latchOverlap = true
        let sender = SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
        var lines = [String]()
        var outcome = "complete"
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,
                            simulationHeartbeat:retry == 20 ? nil : { retry == 0 || peer.activityAllowsBeat(recheckMS:retry) },
                            report:{lines.append($0)})
            precondition(scenario == .needsIdle && retry > 0 && peer.finished != nil)
            precondition(peer.observedGaps.count == 18 && peer.received == (try? file.read(0..<file.size)))
        } catch MonitorFailure.receiveGap {
            outcome = "receiveGap"
            print("activity timeout",retry,"ages",peer.activityAges,"overlap",peer.overlap)
            fflush(stdout)
            precondition(scenario == .silent || (retry == 0 && peer.overlap))
            let timeout = lines.first { $0.hasPrefix("Heartbeat timeout ") }!
            let age = Int(timeout.split(separator:" ")[3].split(separator:"=")[1])!
            precondition((10000..<10040).contains(age))
            checkPendingGaps(peer, recoveryAtFourthBlock:true)
        } catch FileStop.cancelled {
            outcome = "cancelled"
            precondition(scenario == .cancelDuringGap && peer.received.count == Transfer.chunkSize && peer.reads == 2)
        }
        if retry > 0 {
            precondition(!peer.overlap && peer.activityAges.allSatisfy { $0 >= 400 }, "activity ages: \(peer.activityAges)")
            if retry == 20 && scenario == .needsIdle {
                precondition(peer.activityAges == Array(repeating:400,count:18))
                precondition(peer.observedGaps == Array(repeating:420,count:18))
                precondition(peer.frameChecks == FileLayout(size:file.size).frames + 3)
            }
        }
        if outcome != "complete" {
            precondition(peer.finished == nil && !lines.contains { $0.contains("finalWrite") })
        }
        if outcome == "complete" {
            precondition(peer.observedGaps.allSatisfy { (100...500).contains($0) })
        }
        precondition(peer.base.cleaned && peer.pending == nil && peer.frameChecks == peer.writes)
        print("PASS activity",scenario,"retryMs",retry,outcome,"beats",peer.activityAges.count,
              "gaps",peer.observedGaps.count,"maxMs",peer.observedGaps.max() ?? 0,"frames",peer.frameChecks)
    }
}

private func checkPendingGaps(_ peer: SamplePeer, recoveryAtFourthBlock: Bool = false) {
    let gaps = peer.observedGaps
    precondition(gaps.count >= 2 && gaps.first == 500 && peer.gapWriteAges.count == gaps.count)
    // At 40 ms/frame only the fourth boundary triggers a long pause before the deadline.
    if recoveryAtFourthBlock { precondition(gaps.count == 5) }
    for i in 1..<gaps.count {
        if recoveryAtFourthBlock && i == 3 {
            precondition(gaps[i] == 2200)
            continue
        }
        let overdue = peer.gapWriteAges[i] >= 2000 && peer.pendingBeatCase != .writeStalled
        precondition(gaps[i] == (overdue ? 20 : 100), "pending gaps: \(gaps), ages: \(peer.gapWriteAges)")
    }
}

// 21 blocks, 10 ms per simulated data write. A completed finish frame alone
// must not turn permanent heartbeat loss into a successful session.
func pendingBeatTests(_ file: SelectedFile) throws {
    let layout = FileLayout(size:file.size)
    precondition(layout.blocks == 21)
    try exerciseFileHeartbeat(file)
    try delayedRecoveryTests(file)
    try cancelFastGapTest(file)
    try periodicGapTests(file)
    // These timing controls model the old schedule, including replies only after finalWrite.
    for scenario in PendingBeatCase.allCases {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.pendingBeatCase = scenario
        peer.gapCase = .silent
        let policy: SampleFileLink.GapPolicy = scenario == .recover || scenario == .cancelSecond ? .standard : .legacySimulation
        let sender = SampleFileLink(status:{0},selected:file,gapPolicy:policy,frameGuard:peer.checkFrame)
        var lines = [String]()
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,report:{lines.append($0)})
            precondition(scenario == .afterFinish || scenario == .recover)
        } catch let failure as PostSendTimeout {
            let timeout = lines.first { $0.hasPrefix("Heartbeat timeout ") }!
            print("pending beat",scenario,timeout,"gaps",peer.observedGaps)
            fflush(stdout)
            let lostReceive = scenario == .permanent
            precondition(lostReceive || scenario == .writeStalled)
            precondition(failure == (lostReceive ? .receiveGap : .writeTimeout))
            precondition(lines.firstIndex { $0.hasPrefix("Selected file finalWrite ") }! < lines.firstIndex(of:timeout)!)
            let age = Int(timeout.split(separator:" ")[lostReceive ? 3 : 4].split(separator:"=")[1])!
            precondition((10000..<10020).contains(age))
        } catch FileStop.cancelled {
            precondition(scenario == .cancelSecond && peer.reads == 2)
        }
        precondition(peer.frameChecks == peer.writes && peer.base.cleaned && peer.pending == nil)
        precondition(!peer.overlap && peer.activityAges.first == 400)
        if scenario == .cancelSecond {
            checkSelectedResult(lines,complete:false,bytes:2*Transfer.chunkSize,heartbeat:"observationInterrupted")
            precondition(peer.observedGaps == [500] && peer.finished == nil)
            precondition(peer.received.count == 2*Transfer.chunkSize)
        } else {
            precondition(peer.finished != nil && peer.received == (try? file.read(0..<file.size)))
            precondition(peer.frameChecks == layout.frames+3 && peer.observedGaps.count == 20)
            let heartbeat = scenario == .permanent ? "receiveGap" :
                (scenario == .writeStalled ? "writeTimeout" : "observationEnded")
            checkSelectedResult(lines,complete:true,bytes:file.size,heartbeat:heartbeat)
            if scenario == .recover {
                precondition(peer.observedGaps.prefix(3).elementsEqual([500,100,100]))
                precondition(peer.observedGaps.dropFirst(3).allSatisfy { $0 == 420 })
                precondition(peer.activityAges.count == 18)
            } else {
                checkPendingGaps(peer)
                precondition(peer.activityAges == [400])
            }
        }
        print("PASS selected pending beat",scenario,"waitMs",peer.observedGaps.reduce(0,+),
              "beats",peer.activityAges.count,"checks",peer.frameChecks)
    }
}

private func periodicGapTests(_ file: SelectedFile) throws {
    for refuse in [false,true] {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.gapCase = .silent
        peer.periodicCost = 64
        peer.rejectGapCheck = refuse
        let sender = SampleFileLink(status:{0},selected:file,gapPolicy:.legacySimulation,frameGuard:peer.checkFrame)
        var lines = [String]()
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,report:{lines.append($0)})
            precondition(!refuse && peer.finished != nil && peer.received == (try? file.read(0..<file.size)))
            precondition(peer.observedGaps.count == 20 && peer.activityAges.count == 2)
            precondition(peer.frameChecks == FileLayout(size:file.size).frames + 3)
            precondition(peer.gapChecks == peer.periodicStarts.count && peer.gapChecks >= 9)
            for (a,b) in zip(peer.periodicStarts,peer.periodicStarts.dropFirst()) {
                // Maximum normal period plus one poll, measured from check completion.
                precondition((500...1020).contains(b-a-peer.periodicCost))
            }
            precondition(peer.observedGaps.prefix(2).allSatisfy { (500...520).contains($0) })
            for i in 2..<peer.observedGaps.count {
                let range = peer.gapWriteAges[i] >= 2000 ? 20...84 : 100...120
                precondition(range.contains(peer.observedGaps[i]),"periodic gaps: \(peer.observedGaps)")
            }
        } catch TrialError.vendorActive {
            precondition(refuse && peer.finished == nil && peer.gapChecks == 1)
            precondition(peer.observedGaps.isEmpty && peer.received.count == Transfer.chunkSize)
        }
        precondition(peer.base.cleaned && peer.pending == nil && peer.frameChecks == peer.writes)
        let elapsed = Int(((peer.finished ?? peer.now)*1000).rounded()) - peer.firstDataMS!
        print("PASS selected periodic check refuse",refuse,"elapsedMs",elapsed,"inGap",peer.gapChecks)
    }
}

private func delayedRecoveryTests(_ file: SelectedFile) throws {
    for delay in [1300,1600,1620,1700] {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.gapCase = .silent
        peer.pendingBeatCase = .afterFinish
        peer.recoveryDelayMS = delay
        let sender = SampleFileLink(status:{0},selected:file,gapPolicy:.legacySimulation,frameGuard:peer.checkFrame)
        var lines = [String]()
        var timedOut = false
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,report:{lines.append($0)})
        } catch PostSendTimeout.receiveGap {
            timedOut = true
        }
        let elapsed = Int((peer.finished!*1000).rounded()) - peer.firstDataMS!
        let end = Int((peer.finished!*1000).rounded())
        let rx = timedOut ? "none" : String(end+delay)
        let rxDelay = timedOut ? "none" : String(delay)
        let timing = lines.filter { $0.hasPrefix("Selected file timing ") }
        precondition(elapsed == 7980 && timedOut == (delay >= 1620))
        precondition(timing.count == 1 && timing[0].contains("lastDataMs=\(end-10) finishSubmitMs=\(end-10) finishCallbackMs=\(end) finishWriteMs=10 rxRemainingMs=1620 "),timing.joined())
        precondition(timing[0].contains("firstRxMs=\(rx) firstTxMs=\(end+delay-200) rxAfterFinishMs=\(rxDelay) txAfterFinishMs=\(delay-200)"))
        precondition(!timing[0].contains("lastPipe2Ms=none") && !timing[0].contains(file.name))
        precondition(peer.observedGaps == [500] + Array(repeating:100,count:4) + Array(repeating:20,count:15))
        checkSelectedResult(lines,complete:true,bytes:file.size,heartbeat:timedOut ? "receiveGap" : "observationEnded")
        print("PASS selected delayed heartbeat",delay,"timeout",timedOut,"elapsedMs",elapsed,timing[0])
        precondition(peer.base.cleaned && peer.pending == nil && peer.frameChecks == 680)
        precondition(peer.received == (try? file.read(0..<file.size)))
    }
}

private func cancelFastGapTest(_ file: SelectedFile) throws {
    let peer = try SamplePeer(.immediate)
    peer.expected = file
    peer.gapCase = .silent
    peer.pendingBeatCase = .afterFinish
    peer.cancelFastGap = true
    let sender = SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
    do {
        _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                        login:LoginProbe(peerFirst:true,status:peer.base.status),
                        holdAfterLogin:true,sample:sender)
        fatalError("cancellation at the first fast gap was ignored")
    } catch FileStop.cancelled {}
    precondition(peer.observedGaps == [500,100,100,100,100] && peer.received.count == 6*Transfer.chunkSize)
    precondition(peer.base.cleaned && peer.finished == nil && peer.pending == nil && peer.frameChecks == peer.writes)
    print("PASS selected cancel at 20 ms before block 7")
}

func exerciseFileHeartbeat(_ file: SelectedFile) throws {
    let layout = FileLayout(size:file.size)
    precondition(layout.blocks == 66 || layout.blocks == 21)
    let scenarios: [PauseCase] = layout.blocks == 66 ? PauseCase.allCases : [.idle, .silent]
    for scenario in scenarios {
        let peer = try SamplePeer(.immediate)
        peer.expected = file
        peer.pauseCase = scenario
        peer.gapCase = .silent
        peer.periodicCost = 64
        let sender = scenario == .original
            ? SampleFileLink(status:{0},selected:file,gapPolicy:.legacySimulation,frameGuard:peer.checkFrame)
            : SampleFileLink(status:{0},selected:file,frameGuard:peer.checkFrame)
        var lines = [String]()
        var outcome = "complete"
        do {
            _ = try monitor(peer,dataRead:true,outStatus:{0},activityMode:true,
                            login:LoginProbe(peerFirst:true,status:peer.base.status),
                            holdAfterLogin:true,sample:sender,report:{lines.append($0)})
            precondition(scenario == .idle || scenario == .slowRecovery)
        } catch MonitorFailure.receiveGap {
            precondition([.original,.silent,.onlyTx,.deadline].contains(scenario))
            outcome = "receiveGap"
        } catch MonitorFailure.writeTimeout {
            precondition(scenario == .onlyRx)
            outcome = "writeTimeout"
        } catch TrialError.vendorActive {
            precondition(scenario == .vendor)
            outcome = "vendor"
        } catch FileStop.cancelled {
            precondition(scenario == .cancel)
            outcome = "cancel"
        }
        let starts = lines.filter { $0.hasPrefix("Selected file pause start ") }
        let ends = lines.filter { $0.hasPrefix("Selected file pause end ") }
        let blocks = lines.filter { $0.contains("event=blockComplete ") }.count
        let elapsed = Int(((peer.finished ?? peer.now)*1000).rounded()) - peer.firstDataMS!
        precondition(peer.frameChecks == peer.writes && peer.pending == nil && peer.base.cleaned && !peer.overlap)
        precondition(!lines.joined().contains(file.name))
        if scenario == .original {
            precondition(starts.isEmpty && ends.isEmpty && blocks == 22)
        } else if scenario == .deadline {
            precondition(starts.count == 1 && ends.isEmpty && blocks == 1)
            precondition(peer.verifiedBytes == Transfer.chunkSize)
        } else {
            precondition(starts.allSatisfy { Int($0.split(separator:"=").last!)! >= 6000 })
            precondition(starts.first?.contains("afterBlock=12 ") == true)
        }
        if outcome == "complete" {
            precondition(peer.verifiedBytes == file.size && blocks == layout.blocks && peer.finished != nil)
            precondition(peer.frameChecks == layout.frames+3 && starts.count == (layout.blocks == 66 ? 4 : 1) && ends.count == starts.count)
            precondition(ends.allSatisfy { $0.hasSuffix("rx=true tx=true") })
            precondition(ends.allSatisfy { line in
                let ms = Int(line.split(separator:" ")[4].split(separator:"=")[1])!
                return ms >= (scenario == .idle ? 1700 : 2100) && ms < 2200
            })
        } else {
            precondition(peer.finished == nil && !lines.contains { $0.contains("finalWrite") })
            if scenario == .cancel || scenario == .vendor {
                precondition(starts.count == 1 && ends.isEmpty && blocks == 12 && peer.verifiedBytes == 12*Transfer.chunkSize)
            } else {
                let timeout = lines.first { $0.hasPrefix("Heartbeat timeout ") }!
                let age = Int(timeout.split(separator:" ")[scenario == .onlyRx ? 4 : 3].split(separator:"=")[1])!
                precondition((10000..<10084).contains(age))
                if scenario != .original && scenario != .deadline {
                    precondition(starts.count == 1 && ends.count == 1)
                    let waited = Int(ends[0].split(separator:" ")[4].split(separator:"=")[1])!
                    precondition(waited == 2200)
                    precondition(ends[0].hasSuffix("rx=\(scenario == .onlyRx) tx=\(scenario == .onlyTx)"))
                }
            }
        }
        print("PASS selected heartbeat",scenario,outcome,"blocks",blocks,"checks",peer.frameChecks,
              "elapsedMs",elapsed,"pauses",starts.count,ends)
        fflush(stdout)
    }
}
