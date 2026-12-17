import Foundation

// No live mode. Tests use fabricated identities, OS values and heartbeat marker.
guard CommandLine.arguments.count == 1 else { print("Offline tests only"); exit(2) }
let host = Login(os: 42, codePage: 0, name: "原型")
let remote = Login(os: 77, codePage: 0, name: "Peer")
let foreign = Session.Output.heartbeat([9] + Array(repeating: 0, count: 62))
let beat = Session.Output.heartbeat(BridgeWire.heartbeat)
func fresh() -> Session { Session(local: host, peerBigEndian: true) }
func frame(_ bytes: [UInt8], parts: UInt32 = 1) throws -> Session.Output {
    .frame(try Fragment(serial: 7, message: 8, index: 0, count: parts, payload: bytes).encoded())
}
// Independent fixture: big-endian extra length 10, followed by a synthetic tag.
var ok: [UInt8] = [161,1,0] + [UInt8](repeating: 0, count: 16)
ok += [3,0,0,0,10,79,83,86,69,82,83,73,79,78,77,0,0,0,0,0,0]
let success = try frame(ok)
func check(_ condition: Bool, _ name: String) {
    precondition(condition, name)
    print("PASS", name)
}
func reject<E: Error & Equatable>(_ expected: E, _ name: String, _ action: () throws -> Void) {
    do { try action(); fatalError("Accepted: " + name) }
    catch let error as E { check(error == expected, name) }
    catch { fatalError("Wrong error: " + name) }
}
func pending() throws -> Session {
    var s = fresh()
    _ = try s.receive(foreign, generation: 1)
    return s
}

var a = fresh()
var b = Session(local: remote, peerBigEndian: true)
check(try a.tick(0) == [beat], "first send")
check(try a.tick(399).isEmpty, "no early send")
check(try a.tick(400) == [beat], "400 ms tick")
check(a.phase == .probing, "sending alone does not establish presence")
let fromA = try a.receive(foreign, generation: 1)
let fromB = try b.receive(beat, generation: 1)
check(a.differingHeartbeats == 1 && a.phase == .awaitingReply, "different marker is diagnostic only")
check(try a.receive(beat, generation: 1).isEmpty, "no repeated login")
let replyA = try a.receive(fromB[0], generation: 1)
let replyB = try b.receive(fromA[0], generation: 1)
check(a.peer == remote && b.peer == host && a.phase == .awaitingReply, "crossed requests do not count as replies")
_ = try a.receive(replyB[0], generation: 1)
_ = try b.receive(replyA[0], generation: 1)
check(a.phase == .accepted(77) && b.phase == .accepted(42), "bidirectional simulated login")
reject(SessionError.wrongPhase, "duplicate response") { _ = try a.receive(replyB[0], generation: 1) }
for n in 2...1501 {
    let sent = try a.tick(n * 400)
    precondition(sent == [beat])
    let result = try a.receive(foreign, generation: 1)
    precondition(result.isEmpty)
}
check(a.phase == .accepted(77) && a.generation == 1, "10 minutes / 1500 intervals without relogin")
_ = try a.tick(602400)
check(a.phase == .accepted(77), "exactly 2000 ms still active")
let afterGap = try a.tick(602401)
check(a.phase == .probing && a.generation == 2 && a.peer == nil && afterGap == [beat], "2001 ms clears session")
let retry = try a.receive(foreign, generation: 2)
check(retry.count == 1, "new login on recovery")
reject(SessionError.stale, "old callback after recovery") { _ = try a.receive(success, generation: 1) }
_ = try a.receive(success, generation: 2)
check(a.phase == .accepted(77), "recovered with independent reply fixture")
a.disconnect()
check(a.generation == 3 && a.phase == .probing, "disconnect")
check(try a.tick(900000) == [beat], "no catch-up burst")
reject(SessionError.reversedClock, "clock reversal") { _ = try a.tick(1) }
reject(SessionError.wrongPhase, "unsolicited reply") { _ = try a.receive(success, generation: 3) }
reject(SessionError.invalidHeartbeat, "short heartbeat") { _ = try a.receive(.heartbeat([1]), generation: 3) }

var s = try pending()
for n in 1...5 {
    _ = try s.tick(n * 1000)
    _ = try s.receive(beat, generation: 1)
}
check(s.phase == .loginTimedOut, "heartbeats continue but login expires")
reject(SessionError.wrongPhase, "late reply") { _ = try s.receive(success, generation: 1) }
s = try pending()
var denied = ok
denied[2] = 1
_ = try s.receive(frame(denied), generation: 1)
check(s.phase == .rejected(1), "negative result")
s = try pending()
for (i, label) in [(0,"wrong command"),(1,"unrelated response"),(19,"unknown layout"),(24,"bad OS tag")] {
    var bad = ok
    bad[i] ^= 1
    reject(SessionError.invalidReply, label) { _ = try s.receive(frame(bad), generation: 1) }
}
reject(SessionError.invalidReply, "truncated OS field") { _ = try s.receive(frame(Array(ok.prefix(33))), generation: 1) }
reject(SessionError.invalidReply, "fragmented reply") { _ = try s.receive(frame(ok, parts: 2), generation: 1) }
reject(WireError.invalidFrame, "truncated envelope") { _ = try s.receive(.frame([1]), generation: 1) }
check(s.phase == .awaitingReply, "invalid replies never establish login")
_ = try s.receive(fromB[0], generation: 1)
var conflict = ok
conflict[33] = 88
reject(SessionError.unexpectedLogin, "conflicting peer OS") { _ = try s.receive(frame(conflict), generation: 1) }
var impossible = ok
impossible[23] = 255
reject(SessionError.invalidReply, "invalid OS extension length") { _ = try s.receive(frame(impossible), generation: 1) }
reject(SessionError.invalidReply, "partial trailing tag") { _ = try s.receive(frame(Array(ok.dropLast())), generation: 1) }
s = try pending()
for n in 1...6 { _ = try s.tick(400 * n) }
check(s.phase == .probing && s.generation == 2, "outbound traffic alone cannot keep a session alive")
s = try pending()
_ = try s.tick(1800)
_ = try s.receive(success, generation: 1)
_ = try s.tick(3800)
check(s.phase == .accepted(77), "valid inbound login refreshes activity")
_ = try s.tick(3801)
check(s.phase == .probing, "timeout measured from latest inbound activity")
