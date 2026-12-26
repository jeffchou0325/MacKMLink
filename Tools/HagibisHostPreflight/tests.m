#import "Preflight.h"
#include <assert.h>

static uint64_t nextID;
static Node *add(Node *parent, Kind kind, unsigned loc) {
    Node *n=[Node new];
    n.uid=++nextID; n.kind=kind; n.location=loc; n.children=@[];
    parent.children=[parent.children arrayByAddingObject:n];
    return n;
}
static Node *dev(Node *p, unsigned vid, unsigned pid, unsigned rev, unsigned speed) {
    Node *d=add(p,Device,p.location);
    d.vendor=vid; d.product=pid; d.revision=rev; d.speed=speed;
    return d;
}
static Node *hub(Node *p, unsigned vid, unsigned pid, unsigned revision, unsigned gen,
                 unsigned count, unsigned step) {
    Node *d=dev(p,vid,pid,revision,gen+1);
    d.cls=9;
    Node *driver=add(d,Driver,0);
    driver.generation=gen;
    for (unsigned i=1;i<=count;i++) {
        Node *q=add(driver,Port,p.location+i*step);
        q.port=q.number=i; q.generation=gen; q.status=gen==2 ? 0x1300 : 0x1400;
    }
    return driver;
}
static NSArray *fixture(int fault) {
    nextID=0;
    Node *root=add(nil,Controller,0);
    Node *a=add(root,RootPort,0x00100000); a.generation=2;
    Node *b=add(root,RootPort,0x00200000); b.generation=3;
    Node *hs=hub(a,0xbda,0x5420,0x184,2,5,0x10000);
    Node *ss=hub(b,0xbda,0x420,0x184,3,4,0x10000);
    Node *inner=hub(hs.children[2],0xbda,0x5411,0x103,2,4,0x1000);
    Node *fast=hub(ss.children[2],0xbda,0x411,0x103,3,4,0x1000);
    Node *sub=hub(inner.children[3],0x1a40,0x801,0x100,2,4,0x100);
    Node *rx=dev(sub.children[2],0x46d,0xc548,0x503,1);
    Node *hid=add(rx,Interface,0); hid.cls=3; hid.protocolCode=2;
    Node *km=dev(fast.children[2],0xea0,0x7301,0x100,4);
    Node *link=add(km,Interface,0); link.cls=255; link.number=5;
    switch (fault) {
        case 1: a.children[0].product=0x5411; break;
        case 2: b.children[0].vendor++; break;
        case 3: ss.children[2].port=2; break;
        case 4: hs.children[2].number=1; break;
        case 5: inner.children[3].status=0; break;
        case 6: fast.children[2].children=@[]; break;
        case 7: sub.children[2].children=@[]; break;
        case 8: hid.protocolCode=1; break;
        case 9: link.number=4; break;
        case 10: km.speed=3; break;
        case 11: rx.product++; break;
        case 12: add(add(inner.children[0],Other,0),Device,0x131000); break;
        case 13: add(link,Other,0).media=YES; break;
        case 14: add(km,Interface,0).cls=8; break;
        case 15: add(root,Device,0x1100000).product=0x7301;
                 root.children.lastObject.vendor=0xea0; break;
        case 16: b.uid=a.uid; break;
        case 17: ss.generation=2; break;
        case 18: hs.children[2].children[0].product=0x411; break;
        case 19: ss.children[2].children[0].product=0x5411; break;
        case 20: km.revision++; break;
        case 21: sub.children[2].location++; break;
        case 22: hs.children[0].uid=0; break;
        case 23: root.children=@[a]; {
            Node *other=add(nil,Controller,0); other.children=@[b]; return @[root,other];
        }
        case 24: fast.children[0].children=fast.children[2].children;
                 fast.children[2].children=@[]; break;
        case 25: add(ss.children[1],Device,0x220000); break;
        case 26: b.children[0].cls=0; break;
        case 27: ss.children[2].status=UINT32_MAX; break;
        case 28: add(root,Device,0x00130000); break;
        case 29: link.cls=2; break;
        case 30: inner.children[3].generation=3; break;
        case 31: return nil;
        case 32: rx.uid+=500; break;
        case 33: b.children[0].uid+=500; break;
        case 34: a.location=UINT32_MAX; break;
        case 35: b.kind=Other; break;
        case 36: a.generation=3; break;
        case 37: rx.bsd=YES; break;
        case 38: fast.kind=Other; break;
        case 39: km.children=@[]; break;
        case 40: hid.cls=255; break;
        case 41: km.cls=UINT32_MAX; break;
        case 42: a.children[0].vendor++; a.children[0].product++; break;
        case 43: return @[];
        case 44: b.children[0].revision=UINT32_MAX; break;
        case 45: ss.children[2].number=UINT32_MAX; break;
        case 46: ss.children[3].location++; break;
        case 47: inner.children[3].status=0xe800; break;
        case 48: a.children[0].children=@[hs,add(nil,Driver,0)]; break;
        case 49: inner.children[3].number=3; break;
        case 50: ss.children[2].port=UINT32_MAX; break;
    }
    return @[root];
}

