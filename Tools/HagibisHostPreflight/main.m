#import "Preflight.h"
#import <IOKit/IOCFPlugIn.h>
#include <unistd.h>
#include <sys/mount.h>

static uint32_t number(io_service_t s, CFStringRef key) {
    id v=CFBridgingRelease(IORegistryEntryCreateCFProperty(s,key,NULL,0));
    if ([v isKindOfClass:NSNumber.class] && [v unsignedLongLongValue]<=UINT32_MAX)
        return [v unsignedIntValue];
    if ([v isKindOfClass:NSData.class] && [v length]==4) {
        uint32_t x;
        [v getBytes:&x length:4];
        return CFSwapInt32LittleToHost(x);
    }
    return UINT32_MAX;
}

static NSNumber *booleanProperty(io_service_t s, CFStringRef key) {
    CFTypeRef v=IORegistryEntryCreateCFProperty(s,key,NULL,0);
    if (!v) return nil;
    NSNumber *result=CFGetTypeID(v)==CFBooleanGetTypeID() ? @(CFBooleanGetValue(v)) : nil;
    CFRelease(v);
    return result;
}

// Use the cached mount table, never open disks, resolve paths, or request a mount.
static NSDictionary *mountTable(void) {
    int count=getfsstat(NULL,0,MNT_NOWAIT);
    if (count<1 || count>4096) return nil;
    int capacity=count+8;
    NSMutableData *buffer=[NSMutableData dataWithLength:sizeof(struct statfs)*capacity];
    struct statfs *rows=buffer.mutableBytes;
    int used=getfsstat(rows,(int)buffer.length,MNT_NOWAIT);
    if (used<1 || used>=capacity || used!=count) return nil;
    NSMutableDictionary *flags=[NSMutableDictionary dictionary];
    for (int i=0;i<used;i++) {
        const char *source=rows[i].f_mntfromname;
        if (strncmp(source,"/dev/disk",9)) continue;
        NSString *name=[NSString stringWithUTF8String:source+5];
        if (!name) return nil;
        BOOL ro=(rows[i].f_flags&MNT_RDONLY)!=0;
        if (!flags[name] || !ro) flags[name]=@(ro);
    }
    return flags;
}

static void captureFailure(Diagnostic *d, const char *reason, IOReturn rc) {
    if (!d->reason) {
        d->reason=reason;
        d->captureError=rc;
    }
}

