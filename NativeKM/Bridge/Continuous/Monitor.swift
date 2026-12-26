import Foundation

struct Summary: CustomStringConvertible {
    var elapsed = 0, sent = 0, received = 0, differing = 0
    var maxReceiveGap = 0, maxSendGap = 0
    var dataReads = 0, dataBytes = 0, partialReads = 0
    var description: String {
        "elapsedMs=\(elapsed) out=\(sent) in=\(received) different=\(differing) maxInGapMs=\(maxReceiveGap) maxOutGapMs=\(maxSendGap)"
    }
}

enum MonitorFailure: Error, Equatable { case receiveGap, sendGap, unfinishedWrite, clock, inboundSilence, writeTimeout }

enum HoldFailure: Error { case peerLogout, newLogin, conflictingReply, missingTraffic }
enum FixedTextFailure: Error { case writeTimeout, noCompletion, noMatch }

private struct Hold {
    let start: TimeInterval
    let baseline: Summary
    var maxIn = 0, maxOut = 0, lastIn = 0, lastOut = 0

    mutating func measure(_ stats: Summary) {
        let ms = stats.elapsed - baseline.elapsed
        maxIn = max(maxIn, ms - lastIn)
        maxOut = max(maxOut, ms - lastOut)
        if stats.received > baseline.received + received { lastIn = ms }
        if stats.sent > baseline.sent + sent { lastOut = ms }
        received = stats.received - baseline.received
        sent = stats.sent - baseline.sent
    }
    private(set) var received = 0, sent = 0

    func line(_ stats: Summary) -> String {
        "postLogin elapsedMs=\(stats.elapsed - baseline.elapsed) out=\(sent) in=\(received) dataReads=\(stats.dataReads - baseline.dataReads) maxInGapMs=\(maxIn) maxOutGapMs=\(maxOut)"
    }
}

// The login diagnostic tracks Pipe 4 silence and each Pipe 3 write separately.
// No Pipe 2 traffic can refresh either timer.
struct HeartbeatWatch {
    static let warning = 2000, limit = 10000
    private var lastReceive: Int?
    private var lastWrite: Int?

    // A count from earlier in this login is not sufficient during a later stall.
    func fresh(at ms: Int) -> Bool {
        guard let lastReceive, let lastWrite else { return false }
        return !warnedIn && !warnedOut && ms-lastReceive < Self.warning && ms-lastWrite < Self.warning
    }
    // Ignore callbacks already seen at the block boundary. Never change the watchdog clocks.
    func fileBeats(after boundary: Int) -> (rx: Bool, tx: Bool) {
        ((lastReceive ?? -1) > boundary, (lastWrite ?? -1) > boundary)
    }

    // Observe the same two clocks as check(), without resetting either one.
    func fileStallMs(at now: Int, submitted: Int?) -> Int {
        max(now - (lastReceive ?? 0), submitted.map { now - $0 } ?? 0)
    }

    // Same relative millisecond clock as check(). Snapshot only; never refresh the watchdog.
    func fileTiming(at now: Int, submitted: Int?) -> String {
        func age(_ time: Int?) -> String { time.map { String(now-$0) } ?? "none" }
        return "beatInGapMs=\(age(lastReceive)) beatOutGapMs=\(age(lastWrite)) beatPendingMs=\(age(submitted))"
    }

    private var warnedIn = false, warnedOut = false
    var fileWarnings: (Bool,Bool) { (warnedIn,warnedOut) }

