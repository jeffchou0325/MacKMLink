import Foundation
import CryptoKit

// A port exposes only its current value. Access is serialized by the caller.
protocol TextPort: AnyObject {
    var revision: UInt64 { get }
    func currentText() -> String?
    func replace(_ text: String, ifRevision: UInt64) -> UInt64?
}

enum SyncResult: Equatable {
    case paused, stale, unchanged, duplicate, skipped, conflict, failed, sent, applied
}

// The generation belongs to the local observer/transport callback, not the wire.
final class SyncEndpoint {
    private let port: TextPort
    private(set) var generation: UInt64 = 0
    private(set) var enabled = false
    private(set) var observed: UInt64 = 0

    // A sibling image transfer published to the same port. Its revision is not a local copy.
    func observeImageWrite(_ revision: UInt64) {
        observed = revision
        last = nil
    }
    private var key: SymmetricKey?
    private var last: HMAC<SHA256>.MAC?
    private var applying = false
    private var sequence: UInt32 = 0

    init(_ port: TextPort, afterSequence: UInt32 = 0) {
        self.port = port
        self.sequence = afterSequence
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        generation &+= 1
        enabled = on
        last = nil
        key = on ? SymmetricKey(size: .bits256) : nil
        if on { observed = port.revision }
    }

    // Never retain a text, frame or retry queue. Deduplicate the normalized wire payload.
    func changed(generation token: UInt64, send: ([UInt8]) throws -> Void) -> SyncResult {
        guard enabled, let key else { return .paused }
        guard token == generation else { return .stale }
        let revision = port.revision
        guard !applying, revision != observed else { return .unchanged }
        guard let text = port.currentText(), !text.isEmpty,
              let payload = try? PlainText.command(text) else {
            observed = revision
            last = nil
            return .skipped
        }
        guard token == generation, revision == port.revision else { return .conflict }
        let digest = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        observed = revision
        guard digest != last else { return .duplicate }
        sequence = sequence == UInt32.max ? 1 : sequence + 1
        last = digest // A synchronous peer may echo before send returns.
        do {
            try send(Fragment(serial: sequence, message: sequence, index: 0, count: 1,
                              payload: payload).encoded())
            return .sent
        } catch {
            if generation == token && observed == revision { last = nil }
            return .failed
        }
    }

    func receive(_ frame: [UInt8], generation token: UInt64, diagnostic d: TextReceiveDiagnostic? = nil) -> SyncResult {
        d?.reason = "paused"
        guard enabled, let key else { return .paused }
        d?.reason = "stale"
        guard token == generation else { return .stale }
        d?.reason = "localChange"
        guard !applying, port.revision == observed else { return .conflict }
        guard let text = try? PlainText.decode(frame,diagnostic:d) else { return .skipped }
        d?.reason = "emptyText"
        guard !text.isEmpty else { return .skipped }
        d?.reason = "reencode"
        guard let payload = try? PlainText.command(text) else { return .skipped }
        let digest = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        d?.reason = "duplicate"
        guard digest != last else { return .duplicate }
        d?.reason = "replaceFailed"
        applying = true
        defer { applying = false }
        guard let revision = port.replace(text, ifRevision: observed) else { return .conflict }
        d?.reason = "stale"
        guard generation == token else { return .stale }
        observed = revision
        last = digest
        d?.reason = "written"
        return .applied
    }
}
