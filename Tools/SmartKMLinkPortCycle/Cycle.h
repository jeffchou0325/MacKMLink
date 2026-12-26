#import "../SmartKMLinkHubInfo/HubInfo.h"

// A receipt for this observed outage, not portable identifiers for another hub.
#define FAILED_PORT_ID 0x1000fbf82ULL
#define PROTECTED_PORT_ID 0x1000fbf84ULL
typedef struct {
    Target target;
    uint64_t upstream, upstreamPort, sibling, subhub, receiverPort, receiver;
    BOOL recovered;
} Route;

typedef Route (^Scan)(void);
typedef void (^PortDelay)(unsigned milliseconds);
typedef BOOL (^Stop)(void);
typedef IOReturn (^Transfer)(IOUSBDevRequestTO *);
Route topology(NSArray *roots);
int cycle(BOOL authorize, Scan scan, Transfer transfer, PortDelay delay, Stop stop);
