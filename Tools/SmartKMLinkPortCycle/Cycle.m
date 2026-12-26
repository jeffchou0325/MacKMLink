#import "Cycle.h"

// USB 2.0 hub class port status bits. These differ from Apple's registry port-status.
enum { Connection=1, Enabled=2, Suspend=4, OverCurrent=8, Reset=16, Power=256, Test=2048 };

static BOOL same(Route a,Route b) {
    return a.target.hubID && a.target.hubID==b.target.hubID &&
        a.target.driverID==b.target.driverID && a.target.portID==b.target.portID &&
        a.upstream==b.upstream && a.upstreamPort==b.upstreamPort && a.sibling==b.sibling &&
        a.subhub==b.subhub && a.receiverPort==b.receiverPort && a.receiver==b.receiver;
}

static BOOL status(Transfer io, unsigned port, unsigned *bits, BOOL changing) {
    uint8_t b[4]={0};
    IOUSBDevRequestTO r={.bmRequestType=0xa3,.bRequest=0,.wIndex=port,.wLength=4,
                        .pData=b,.noDataTimeout=1000,.completionTimeout=1000};
    if (io(&r)!=kIOReturnSuccess || r.wLenDone!=4) return NO;
    *bits = b[0] | ((unsigned)b[1]<<8);
    if (*bits & (OverCurrent|Test)) return NO;
    if (!changing && (*bits & (Suspend|Reset))) return NO;
    // A pending port change before acting makes the observation stale. Never clear it.
    return changing || !(b[2] || b[3]);
}

static BOOL protectedPorts(Transfer io) {
    unsigned bits;
    for (unsigned n=1;n<=4;n++) {
        if (n==TargetPort) continue;
        if (!status(io,n,&bits,NO)) return NO;
        if (n==4) {
            if ((bits & (Connection|Enabled|Power)) != (Connection|Enabled|Power)) return NO;
        } else if (bits & (Connection|Enabled)) return NO;
    }
    return YES;
}

static IOReturn power(Transfer io, BOOL on) {
    // Only CLEAR_FEATURE / SET_FEATURE, PORT_POWER, fixed wIndex=3.
    IOUSBDevRequestTO r={.bmRequestType=0x23,.bRequest=on ? 3 : 1,.wValue=8,.wIndex=3,
                         .noDataTimeout=1000,.completionTimeout=1000};
    return io(&r);
}

int cycle(BOOL authorize, Scan scan, Transfer io, PortDelay delay, Stop stop) {
    Route original=scan();
    if (!original.target.hubID || original.recovered || stop()) return 10;
    Descriptor d;
    IOReturn err;
    __block BOOL powerDelay=NO;
    int result=queryHub(^Target{
        Route r=scan();
        if (!same(original,r) || r.recovered || stop()) return (Target){0};
        return r.target;
    },^IOReturn(IOUSBDevRequestTO *r){
        IOReturn rc=io(r);
        if (!rc && r->wLenDone>=6) powerDelay=((const uint8_t *)r->pData)[5]!=0;
        return rc;
    },&d,&err);
    if (result || d.ports!=4 || d.characteristics!=0x00a9) return 11;
    // A zero bPwrOn2PwrGood can indicate a hub without physical switches.
    if (!powerDelay) return 14;
    unsigned bits;
    if (!protectedPorts(io) || !status(io,3,&bits,NO) || !(bits & Power) || (bits & Enabled)) return 12;
    Route last=scan();
    if (!same(original,last) || last.recovered || stop()) return 13;
    unsigned checked;
    if (!protectedPorts(io) || !status(io,3,&checked,NO) || checked!=bits || stop()) return 13;
    if (!authorize) return 0;

    // From here the adapter is pinned to the original device. Even a timed-out
    // CLEAR may have taken effect. Never look up a replacement to restore power.
    BOOL offOK=NO, offObserved=NO, siblingOK=YES, refused=NO;
    IOReturn restore=kIOReturnError;
    @try {
        IOReturn rc=power(io,NO);
        refused=(rc==kIOReturnNotPermitted || rc==kIOReturnNotOpen ||
                 rc==kIOReturnNotPrivileged || rc==kIOReturnExclusiveAccess);
        offOK=rc==kIOReturnSuccess;
        if (offOK && !stop()) {
            offObserved=status(io,3,&bits,YES) && !(bits & Power);
            if (offObserved && !stop()) {
                delay(500);
                if (!stop()) siblingOK=status(io,4,&bits,NO) &&
                    (bits & (Connection|Enabled|Power))==(Connection|Enabled|Power);
            }
        }
    } @finally {
        if (!refused) restore=power(io,YES);
    }
    if (refused) return 15;
    if (restore!=kIOReturnSuccess) return 20;
    delay(600); // longer than the maximum 255 x 2 ms power-good delay
    if (!siblingOK || !protectedPorts(io)) return 21;
    // A successful reattach can set C_PORT_CONNECTION. Leave change bits for macOS.
    if (!status(io,3,&bits,YES) || !(bits & Power)) return 26;
    if (stop()) return 22;
    if (!offOK || !offObserved) return 23;
    for (int i=0;i<20;i++) {
        delay(500);
        if (stop()) return 22;
        Route now=scan();
        if (!same(original,now)) return 24;
        if (now.recovered) {
            if (!protectedPorts(io)) return 21;
            if (!status(io,3,&bits,YES) || (bits & (Power|Connection|Enabled|Suspend|Reset)) !=
                (Power|Connection|Enabled)) return 26;
            return 0;
        }
    }
    return 25;
}
