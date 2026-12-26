#import "HubInfo.h"

static BOOL valid(Target t) {
    return t.count == 1 && t.hubID && t.driverID && t.portID &&
           t.hubLocation == HubLocation && t.portLocation == TargetLocation &&
           t.portNumber == TargetPort && t.vendor == HubVendor &&
           t.product == HubProduct && t.deviceClass == 9;
}

static BOOL same(Target a, Target b) {
    return valid(b) && a.hubID == b.hubID && a.driverID == b.driverID && a.portID == b.portID;
}

const char *powerMode(Descriptor d) {
    switch (d.characteristics & 3) {
        case 0: return "ganged";
        case 1: return "individual";
        default: return "reservedOrLegacy";
    }
}

int queryHub(Lookup lookup, ReadDescriptor readDescriptor, Descriptor *out, IOReturn *error) {
    *out = (Descriptor){0};
    *error = kIOReturnSuccess;
    Target target = lookup();
    if (!valid(target)) return 4;
    uint8_t bytes[DescriptorLimit] = {0};
    // USB 2.0 section 11.24.2.5. Device-to-host, class, device recipient.
    IOUSBDevRequestTO request = {
        .bmRequestType = 0xa0, .bRequest = 6, .wValue = 0x2900, .wIndex = 0,
        .wLength = sizeof bytes, .pData = bytes,
        .noDataTimeout = 2000, .completionTimeout = 2000
    };
    if (!same(target,lookup())) return 5;
    *error = readDescriptor(&request);
    if (*error != kIOReturnSuccess) return 6;
    if (!same(target,lookup())) return 5;
    // Two bitmaps include bit zero for the hub, hence ceil((ports+1)/8).
    if (request.wLenDone < 7 || request.wLenDone > sizeof bytes ||
        bytes[0] != request.wLenDone || bytes[1] != 0x29 || bytes[2] < TargetPort ||
        bytes[0] != 7 + 2*(1 + bytes[2]/8)) return 7;
    uint16_t flags = bytes[3] | ((uint16_t)bytes[4] << 8);
    if (flags & 0xff00) return 7; // USB 2.0 reserves bits 15:8.
    *out = (Descriptor){bytes[2], flags};
    return 0;
}
