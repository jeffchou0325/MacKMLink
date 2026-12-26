#import "Preflight.h"
@implementation Node
@end

// Each parent is an index into this table. The first two devices must share an XHCI.
typedef struct { int parent; unsigned port, location, vid, pid, speed, revision; } Expected;
static const Expected route[]={
    {-1,0,0x00100000,0x0bda,0x5420,3,0x184},
    {-1,0,0x00200000,0x0bda,0x0420,4,0x184},
    { 0,3,0x00130000,0x0bda,0x5411,3,0x103},
    { 1,3,0x00230000,0x0bda,0x0411,4,0x103},
    { 2,4,0x00134000,0x1a40,0x0801,3,0x100},
    { 4,3,0x00134300,0x046d,0xc548,1,0x503},
    { 3,3,0x00233000,0x0ea0,0x7301,4,0x100}
};
enum { DeviceCount=sizeof route/sizeof route[0] };
typedef struct { uint64_t hub[2]; unsigned ports[2]; } Targets;

// Only fixed labels and USB metadata. Do not print registry objects or identifiers.
static void record(Diagnostic *d, const char *reason, unsigned location) {
    if (!d->reason) {
        d->reason=reason;
        d->location=location;
    }
}

static BOOL differs(Diagnostic *d, const char *field, unsigned loc, unsigned expected, unsigned actual) {
    if (actual==expected) return NO;
    if (!d->reason) {
        record(d,field,loc);
        d->expected=expected;
        d->actual=actual;
        d->comparison=YES;
    }
    return YES;
}

static Node *only(Node *parent, Kind kind, unsigned location, Diagnostic *d) {
    Node *found=nil;
    for (Node *child in parent.children) {
        if (child.kind!=kind || (kind!=Driver && child.location!=location)) continue;
        if (found || !child.uid) {
            record(d,!child.uid ? "missingIdentity" : kind==Port ? "duplicatePort" :
                   kind==Driver ? "duplicateDriver" : "duplicateDevice",location);
            return nil;
        }
        found=child;
    }
    if (!found) record(d,kind==Port ? "missingPort" : kind==Driver ? "missingDriver" :
                        "deviceParentMismatch",location);
    return found;
}

static BOOL inspect(Node *n, NSMutableDictionary *identity, unsigned *devices,
                    Diagnostic *d, unsigned loc) {
    if (n.kind==Device || n.kind==Port) loc=n.location;
    if (!n.uid) record(d,"missingIdentity",loc);
    else if (identity[@(n.uid)]) record(d,"duplicateIdentity",loc);
    else if (n.media) record(d,"media",loc);
    else if (n.bsd) record(d,"bsdNode",loc);
    else if ((n.kind==Device || n.kind==Interface) && n.cls==8) record(d,"storageClass",loc);
    if (d->reason) { d->rejectedNode=n.uid; return NO; }
    if (n.kind==Device) ++*devices;
    identity[@(n.uid)]=@[@(n.kind),@(n.location),@(n.number),@(n.cls),@(n.protocolCode),
                         @(n.generation),@(n.port)];
    for (Node *child in n.children)
        if (!inspect(child,identity,devices,d,loc)) return NO;
    return YES;
}

static BOOL interfaceMatches(Node *n, BOOL mouse, Diagnostic *d) {
    BOOL seen=NO, candidate=NO;
    for (Node *c in n.children) {
        if (c.kind!=Interface) continue;
        seen=YES;
        if (mouse ? c.cls!=3 : c.number!=5) continue;
        candidate=YES;
        if (mouse ? c.protocolCode==2 : c.cls==255) return YES;
    }
    const char *reason=!seen ? "missingInterface" :
        mouse ? (candidate ? "mouseProtocol" : "missingHID") :
                (candidate ? "bridgeInterfaceClass" : "missingInterface5");
    record(d,reason,n.location);
    return NO;
}

// Reject duplicate bridge identities and ambiguous device locations across controllers.
static BOOL uniqueDevices(Node *n, NSMutableSet *locations, unsigned *bridges, Diagnostic *d) {
    if (n.kind==Device) {
        if (n.vendor==0x0ea0 && n.product==0x7301) ++*bridges;
        for (unsigned i=0;i<DeviceCount;i++) {
            if (route[i].location!=n.location) continue;
            if ([locations containsObject:@(n.location)]) {
                record(d,"duplicateLocation",n.location);
                return NO;
            }
            [locations addObject:@(n.location)];
        }
    }
    for (Node *child in n.children)
        if (!uniqueDevices(child,locations,bridges,d)) return NO;
    return YES;
}

