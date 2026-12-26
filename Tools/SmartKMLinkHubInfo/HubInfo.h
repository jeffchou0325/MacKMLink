#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/usb/IOUSBLib.h>

enum { HubLocation = 0x00130000, TargetLocation = 0x00133000, TargetPort = 3,
       HubVendor = 0x0bda, HubProduct = 0x5411, DescriptorLimit = 7+2*32 };

typedef struct {
    uint64_t hubID, driverID, portID;
    unsigned count;
    uint32_t hubLocation, portLocation, portNumber, vendor, product, deviceClass;
} Target;

typedef struct {
    uint8_t ports;
    uint16_t characteristics;
} Descriptor;

typedef Target (^Lookup)(void);
typedef IOReturn (^ReadDescriptor)(IOUSBDevRequestTO *);
int queryHub(Lookup lookup, ReadDescriptor readDescriptor, Descriptor *out, IOReturn *error);
const char *powerMode(Descriptor descriptor);
