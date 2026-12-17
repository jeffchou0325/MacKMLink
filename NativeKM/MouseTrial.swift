import Foundation
import IOKit

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

func requireSuccess(_ rc: IOReturn, _ step: String) throws {
    guard rc == 0 else { throw Failure(String(format: "%@: 0x%08x", step, rc)) }
}

// One relative report. No buttons, scrolling or keyboard input.
func trial(dx: Int8 = 24, _ submit: (inout IOUSBDevRequestTO) throws -> Void) throws {
    var payload: [UInt8] = [0x20, UInt8(bitPattern: dx), 0, 0]
    try payload.withUnsafeMutableBytes { buffer in
        var req = IOUSBDevRequestTO()
        req.bmRequestType = 0x40
        req.bRequest = 9
        req.wValue = 0
        req.wIndex = 3
        req.wLength = 4
        req.pData = buffer.baseAddress
        req.noDataTimeout = 1000
        req.completionTimeout = 1500
        try submit(&req)
        guard req.wLenDone == 4 else { throw Failure("Short transfer: \(req.wLenDone)/4") }
    }
}

func number(_ service: io_object_t, _ key: String) -> Int? {
    let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)
    return (value?.takeRetainedValue() as? NSNumber)?.intValue
}

func matches(_ service: io_object_t) -> Bool {
    guard number(service,"idVendor") == 0x0ea0, number(service,"idProduct") == 0x7301,
          number(service,"bcdDevice") == 256 else { return false }
    var children: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == 0 else { return false }
    defer { IOObjectRelease(children) }
    var mouse = false, vendor = false
    while true {
        let child = IOIteratorNext(children)
        if child == 0 { break }
        defer { IOObjectRelease(child) }
        switch number(child,"bInterfaceNumber") {
        case 3: mouse = number(child,"bInterfaceClass") == 3 && number(child,"bInterfaceProtocol") == 2
        case 5: vendor = number(child,"bInterfaceClass") == 255
        default: break
        }
    }
    return mouse && vendor
}

func cycles(_ move: (Int8) throws -> Void) throws {
    for (i, dx) in [Int8(48), -48, 48, -48, 48, -48].enumerated() {
        if i > 0 { Thread.sleep(forTimeInterval: 1) }
        try move(dx)
    }
}

func liveTrial(repeatMotion: Bool = false) throws {
    var iterator: io_iterator_t = 0
    try requireSuccess(IOServiceGetMatchingServices(kIOMainPortDefault,
        IOServiceMatching("IOUSBHostDevice"), &iterator), "USB enumeration")
    defer { IOObjectRelease(iterator) }
    var devices: [io_service_t] = []
    defer { for item in devices { IOObjectRelease(item) } }
    while true {
        let item = IOIteratorNext(iterator)
        if item == 0 { break }
        if matches(item) { devices.append(item) } else { IOObjectRelease(item) }
    }
    guard devices.count == 1, IOIteratorIsValid(iterator) != 0 else {
        throw Failure("Expected one matching SmartKMLink on a stable bus")
    }
    var handle: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface500>?>?
    try requireSuccess(connectKM(devices[0], &handle), "USB user client")
    guard let handle, let api = handle.pointee?.pointee else { throw Failure("Missing USB interface") }
    defer { _ = api.Release(handle) }
    func send(_ dx: Int8) throws {
        if repeatMotion {
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            check.arguments = ["-ix", "U3MacKMLink|U3MacKMLinkShell|GoBridgeDemonU3"]
            try check.run()
            check.waitUntilExit()
            guard check.terminationStatus == 1 else { throw Failure("Cannot confirm vendor exit") }
        }
        try trial(dx: dx) { request in
            try requireSuccess(api.DeviceRequestTO(handle, &request), "DeviceRequestTO")
        }
        print(Date().timeIntervalSince1970, "USB accepted 4 bytes", dx)
    }
    if repeatMotion { try cycles(send) } else { try send(24) }
}

func offline() throws {
    var calls = 0
    try trial { req in
        calls += 1
        let data = Array(UnsafeRawBufferPointer(start: req.pData, count: Int(req.wLength)))
        guard req.bmRequestType == 64, req.bRequest == 9, req.wValue == 0,
              req.wIndex == 3, data == [32,24,0,0], req.noDataTimeout > 0,
              req.completionTimeout > 0 else { throw Failure("Unexpected report") }
        req.wLenDone = 4
    }
    guard calls == 1 else { throw Failure("Unexpected repeat") }
    for short in [true,false] {
        calls = 0
        do {
            try trial { req in
                calls += 1
                if short { req.wLenDone = 2 } else { throw Failure("mock timeout") }
            }
            throw Failure("Unexpected success")
        } catch let e as Failure {
            guard calls == 1, e.description == (short ? "Short transfer: 2/4" : "mock timeout") else { throw e }
        }
    }
    var sequence: [UInt8] = []
    try cycles { dx in
        try trial(dx: dx) { req in
            let bytes = Array(UnsafeRawBufferPointer(start: req.pData, count: Int(req.wLength)))
            guard bytes == [32, sequence.count % 2 == 0 ? 48 : 208, 0, 0] else { throw Failure("Bad cycle") }
            sequence.append(bytes[1])
            print(Date().timeIntervalSince1970, dx)
            req.wLenDone = 4
        }
    }
    guard sequence.count == 6 else { throw Failure("Unexpected count") }
    print("Offline OK: single, short write, timeout, three cycles. No USB access.")
}

do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case [], ["--offline"]: try offline()
    case ["--live-once"]: try liveTrial()
    case ["--live-three-cycles"]: try liveTrial(repeatMotion: true)
    default: throw Failure("Invalid arguments. Default mode is offline.")
    }
} catch {
    print(error)
    exit(1)
}