static NSDictionary *validate(NSArray<Node *> *controllers, Targets *targets, Diagnostic *d) {
    if (!controllers.count) {
        record(d,controllers ? "noController" : "snapshotUnavailable",0);
        return nil;
    }
    NSMutableDictionary *identity=[NSMutableDictionary dictionary];
    Node *drivers[DeviceCount]={nil};
    Node *controller=nil;
    unsigned devices=0, bridges=0;
    NSMutableSet *locations=[NSMutableSet set];
    for (Node *root in controllers)
        if (!uniqueDevices(root,locations,&bridges,d)) return nil;
    if (differs(d,"bridgeCount",0x00233000,1,bridges)) return nil;
    for (unsigned i=0;i<DeviceCount;++i) {
        if (![locations containsObject:@(route[i].location)]) {
            record(d,"missingDeviceLocation",route[i].location);
            return nil;
        }
    }
    for (unsigned i=0;i<DeviceCount;++i) {
        Expected e=route[i];
        unsigned loc=e.location;
        Node *p=nil;
        if (e.parent<0) {
            for (Node *root in controllers) {
                if (root.kind!=Controller || !root.uid) { record(d,"invalidController",loc); return nil; }
                for (Node *rp in root.children) {
                    if (rp.kind!=RootPort || rp.location!=loc) continue;
                    if (p || !rp.uid || (controller && controller!=root)) {
                        record(d,p ? "duplicateRootPort" : !rp.uid ? "missingIdentity" : "splitController",loc);
                        return nil;
                    }
                    controller=root;
                    p=rp;
                }
            }
            if (!p) {
                // The expected device exists. Explain why its parent did not match.
                for (Node *root in controllers) for (Node *rp in root.children)
                    for (Node *c in rp.children) if (c.kind==Device && c.location==loc) {
                        if (rp.kind!=RootPort) record(d,"rootPortClass",loc);
                        else differs(d,"rootPortLocation",loc,loc,rp.location);
                    }
                record(d,"missingRootPort",loc);
                return nil;
            }
            if (differs(d,"rootGeneration",loc,i+2,p.generation) ||
                !inspect(p,identity,&devices,d,loc)) return nil;
        } else {
            p=only(drivers[e.parent],Port,loc,d);
            if (!p || differs(d,"port",loc,e.port,p.port) ||
                differs(d,"usbPortNumber",loc,e.port,p.number)) return nil;
            if (p.status==UINT32_MAX || !(p.status&0x1000) || (p.status&0xe800)) {
                differs(d,"portStatusMask",loc,0x1000,p.status==UINT32_MAX ? p.status : p.status&0xf800);
                return nil;
            }
        }
        Node *device=only(p,Device,loc,d);
        if (!device) return nil;
        if (device.cls>255) { record(d,"deviceClassUnavailable",loc); return nil; }
        if (differs(d,"vendor",loc,e.vid,device.vendor) || differs(d,"product",loc,e.pid,device.product) ||
            differs(d,"speed",loc,e.speed,device.speed) || differs(d,"revision",loc,e.revision,device.revision))
            return nil;
        if (i>=5) {
            if (!interfaceMatches(device,i==5,d)) return nil;
            continue;
        }
        if (differs(d,"hubClass",loc,9,device.cls)) return nil;
        Node *driver=only(device,Driver,loc,d);
        if (!driver || differs(d,"driverGeneration",loc,e.speed==4 ? 3 : 2,driver.generation)) return nil;
        drivers[i]=driver;
        unsigned mask=0, count=0;
        for (Node *port in driver.children) {
            if (port.kind!=Port) continue;
            unsigned j=port.port;
            if (i<2) {
                if (j<1 || j>15) { record(d,"portRange",port.location); return nil; }
                if (differs(d,"usbPortNumber",port.location,j,port.number) ||
                    differs(d,"portLocation",port.location,loc+j*0x10000,port.location)) return nil;
                if (mask&(1u<<j)) { record(d,"duplicatePort",port.location); return nil; }
                mask|=1u<<j;
                ++count;
            }
            if (differs(d,"portGeneration",port.location,driver.generation,port.generation)) return nil;
        }
        if (i<2) {
            if (count<3 || mask!=((2u<<count)-2)) { record(d,"portLayout",loc); return nil; }
            targets->ports[i]=count;
            targets->hub[i]=device.uid;
        }
    }
    if (differs(d,"deviceCount",0,DeviceCount,devices)) return nil;
    if (identity[@(controller.uid)]) { record(d,"controllerIdentity",0); return nil; }
    identity[@"controller"]=@(controller.uid);
    return identity;
}

int topologyOnly(Snapshot snapshot, Diagnostic *detail) {
    *detail=(Diagnostic){0};
    Targets t={0};
    return validate(snapshot(detail),&t,detail) ? 0 : 4;
}

const char *powerMode(Descriptor d) {
    switch (d.flags&3) {
        case 0: return "ganged";
        case 1: return "individual";
        default: return "reservedOrLegacy";
    }
}

int preflight(Snapshot snapshot, ReadHub readHub, Descriptor out[2], unsigned *stage, IOReturn *error, Diagnostic *detail) {
    *detail=(Diagnostic){0};
    Targets initial={0};
    Descriptor found[2]={0};
    out[0]=out[1]=(Descriptor){0};
    *stage=0;
    *error=0;
    NSDictionary *baseline=validate(snapshot(detail),&initial,detail);
    if (!baseline) return 4;
    for (unsigned i=0;i<2;++i) {
        *stage=i+1;
        uint8_t bytes[71]={0};
        unsigned length=i ? 12 : 7+2*(1+initial.ports[i]/8);
        IOUSBDevRequestTO request={
            .bmRequestType=0xa0,.bRequest=6,.wValue=i ? 0x2a00 : 0x2900,
            .wIndex=0,.wLength=length,.pData=bytes,.noDataTimeout=2000,.completionTimeout=2000
        };
        Targets now={0};
        if (![baseline isEqual:validate(snapshot(detail),&now,detail)]) {
            record(detail,"identityChanged",0);
            return 5;
        }
        *error=readHub(initial.hub[i],&request);
        if (*error) return 6;
        if (![baseline isEqual:validate(snapshot(detail),&now,detail)]) {
            record(detail,"identityChanged",0);
            return 5;
        }
        unsigned flags=bytes[3]|(bytes[4]<<8);
        if (request.wLenDone!=length || bytes[0]!=length || bytes[1]!=(i ? 0x2a : 0x29) ||
            bytes[2]!=initial.ports[i] || (flags&(i ? 0xffe0 : 0xff00)) ||
            (i && bytes[7]>10)) return 7;
        found[i]=(Descriptor){bytes[2],flags};
    }
    out[0]=found[0]; out[1]=found[1];
    return 0;
}
