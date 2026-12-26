import Foundation

enum SyncControl { case paused, enabled, stop }
enum SyncFailure: Error { case writeTimeout, sendFailed, unfinished }

// One session on the monitor's thread. The login exchange used messages 1 and 2.
final class TextSyncLink {
    let endpoint: SyncEndpoint
    let files: ClipboardFiles?
    let images: ClipboardImages?
    private let state: () -> SyncControl
    private let pipeStatus: () -> Int32
    private(set) var logout: SessionLogout?
    private var pending: OperationSlot?
    private var submitted: TimeInterval = 0
    private var nextPoll: TimeInterval = 0
    private var lastTick: TimeInterval?
    private(set) var remaining: TimeInterval = 180
    var display: (Int) -> Void = { _ in }
    var writing: Bool { (pending != nil && pending?.result == nil) || images?.busy == true || files?.busy == true }
    private(set) var skipped = 0, otherFrames = 0
    private(set) var sent = 0, applied = 0, duplicates = 0, conflicts = 0

    init(port: TextPort, state: @escaping () -> SyncControl, pipeStatus: @escaping () -> Int32, images: ImageClipboardPort? = nil, files: FileSyncPort? = nil) {
        let images = (files ?? images).map { ClipboardImages(port:$0,status:pipeStatus,control:state) }
        self.images = images
        self.files = files.flatMap { port in images.map { ClipboardFiles(port:port,status:pipeStatus,sequence:$0.sequence) } }
        endpoint = SyncEndpoint(port, afterSequence: 2)
        self.state = state
        self.pipeStatus = pipeStatus
    }

    func arm(_ slot: OperationSlot) {
        slot.mixedClipboardRead = images != nil
        slot.syncGeneration = { [weak self] in
            // The already armed read may carry the logout reply, even when paused.
            guard let self, self.endpoint.enabled || self.logout?.finished == false else { return nil }
            return self.endpoint.generation
        }
    }

