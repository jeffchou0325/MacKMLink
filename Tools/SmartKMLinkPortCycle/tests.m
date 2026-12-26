#import "Cycle.h"
#include <assert.h>

static NSMutableDictionary *node(NSString *cls,unsigned loc,uint64_t key,NSArray *kids) {
    return [@{@"IOObjectClass":cls,@"locationID":@(loc),@"IORegistryEntryID":@(key),
              @"IORegistryEntryChildren":kids} mutableCopy];
}

static NSMutableDictionary *port(unsigned loc,uint64_t key,unsigned n,NSArray *kids) {
    NSMutableDictionary *p=node(@"AppleUSB20HubPort",loc,key,kids);
    NSData *value=[NSData dataWithBytes:&n length:4];
    p[@"port"]=value;
    p[@"usb-port-number"]=value;
    p[@"port-status"]=@(kids.count ? 4864 : 256);
    return p;
}

static NSMutableDictionary *device(unsigned loc,uint64_t key,unsigned vid,unsigned pid,NSArray *kids) {
    NSMutableDictionary *d=node(@"IOUSBHostDevice",loc,key,kids);
    d[@"idVendor"]=@(vid);
    d[@"idProduct"]=@(pid);
    d[@"bDeviceClass"]=@9;
    return d;
}

static Route fixture(int fault,BOOL recovered) {
    NSMutableDictionary *hid=node(@"IOUSBHostInterface",0,800,@[]);
    hid[@"bInterfaceClass"]=@3;
    hid[@"bInterfaceProtocol"]=@2;
    NSMutableDictionary *rx=device(0x134300,81,1,2,@[hid]);
    rx[@"bDeviceClass"]=@0;
    NSMutableDictionary *nested=port(0x134300,82,3,@[rx]);
    NSMutableDictionary *sub=device(0x134000,83,0x1a40,0x0801,@[node(@"AppleUSB20Hub",0,84,@[nested])]);
    NSMutableDictionary *other=port(0x134000,PROTECTED_PORT_ID,4,@[sub]);
    NSMutableDictionary *iface=node(@"IOUSBHostInterface",0,900,@[]);
    iface[@"bInterfaceClass"]=@255;
    iface[@"bInterfaceNumber"]=@5;
    NSMutableDictionary *km=device(0x133000,85,0x0ea0,0x7301,@[iface]);
    km[@"bcdDevice"]=@256;
    NSMutableDictionary *target=port(0x133000,FAILED_PORT_ID,3,recovered?@[km]:@[]);
    NSMutableDictionary *driver=node(@"AppleUSB20Hub",0,86,@[target,other]);
    NSMutableDictionary *hub=device(0x130000,87,0x0bda,0x5411,@[driver]);
    NSMutableDictionary *parent=port(0x130000,88,3,@[hub]);
    NSMutableDictionary *up=device(0x100000,89,0x0bda,0x5420,@[node(@"AppleUSB20Hub",0,90,@[parent])]);
    switch (fault) {
        case 1: target[@"port-status"]=@4864; break;
        case 2: target[@"IORegistryEntryChildren"]=@[rx]; break;
        case 3: target[@"IORegistryEntryChildren"]=@[node(@"IOMedia",0,7,@[])]; break;
        case 4: other[@"IORegistryEntryChildren"]=@[]; break;
        case 5: nested[@"port"]=@2; break;
        case 6: hid[@"bInterfaceProtocol"]=@1; break;
        case 7: hub[@"idProduct"]=@123; break;
        case 8: up[@"locationID"]=@1; break;
        case 9: target[@"IORegistryEntryID"]=@1; break;
        case 10: driver[@"IORegistryEntryChildren"]=@[target,other,target]; break;
        case 11: driver[@"IORegistryEntryChildren"]=@[target,other,port(0x131000,99,1,@[km])]; break;
        case 12: target[@"UsbProtocolCompanion (3.x)"]=@"other"; break;
        case 13: nested[@"port-status"]=@256; break;
        case 14: hid[@"BSD Name"]=@"disk"; break;
        case 15: other[@"usb-port-number"]=@3; break;
        case 16: sub[@"idProduct"]=@123; break;
        case 17: parent[@"port-status"]=@0; break;
        case 18: target[@"port"]=@4; break;
        case 19: return topology(@[up,up]);
        case 20: return topology(@[up,km]);
        case 21: iface[@"bInterfaceNumber"]=@4; break;
        case 22: km[@"bcdDevice"]=@123; break;
        case 23: km[@"idVendor"]=@123; break;
        case 24: up[@"IORegistryEntryChildren"]=@[node(@"AppleUSB20Hub",0,90,
                     @[parent,port(0x120000,91,2,@[device(0x120000,92,3,4,@[])])])]; break;
        case 25: driver[@"BSD Name"]=@"disk"; break;
    }
    return topology(@[up]);
}