    mutating func check(now: Int, received: Int?, submitted: Int?, written: Int?,
                        report: (String) -> Void) throws {
        let inGap = (received ?? now) - (lastReceive ?? 0)
        let outWait = submitted.map { (written ?? now) - $0 } ?? 0
        if inGap >= Self.warning && !warnedIn {
            report("warning pipe=4 at=\(now) silenceMs=\(inGap)")
            warnedIn = true
        }
        if outWait >= Self.warning && !warnedOut {
            report("warning pipe=3 at=\(now) writeAgeMs=\(outWait)")
            warnedOut = true
        }
        if inGap >= Self.limit || outWait >= Self.limit {
            let stalled = inGap >= Self.warning && outWait >= Self.warning ? "both" :
                (inGap >= Self.limit ? "receive" : "write")
            report("Heartbeat timeout stalled=\(stalled) receiveGapMs=\(inGap) writeAgeMs=\(outWait)")
            throw inGap >= Self.limit ? MonitorFailure.receiveGap : MonitorFailure.writeTimeout
        }
        if let received {
            if warnedIn { report("recovered pipe=4 at=\(received)") }
            lastReceive = received
            warnedIn = false
            if received != now {
                try check(now: now, received: nil, submitted: nil, written: nil, report: report)
            }
        }
        if let written {
            lastWrite = written
            if warnedOut { report("recovered pipe=3 at=\(written)") }
            warnedOut = false
        }
    }
}

// Successful callbacks only. Local writes never count as evidence of peer activity.
private struct Activity {
    static let writeLimit = 2000
    var beatIn = 0, beatOut = 0, dataIn = 0
    var inbound: Int { max(beatIn, dataIn) }
    var overall: Int { max(inbound, beatOut) }
    var maxInboundGap = 0, maxOverallGap = 0, maxWriteAge = 0
    var writeAge: Int?
    var quiet = false

    mutating func update(_ now: Int, rx: Int?, tx: Int?, data: Int?, submitted: Int?) -> MonitorFailure? {
        // Preserve gaps between completions, even when several arrive in one poll.
        for time in [rx, tx, data].compactMap({ $0 }).sorted() {
            maxOverallGap = max(maxOverallGap, time - overall)
            if time == rx || time == data { maxInboundGap = max(maxInboundGap, time - inbound) }
            if time == rx { beatIn = time }
            if time == tx { beatOut = time }
            if time == data { dataIn = time }
        }
        maxInboundGap = max(maxInboundGap, now - inbound)
        maxOverallGap = max(maxOverallGap, now - overall)
        writeAge = submitted.map { (tx ?? now) - $0 }
        maxWriteAge = max(maxWriteAge, writeAge ?? 0)
        quiet = now - min(beatIn, beatOut) > HeartbeatTiming.silenceLimit
        if maxWriteAge > Self.writeLimit { return .writeTimeout }
        if maxInboundGap > HeartbeatTiming.silenceLimit { return .inboundSilence }
        return nil
    }

    func line(_ ms: Int) -> String {
        "activity at=\(ms) beatInGapMs=\(ms-beatIn) beatOutGapMs=\(ms-beatOut) inboundGapMs=\(ms-inbound) overallGapMs=\(ms-overall) writeAgeMs=\(writeAge.map(String.init) ?? "none") maxInboundGapMs=\(maxInboundGap) maxOverallGapMs=\(maxOverallGap) maxWriteAgeMs=\(maxWriteAge)"
    }
}

// Retain timing only. Do not print inside the measured poll/submit calls.
private struct Trace {
    let start: TimeInterval
    var lines = [String]()
    var counts = [UInt8:Int]()
    var maxPoll = 0, maxGuard = 0, maxLoop = 0, previous = 0
    var lastSubmit = [UInt8:Int]()
    var maxStatusMs = 0

    func ms(_ time: TimeInterval) -> Int { Int(((time - start) * 1000).rounded()) }

    mutating func sample(_ query: () -> Int32, on link: Transport, id: Int, phase: String) -> Int32 {
        let begin = ms(link.now)
        let code = query()
        let duration = ms(link.now) - begin
        maxStatusMs = max(maxStatusMs, duration)
        let hex = String(format: "0x%08X", UInt32(bitPattern: code))
        lines.append("pipe=3 #\(id) GetPipeStatus phase=\(phase) at=\(begin) duration=\(duration) rc=\(hex)")
        return code
    }