    // Consume controls before applying any completion delivered in the same poll.
    func step(_ link: Transport, incoming: OperationSlot?, canSend: Bool, clock: FileClock? = nil, login: LoginProbe? = nil,
              report: (String)->Void = { _ in }) throws -> Bool {
        let control = state()
        if let logout {
            // Pump the window above, but never return to the clipboard routes.
            return try !logout.step(link,incoming:incoming)
        }
        if control == .stop {
            guard let files, let images, let clock, let login else { return false }
            endpoint.setEnabled(false)
            images.reset()
            // A failed or incomplete Pipe 1 operation must never be mistaken for idle.
            if let pending {
                try pending.check()
                guard (pending.callbackTime ?? link.now) - submitted < 10 else { throw SyncFailure.writeTimeout }
            }
            let exchange = SessionLogout()
            logout = exchange
            // A completion already present at the stop boundary predates our logout.
            if let slot = incoming, let (_,length) = slot.result {
                guard length == slot.capacity else { throw TrialError.shortTransfer }
                slot.discardFrame()
            }
            try exchange.begin(link,login:login,sequence:images.sequence,files:files,
                               status:pipeStatus,clock:clock,busy:pending != nil || writing || !canSend,report:report)
            return exchange.result == nil
        }
        let now = link.now
        if files == nil, let lastTick, endpoint.enabled { remaining = max(0, remaining - (now - lastTick)) }
        lastTick = now
        display(Int(ceil(remaining)))
        if remaining <= 0 {
            if writing { throw SyncFailure.unfinished }
            return false
        }
        if control == .paused {
            endpoint.setEnabled(false)
            images?.reset()
            // Never continue a partially advertised image in a new generation.
            if images?.busy == true || files?.busy == true { return false }
        }
        if let pending {
            try pending.check()
            guard (pending.callbackTime ?? link.now) - submitted <= 10 else { throw SyncFailure.writeTimeout }
            if pending.result != nil {
                sent += 1
                self.pending = nil
            }
        }
        if control == .enabled && !endpoint.enabled && pending == nil {
            endpoint.setEnabled(true)
            nextPoll = link.now
        }
        if let slot = incoming, let (_,size) = slot.result {
            if !endpoint.enabled { report("Sync IN route=paused") }
            else if size != slot.capacity { report("Sync IN route=shortFrame") }
            else if slot.receivedGeneration == nil { report("Sync IN route=unclassified") }
            else if slot.receivedGeneration != endpoint.generation { report("Sync IN route=stale") }
            else if let images, images.busy && slot.buffer[20] == 0x39 &&
                (8..<12).allSatisfy({ slot.buffer[$0] == 0 }) { report(images.busySummary(slot)) }
        }
        guard endpoint.enabled else { return true }
        if let files, files.busy {
            guard let clock else { throw TrialError.unexpectedLayout }
            try files.advance(link,incoming:incoming,endpoint:endpoint,clock:clock,report:report)
            return true
        }
        if let images, images.busy {
            try autoreleasepool { try images.advance(link,incoming:incoming,endpoint:endpoint) }
            return true
        }
        if let slot = incoming, let token = slot.receivedGeneration {
            defer { slot.discardFrame() }
            if token == endpoint.generation {
                if let files, let clock, files.beginRemote(slot,endpoint:endpoint,
                    canStart:canSend && pending == nil && clock.ready) {
                    images?.reset()
                    if files.busy { try files.advance(link,incoming:slot,endpoint:endpoint,clock:clock,report:report) }
                    return true
                }
                if let images {
                    if images.beginIfImage(slot,endpoint:endpoint,canStart:canSend && pending == nil && remaining > 0.5,on:link) {
                        report("Sync IN route=image")
                        if images.busy { try images.advance(link,incoming:slot,endpoint:endpoint) }
                        return true
                    }
                    if slot.buffer[20] != 0x39 {
                        otherFrames += 1
                        let kind: StaticString
                        if (8..<12).contains(where:{ slot.buffer[$0] != 0 }) { kind = "continuation" }
                        else {
                            switch slot.buffer[20] {
                            case 0xa1: kind = "ack"
                            case 0xad,0xa4: kind = "info"
                            case 0x10,0x0b:
                                kind = "download"
                                if files != nil {
                                    report("Clipboard file stage=idle opcode=\(slot.buffer[20])")
                                    fflush(stdout)
                                }
                            default: kind = "other"
                            }
                        }
                        report("Sync IN route=nonXML command=\(kind)")
                        return true
                    }
                }
                let diagnostic = TextReceiveDiagnostic()
                let result = autoreleasepool {
                    endpoint.receive(Array(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity)),
                                     generation: token, diagnostic: diagnostic)
                }
                switch result {
                case .applied: applied += 1; images?.reset(); report(diagnostic.summary("applied"))
                case .duplicate: duplicates += 1; report(diagnostic.summary("duplicate"))
                case .conflict: conflicts += 1; report(diagnostic.summary("conflict"))
                case .skipped: skipped += 1; report(diagnostic.summary("skipped"))
                default: report(diagnostic.summary("ignored"))
                }
            }
        }
        guard canSend, remaining > 0.5, pending == nil, link.now >= nextPoll else { return true }
        nextPoll = link.now + 0.15
        var failure: Error?
        let result = autoreleasepool {
            endpoint.changed(generation: endpoint.generation) { frame in
                do {
                    let slot = try OperationSlot(syncFrame: frame)
                    let rc = pipeStatus()
                    guard rc == 0 else { throw TrialError.usb("pipe 1 text",rc) }
                    submitted = link.now
                    images?.sequence.stamp(slot)
                    try link.submit(slot)
                    pending = slot
                } catch {
                    failure = error
                    throw error
                }
            }
        }
        if result == .sent { images?.reset() }
        if result == .skipped, let images {
            if files?.local(endpoint.observed) == true { images.reset(); return true }
            autoreleasepool { images.offerLocal(revision:endpoint.observed,on:link) }
        }
        if result == .failed { throw failure ?? SyncFailure.sendFailed }
        if result == .duplicate { duplicates += 1 }
        return true
    }

    func finish(_ link: Transport, report: (String) -> Void) {
        endpoint.setEnabled(false)
        if let logout {
            logout.finish(link)
            let result = logout.result.map { String(describing:$0) } ?? "aborted"
            report("Clipboard logout result=\(result) written=\(logout.completed != nil)")
            fflush(stdout)
        }
        if let files {
            files.finish(link)
            report("Clipboard files sent=\(files.sent) applied=\(files.applied)")
        } else if images != nil {
            report("Clipboard activeMs=\(Int((180 - remaining) * 1000)) countdownComplete=\(remaining == 0)")
        }
        images?.finish(link,report:report)
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        report("Sync sent=\(sent) applied=\(applied) duplicates=\(duplicates) conflicts=\(conflicts) skipped=\(skipped) otherFrames=\(otherFrames)")
    }
}
