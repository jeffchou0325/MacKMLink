import Foundation

enum SyncControl { case paused, enabled, stop }
enum SyncFailure: Error { case writeTimeout, sendFailed, unfinished }

// One session on the monitor's thread. The login exchange used messages 1 and 2.
final class TextSyncLink {
    let endpoint: SyncEndpoint
    private let state: () -> SyncControl
    private let pipeStatus: () -> Int32
    private var pending: OperationSlot?
    private var submitted: TimeInterval = 0
    private var nextPoll: TimeInterval = 0
    private var lastTick: TimeInterval?
    private(set) var remaining: TimeInterval = 180
    var display: (Int) -> Void = { _ in }
    var writing: Bool { pending != nil && pending?.result == nil }
    private(set) var sent = 0, applied = 0, duplicates = 0, conflicts = 0

    init(port: TextPort, state: @escaping () -> SyncControl, pipeStatus: @escaping () -> Int32) {
        endpoint = SyncEndpoint(port, afterSequence: 2)
        self.state = state
        self.pipeStatus = pipeStatus
    }

    func arm(_ slot: OperationSlot) {
        slot.syncGeneration = { [weak self] in
            guard let endpoint = self?.endpoint, endpoint.enabled else { return nil }
            return endpoint.generation
        }
    }

    // Consume controls before applying any completion delivered in the same poll.
    func step(_ link: Transport, incoming: OperationSlot?, canSend: Bool) throws -> Bool {
        let control = state()
        if control == .stop { return false }
        let now = link.now
        if let lastTick, endpoint.enabled { remaining = max(0, remaining - (now - lastTick)) }
        lastTick = now
        display(Int(ceil(remaining)))
        if remaining <= 0 {
            if writing { throw SyncFailure.unfinished }
            return false
        }
        if control == .paused { endpoint.setEnabled(false) }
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
        guard endpoint.enabled else { return true }
        if let slot = incoming, let token = slot.receivedGeneration {
            defer { slot.discardFrame() }
            if token == endpoint.generation {
                let result = autoreleasepool {
                    endpoint.receive(Array(UnsafeBufferPointer(start: slot.buffer, count: slot.capacity)),
                                     generation: token)
                }
                switch result {
                case .applied: applied += 1
                case .duplicate: duplicates += 1
                case .conflict: conflicts += 1
                default: break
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
                    try link.submit(slot)
                    pending = slot
                } catch {
                    failure = error
                    throw error
                }
            }
        }
        if result == .failed { throw failure ?? SyncFailure.sendFailed }
        if result == .duplicate { duplicates += 1 }
        return true
    }

    func finish(_ link: Transport, report: (String) -> Void) {
        endpoint.setEnabled(false)
        if let pending, pending.result == nil { link.cancel(1) }
        pending = nil
        report("Sync sent=\(sent) applied=\(applied) duplicates=\(duplicates) conflicts=\(conflicts)")
    }
}