    mutating func submit(_ slot: OperationSlot, to link: Transport) throws {
        let pipe = slot.pipe
        counts[pipe, default: 0] += 1
        let id = counts[pipe]!
        let begin = ms(link.now)
        lastSubmit[pipe] = begin
        do { try link.submit(slot) }
        catch {
            lines.append("pipe=\(pipe) #\(id) submit=\(begin) rejected=\(ms(link.now))")
            throw error
        }
        let end = ms(link.now)
        if id <= 3 || end - begin >= 100 {
            lines.append("pipe=\(pipe) #\(id) submit=\(begin) queued=\(end)")
        }
    }

    mutating func observe(_ slot: OperationSlot?, at now: Int, stopping: Bool = false) {
        guard let slot else { return }
        let id = counts[slot.pipe]!
        let prefix = "pipe=\(slot.pipe) #\(id)"
        if let (status, bytes) = slot.result {
            let callback = slot.callbackTime.map(ms)
            if stopping || id <= 3 || now - (callback ?? now) >= 100 || status != 0 || (slot.pipe != 2 && bytes != 63) {
                lines.append("\(prefix) callback=\(callback.map(String.init) ?? "unknown") observed=\(now) status=\(status) bytes=\(bytes)")
            }
        } else if stopping {
            lines.append("\(prefix) pendingSince=\(lastSubmit[slot.pipe]!) at=\(now) cancelRequested")
        }
    }
}

protocol ReverseTransfer: AnyObject {
    func step(_ link: Transport, incoming: OperationSlot?, ready: Bool, report: (String)->Void) throws -> Bool
    func finish(_ link: Transport)
}
extension ReverseImageLink: ReverseTransfer {}

