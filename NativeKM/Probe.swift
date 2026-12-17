import Foundation
import IOKit

// Offline model inferred from OTiTransfer sendRmtMouseHID: and sendRmtKeyHID:.
// This probe never opens a USB interface or submits a request.
enum RemoteReport {
    case mouse(UInt8, UInt8, UInt8, UInt8)
    case keyboard(UInt8, UInt8, UInt8)

    var bytes: [UInt8] {
        let index: UInt8
        let payload: [UInt8]
        switch self {
        case let .mouse(a,b,c,d):
            index = 3
            payload = [a | 0x20, b, c, d]
        case let .keyboard(a,b,c):
            index = 4
            payload = [a,b,c,0,0,0,0,0]
        }
        return [0x40, 9, 0, 0, index, 0, UInt8(payload.count), 0] + payload
    }
}

func property(_ service: io_object_t, _ key: String) -> Int? {
    let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)
    return (value?.takeRetainedValue() as? NSNumber)?.intValue
}

func inspect(_ device: io_object_t) -> Bool {
    var children: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return false }
    defer { IOObjectRelease(children) }
    var classes = [Int:Int]()
    while true {
        let child = IOIteratorNext(children)
        if child == 0 { break }
        defer { IOObjectRelease(child) }
        if let number = property(child, "bInterfaceNumber"), let kind = property(child, "bInterfaceClass") {
            classes[number] = kind
        }
    }
    print("SmartKMLink 0ea0:7301", classes.sorted { $0.key < $1.key })
    return classes[3] == 3 && classes[4] == 3 && classes[5] == 255
}

func detect() -> Bool {
    var devices: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &devices) == KERN_SUCCESS else { return false }
    defer { IOObjectRelease(devices) }
    while true {
        let device = IOIteratorNext(devices)
        if device == 0 { return false }
        defer { IOObjectRelease(device) }
        if property(device,"idVendor") == 0x0ea0 && property(device,"idProduct") == 0x7301 && inspect(device) { return true }
    }
}

precondition(RemoteReport.mouse(1,2,255,0).bytes == [64,9,0,0,3,0,4,0,33,2,255,0])
precondition(RemoteReport.keyboard(2,0,4).bytes == [64,9,0,0,4,0,8,0,2,0,4,0,0,0,0,0])
precondition(RemoteReport.keyboard(0,0,0).bytes.suffix(8).allSatisfy { $0 == 0 })
print("Offline model: 3 checks passed")
guard detect() else { print("Expected USB layout unavailable"); exit(1) }
print("Registry match only. No transfers attempted.")
