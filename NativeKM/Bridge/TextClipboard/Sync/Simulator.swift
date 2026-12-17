import Foundation

final class SimulatedBoard: TextPort {
    private(set) var revision: UInt64 = 0
    private(set) var value: String?
    private(set) var reads = 0
    private(set) var writes = 0
    var onChange: (() -> Void)?

    func currentText() -> String? {
        reads += 1
        return value
    }

    func copy(_ text: String?) {
        value = text
        revision &+= 1
        onChange?()
    }

    func replace(_ text: String, ifRevision expected: UInt64) -> UInt64? {
        guard revision == expected else { return nil }
        writes += 1
        let next = revision &+ 1
        copy(text)
        return next
    }
}

final class SimulatedPair {
    enum Side { case mac, windows }
    let mac = SimulatedBoard()
    let windows = SimulatedBoard()
    lazy var left = SyncEndpoint(mac)
    lazy var right = SyncEndpoint(windows)
    private(set) var sent = 0, duplicates = 0
    private(set) var result = SyncResult.paused
    var enabled: Bool { left.enabled && right.enabled }

    func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        left.setEnabled(on)
        right.setEnabled(on)
        result = on ? .unchanged : .paused
        if on {
            let a = left.generation, b = right.generation
            mac.onChange = { [weak self] in self?.transfer(.mac, from: a, to: b) }
            windows.onChange = { [weak self] in self?.transfer(.windows, from: b, to: a) }
        } else {
            mac.onChange = nil
            windows.onChange = nil
        }
    }

    private func transfer(_ side: Side, from: UInt64, to: UInt64) {
        let source = side == .mac ? left : right
        let target = side == .mac ? right : left
        var received: SyncResult?
        let sentResult = source.changed(generation: from) { frame in
            sent += 1
            let outcome = target.receive(frame, generation: to)
            received = outcome
            if outcome != .applied && outcome != .duplicate { throw TextError.unsupported }
        }
        result = received ?? sentResult
        if result == .duplicate { duplicates += 1 }
    }
}
