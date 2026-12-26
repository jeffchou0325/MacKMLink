#import "HubInfo.h"
#import <IOKit/IOCFPlugIn.h>
#include <unistd.h>

static uint32_t number(io_service_t service, CFStringRef key) {
    id value = CFBridgingRelease(IORegistryEntryCreateCFProperty(service,key,NULL,0));
    if ([value isKindOfClass:NSNumber.class] && [value unsignedLongLongValue] <= UINT32_MAX)
        return [value unsignedIntValue];
    if ([value isKindOfClass:NSData.class] && [value length] == 4) {
        uint32_t n;
        [value getBytes:&n length:sizeof n];
        return CFSwapInt32LittleToHost(n);
    }
    return UINT32_MAX;
}

// Match the port even when SmartKMLink itself has disappeared. Never open a child.
static Target lookupPort(io_service_t *retainedHub) {
    Target t = {0};
    io_iterator_t ports = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("AppleUSB20HubPort"),&ports))
        return t;
    io_service_t port;
    while ((port = IOIteratorNext(ports))) {
        if (number(port,CFSTR("locationID")) == TargetLocation) {
            t.count++;
            io_service_t driver = 0, hub = 0;
            if (!IORegistryEntryGetParentEntry(port,kIOServicePlane,&driver) &&
                IOObjectConformsTo(driver,"AppleUSB20Hub") &&
                !IORegistryEntryGetParentEntry(driver,kIOServicePlane,&hub) &&
                IOObjectConformsTo(hub,"IOUSBHostDevice") &&
                !IORegistryEntryGetRegistryEntryID(hub,&t.hubID) &&
                !IORegistryEntryGetRegistryEntryID(driver,&t.driverID) &&
                !IORegistryEntryGetRegistryEntryID(port,&t.portID)) {
                t.portLocation = TargetLocation;
                t.portNumber = number(port,CFSTR("usb-port-number"));
                t.hubLocation = number(hub,CFSTR("locationID"));
                t.vendor = number(hub,CFSTR("idVendor"));
                t.product = number(hub,CFSTR("idProduct"));
                t.deviceClass = number(hub,CFSTR("bDeviceClass"));
                if (retainedHub && t.count == 1) {
                    *retainedHub = hub;
                    hub = 0;
                }
            }
            if (hub) IOObjectRelease(hub);
            if (driver) IOObjectRelease(driver);
        }
        IOObjectRelease(port);
    }
    if (!IOIteratorIsValid(ports)) t.count = 0;
    IOObjectRelease(ports);
    return t;
}

static IOReturn readOnce(io_service_t hub, IOUSBDevRequestTO *request) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn rc = IOCreatePlugInInterfaceForService(hub,kIOUSBDeviceUserClientTypeID,
                                                   kIOCFPlugInInterfaceID,&plugin,&score);
    if (rc != kIOReturnSuccess || !plugin) return rc ? rc : kIOReturnUnsupported;
    IOUSBDeviceInterface500 **device = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin,CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID500),
                                           (LPVOID *)&device);
    (*plugin)->Release(plugin);
    if (hr != S_OK || !device) return kIOReturnUnsupported;
    // IOUSBLib.h permits DeviceRequestTO without an exclusive session. No fallback.
    rc = (*device)->DeviceRequestTO(device,request);
    (*device)->Release(device);
    return rc;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2 || strcmp(argv[1],"--read-once")) {
            fputs("Usage: HubInfo --read-once\n",stderr);
            return 2;
        }
        if (geteuid() == 0) return 3;
        __block io_service_t hub = 0;
        Descriptor d;
        IOReturn error;
        int rc = queryHub(^Target{ return lookupPort(hub ? NULL : &hub); },
                          ^IOReturn(IOUSBDevRequestTO *r){ return readOnce(hub,r); },&d,&error);
        if (hub) IOObjectRelease(hub);
        if (rc) {
            fprintf(stderr,"HubInfo status=%d error=0x%08x powerMode=unknown\n",rc,(unsigned)error);
            return rc;
        }
        printf("HubInfo hub=0bda:5411 port=3 ports=%u characteristics=0x%04x powerMode=%s physicalIsolation=unverified\n",
               d.ports,d.characteristics,powerMode(d));
        return 0;
    }
}