enum Scenario { Good, Hot, WrongDescriptor, Ganged, LostReceiver, AlreadyEnabled, BusyOther,
    PortFault, StatusShort, DescriptorDenied, Moved, BeforeOff, DuringOff, OffTimeout,
    NoOff, OnFailed, PowerLow, SiblingFailed, NewHub, NoReturn, NewReceiver, ChangedStatus,
    NoPower, OtherChange, AbortBefore, BadRead, RecoveredLate, NoPowerDelay, OffDenied, UnconfirmedEnable, SiblingLateChange };

static int exercise(enum Scenario s, BOOL live) {
    Route a=fixture(0,NO), b=fixture(0,YES);
    __block unsigned clears=0,sets=0,scans=0,reads=0,targetReads=0;
    __block BOOL stop=s==AbortBefore;
    int rc=cycle(live,^Route{
        scans++;
        Route r=(s==Hot || (sets && s!=NoReturn && (s!=RecoveredLate || scans>8))) ? b : a;
        if (s==Moved && scans==3) r.target.hubID++;
        if (s==LostReceiver && scans==5) r.receiver++;
        if (s==NewHub && sets) r.target.hubID++;
        if (s==NewReceiver && sets) r.receiver++;
        return r;
    },^IOReturn(IOUSBDevRequestTO *r){
        if (r->bmRequestType==0xa0) {
            assert(++reads==1 && r->bRequest==6 && r->wValue==0x2900 && r->wIndex==0 && r->wLength==71);
            if (s==DescriptorDenied) return kIOReturnNotPermitted;
            uint8_t d[]={9,0x29,4,0xa9,0,50,0,0,255};
            if (s==NoPowerDelay) d[5]=0;
            if (s==Ganged) d[3]=0xa8;
            if (s==WrongDescriptor) d[2]=5;
            memcpy(r->pData,d,9); r->wLenDone=9;
            return kIOReturnSuccess;
        }
        if (r->bmRequestType==0xa3) {
            assert(r->bRequest==0 && r->wValue==0 && r->wLength==4 && r->wIndex>=1 && r->wIndex<=4);
            unsigned n=r->wIndex;
            if (s==BadRead) return kIOReturnTimeout;
            unsigned bits=n==4 ? 0x503 : 0x100;
            if (s==BusyOther && n==2) bits|=1;
            if (s==SiblingFailed && clears && n==4) bits=0;
            if (s==SiblingLateChange && n==4 && targetReads==1) bits=0;
            if (s==OtherChange && n==4) bits|=0x10000;
            if (n==3) {
                targetReads++;
                if (s==AlreadyEnabled) bits|=2;
                if (s==PortFault) bits|=8;
                if (s==NoPower) bits=0;
                if (s==ChangedStatus && targetReads==2) bits|=1;
                if (s==BeforeOff && targetReads==2) stop=YES;
                if (clears && !sets && s!=NoOff) bits=0x10000;
                if (sets && s!=NoReturn && s!=UnconfirmedEnable) bits=0x10503;
                if (sets && s==PowerLow) bits=0;
            }
            r->wLenDone=s==StatusShort ? 3 : 4;
            memcpy(r->pData,&bits,4);
            return kIOReturnSuccess;
        }
        assert(live && r->bmRequestType==0x23 && r->wValue==8 && r->wIndex==3 && !r->pData && !r->wLength);
        if (r->bRequest==1) {
            assert(!clears && !sets && scans==5 && targetReads==2);
            clears++;
            if (s==OffDenied) return kIOReturnNotPermitted;
            if (s==DuringOff) stop=YES;
            return s==OffTimeout ? kIOReturnTimeout : kIOReturnSuccess;
        }
        assert(r->bRequest==3 && clears==1 && !sets);
        sets++;
        return s==OnFailed ? kIOReturnError : kIOReturnSuccess;
    },^(unsigned t){ assert(t==500 || t==600); },^BOOL{ return stop; });
    if (s==OffDenied && live) {
        assert(clears==1 && !sets);
        return rc;
    }
    assert(clears==sets && clears<=1);
    if (!live || (rc>=10 && rc<=14)) assert(!clears);
    else assert(clears==1);
    return rc;
}

int main(void) {
    @autoreleasepool {
        assert(fixture(0,NO).target.hubID && fixture(0,YES).recovered);
        for (int i=1;i<=25;i++) assert(!fixture(i,i>=21 && i<=23).target.hubID);
        puts("PASS topology and 25 rejection scenarios");
        assert(exercise(Good,NO)==0);
        int expected[]={0,10,11,11,13,12,12,12,12,11,11,13,22,23,23,20,26,21,24,25,24,13,12,12,10,12,0,14,15,26,13};
        for (int i=Good;i<=SiblingLateChange;i++) {
            int probe=exercise(i,NO);
            assert(probe==(expected[i]>=10 && expected[i]<=14 ? expected[i] : 0));
            int rc=exercise(i,YES);
            if (rc!=expected[i]) { fprintf(stderr,"scenario %d expected %d got %d\n",i,expected[i],rc); return 1; }
        }
        puts("PASS preflight with zero writes, 31 simulated scenarios, pinned port, single restore");
    }
}