static Node *capture(io_service_t s, unsigned depth, unsigned *budget, Diagnostic *d, BOOL storage, BOOL inBridge) {
    if (depth>40 || !*budget) {
        captureFailure(d,depth>40 ? "depthLimit" : "nodeLimit",0);
        return nil;
    }
    --*budget;
    Node *n=[Node new];
    uint64_t uid=0;
    IOReturn rc=IORegistryEntryGetRegistryEntryID(s,&uid);
    if (rc || !uid) { captureFailure(d,"registryIdentity",rc); return nil; }
    n.uid=uid;
    n.kind=Other;
    if (!depth) n.kind=Controller;
    else if (IOObjectConformsTo(s,"IOUSBHostDevice")) n.kind=Device;
    else if (IOObjectConformsTo(s,"IOUSBHostInterface")) n.kind=Interface;
    else if (IOObjectConformsTo(s,"AppleUSB20HubPort")) { n.kind=Port; n.generation=2; }
    else if (IOObjectConformsTo(s,"AppleUSB30HubPort")) { n.kind=Port; n.generation=3; }
    else if (IOObjectConformsTo(s,"AppleUSB20Hub")) { n.kind=Driver; n.generation=2; }
    else if (IOObjectConformsTo(s,"AppleUSB30Hub")) { n.kind=Driver; n.generation=3; }
    else if (IOObjectConformsTo(s,"AppleUSB20XHCIPort") || IOObjectConformsTo(s,"AppleUSB20XHCIARMPort")) { n.kind=RootPort; n.generation=2; }
    else if (IOObjectConformsTo(s,"AppleUSB30XHCIPort") || IOObjectConformsTo(s,"AppleUSB30XHCIARMPort")) { n.kind=RootPort; n.generation=3; }
    if (n.kind==Device || n.kind==RootPort || n.kind==Port)
        n.location=number(s,CFSTR("locationID"));
    if (n.kind==Device) {
        n.vendor=number(s,CFSTR("idVendor"));
        n.product=number(s,CFSTR("idProduct"));
        n.revision=number(s,CFSTR("bcdDevice"));
        n.speed=number(s,CFSTR("USBSpeed"));
        n.cls=number(s,CFSTR("bDeviceClass"));
    } else if (n.kind==Port) {
        n.number=number(s,CFSTR("usb-port-number"));
        n.port=number(s,CFSTR("port"));
        n.status=number(s,CFSTR("port-status"));
    } else if (n.kind==Interface) {
        n.cls=number(s,CFSTR("bInterfaceClass"));
        n.number=number(s,CFSTR("bInterfaceNumber"));
        n.protocolCode=number(s,CFSTR("bInterfaceProtocol"));
    }
    CFTypeRef bsd=IORegistryEntryCreateCFProperty(s,CFSTR("BSD Name"),NULL,0);
    n.bsd=bsd!=NULL;
    n.media=IOObjectConformsTo(s,"IOMedia");
    if (storage && n.kind==Device)
        inBridge=n.vendor==0x0ea0 && n.product==0x7301 && n.location==0x00233000;
    if (storage && inBridge) {
        if (n.kind==Interface && n.cls==8) n.subclass=@(number(s,CFSTR("bInterfaceSubClass")));
        uint32_t type=number(s,CFSTR("Peripheral Device Type"));
        n.optical=type==5 || IOObjectConformsTo(s,"IOCDMedia") || IOObjectConformsTo(s,"IODVDMedia") ||
            IOObjectConformsTo(s,"IOCDBlockStorageDevice") || IOObjectConformsTo(s,"IODVDBlockStorageDevice");
        n.directAccess=type==0;
        n.blockDevice=IOObjectConformsTo(s,"IOBlockStorageDevice");
        if (n.media) {
            n.whole=booleanProperty(s,CFSTR("Whole"));
            n.writable=booleanProperty(s,CFSTR("Writable"));
            if (bsd && CFGetTypeID(bsd)==CFStringGetTypeID() &&
                [(__bridge NSString *)bsd hasPrefix:@"disk"]) n.diskName=(__bridge NSString *)bsd;
        }
    }
    if (bsd) CFRelease(bsd);
    io_iterator_t it=0;
    rc=IORegistryEntryGetChildIterator(s,kIOServicePlane,&it);
    if (rc) { captureFailure(d,"childIterator",rc); return nil; }
    NSMutableArray *children=[NSMutableArray array];
    io_service_t child;
    BOOL ok=YES;
    while ((child=IOIteratorNext(it))) {
        Node *c=capture(child,depth+1,budget,d,storage,inBridge);
        IOObjectRelease(child);
        if (!c) { ok=NO; break; }
        if (c.kind!=Other || c.media || c.bsd || c.optical || c.directAccess || c.blockDevice || c.children.count) [children addObject:c];
    }
    ok=ok && IOIteratorIsValid(it);
    IOObjectRelease(it);
    if (!ok) { captureFailure(d,"childIteratorChanged",0); return nil; }
    n.children=children;
    return n;
}

static NSArray *snapshot(Diagnostic *d, BOOL storage) {
    io_iterator_t it=0;
    IOReturn rc=IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("AppleUSBXHCI"),&it);
    if (rc) { captureFailure(d,"controllerLookup",rc); return nil; }
    NSMutableArray *roots=[NSMutableArray array];
    io_service_t s;
    unsigned budget=4096;
    BOOL ok=YES;
    while ((s=IOIteratorNext(it))) {
        Node *root=capture(s,0,&budget,d,storage,NO);
        IOObjectRelease(s);
        if (!root) { ok=NO; break; }
        [roots addObject:root];
    }
    ok=ok && IOIteratorIsValid(it);
    IOObjectRelease(it);
    if (!ok) captureFailure(d,"controllerIteratorChanged",0);
    return ok ? roots : nil;
}

