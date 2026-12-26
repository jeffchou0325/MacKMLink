import AppKit
import IOKit

enum InitFailure: Error, Equatable {
    case controlCount, badLength(UInt32), notReady
}

protocol StatusControl: AnyObject {
    func open() throws
    func read(_ request: inout IOUSBDevRequestTO) -> Int32
    func close() -> Int32
}

private func checked(_ rc: Int32, _ step: String) throws {
    guard rc == 0 else { throw TrialError.usb(step, rc) }
}

// Select by parent, not by the first interface 0 on the system.
final class USBControl: StatusControl {
    typealias Handle = UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface500>?>
    let handle: Handle
    let api: IOUSBInterfaceInterface500

    init(siblingOf data: io_service_t) throws {
        var parent: io_service_t = 0
        try checked(IORegistryEntryGetParentEntry(data, kIOServicePlane, &parent), "control parent")
        defer { IOObjectRelease(parent) }
        var it: io_iterator_t = 0
        try checked(IORegistryEntryGetChildIterator(parent, kIOServicePlane, &it), "control children")
        defer { IOObjectRelease(it) }
        var match: io_service_t = 0
        defer { if match != 0 { IOObjectRelease(match) } }
        while true {
            let child = IOIteratorNext(it)
            if child == 0 { break }
            defer { IOObjectRelease(child) }
            func number(_ name: String) -> Int? {
                (IORegistryEntryCreateCFProperty(child, name as CFString, nil, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            }
            guard number("bInterfaceNumber") == 0, number("bInterfaceClass") == 2,
                  number("bInterfaceSubClass") == 2, number("bInterfaceProtocol") == 255 else { continue }
            guard match == 0 else { throw InitFailure.controlCount }
            try checked(IOObjectRetain(child), "retain control")
            match = child
        }
        guard match != 0, IOIteratorIsValid(it) != 0 else { throw InitFailure.controlCount }
        var ref: Handle?
        try checked(getInterface(match, &ref), "control client")
        guard let ref, let table = ref.pointee?.pointee else { throw InitFailure.controlCount }
        handle = ref
        api = table
    }

    deinit { _ = api.Release(handle) }
    func open() throws { try checked(api.USBInterfaceOpen(handle), "open control") }
    func close() -> Int32 { api.USBInterfaceClose(handle) }
    func read(_ request: inout IOUSBDevRequestTO) -> Int32 {
        api.ControlRequestTO(handle, 0, &request)
    }
}

private func readStatus(_ control: StatusControl) throws -> (UInt8, UInt8) {
    var bytes = [UInt8](repeating: 0, count: 2)
    try bytes.withUnsafeMutableBytes { storage in
        var request = IOUSBDevRequestTO()
        request.bmRequestType = 0xc0
        request.bRequest = 0xf1
        request.wValue = 0
        request.wIndex = 0
        request.wLength = 2
        request.pData = storage.baseAddress
        request.noDataTimeout = 1000
        request.completionTimeout = 1000
        try checked(control.read(&request), "F1")
        guard request.wLenDone == 2 else { throw InitFailure.badLength(request.wLenDone) }
    }
    return (bytes[0], bytes[1])
}

func withReadyControl(_ control: StatusControl, guardVendor: () throws -> Void,
                      sleep: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:),
                      report: (String) -> Void = { print($0) }, body: () throws -> Void) throws {
    try guardVendor()
    try control.open()
    var closeResult: Int32 = 0
    do {
        defer {
            closeResult = control.close()
            report("control close rc=\(closeResult)")
        }
        let start = ProcessInfo.processInfo.systemUptime
        sleep(1)
        var stable = 0
        var ready = false
        for attempt in 1...12 {
            if attempt > 1 { sleep(0.5) }
            try guardVendor()
            let (a,b) = try readStatus(control)
            let awake = a & 8 == 0 && b & 10 == 2
            let aligned = (a ^ b) & 4 == 0
            stable = awake && aligned ? stable + 1 : 0
            // Conservatively require eight consecutive samples on the slower path.
            ready = stable > 0 && (a & 4 != 0 || stable >= 8)
            let elapsed = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
            let pair = String(format: "%02X %02X", a, b)
            report("F1 #\(attempt) elapsedMs=\(elapsed) status=\(pair) awake=\(awake) aligned=\(aligned) stable=\(stable) ready=\(ready)")
            if ready { break }
        }
        guard ready else { throw InitFailure.notReady }
        try guardVendor()
        try body()
    }
    try checked(closeResult, "close control")
}

func initializedLive(login: Bool = false, duplex: Bool = false, peerFirst: Bool = false,
                     holdAfterLogin: Bool = false, fixedText: Bool = false, receiveFixedText: Bool = false,
                     fixedImage: Bool = false, receiveImage: Bool = false, screenshotOffer: FixedOffer? = nil, sampleFile: Bool = false,
                     selectedFile: SelectedFile? = nil,
                     receiveFile: Bool = false, noticeOnly: Bool = false) throws {
    let sendingFile = sampleFile || selectedFile != nil
    guard !sendingFile || (login && duplex && peerFirst && holdAfterLogin && !fixedText &&
          !receiveFixedText && !fixedImage && !receiveImage && screenshotOffer == nil &&
          !(sampleFile && selectedFile != nil)) else { throw TrialError.unexpectedLayout }
    let sendingImage = fixedImage || screenshotOffer != nil
    guard !(receiveFile || noticeOnly) || (!(receiveFile && noticeOnly) && login && duplex && peerFirst && holdAfterLogin && !sendingFile &&
          !fixedText && !receiveFixedText && !sendingImage && !receiveImage) else { throw TrialError.unexpectedLayout }
    let approval = receiveFile ? MainActor.assumeIsolated { ReverseFileApproval() } : nil
    defer { if let approval { MainActor.assumeIsolated { approval.close() } } }
    var fileReceiver: ReverseFileLink?
    var receiver: ReverseImageLink?
    try withDataInterface { link, service in
        try validateHeartbeatPipes(link, dataRead: true)
        let control = try USBControl(siblingOf: service)
        try withReadyControl(control, guardVendor: vendorGuard) {
            if let approval {
                fileReceiver = ReverseFileLink(status:link.loginOutStatus,revision:{ NSPasteboard.general.changeCount },
                    approval:{ notice in MainActor.assumeIsolated { approval.poll(notice) } })
            }
            if receiveImage {
                receiver = ReverseImageLink(status:link.loginOutStatus, currentRevision:{ NSPasteboard.general.changeCount })
            }
            let incoming: (any ReverseTransfer)? = noticeOnly ? FileNoticeProbe() : ((receiver as (any ReverseTransfer)?) ?? fileReceiver)
            let probe = login ? LoginProbe(duplex: duplex, peerFirst: peerFirst, status: link.loginOutStatus) : nil
            _ = try monitor(link, dataRead: true, outStatus: link.heartbeatOutStatus,
                            activityMode: true, login: probe, holdAfterLogin: holdAfterLogin,
                            fixedTextStatus: fixedText ? link.loginOutStatus : nil,
                            receiveFixedText: receiveFixedText,
                            image: sendingImage ? FixedImageLink(status:link.loginOutStatus,
                                timeline:ImageTimeline(start:link.now, utcStart:Date()),prepared:screenshotOffer) : nil,
                            reverseTransfer: incoming, sample: sendingFile ? SampleFileLink(status:link.loginOutStatus,selected:selectedFile,
                                frameGuard:selectedFile == nil ? link.ensureVendorStopped : FileFrameGuard.check) : nil,
                            report: { print($0) })
        }
    }
    if noticeOnly { print("Reverse file notice trial ended. No download.") }
    else if let fileReceiver {
        try vendorGuard()
        try fileReceiver.publish(ReceivedFile.writeLocal)
        print("WINDOWS_FILE_WRITTEN")
        fflush(stdout)
    } else if let receiver {
        try receiver.publish(ReverseImageLink.writeLocal)
        print("REVERSE_IMAGE_WRITTEN")
        fflush(stdout)
    }
    else if selectedFile != nil { print("Selected file trial ended. Windows paste unverified.") }
    else if sampleFile { print("Sample trial ended. Windows paste unverified.") }
    else if sendingImage { print("Image paste window closed. Windows paste unverified.") }
    else if receiveFixedText { print("Reverse comparison complete. No pasteboard access.") }
    else if fixedText { print("Fixed-text trial ended. Verify in a blank Windows editor.") }
    else if holdAfterLogin { print("60 s post-login heartbeat observation completed.") }
    else if duplex { print("Matching response received and peer response written. Peer receipt unverified.") }
    else { print(login ? "Matching login success response observed." : "Initialized heartbeat observation completed. No login attempted.") }
}
