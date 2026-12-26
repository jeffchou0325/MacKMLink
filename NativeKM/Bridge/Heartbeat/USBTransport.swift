import Foundation
import IOKit

private func check(_ code: IOReturn, _ step: String) throws {
    if code != 0 { throw TrialError.usb(step, code) }
}

private func field(_ item: io_object_t, _ key: String) -> Int? {
    (IORegistryEntryCreateCFProperty(item,key as CFString,nil,0)?.takeRetainedValue() as? NSNumber)?.intValue
}

func vendorGuard() throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-ix", "U3MacKMLink|U3MacKMLinkShell|GoBridgeDemonU3"]
    try p.run()
    p.waitUntilExit()
    guard p.terminationReason == .exit && p.terminationStatus == 1 else { throw TrialError.vendorActive }
}

func live() throws {
    try withHeartbeatUSB { link in try exchange(link, report: { print($0) }) }
    print("One OUT completed and one matching IN observed. Login not tested.")
}

protocol HeartbeatUSB: Transport {
    func heartbeatOutStatus() -> Int32
    func loginOutStatus() -> Int32
}

func withHeartbeatUSB(_ body: (HeartbeatUSB) throws -> Void) throws {
    try withDataInterface { link, _ in try body(link) }
}

// The service is retained for this scope only. Control must be a sibling of this interface.
func withDataInterface(_ body: (HeartbeatUSB, io_service_t) throws -> Void) throws {
    try vendorGuard()
    var it: io_iterator_t = 0
    try check(IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &it), "enumerate")
    defer { IOObjectRelease(it) }
    var matches = [io_service_t]()
    defer { for item in matches { IOObjectRelease(item) } }
    while true {
        let item = IOIteratorNext(it)
        if item == 0 { break }
        defer { IOObjectRelease(item) }
        guard field(item,"bInterfaceNumber") == 5, field(item,"bInterfaceClass") == 255 else { continue }
        var parent: io_service_t = 0
        try check(IORegistryEntryGetParentEntry(item, kIOServicePlane, &parent), "parent")
        defer { IOObjectRelease(parent) }
        if field(parent,"idVendor") == 0x0ea0 && field(parent,"idProduct") == 0x7301 && field(parent,"bcdDevice") == 256 {
            try check(IOObjectRetain(item), "retain")
            matches.append(item)
        }
    }
    guard matches.count == 1, IOIteratorIsValid(it) != 0 else { throw TrialError.deviceCount }
    var ref: USBTransport.Handle?
    try check(getInterface(matches[0], &ref), "interface client")
    guard let ref, let api = ref.pointee?.pointee else { throw TrialError.unexpectedLayout }
    defer { _ = api.Release(ref) }
    try check(api.USBInterfaceOpen(ref), "open")
    defer { _ = api.USBInterfaceClose(ref) }
    var raw: Unmanaged<CFRunLoopSource>?
    try check(api.CreateInterfaceAsyncEventSource(ref, &raw), "event source")
    guard let source = raw?.takeRetainedValue() else { throw TrialError.unexpectedLayout }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
    defer { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode) }
    let link = USBTransport(ref: ref, api: api)
    try body(link, matches[0])
    try vendorGuard()
}

private struct USBTransport: HeartbeatUSB {
    typealias Handle = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface500>?>
    let ref: Handle
    let api: IOUSBInterfaceInterface500
    func heartbeatOutStatus() -> Int32 { api.GetPipeStatus(ref, 3) }
    func loginOutStatus() -> Int32 { api.GetPipeStatus(ref, 1) }
    func ensureVendorStopped() throws { try vendorGuard() }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func layout() throws -> [Pipe] {
        var alt: UInt8 = 0, count: UInt8 = 0
        try check(api.GetAlternateSetting(ref, &alt), "alt")
        try check(api.GetNumEndpoints(ref, &count), "count")
        guard alt == 0, count == 4 else { throw TrialError.unexpectedLayout }
        return try (1...4).map { i in
            var dir: UInt8 = 0, num: UInt8 = 0, kind: UInt8 = 0, interval: UInt8 = 0
            var size: UInt16 = 0
            try check(api.GetPipeProperties(ref, UInt8(i), &dir, &num, &kind, &size, &interval), "properties")
            guard dir < 2, num < 16 else { throw TrialError.unexpectedLayout }
            let pipe = Pipe(address: num | (dir << 7), type: kind, maxPacket: size)
            print("pipe \(i)", pipe)
            return pipe
        }
    }
    func submit(_ op: OperationSlot) throws {
        // Callback owns the buffer until completion, even if cancellation is late.
        let token = Unmanaged.passRetained(op)
        let callback: IOAsyncCallback1 = { context, rc, size in
            guard let context else { return }
            let slot = Unmanaged<OperationSlot>.fromOpaque(context).takeRetainedValue()
            slot.callbackTime = ProcessInfo.processInfo.systemUptime
            slot.result = (rc, Int(bitPattern: size))
        }
        let rc: IOReturn
        switch op.pipe {
        case 2, 4: rc = api.ReadPipeAsync(ref, op.pipe, op.buffer, UInt32(op.capacity), callback, token.toOpaque())
        case 1, 3: rc = api.WritePipeAsync(ref, op.pipe, op.buffer, UInt32(op.capacity), callback, token.toOpaque())
        default: token.release(); throw TrialError.unexpectedLayout
        }
        if rc != 0 { token.release(); throw TrialError.usb("submit \(op.pipe)", rc) }
    }
    func poll() { CFRunLoopRunInMode(.defaultMode, 0.02, true) }
    func poll(maxWaitMs: Int) {
        CFRunLoopRunInMode(.defaultMode, Double(max(0,min(20,maxWaitMs))) / 1000, true)
    }
    func cancel(_ pipe: UInt8) { _ = api.AbortPipe(ref, pipe) }
}