static void check(int badTree,int changeAt,int badRead,int fault,int expected,int calls) {
    __block int snapshots=0,reads=0;
    NSArray<Node *> *roots=fixture(0);
    uint64_t ids[2]={roots[0].children[0].children[0].uid,roots[0].children[1].children[0].uid};
    uint64_t *bound=ids;
    Descriptor output[2]={{1,1},{1,1}};
    unsigned stage=99;
    IOReturn error=0;
    Diagnostic detail;
    int status=preflight(^NSArray *(Diagnostic *info){
        (void)info;
        ++snapshots;
        return fixture(!changeAt || changeAt==snapshots ? badTree : 0);
    },^IOReturn(uint64_t uid,IOUSBDevRequestTO *r){
        int i=reads++;
        assert(i<2 && uid==bound[i]);
        assert(r->bmRequestType==0xa0 && r->bRequest==6 && !r->wIndex);
        assert(r->wValue==(i?0x2a00:0x2900) && r->wLength==(i?12:9));
        assert(r->noDataTimeout==2000 && r->completionTimeout==2000);
        uint8_t *b=r->pData;
        b[0]=r->wLength; b[1]=i?0x2a:0x29; b[2]=i?4:5;
        b[3]=i?9:0xa9; b[5]=50; b[8]=i?0:255;
        r->wLenDone=r->wLength;
        if (badRead==reads) switch (fault) {
            case 1: return kIOReturnTimeout;
            case 2: --r->wLenDone; break;
            case 3: ++r->wLenDone; break;
            case 4: b[0]--; break;
            case 5: b[1]^=3; break;
            case 6: b[2]--; break;
            case 7: b[4]=1; break;
            case 8: b[3]=0x20; break;
            case 9: b[7]=11; break;
            case 10: b[3]=0; break;
            case 11: b[3]=3; break;
        }
        return kIOReturnSuccess;
    },output,&stage,&error,&detail);
    assert(status==expected && reads==calls);
    if (status==4 || status==5) assert(detail.reason);
    else assert(!detail.reason);
    if (changeAt) {
        assert(snapshots==changeAt);
        assert(!strcmp(detail.reason,"identityChanged"));
    }
    if (badRead) assert(stage==(status ? (unsigned)badRead : 2u));
    assert(error==(fault==1 ? kIOReturnTimeout : 0));
    if (status) {
        for (int i=0;i<2;i++) assert(!output[i].ports && !output[i].flags);
    } else {
        assert(snapshots==5 && output[0].ports==5 && output[1].ports==4);
        for (int i=0;i<2;i++) {
            const char *mode=(badRead!=i+1)?"individual":fault==10?"ganged":"reservedOrLegacy";
            assert(!strcmp(powerMode(output[i]),mode));
        }
    }
}
static void checkReasons(void) {
    const char *reasons[]={
        NULL,"product","vendor","usbPortNumber","usbPortNumber","portStatusMask",
        "bridgeCount","missingDeviceLocation","mouseProtocol","missingInterface5","speed",
        "product","deviceCount","media","storageClass","bridgeCount","duplicateIdentity",
        "driverGeneration","product","product","revision","missingPort","missingIdentity",
        "splitController","deviceParentMismatch","deviceCount","hubClass","portStatusMask",
        "duplicateLocation","bridgeInterfaceClass","portGeneration","snapshotUnavailable",
        NULL,NULL,"rootPortLocation","rootPortClass","rootGeneration","bsdNode",
        "missingDriver","missingInterface","missingHID","deviceClassUnavailable","vendor",
        "noController","revision","usbPortNumber","portLocation","portStatusMask",
        "duplicateDriver","usbPortNumber","portRange"
    };
    Diagnostic d;
    for (unsigned i=0;i<sizeof reasons/sizeof reasons[0];i++) {
        __block int calls=0;
        int rc=topologyOnly(^NSArray *(Diagnostic *info){
            (void)info; ++calls; return fixture(i);
        },&d);
        assert(calls==1);
        if (!reasons[i]) { assert(!rc && !d.reason); continue; }
        assert(rc==4 && d.reason && !strcmp(d.reason,reasons[i]));
        if (i==1) assert(d.location==0x100000 && d.comparison && d.expected==0x5420 && d.actual==0x5411);
        if (i==7) assert(d.location==0x134300);
        if (i==9 || i==29) assert(d.location==0x233000);
        if (i==34 || i==44 || i==45) assert(d.comparison && d.actual==UINT32_MAX);
        if (i==42) assert(d.expected==0xbda && d.actual==0xbdb);
        if (i>=34) check(i,0,0,0,4,0);
    }
    assert(topologyOnly(^NSArray *(Diagnostic *info){
        info->captureError=kIOReturnNotFound;
        info->reason="controllerLookup";
        return nil;
    },&d)==4);
    assert(!strcmp(d.reason,"controllerLookup") && d.captureError==kIOReturnNotFound);
    puts("PASS first reason, location, unavailable fields, capture failure and topology-only");
}