// At most one outstanding operation per pipe. Pipe 2 never refreshes heartbeat timers.
// Inbound traffic can be spontaneous, so counts need not match.
func monitor(_ link: Transport, dataRead: Bool = false, outStatus: (() -> Int32)? = nil, activityMode: Bool = false,
             login: LoginProbe? = nil, holdAfterLogin: Bool = false, fixedTextStatus: (() -> Int32)? = nil,
             receiveFixedText: Bool = false, sync: TextSyncLink? = nil, image: FixedImageLink? = nil,
             reverseTransfer: (any ReverseTransfer)? = nil, sample: SampleFileLink? = nil,
             simulationHeartbeat: (() -> Bool)? = nil,
             report: (String) -> Void = { _ in }) throws -> Summary {
    try validateHeartbeatPipes(link, dataRead: dataRead)
    try link.ensureVendorStopped()
    if holdAfterLogin && login?.peerFirst != true { throw TrialError.unexpectedLayout }
    if sample != nil && (!holdAfterLogin || !dataRead || reverseTransfer != nil || image != nil ||
                         receiveFixedText || sync != nil || fixedTextStatus != nil) {
        throw TrialError.unexpectedLayout
    }
    if reverseTransfer != nil && (!holdAfterLogin || image != nil || receiveFixedText || sync != nil || fixedTextStatus != nil) {
        throw TrialError.unexpectedLayout
    }
    if image != nil && (!holdAfterLogin || receiveFixedText || sync != nil || fixedTextStatus != nil) {
        throw TrialError.unexpectedLayout
    }
    if fixedTextStatus != nil && !holdAfterLogin { throw TrialError.unexpectedLayout }
    if receiveFixedText && (!holdAfterLogin || fixedTextStatus != nil) { throw TrialError.unexpectedLayout }
    if sync != nil && (!holdAfterLogin || receiveFixedText || fixedTextStatus != nil) {
        throw TrialError.unexpectedLayout
    }
    if login != nil {
        guard activityMode, dataRead, outStatus != nil else { throw TrialError.unexpectedLayout }
        let pipes = try link.layout()
        guard pipes.first?.address == 8, pipes.first?.type == 2, (pipes.first?.maxPacket ?? 0) > 0
        else { throw TrialError.unexpectedLayout }
    }
    var rx: OperationSlot?, tx: OperationSlot?, data: OperationSlot?
    var stats = Summary()
    var timing = HeartbeatTiming()
    var lastIn = 0, lastOut = 0, nextGuard = 1000, nextReport = 5000
    var trace = Trace(start: link.now)
    var activity = Activity()
    var watch = HeartbeatWatch()
    var fileHeartbeat = "observationInterrupted"
    // Allow an initial heartbeat, the full write deadline and the full reply window.
    var endMs = login?.peerFirst == true ? 75000 : (login == nil ? 30000 : (login?.duplex == true ? 55000 : 45000))
    var hold: Hold?
    var holdLimit: TimeInterval = sample != nil ? SampleFileLink.limit : reverseTransfer is ReverseFileLink ? 220 : reverseTransfer != nil ? 160 : (sync == nil ? 60 : 600)
    var textWrite: OperationSlot?
    var textStarted: TimeInterval?, textCompleted: TimeInterval?
    defer {
        let end = trace.ms(link.now)
        sync?.finish(link, report: report)
        var finalProgress: String?
        sample?.progress("stop",now:link.now,start:trace.start,watch:watch,
                         beatSubmitted:tx == nil || tx?.result != nil ? nil : trace.lastSubmit[3],report:{ finalProgress = $0 })
        sample?.finish(link)
        image?.finish(link)
        reverseTransfer?.finish(link)
        if data?.result != nil { data?.discardFrame() }
        trace.observe(textWrite, at: end, stopping: true)
        if let textWrite, textWrite.result == nil { link.cancel(1) }
        trace.observe(login?.write, at: end, stopping: true)
        if let write = login?.write, write.result == nil { link.cancel(1) }
        trace.observe(rx, at: end, stopping: true)
        trace.observe(tx, at: end, stopping: true)
        trace.observe(data, at: end, stopping: true)
        if let data, data.result == nil { link.cancel(data.pipe) }
        if let rx, rx.result == nil { link.cancel(rx.pipe) }
        if let tx, tx.result == nil { link.cancel(tx.pipe) }
        if let finalProgress { report(finalProgress) }
        sample?.reportResult(heartbeat:fileHeartbeat,start:trace.start,report:report)
        report("Trace ms: pipe 3 OUT, pipe 4 IN")
        if dataRead {
            report("pipe 2 IN attempts=\(trace.counts[2, default: 0]) completed=\(stats.dataReads) bytes=\(stats.dataBytes) partial=\(stats.partialReads)")
        }
        trace.lines.forEach(report)
        if outStatus != nil { report("maxGetPipeStatusMs=\(trace.maxStatusMs)") }
        if activityMode { report(activity.line(stats.elapsed)) }
        if let login { report(login.summary) }
        if var final = hold {
            final.measure(stats)
            report(final.line(stats))
        }
        report("attemptsOut=\(trace.counts[3, default: 0]) attemptsIn=\(trace.counts[4, default: 0]) maxPollMs=\(trace.maxPoll) maxGuardMs=\(trace.maxGuard) maxLoopMs=\(trace.maxLoop)")
        report("Final \(stats)")
    }
    while true {
        var ms = trace.ms(link.now)
        trace.maxLoop = max(trace.maxLoop, ms - trace.previous)
        trace.previous = ms
        // File transfers keep the login/approval limits and per-operation watchdogs.
        // After authorization, do not end an advancing stream based on its total duration.
        let writer = sample ?? sync?.files?.sender
        if let hold, sync?.files != nil || sample?.transferring == true || (reverseTransfer as? ReverseFileLink)?.transferring == true {
            holdLimit = max(holdLimit,link.now-hold.start+40)
            endMs = max(endMs,ms+40000)
        }
        if (sample != nil || sync?.files != nil || reverseTransfer is ReverseFileLink) && trace.lines.count >= 1024 {
            trace.lines.forEach(report)
            trace.lines.removeAll(keepingCapacity:true)
        }
        // Bring a check forward by at most half its interval, never defer a due check.
        if ms < endMs && (ms >= nextGuard ||
            (nextGuard - ms <= 500 && writer?.canRunPeriodicCheck(at:ms) == true)) {
            let begin = ms
            defer {
                ms = trace.ms(link.now)
                trace.maxGuard = max(trace.maxGuard, ms - begin)
                trace.lines.append("vendorCheck=\(begin) duration=\(ms - begin)")
                nextGuard = ms + 1000
            }
            try link.ensureVendorStopped()
        }
        guard ms >= stats.elapsed else { throw MonitorFailure.clock }
        stats.elapsed = ms
        stats.maxReceiveGap = max(stats.maxReceiveGap, ms - lastIn)
        stats.maxSendGap = max(stats.maxSendGap, ms - lastOut)
        try rx?.check()
        try tx?.check()
        try data?.check()
        if hold != nil, let image, let data, data.result != nil {
            image.observe(data, now:link.now, report:report)
        }
        var matched = false
        if let login {
            if !receiveFixedText && sync == nil && image == nil && reverseTransfer == nil && sample == nil, let data, let (_, n) = data.result {
                report("frame IN at=\(ms) bytes=\(n) \(data.frameSummary ?? "incomplete")")
                if let kind = data.xmlKind { report("XML kind=\(kind)") }
            }
            do {
                let priorWarnings = watch.fileWarnings
                try watch.check(now: ms, received: rx?.callbackTime.map(trace.ms),
                                submitted: tx == nil ? nil : trace.lastSubmit[3],
                                written: tx?.callbackTime.map(trace.ms), report: report)
                if sample?.transferring == true && priorWarnings != watch.fileWarnings {
                    sample?.progress("heartbeatChange",now:link.now,start:trace.start,watch:watch,
                                     beatSubmitted:tx == nil || tx?.result != nil ? nil : trace.lastSubmit[3],report:report)
                }
            } catch {
                let phase = hold == nil ? "beforeLogin" : "afterLogin"
                report("Heartbeat stopped phase=\(phase) in=\(stats.received) out=\(stats.sent) dataReads=\(stats.dataReads) \(login.summary)")
                fflush(stdout)
                if let cause = error as? MonitorFailure, cause == .receiveGap || cause == .writeTimeout {
                    let timeout: PostSendTimeout = cause == .receiveGap ? .receiveGap : .writeTimeout
                    fileHeartbeat = timeout.rawValue
                    if sample?.localWriteComplete == true { throw timeout }
                }
                throw error
            }
            if let write = login.write, write.result != nil { trace.observe(write, at: ms) }
            if holdAfterLogin && data?.peerLogout == true { throw HoldFailure.peerLogout }
            if hold != nil {
                if data?.peerLogin == true { throw HoldFailure.newLogin }
                if let result = data?.loginResult, result != 0 { throw HoldFailure.conflictingReply }
            } else {
                matched = try login.completed(now: link.now, data: data, report: report)
            }
        }
        if activityMode {
            let wasQuiet = activity.quiet
            let legacyFailure = activity.update(ms, rx: rx?.callbackTime.map(trace.ms),
                tx: tx?.callbackTime.map(trace.ms), data: data?.callbackTime.map(trace.ms),
                submitted: tx == nil ? nil : trace.lastSubmit[3])
            let failure = login == nil ? legacyFailure : nil
            if activity.quiet != wasQuiet || failure != nil {
                trace.lines.append(activity.line(ms))
                if let outStatus, let id = trace.counts[3] {
                    let rc = trace.sample(outStatus, on: link, id: id, phase: "gap")
                    if failure == nil && rc != 0 { throw TrialError.usb("pipe 3 gap", rc) }
                }
            }
            if let failure { throw failure }
        }
        if let hold, let sample {
            let age = link.now - hold.start
            guard age < holdLimit else { throw FileStop.expired }
            defer { sample.observeCallbacks(data:data?.callbackTime,rx:rx?.callbackTime,tx:tx?.callbackTime) }
            if try sample.step(link, incoming:data, ready:age >= 1 && hold.sent > 0 && hold.received > 0 && watch.fresh(at:ms),
                               start:trace.start,watch:watch,beatSubmitted:tx == nil || tx?.result != nil ? nil : trace.lastSubmit[3],
                               report:report) {
                try link.ensureVendorStopped()
                fileHeartbeat = "observationEnded"
                return stats
            }
        }
        if let hold, let reverseTransfer {
            let age = link.now - hold.start
            guard age < holdLimit else { throw ReceiveImageError.timeout }
            if try reverseTransfer.step(link,incoming:data,ready:age >= 2 && hold.sent > 0 && hold.received > 0 && watch.fresh(at:ms),report:report) {
                return stats
            }
        }
        if let hold, let image {
            let age = link.now - hold.start
            guard image.finished != nil || age < holdLimit else { throw OfferFailure.expired }
            if try image.step(link, incoming:data, ready:age >= 1 && hold.sent > 0 && hold.received > 0 && watch.fresh(at:ms),
                              report:report) {
                if let tx {
                    try tx.check()
                    guard tx.result != nil else { throw MonitorFailure.unfinishedWrite }
                }
                try link.ensureVendorStopped()
                return stats
            }
            if let finished = image.finished { endMs = trace.ms(finished + FixedImageLink.observation) }
        }
        if let hold, let sync {
            let age = link.now - hold.start
            if age < holdLimit {
                let clock = FileClock(start:trace.start,watch:watch,
                                      submitted:tx == nil || tx?.result != nil ? nil : trace.lastSubmit[3],
                                      ready:age >= 2 && hold.sent > 0 && hold.received > 0 && watch.fresh(at:ms))
                let active = try autoreleasepool {
                    try sync.step(link,incoming:data,canSend:age < holdLimit - 0.5,clock:clock,login:login,report:report)
                }
                if !active { return stats }
            } else if sync.writing { throw SyncFailure.unfinished }
        }
        if let slot = data, let (_, bytes) = slot.result {
            if slot.receivedGeneration != nil { slot.discardFrame() }
            trace.observe(slot, at: ms)
            stats.dataReads += 1
            stats.dataBytes += bytes
            if bytes < slot.capacity { stats.partialReads += 1 }
            data = nil
            if receiveFixedText, let hold, slot.fixedTextMatched,
               let arrival = slot.callbackTime, arrival >= hold.start, arrival - hold.start < 60 {
                try link.ensureVendorStopped()
                report("Reverse fixed text matched")
                return stats
            }
        }
        if matched && !holdAfterLogin { return stats }
        if !activityMode && max(stats.maxReceiveGap, stats.maxSendGap) > HeartbeatTiming.silenceLimit {
            trace.lines.append("gap at=\(ms) inMs=\(ms - lastIn) outMs=\(ms - lastOut)")
            if let outStatus, let id = trace.counts[3] {
                // Preserve the original timeout as the primary failure.
                _ = trace.sample(outStatus, on: link, id: id, phase: "gap")
            }
        }
        if !activityMode {
            guard stats.maxReceiveGap <= HeartbeatTiming.silenceLimit else { throw MonitorFailure.receiveGap }
            guard stats.maxSendGap <= HeartbeatTiming.silenceLimit else { throw MonitorFailure.sendGap }
        }
        if let slot = rx, slot.result != nil {
            trace.observe(slot, at: ms)
            let bytes = UnsafeBufferPointer(start: slot.buffer, count: 63)
            if !bytes.elementsEqual(BridgeWire.heartbeat) { stats.differing += 1 }
            stats.received += 1
            lastIn = ms
            rx = nil
        }
        if tx?.result != nil {
            trace.observe(tx, at: ms)
            stats.sent += 1
            lastOut = ms
            tx = nil
            if let outStatus, stats.sent <= 2 {
                let rc = trace.sample(outStatus, on: link, id: stats.sent, phase: "completed")
                guard rc == 0 else { throw TrialError.usb("pipe 3 completed", rc) }
                if !holdAfterLogin { continue }
            }
        }
        if matched {
            let start = link.now
            hold = Hold(start: start, baseline: stats)
            endMs = trace.ms(start) + Int(holdLimit * 1000)
            nextReport = ms + 5000
            if sample != nil { report("Sample waiting for fresh heartbeats") }
            else if reverseTransfer is FileNoticeProbe { report("Reverse file notice waiting for fresh heartbeats") }
            else if reverseTransfer is ReverseFileLink { report("Reverse file waiting for fresh heartbeats") }
            else if reverseTransfer != nil { report("Reverse image waiting for fresh heartbeats") }
            else if image != nil { report("Image transfer limit 60 s plus \(Int(FixedImageLink.observation)) s after final write") }
            else { report("Handshake confirmed at=\(ms) " + (sync != nil ? "sync paused" : (fixedTextStatus == nil ? "starting 60 s observation" : "waiting for fresh heartbeats"))) }
            if receiveFixedText {
                report("Ready for Windows copy")
                fflush(stdout)
            }
        }
        hold?.measure(stats)
        if let hold, let fixedTextStatus {
            if let slot = textWrite, let textStarted {
                try slot.check()
                guard (slot.callbackTime ?? link.now) - textStarted <= 10 else { throw FixedTextFailure.writeTimeout }
                if let done = slot.callbackTime, slot.result != nil {
                    trace.observe(slot, at: ms)
                    textCompleted = done
                    textWrite = nil
                    report("Fixed text USB write completed. Windows paste unverified.")
                }
            }
            if let textCompleted, link.now - textCompleted >= 5 {
                try link.ensureVendorStopped()
                return stats
            }
            if textStarted == nil && hold.sent > 0 && hold.received > 0 && watch.fresh(at:ms) && link.now - hold.start >= 1 {
                try link.ensureVendorStopped()
                let rc = fixedTextStatus()
                guard rc == 0 else { throw TrialError.usb("pipe 1 fixed text", rc) }
                let slot = try OperationSlot(fixedTextOnly: ())
                textStarted = link.now
                try trace.submit(slot, to: link)
                textWrite = slot
                report("Fixed text queued once at=\(ms) command=0x39")
            }
        }
        if image == nil, let hold, link.now - hold.start >= holdLimit {
            if receiveFixedText { throw FixedTextFailure.noMatch }
            if fixedTextStatus != nil { throw FixedTextFailure.noCompletion }
            guard tx == nil else { throw MonitorFailure.unfinishedWrite }
            guard hold.sent > 0, hold.received > 0 else { throw HoldFailure.missingTraffic }
            try link.ensureVendorStopped()
            return stats
        }
        if hold == nil && ms >= endMs {
            if login != nil { throw LoginFailure.replyTimeout }
            guard tx == nil else { throw MonitorFailure.unfinishedWrite }
            return stats
        }
        if ms >= nextReport {
            sample?.progress("periodic",now:link.now,start:trace.start,watch:watch,
                             beatSubmitted:tx == nil || tx?.result != nil ? nil : trace.lastSubmit[3],report:report)
            report("Progress \(stats)")
            if let hold { report(hold.line(stats)) }
            if activityMode { report(activity.line(ms)) }
            nextReport += 5000
        }
        // Match readAliveMsgDone: queue the data read before rearming heartbeat IN.
        if dataRead && stats.received > 0 && data == nil {
            let read = OperationSlot(dataRead: ())
            if receiveFixedText || sync != nil || image != nil || reverseTransfer != nil || sample != nil {
                read.reverseImageRead = reverseTransfer != nil && hold != nil
                read.watchDownload = hold != nil && (sample != nil || (image != nil && image?.finished == nil))
                read.compareFixedText = receiveFixedText && hold != nil
                if hold != nil { sync?.arm(read) }
                read.classifyReply = { bytes in
                    guard bytes[20] == 0xa1 else { return (nil, "") }
                    return (LoginProbe.classify(bytes).result, "")
                }
                if image != nil && hold != nil { read.classifyReply = FixedImageLink.classify }
            } else if login != nil { read.classifyReply = LoginProbe.classify }
            if login?.duplex == true {
                if fixedTextStatus == nil && !receiveFixedText && sync == nil && image == nil && reverseTransfer == nil && sample == nil { read.inspectPeer = LoginProbe.inspectPeer }
                else {
                    // Fixed text trials bypass the general XML parser.
                    read.inspectPeer = { bytes in
                        guard bytes[20] == 1 || bytes[20] == 2 else { return (false,false,nil) }
                        return LoginProbe.inspectPeer(bytes)
                    }
                }
            }
            try trace.submit(read, to: link)
            data = read
            login?.beginListening(at: link.now)
        }
        if rx == nil {
            let read = OperationSlot(pipe: 4, bytes: [UInt8](repeating: 0, count: 63))
            try trace.submit(read, to: link)
            rx = read
        }
        // Reserve the final 200 ms for completion, never send after the deadline.
        var candidate = timing
        if tx == nil && ms < endMs - 200 && candidate.due(at: ms),
           simulationHeartbeat?() ?? (sample ?? sync?.files?.sender)?.allowsHeartbeat(at: trace.ms(link.now)) ?? true {
            let id = stats.sent + 1
            if let outStatus {
                let rc = trace.sample(outStatus, on: link, id: id, phase: "before")
                guard rc == 0 else { throw TrialError.usb("pipe 3 before", rc) }
                let after = trace.ms(link.now)
                let lastEvidence = activityMode ? activity.inbound : min(lastIn, lastOut)
                let expired = login == nil ? after - lastEvidence > HeartbeatTiming.silenceLimit :
                    after - activity.beatIn >= HeartbeatWatch.limit
                if after >= endMs - 200 || expired {
                    trace.lines.append("pipe=3 #\(id) skipped after status at=\(after)")
                    continue
                }
                // Measure the next interval from submission, not the start of a slow query.
                _ = timing.due(at: after)
            } else {
                timing = candidate
            }
            let write = OperationSlot(pipe: 3, bytes: BridgeWire.heartbeat)
            try trace.submit(write, to: link)
            tx = write
            if let outStatus, id <= 2 {
                let rc = trace.sample(outStatus, on: link, id: id, phase: "queued")
                guard rc == 0 else { throw TrialError.usb("pipe 3 queued", rc) }
            }
        }
        if hold == nil, let login, stats.received > 0, stats.sent > 0, login.needsWrite {
            try link.ensureVendorStopped()
            let write = try login.prepare()
            report("frame OUT \(LoginProbe.classify(UnsafeBufferPointer(start: write.buffer, count: write.capacity)).summary)")
            let submitted = link.now
            try trace.submit(write, to: link)
            login.queued(write, at: submitted)
        }
        let begin = trace.ms(link.now)
        if let remaining = (sample ?? sync?.files?.sender)?.pauseRemainingMs(at:begin), remaining < 20 {
            link.poll(maxWaitMs:remaining)
        } else {
            link.poll()
        }
        let duration = trace.ms(link.now) - begin
        trace.maxPoll = max(trace.maxPoll, duration)
        if duration >= 100 { trace.lines.append("poll=\(begin) duration=\(duration)") }
    }
}
