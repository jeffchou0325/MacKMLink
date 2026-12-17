import Foundation
import IOKit

enum CheckError: Error { case malformed, noMatch, ambiguous, usb(IOReturn), unsupported }

func endpoints(_ bytes: [UInt8]) throws -> [UInt8] {
    guard bytes.count >= 9, bytes[0] == 9, bytes[1] == 2,
          Int(bytes[2]) + 256 * Int(bytes[3]) == bytes.count else { throw CheckError.malformed }
    var offset = 9, addresses = [UInt8]()
    var selected = false, found = false
    while offset < bytes.count {
        let n = Int(bytes[offset])
        guard n >= 2, offset + n <= bytes.count else { throw CheckError.malformed }
        let d = bytes[offset..<(offset+n)]
        switch bytes[offset+1] {
        case 4:
            guard n >= 9 else { throw CheckError.malformed }
            selected = d[offset+2] == 5 && d[offset+3] == 0 && d[offset+5] == 255
            if selected {
                guard !found, d[offset+4] == 4 else { throw CheckError.unsupported }
                found = true
            }
        case 5 where selected:
            guard n >= 7 else { throw CheckError.malformed }
            let address = d[offset+2]
            guard address & 0x70 == 0, address & 15 != 0, !addresses.contains(address) else { throw CheckError.malformed }
            addresses.append(address)
        default: break
        }
        offset += n
    }
    guard addresses.count == 4 else { throw CheckError.noMatch }
    return addresses
}

func inspect() throws {
    var it: io_iterator_t = 0
    let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it)
    guard result == 0 else { throw CheckError.usb(result) }
    defer { IOObjectRelease(it) }
    var matches = [io_service_t]()
    defer { for device in matches { IOObjectRelease(device) } }
    while true {
        let item = IOIteratorNext(it)
        if item == 0 { break }
        func field(_ key: String) -> Int? {
            (IORegistryEntryCreateCFProperty(item,key as CFString,nil,0)?.takeRetainedValue() as? NSNumber)?.intValue
        }
        if field("idVendor") == 0x0ea0 && field("idProduct") == 0x7301 && field("bcdDevice") == 256 {
            matches.append(item)
        } else { IOObjectRelease(item) }
    }
    guard !matches.isEmpty else { throw CheckError.noMatch }
    guard matches.count == 1, IOIteratorIsValid(it) != 0 else { throw CheckError.ambiguous }
    var ref: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface500>?>?
    let rc = connectKM(matches[0], &ref)
    guard rc == 0, let ref, let api = ref.pointee?.pointee else { throw CheckError.usb(rc) }
    defer { _ = api.Release(ref) }
    var descriptor: IOUSBConfigurationDescriptorPtr?
    let status = api.GetConfigurationDescriptorPtr(ref, 0, &descriptor)
    guard status == 0, let descriptor else { throw CheckError.usb(status) }
    let size = Int(UInt16(littleEndian: descriptor.pointee.wTotalLength))
    let bytes = Array(UnsafeRawBufferPointer(start: descriptor, count: size))
    let addresses = try endpoints(bytes)
    print("Configuration index 0, interface 5 alt 0, descriptor order:",
          addresses.map { String(format:"0x%02X", $0) })
    print("OUT / IN / OUT / IN:", addresses.map { $0 >> 7 } == [0,1,0,1])
}

func offline() throws {
    var fixture: [UInt8] = [9,2,46,0,1,1,0,128,50, 9,4,5,0,4,255,0,0,0]
    let example: [UInt8] = [1,129,2,130]
    for address in example { fixture += [7,5,address,2,0,2,0] }
    let parsed = try endpoints(fixture)
    precondition(parsed == example)
    for (offset, value) in [(2,45),(9,0),(18,1),(27,1),(39,8)] {
        var invalid = fixture
        invalid[offset] = UInt8(value)
        do { _ = try endpoints(invalid); fatalError("Accepted malformed descriptor") }
        catch CheckError.malformed {}
    }
    print("Offline OK: synthetic descriptor and five malformed variants. No USB access.")
}

do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case [], ["--offline"]: try offline()
    case ["--inspect-descriptor"]: try inspect()
    default: throw CheckError.unsupported
    }
} catch { print(error); exit(1) }
