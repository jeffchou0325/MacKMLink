#import "HubInfo.h"
#include <assert.h>

static const Target fixture = {
    .hubID=41, .driverID=42, .portID=43, .count=1,
    .hubLocation=0x00130000, .portLocation=0x00133000, .portNumber=3,
    .vendor=0x0bda, .product=0x5411, .deviceClass=9
};

static unsigned cases;
static void check(Target changed, int at, IOReturn response, const uint8_t *data,
                  unsigned length, int expected, int calls, const char *mode) {
    __block int scans = 0, reads = 0;
    Descriptor result = {9,1};
    IOReturn error;
    int rc = queryHub(^Target{
        return ++scans == at ? changed : fixture;
    }, ^IOReturn(IOUSBDevRequestTO *r){
        assert(++reads == 1 && scans == 2);
        assert(r->bmRequestType == 0xa0 && r->bRequest == 6 && r->wValue == 0x2900);
        assert(r->wIndex == 0 && r->wLength == 71 && !r->wLenDone);
        assert(r->noDataTimeout == 2000 && r->completionTimeout == 2000);
        if (length <= 71) memcpy(r->pData,data,length);
        r->wLenDone = length;
        return response;
    },&result,&error);
    assert(rc == expected && reads == calls);
    assert(scans == (rc == 4 ? 1 : rc == 6 ? 2 : rc == 5 ? at : 3));
    if (rc) {
        assert(!result.ports && !result.characteristics);
        assert(error == (rc == 6 ? response : kIOReturnSuccess));
    } else {
        assert(!error && result.ports == data[2] && result.characteristics == data[3]);
        assert(!strcmp(powerMode(result),mode));
    }
    ++cases;
}

int main(void) {
    @autoreleasepool {
        uint8_t b[71] = {9,0x29,4,9,0,50,0,0,255};
        for (int i=0;i<11;i++) {
            Target t = fixture;
            switch (i) {
                case 0: t.hubID=0; break;
                case 1: t.portID=0; break;
                case 2: t.driverID=0; break;
                case 3: t.count=0; break;
                case 4: t.count=2; break;
                case 5: t.hubLocation++; break;
                case 6: t.portLocation++; break;
                case 7: t.portNumber=4; break;
                case 8: t.vendor++; break;
                case 9: t.product++; break;
                case 10: t.deviceClass=0; break;
            }
            check(t,1,0,b,9,4,0,NULL);
        }
        for (int at=2;at<=3;at++) {
            Target t=fixture;
            t.hubID++;
            check(t,at,0,b,9,5,at-2,NULL);
            t=fixture; t.driverID++;
            check(t,at,0,b,9,5,at-2,NULL);
            t=fixture; t.portID++;
            check(t,at,0,b,9,5,at-2,NULL);
            check((Target){0},at,0,b,9,5,at-2,NULL);
        }
        printf("PASS identity, ambiguity and replacement before/after read (%u)\n",cases);
        IOReturn errors[] = {kIOReturnNotOpen,kIOReturnNotPermitted,kIOReturnExclusiveAccess,
                             kIOReturnTimeout,kIOReturnNoDevice,kIOReturnUnsupported};
        for (unsigned i=0;i<sizeof(errors)/sizeof(errors[0]);i++)
            check(fixture,0,errors[i],b,9,6,1,NULL);
        puts("PASS fixed IN query, failure without fallback or retry");
        const char *modes[]={"ganged","individual","reservedOrLegacy","reservedOrLegacy"};
        for (int i=0;i<256;i++) {
            b[3]=i;
            check(fixture,0,0,b,9,0,1,modes[i&3]);
        }
        b[3]=9;
        for (int n=0;n<=72;n++) if (n!=9) check(fixture,0,0,b,n,7,1,NULL);
        b[1]=0x2a; check(fixture,0,0,b,9,7,1,NULL); b[1]=0x29;
        b[4]=1; check(fixture,0,0,b,9,7,1,NULL); b[4]=0;
        b[2]=2; check(fixture,0,0,b,9,7,1,NULL);
        b[2]=8; check(fixture,0,0,b,9,7,1,NULL);
        b[0]=11; b[9]=b[10]=255; check(fixture,0,0,b,11,0,1,"individual");
        b[0]=71; b[2]=255; memset(b+39,255,32); check(fixture,0,0,b,71,0,1,"individual");
        printf("PASS all 256 low bytes, lengths, type, reserved bits, port coverage; %u offline cases\n",cases);
    }
}
