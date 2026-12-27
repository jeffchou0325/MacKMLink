func rejects(_ error: WireError, _ action: () throws -> Void) {
    do { try action(); fatalError("Accepted bad input") }
    catch let e as WireError where e == error { return }
    catch { fatalError("Unexpected error: \(error)") }
}

// Synthetic values only. Expected bytes are specified separately from the encoder.
precondition(BridgeWire.heartbeat.count == 63 && BridgeWire.heartbeat.first == 1 &&
             BridgeWire.heartbeat.dropFirst().allSatisfy { $0 == 0 })
let login = Login(os: 42, codePage: 0x1234, name: "測A")
let command: [UInt8] = [1,42,18,52,4,0xe6,0xb8,0xac,65]
let encoded = try login.encoded()
precondition(encoded == command)
let decoded = try Login.parse(command, bigEndian: true)
let peer = try Login.parse([1,42,52,18] + command.dropFirst(4), bigEndian: false)
precondition(decoded == login && peer == login)
let part = Fragment(serial: 0x102, message: 7, index: 0, count: 1, payload: command)
let header: [UInt8] = [2,1,0,0,7,0,0,0,0,0,0,0,1,0,0,0,9,0,0,0]
let frame = try part.encoded()
let fixture = header + command + [UInt8](repeating: 0, count: 262104 - 9) + header
precondition(frame == fixture)
let parsed = try Fragment.parse(fixture)
precondition(parsed == part)
let full = Fragment(serial: 1, message: 1, index: 0, count: 2, payload: [UInt8](repeating: 7, count: 262104))
let roundTrip = try Fragment.parse(full.encoded())
precondition(roundTrip == full)
// The final fragment of an 8 MiB file block follows 32 full frames.
for n in [1, 8*1024*1024 + 17 - 32*Fragment.capacity, Fragment.capacity-1, Fragment.capacity] {
    let payload = [UInt8](repeating:0xa5,count:n)
    let tail = Fragment(serial:37,message:5,index:32,count:33,payload:payload)
    let wire = try tail.encoded()
    let decodedTail = try Fragment.parse(wire)
    precondition(decodedTail == tail && wire.count == 262144)
    precondition(wire[20..<(20+n)].elementsEqual(payload))
    precondition(wire[(20+n)..<262124].allSatisfy { $0 == 0 })
    precondition(wire.prefix(20).elementsEqual(wire.suffix(20)))
}
rejects(.invalidLength) { _ = try Login(os: 0, codePage: 0, name: String(repeating:"a", count:256)).encoded() }
rejects(.invalidLogin) { _ = try Login.parse([1,0,0,0,1,0xff], bigEndian: true) }
rejects(.invalidLogin) { _ = try Login.parse(Array(command.dropLast()), bigEndian: true) }
rejects(.invalidFrame) { _ = try Fragment.parse(Array(frame.dropLast())) }
var bad = frame
bad[0] ^= 1
rejects(.invalidFrame) { _ = try Fragment.parse(bad) }
bad = frame
for offset in [0, frame.count - 20] { bad[offset+19] = 0xff }
rejects(.invalidLength) { _ = try Fragment.parse(bad) }
bad = frame
for offset in [0, frame.count - 20] { bad[offset+8] = 1 }
rejects(.invalidSequence) { _ = try Fragment.parse(bad) }
print("Offline OK: heartbeat, UTF-8 login, code page byte orders, frame layout, full fragment, 7 rejection cases")
