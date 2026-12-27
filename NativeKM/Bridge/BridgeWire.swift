// Wire model of the Mac sender. Not linked to IOKit or to the vendor runtime.
enum WireError: Error, Equatable {
    case invalidFrame, invalidLength, invalidLogin, invalidSequence
}

struct Login: Equatable {
    let os: UInt8
    let codePage: UInt16
    let name: String

    func encoded() throws -> [UInt8] {
        let bytes = Array(name.utf8)
        guard let length = UInt8(exactly: bytes.count) else { throw WireError.invalidLength }
        return [1, os, UInt8(codePage >> 8), UInt8(truncatingIfNeeded: codePage), length] + bytes
    }

    // The receiving code branches on peer byte order. Do not guess it from the name.
    static func parse(_ bytes: [UInt8], bigEndian: Bool) throws -> Login {
        guard bytes.count >= 5, bytes[0] == 1, bytes.count == 5 + Int(bytes[4]),
              let name = String(validating: bytes.dropFirst(5), as: UTF8.self) else {
            throw WireError.invalidLogin
        }
        let high = UInt16(bytes[bigEndian ? 2 : 3])
        let low = UInt16(bytes[bigEndian ? 3 : 2])
        return Login(os: bytes[1], codePage: high << 8 | low, name: name)
    }
}

struct Fragment: Equatable {
    static let frameSize = 0x40000
    static let capacity = frameSize - 40
    let serial, message, index, count: UInt32
    let payload: [UInt8]

    private func validate() throws {
        guard serial != 0, message != 0, index < count else { throw WireError.invalidSequence }
        guard !payload.isEmpty, payload.count <= Self.capacity else { throw WireError.invalidLength }
    }

    func encoded() throws -> [UInt8] {
        try validate()
        var bytes = [UInt8]()
        bytes.reserveCapacity(Self.frameSize)
        for word in [serial, message, index, count, UInt32(payload.count)] {
            for shift in [0, 8, 16, 24] { bytes.append(UInt8(truncatingIfNeeded: word >> shift)) }
        }
        let trailer = bytes
        bytes += payload
        // Bulk zero fill: a short final fragment can need almost a full frame of padding.
        if payload.count < Self.capacity {
            bytes += [UInt8](repeating: 0, count: Self.capacity - payload.count)
        }
        bytes += trailer
        return bytes
    }

    // Strict full frames only. No stream recovery or allocation from an untrusted count.
    static func parse(_ bytes: [UInt8]) throws -> Fragment {
        guard bytes.count == frameSize, bytes.prefix(20).elementsEqual(bytes.suffix(20)) else {
            throw WireError.invalidFrame
        }
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
        }
        let size = Int(word(16))
        guard size <= capacity else { throw WireError.invalidLength }
        let item = Fragment(serial: word(0), message: word(4), index: word(8), count: word(12),
                            payload: Array(bytes[20..<(20 + size)]))
        try item.validate()
        return item
    }
}

enum BridgeWire {
    static let heartbeat: [UInt8] = [1] + Array(repeating: 0, count: 62)
}

// Monotonic milliseconds. Never replay missed beats after a pause.
struct HeartbeatTiming {
    static let silenceLimit = 2000
    private var lastBeat: Int?

    mutating func due(at now: Int) -> Bool {
        if let lastBeat, now - lastBeat < 400 { return false }
        lastBeat = now
        return true
    }
}