static IOReturn fetch(uint64_t uid, IOUSBDevRequestTO *r) {
    if (!uid || r->bmRequestType!=0xa0 || r->bRequest!=6 || r->wIndex || !r->pData ||
        r->noDataTimeout!=2000 || r->completionTimeout!=2000) return kIOReturnBadArgument;
    BOOL ss=r->wValue==0x2a00;
    if (ss ? r->wLength!=12 : (r->wValue!=0x2900 || (r->wLength!=9 && r->wLength!=11)))
        return kIOReturnBadArgument;
    io_service_t s=IOServiceGetMatchingService(kIOMainPortDefault,IORegistryEntryIDMatching(uid));
    if (!s) return kIOReturnNoDevice;
    uint64_t current=0;
    BOOL match=IOObjectConformsTo(s,"IOUSBHostDevice") &&
        !IORegistryEntryGetRegistryEntryID(s,&current) && current==uid &&
        number(s,CFSTR("idVendor"))==0x0bda && number(s,CFSTR("bDeviceClass"))==9 &&
        number(s,CFSTR("idProduct"))==(ss ? 0x0420 : 0x5420) &&
        number(s,CFSTR("locationID"))==(ss ? 0x00200000 : 0x00100000);
    IOCFPlugInInterface **plugin=NULL;
    SInt32 score=0;
    IOReturn rc=match ? IOCreatePlugInInterfaceForService(s,kIOUSBDeviceUserClientTypeID,
        kIOCFPlugInInterfaceID,&plugin,&score) : kIOReturnNoDevice;
    IOObjectRelease(s);
    if (rc || !plugin) return rc ? rc : kIOReturnUnsupported;
    IOUSBDeviceInterface500 **device=NULL;
    HRESULT hr=(*plugin)->QueryInterface(plugin,CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID500),
                                         (LPVOID *)&device);
    (*plugin)->Release(plugin);
    if (hr!=S_OK || !device) return kIOReturnUnsupported;
    rc=(*device)->DeviceRequestTO(device,r);
    (*device)->Release(device);
    return rc;
}

int main(int argc,char **argv) {
    @autoreleasepool {
        BOOL storage=argc==2 && !strcmp(argv[1],"--storage-only");
        BOOL tree=argc==2 && !strcmp(argv[1],"--topology-only");
        if (argc!=2 || (!tree && !storage && strcmp(argv[1],"--read-once"))) return 2;
        if (!getuid() || getuid()!=geteuid()) return 3;
        alarm(15);
        Descriptor d[2];
        unsigned stage=0;
        IOReturn error=0;
        Diagnostic detail;
        __block NSArray *observed=nil;
        Snapshot readTree=^NSArray *(Diagnostic *info){
            NSArray *roots=snapshot(info,storage);
            if (storage) observed=roots;
            return roots;
        };
        int rc=(tree || storage) ? topologyOnly(readTree,&detail) : preflight(readTree,
            ^IOReturn(uint64_t uid,IOUSBDevRequestTO *r){return fetch(uid,r);},d,&stage,&error,&detail);
        if (storage) {
            NSString *report=storageReport(observed,detail,^NSDictionary *{return mountTable();});
            fprintf(stderr,"%s\ndescriptors=notQueried resetAuthorized=no\n",report.UTF8String);
        }
        if (rc) {
            fprintf(stderr,"status=%d stage=%u error=0x%08x results=discarded\n",rc,stage,(unsigned)error);
            if (detail.reason) {
                fprintf(stderr,"reason=%s location=0x%08x",detail.reason,detail.location);
                if (detail.comparison) {
                    fprintf(stderr," expected=0x%x",detail.expected);
                    if (detail.actual==UINT32_MAX) fputs(" actual=unavailable",stderr);
                    else fprintf(stderr," actual=0x%x",detail.actual);
                }
                if (detail.captureError) fprintf(stderr," captureError=0x%08x",(unsigned)detail.captureError);
                fputc('\n',stderr);
            }
            return rc;
        }
        puts("topology=matched 5420:3/5411:4/0801:3/C548 0420:3/0411:3/7301");
        if (storage) return 0;
        if (tree) { puts("descriptors=notQueried"); return 0; }
        for (int i=0;i<2;i++)
            printf("hub=0BDA:%04X ports=%u flags=0x%04X power=%s\n",i?0x420:0x5420,
                   d[i].ports,d[i].flags,powerMode(d[i]));
        puts("physicalIsolation=unverified resetAuthorized=no");
        return 0;
    }
}
