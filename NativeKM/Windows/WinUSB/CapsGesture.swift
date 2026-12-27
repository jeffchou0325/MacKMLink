import AppKit
import IOKit

// This observer is armed only for the foreground remote-control lease.
// Match a single usage at the API boundary. Never subscribe to raw reports.
final class CapsGesture {
    private var manager: IOHIDManager?
    private(set) var downs=0, ups=0, filtered=0
    private var started: UInt64 = 0
    private let onEdge: (Bool, UInt64, UInt64) -> Void
    init(_ onEdge:@escaping (Bool, UInt64, UInt64) -> Void) { self.onEdge=onEdge }
    static func accessStatus() -> String {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return "granted"
        case kIOHIDAccessTypeDenied: return "denied"
        default: return "unknown"
        }
    }
    func start() -> Bool {
        guard manager == nil, IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)==kIOHIDAccessTypeGranted else { return false }
        let m=IOHIDManagerCreate(kCFAllocatorDefault,0)
        IOHIDManagerSetDeviceMatching(m,[kIOHIDDeviceUsagePageKey:1,kIOHIDDeviceUsageKey:6] as CFDictionary)
        IOHIDManagerSetInputValueMatching(m,[kIOHIDElementUsagePageKey:7,kIOHIDElementUsageKey:0x39] as CFDictionary)
        IOHIDManagerRegisterInputValueCallback(m,{ context,result,_,value in
            guard let context, result==kIOReturnSuccess else { return }
            let element=IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element)==7, IOHIDElementGetUsage(element)==0x39 else { return }
            let device=IOHIDElementGetDevice(element)
            let owner=Unmanaged<CapsGesture>.fromOpaque(context).takeUnretainedValue()
            let t=IOHIDValueGetTimeStamp(value)
            guard owner.manager != nil, t>=owner.started else { owner.filtered += 1; return }
            var uid:UInt64=0
            guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device),&uid)==0,
                  uid != 0 else { return }
            var scale=mach_timebase_info_data_t()
            guard mach_timebase_info(&scale)==0, scale.denom>0 else { return }
            let ns=UInt64(Double(t-owner.started)*Double(scale.numer)/Double(scale.denom))
            let down=IOHIDValueGetIntegerValue(value) != 0
            if down { owner.downs += 1 } else { owner.ups += 1 }
            owner.onEdge(down,uid,ns)
        },Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(m,CFRunLoopGetCurrent(),CFRunLoopMode.defaultMode.rawValue)
        manager=m
        started=mach_absolute_time()
        guard IOHIDManagerOpen(m,0)==kIOReturnSuccess else { stop();return false }
        return true
    }
    func stop(){
        guard let m=manager else { return }
        manager=nil
        IOHIDManagerRegisterInputValueCallback(m,nil,nil)
        IOHIDManagerUnscheduleFromRunLoop(m,CFRunLoopGetCurrent(),CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(m,0)
    }
    deinit { stop() }
}