static NSString *report(NSArray *roots, NSDictionary *table, const char *reason) {
    Diagnostic d;
    __block int snapshots=0;
    Snapshot readTree=^NSArray *(Diagnostic *detail) {
        (void)detail;
        ++snapshots;
        return roots;
    };
    int rc=topologyOnly(readTree,&d);
    assert(snapshots==1 && rc==4 && !strcmp(d.reason,reason));
    NSString *result=storageReport(roots,d,^NSDictionary *{return table;});
    assert(![result containsString:@"disk"] && ![result containsString:@"/dev/"]);
    Descriptor descriptors[2];
    IOReturn error;
    unsigned stage;
    int full=preflight(readTree,^IOReturn(uint64_t uid, IOUSBDevRequestTO *r){
        (void)uid; (void)r; abort();
    },descriptors,&stage,&error,&d);
    assert(full==4 && !stage && !strcmp(d.reason,reason) && snapshots==2);
    return result;
}

static void checkStorage(void) {
    NSArray<Node *> *roots=fixture(0);
    Node *ss=roots[0].children[1].children[0].children[0];
    Node *fast=ss.children[2].children[0].children[0];
    Node *km=fast.children[2].children[0];
    Node *iface=add(km,Interface,0);
    iface.cls=8; iface.subclass=@6; iface.number=1; iface.protocolCode=0x50;
    NSString *s=report(roots,@{}, "storageClass");
    assert([s containsString:@"interface=0x01 subclass=0x06 protocol=0x50"]);
    assert([s containsString:@"mediaNodes=0"] && [s containsString:@"opticalEvidence=0"]);
    Node *drive=add(iface,Other,0);
    drive.blockDevice=YES; drive.optical=YES;
    Node *cd=add(drive,Other,0);
    cd.media=cd.bsd=YES; cd.diskName=@"disk9"; cd.whole=@YES; cd.writable=@NO;
    s=report(roots,@{@"disk9":@YES}, "storageClass");
    assert([s containsString:@"opticalEvidence=1"] && [s containsString:@"virtualCD=unverified"]);
    assert([s containsString:@"blockDevices=1"] && [s containsString:@"wholeConfirmed=1"]);
    assert([s containsString:@"directMounts=1 rwMounts=0"] && [s containsString:@"writableConfirmed=0 writableUnknown=0"]);
    s=report(roots,@{@"disk90":@NO}, "storageClass");
    assert([s containsString:@"directMounts=0 rwMounts=0"]);
    drive.directAccess=YES;
    Node *part=add(cd,Other,0);
    part.media=part.bsd=YES; part.diskName=@"disk9s1"; part.writable=@YES;
    cd.writable=nil;
    s=report(roots,@{@"disk9s1":@NO,@"disk91":@NO}, "storageClass");
    assert([s containsString:@"directAccessEvidence=1"] && [s containsString:@"mediaNodes=2"]);
    assert([s containsString:@"writableConfirmed=1 writableUnknown=1"] && [s containsString:@"directMounts=1 rwMounts=1"]);
    s=report(roots,nil,"storageClass");
    assert([s containsString:@"mountTable=unknown"] && [s containsString:@"unmappedMedia=2"]);
    part.diskName=nil;
    assert([report(roots,@{},"storageClass") containsString:@"unmappedMedia=1"]);
    iface.cls=3;
    assert([report(roots,@{},"media") containsString:@"storageInterfaces=0"]);
    km.cls=8;
    assert([report(roots,@{},"storageClass") containsString:@"deviceClass=0x08 storageInterfaces=0"]);
    km.children[0].number=4;
    assert([report(roots,@{},"storageClass") isEqual:@"storage=bridgeInterfaceUnconfirmed"]);
    km.children[0].number=5;
    add(km,Device,0x233100);
    assert([report(roots,@{},"storageClass") isEqual:@"storage=nestedDeviceUnconfirmed"]);
    assert([report(fixture(14),@{},"storageClass") containsString:@"storageInterfaces=1"]);
    assert([report(fixture(37),@{},"bsdNode") isEqual:@"storage=notAttributed"]);
    assert([report(fixture(15),@{},"bridgeCount") isEqual:@"storage=notAttributed"]);
    puts("PASS storageClass retained, optical vs class, writable, exact mounts, unknowns, attribution, privacy");
}

int main(void) {
    @autoreleasepool {
        checkStorage();
        checkReasons();
        check(0,0,0,0,0,2);
        for (int i=1;i<=31;i++) check(i,0,0,0,4,0);
        for (int i=2;i<=5;i++) for (int j=32;j<=33;j++) check(j,i,0,0,5,(i-1)/2);
        puts("PASS dual routes, 31 topology refusals, 8 identity changes");
        for (int i=1;i<=2;i++) {
            for (int f=1;f<=7;f++) check(0,0,i,f,f==1?6:7,i);
            check(0,0,i,10,0,2); check(0,0,i,11,0,2);
        }
        check(0,0,2,8,7,2); check(0,0,2,9,7,2);
        for (int i=0;i<256;i++) {
            const char *mode=(i%4)==0?"ganged":(i%4)==1?"individual":"reservedOrLegacy";
            assert(!strcmp(powerMode((Descriptor){4,i}),mode));
        }
        puts("PASS fixed GET_DESCRIPTOR requests, failure isolation, USB2/3 layouts and power modes");
    }
    return 0;
}
