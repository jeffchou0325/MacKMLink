#import "Cycle.h"

static uint64_t number(NSDictionary *node, NSString *key) {
    id value = node[key];
    if ([value isKindOfClass:NSNumber.class]) return [value unsignedLongLongValue];
    if ([value isKindOfClass:NSData.class] && [value length] == 4) {
        uint32_t n;
        [value getBytes:&n length:sizeof n];
        return CFSwapInt32LittleToHost(n);
    }
    return UINT64_MAX;
}

static uint64_t entry(NSDictionary *node) {
    uint64_t n = number(node,@"IORegistryEntryID");
    return n == UINT64_MAX ? 0 : n;
}

static NSArray *children(NSDictionary *node) {
    return node[@"IORegistryEntryChildren"] ?: @[];
}

static BOOL kind(NSDictionary *node,NSString *name) {
    return [node[@"IOObjectClass"] isEqual:name];
}

static NSDictionary *only(NSArray *list, NSString *name, uint32_t location) {
    NSDictionary *found = nil;
    for (NSDictionary *node in list) {
        if (!kind(node,name) || (location && number(node,@"locationID") != location)) continue;
        if (found || !entry(node)) return nil;
        found = node;
    }
    return found;
}

static BOOL device(NSDictionary *node,unsigned vid,unsigned pid) {
    return number(node,@"idVendor")==vid && number(node,@"idProduct")==pid;
}

// Count every USB device including unexpected descendants, even under other drivers.
static NSUInteger deviceCount(NSDictionary *node) {
    NSUInteger count = kind(node,@"IOUSBHostDevice");
    for (NSDictionary *c in children(node)) count += deviceCount(c);
    return count;
}

static BOOL unsafeChild(NSDictionary *node) {
    if (kind(node,@"IOMedia") || node[@"BSD Name"] ||
        (kind(node,@"IOUSBHostInterface") && number(node,@"bInterfaceClass")==8)) return YES;
    for (NSDictionary *child in children(node)) if (unsafeChild(child)) return YES;
    return NO;
}

static BOOL enabled(NSDictionary *p) {
    uint64_t status=number(p,@"port-status");
    return status!=UINT64_MAX && (status & 4096) && !(status & 0xe800);
}

static BOOL port(NSDictionary *p, unsigned n) {
    return number(p,@"usb-port-number")==n && number(p,@"port")==n &&
           !p[@"UsbProtocolCompanion (3.x)"] && !p[@"UsbProtocol (3.x)"];
}

static BOOL mouse(NSDictionary *node) {
    if (kind(node,@"IOUSBHostInterface") && number(node,@"bInterfaceClass")==3 &&
        number(node,@"bInterfaceProtocol")==2) return YES;
    for (NSDictionary *c in children(node)) if (mouse(c)) return YES;
    return NO;
}

static BOOL bridge(NSDictionary *node) {
    if (kind(node,@"IOUSBHostInterface") && number(node,@"bInterfaceClass")==255 &&
        number(node,@"bInterfaceNumber")==5) return YES;
    for (NSDictionary *c in children(node)) if (bridge(c)) return YES;
    return NO;
}

static void collect(NSArray *list, NSMutableArray *devices) {
    for (NSDictionary *n in list) {
        if (kind(n,@"IOUSBHostDevice")) [devices addObject:n];
        collect(children(n),devices);
    }
}

Route topology(NSArray *roots) {
    Route invalid = {0};
    NSMutableArray *all = [NSMutableArray array];
    collect(roots,all);
    NSDictionary *up = only(all,@"IOUSBHostDevice",0x00100000);
    NSDictionary *upDriver = only(children(up),@"AppleUSB20Hub",0);
    NSDictionary *upPort = only(children(upDriver),@"AppleUSB20HubPort",HubLocation);
    NSDictionary *hub = only(children(upPort),@"IOUSBHostDevice",HubLocation);
    NSDictionary *driver = only(children(hub),@"AppleUSB20Hub",0);
    if (!device(up,0x0bda,0x5420) || !port(upPort,3) || !enabled(upPort) || !device(hub,HubVendor,HubProduct) ||
        number(hub,@"bDeviceClass")!=9 || !driver || hub!=only(all,@"IOUSBHostDevice",HubLocation))
        return invalid;
    NSDictionary *target = only(children(driver),@"AppleUSB20HubPort",TargetLocation);
    NSDictionary *sibling = only(children(driver),@"AppleUSB20HubPort",0x00134000);
    if (!port(target,3) || entry(target)!=FAILED_PORT_ID || !port(sibling,4) ||
        entry(sibling)!=PROTECTED_PORT_ID) return invalid;
    NSDictionary *sub = only(children(sibling),@"IOUSBHostDevice",0x00134000);
    NSDictionary *subDriver = only(children(sub),@"AppleUSB20Hub",0);
    NSDictionary *rxPort = only(children(subDriver),@"AppleUSB20HubPort",0x00134300);
    NSDictionary *rx = only(children(rxPort),@"IOUSBHostDevice",0x00134300);
    if (!device(sub,0x1a40,0x0801) || !port(rxPort,3) || !rx || !mouse(rx) || unsafeChild(sub) ||
        !enabled(sibling) || !enabled(rxPort))
        return invalid;
    NSDictionary *km = only(children(target),@"IOUSBHostDevice",TargetLocation);
    if (km) {
        if (!device(km,0x0ea0,0x7301) || number(km,@"bcdDevice")!=256 || !bridge(km) ||
            !enabled(target))
            return invalid;
    } else if (children(target).count || number(target,@"port-status")!=256) return invalid;
    if (deviceCount(hub)!=(km ? 4u : 3u) || deviceCount(up)!=(km ? 5u : 4u)) return invalid;
    if (!km && unsafeChild(up)) return invalid;
    for (NSDictionary *n in all)
        if (device(n,0x0ea0,0x7301) && n!=km) return invalid;
    return (Route){
        .target={entry(hub),entry(driver),entry(target),1,HubLocation,TargetLocation,3,HubVendor,HubProduct,9},
        .upstream=entry(up), .upstreamPort=entry(upPort), .sibling=entry(sibling),
        .subhub=entry(sub), .receiverPort=entry(rxPort), .receiver=entry(rx), .recovered=km!=nil
    };
}
