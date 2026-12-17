import Foundation

@main enum Checks {
    static func main() throws {
        var count = 0
        func check(_ ok: Bool, _ label: String) {
            guard ok else { fatalError(label) }
            count += 1
        }
        let pair = SimulatedPair()
        let a = PlainText.fixture, b = ReverseFixture.text
        pair.mac.copy("before")
        pair.windows.copy("another")
        check(!pair.enabled && pair.mac.reads + pair.windows.reads == 0, "starts paused")
        pair.setEnabled(true)
        check(pair.sent == 0 && pair.mac.reads + pair.windows.reads == 0, "no initial export")
        pair.mac.copy(a)
        check(pair.sent == 1 && pair.windows.value == a && pair.windows.writes == 1, "Mac to Windows")
        check(pair.mac.writes == 0 && pair.windows.reads == 0, "no reflected observer read")
        pair.mac.copy(a)
        check(pair.sent == 1 && pair.duplicates == 1, "duplicate source")
        pair.windows.copy(a.replacingOccurrences(of:"\n",with:"\r\n"))
        check(pair.sent == 1 && pair.duplicates == 2, "CRLF echo")
        pair.windows.copy(b)
        check(pair.mac.value == b && pair.sent == 2 && pair.mac.writes == 1, "Windows to Mac")
        pair.mac.copy(a)
        check(pair.sent == 3 && pair.windows.value == a, "A B A permitted")
        pair.mac.copy("e\u{301}")
        pair.windows.copy("é")
        check(pair.sent == 4 && pair.duplicates == 3, "NFC echo")
        let token = pair.left.generation
        let callback = pair.mac.onChange
        let frame = try Fragment(serial: 4,message: 4,index: 0,count: 1,payload: PlainText.command(a)).encoded()
        let reads = pair.mac.reads + pair.windows.reads
        pair.setEnabled(false)
        pair.mac.copy("paused Mac")
        pair.windows.copy("paused Windows")
        check(pair.left.receive(frame,generation:token) == .paused, "pause inbound")
        callback?()
        check(pair.sent == 4 && pair.mac.reads + pair.windows.reads == reads, "paused observers")
        pair.setEnabled(true)
        let fresh = pair.left.generation
        check(token != fresh && pair.mac.value == "paused Mac" && pair.windows.value == "paused Windows", "resume no replay")
        check(pair.left.receive(frame,generation:token) == .stale, "stale inbound")
        pair.mac.copy(b)
        callback?()
        check(pair.sent == 5 && pair.windows.value == b && pair.mac.reads + pair.windows.reads == reads + 1, "stale observer")
        pair.setEnabled(true)
        pair.mac.copy(b)
        check(pair.sent == 5 && pair.left.generation == fresh, "idempotent switch")
        for value: String? in [nil,"","a\0b",String(repeating:"x",count:66000)] {
            pair.windows.copy(value)
            check(pair.result == .skipped && pair.mac.value == b && pair.sent == 5, "unsupported local change")
        }
        pair.windows.copy(a)
        check(pair.sent == 6 && pair.mac.value == a, "resume after unsupported copy")
        let macWrites = pair.mac.writes
        check(pair.left.receive(frame, generation:fresh) == .duplicate && pair.mac.writes == macWrites, "incoming echo")
        var corrupt = frame
        corrupt[0] ^= 1
        check(pair.left.receive(corrupt, generation:fresh) == .skipped && pair.mac.writes == macWrites, "invalid input")
        let board = SimulatedBoard()
        let endpoint = SyncEndpoint(board)
        endpoint.setEnabled(true)
        let id = endpoint.generation
        board.copy(a)
        check(endpoint.receive(frame,generation:id) == .conflict && board.writes == 0, "protect unprocessed copy")
        var synchronousEcho = SyncResult.failed
        let outcome = endpoint.changed(generation:id) { packet in
            synchronousEcho = endpoint.receive(packet,generation:id)
        }
        check(outcome == .sent && synchronousEcho == .duplicate, "synchronous echo")
        board.copy(b)
        check(endpoint.changed(generation:id) { _ in throw TextError.unsupported } == .failed, "send failed")
        check(endpoint.changed(generation:id) { _ in fatalError("unexpected repeat") } == .unchanged, "no retry queue")
        board.copy(b)
        check(endpoint.changed(generation:id) { _ in } == .sent, "new explicit copy after failure")
        let before = pair.sent
        for i in 0..<100 {
            let source = i.isMultiple(of:2) ? pair.mac : pair.windows
            source.copy("Synthetic-\(i) 中文 🙂")
            source.copy("Synthetic-\(i) 中文 🙂")
        }
        check(pair.sent == before + 100 && pair.mac.value == pair.windows.value, "100 alternating updates")
        let fields = Mirror(reflecting:pair.left).children.compactMap { $0.label }
        check(Set(fields) == Set(["port","generation","enabled","observed","key","last","applying","sequence"]), "no history fields")
        pair.setEnabled(false)
        for field in Mirror(reflecting:pair.left).children where field.label == "key" || field.label == "last" {
            check(Mirror(reflecting:field.value).children.isEmpty, "pause clears secret state")
        }
        print("PASS: \(count) offline checks. Simulated ports and synthetic frames only.")
    }
}
