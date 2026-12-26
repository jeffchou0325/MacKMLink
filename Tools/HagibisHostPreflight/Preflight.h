#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/usb/IOUSBLib.h>

// Only the fields needed for matching are carried across the adapter boundary.
typedef enum { Controller, RootPort, Device, Driver, Port, Interface, Other } Kind;
@interface Node : NSObject
@property Kind kind;
@property uint64_t uid;
@property uint32_t location, vendor, product, revision, speed, cls, number, protocolCode;
@property uint32_t port, status, generation;
@property BOOL media, bsd;
// Storage-only metadata. Device names are only used for in-memory mount matching.
@property BOOL optical, blockDevice, directAccess;
@property (copy) NSString *diskName;
@property (copy) NSNumber *writable, *whole, *subclass;
@property (copy) NSArray<Node *> *children;
@end

typedef struct { uint8_t ports; uint16_t flags; } Descriptor;
typedef struct {
    const char *reason;
    unsigned location, expected, actual;
    IOReturn captureError;
    uint64_t rejectedNode; // In-memory attribution only, never printed.
    BOOL comparison;
} Diagnostic;
typedef NSArray<Node *> *(^Snapshot)(Diagnostic *);
int topologyOnly(Snapshot snapshot, Diagnostic *detail);
typedef IOReturn (^ReadHub)(uint64_t, IOUSBDevRequestTO *);
const char *powerMode(Descriptor d);
int preflight(Snapshot snapshot, ReadHub readHub, Descriptor out[2], unsigned *stage, IOReturn *error, Diagnostic *detail);

// Match BSD device names to cached mount read-only flags. nil means unavailable.
typedef NSDictionary<NSString *, NSNumber *> *(^MountSnapshot)(void);
NSString *storageReport(NSArray<Node *> *roots, Diagnostic rejection, MountSnapshot mounts);
