#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>
#include <unistd.h>

typedef struct {
    uint64_t entry;
    uint32_t port;
    unsigned count;
    BOOL valid, media, vendor;
} Snapshot;

static BOOL identity(int vid, int pid, int version, int number, int cls) {
    return vid == 0x0ea0 && pid == 0x7301 && version == 256 && number == 5 && cls == 255;
}

static BOOL safe(Snapshot s) {
    return s.valid && s.count == 1 && s.entry && s.port && !s.media;
}

static BOOL matches(Snapshot before, Snapshot now, BOOL replaced) {
    return safe(before) && safe(now) && before.port == now.port &&
           ((before.entry != now.entry) == replaced);
}

static id property(io_service_t obj, CFStringRef key) {
    return CFBridgingRelease(IORegistryEntryCreateCFProperty(obj,key,NULL,0));
}

// Look only below the matched device. A media object blocks even if unmounted.
static void inspect(io_service_t device, Snapshot *s) {
    io_iterator_t children = 0;
    if (IORegistryEntryCreateIterator(device,kIOServicePlane,kIORegistryIterateRecursively,&children)) {
        s->valid = NO;
        return;
    }
    io_service_t child;
    while ((child = IOIteratorNext(children))) {
        if (IOObjectConformsTo(child,"IOMedia") || property(child,CFSTR("BSD Name")) ||
            IOObjectConformsTo(child,"IOUSBHostDevice")) s->media = YES;
        NSString *owner = property(child,CFSTR("IOUserClientCreator"));
        if ([owner isKindOfClass:NSString.class] && [owner hasSuffix:@"GoBridgeDemonU3"]) s->vendor = YES;
        IOObjectRelease(child);
    }
    if (!IOIteratorIsValid(children)) s->valid = NO;
    IOObjectRelease(children);
}

// If requested, return a retained handle to this exact device, never its hub.
static Snapshot scan(io_service_t *target) {
    Snapshot s = {0};
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("IOUSBHostInterface"),&it)) return s;
    s.valid = YES;
    io_service_t item;
    while ((item = IOIteratorNext(it))) {
        NSNumber *number = property(item,CFSTR("bInterfaceNumber"));
        NSNumber *cls = property(item,CFSTR("bInterfaceClass"));
        if (number.intValue == 5 && cls.intValue == 255) {
            io_service_t parent = 0;
            if (IORegistryEntryGetParentEntry(item,kIOServicePlane,&parent)) s.valid = NO;
            else {
                if (IOObjectConformsTo(parent,"IOUSBHostDevice") &&
                    identity([property(parent,CFSTR("idVendor")) intValue],
                             [property(parent,CFSTR("idProduct")) intValue],
                             [property(parent,CFSTR("bcdDevice")) intValue],number.intValue,cls.intValue)) {
                    s.count++;
                    if (s.count == 1) {
                        s.port = [property(parent,CFSTR("locationID")) unsignedIntValue];
                        if (IORegistryEntryGetRegistryEntryID(parent,&s.entry)) s.valid = NO;
                        inspect(parent,&s);
                        if (target) {
                            if (IOObjectRetain(parent)) s.valid = NO;
                            else *target = parent;
                        }
                    }
                }
                IOObjectRelease(parent);
            }
        }
        IOObjectRelease(item);
    }
    if (!IOIteratorIsValid(it)) s.valid = NO;
    IOObjectRelease(it);
    return s;
}

static BOOL perform(Snapshot before) {
    io_service_t device = 0;
    Snapshot now = scan(&device);
    BOOL done = NO;
    if (device && matches(before,now,NO) && !now.vendor) {
        NSError *error = nil;
        IOUSBHostDevice *host = [[IOUSBHostDevice alloc] initWithIOService:device options:0
            queue:nil error:&error interestHandler:nil];
        if (!host) fprintf(stderr,"exclusive open failed: %ld\n",(long)error.code);
        else {
            Snapshot last = scan(NULL);
            if (matches(before,last,NO) && !last.vendor) {
                done = [host resetWithError:&error];
                if (!done) fprintf(stderr,"reset failed: %ld\n",(long)error.code);
            } else fprintf(stderr,"final guard refused\n");
            [host destroy];
        }
    } else fprintf(stderr,"device changed, busy or unsafe\n");
    if (device) IOObjectRelease(device);
    return done;
}

static int trial(Snapshot before, BOOL (^reset)(Snapshot), Snapshot (^readState)(void), void (^pause)(void)) {
    if (!safe(before) || !before.vendor) return 10;
    if (!reset(before)) return 11;
    for (int i=0; i<20; i++) {
        pause();
        Snapshot after = readState();
        if (after.count > 1 || after.media || (after.port && after.port != before.port)) return 12;
        if (matches(before,after,YES)) return 0;
    }
    return 13;
}

static void offline(void) {
    assert(identity(3744,29441,256,5,255));
    assert(!identity(1,29441,256,5,255) && !identity(3744,1,256,5,255));
    assert(!identity(3744,29441,257,5,255) && !identity(3744,29441,256,4,255));
    assert(!identity(3744,29441,256,5,3));
    Snapshot a = {1,2,1,YES,NO,YES}, b = {2,2,1,YES,NO,NO};
    __block int calls = 0, reads = 0;
    BOOL (^once)(Snapshot) = ^BOOL(Snapshot s){ calls++; return YES; };
    Snapshot (^later)(void) = ^Snapshot{ reads++; return reads == 1 ? (Snapshot){0} : b; };
    void (^tick)(void) = ^{};
    for (int i=0;i<7;i++) {
        Snapshot bad = a;
        switch(i) {
            case 0: bad.valid=NO; break;
            case 1: bad.count=0; break;
            case 2: bad.count=2; break;
            case 3: bad.media=YES; break;
            case 4: bad.port=0; break;
            case 5: bad.entry=0; break;
            case 6: bad.vendor=NO; break;
        }
        assert(trial(bad,once,later,tick)==10);
    }
    assert(!calls && !reads && !matches(a,b,NO));
    assert(trial(a,^BOOL(Snapshot s){return NO;},later,tick)==11 && !reads);
    assert(trial(a,once,later,tick)==0 && calls==1 && reads==2);
    assert(trial(a,once,^Snapshot{return a;},tick)==13 && calls==2);
    assert(trial(a,once,^Snapshot{Snapshot c=b; c.port++; return c;},tick)==12 && calls==3);
    assert(trial(a,once,^Snapshot{return (Snapshot){0};},tick)==13 && calls==4);
    puts("PASS identity, guards, refusal, one reset, delayed replacement, stale, wrong port, missing");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc==2 && !strcmp(argv[1],"--offline")) { offline(); return 0; }
        if (argc!=2 || (strcmp(argv[1],"--check") && strcmp(argv[1],"--live-reset-once"))) return 2;
        Snapshot before = scan(NULL);
        if (!safe(before) || !before.vendor) {
            fprintf(stderr,"preflight refused: valid=%d count=%u mediaOrChild=%d vendor=%d\n",
                    before.valid,before.count,before.media,before.vendor);
            return 10;
        }
        if (!strcmp(argv[1],"--check")) return 0;
        return trial(before,^BOOL(Snapshot s){
            // Synchronize with the wrapper, which owns shutdown and recovery.
            puts("PREFLIGHT_OK"); fflush(stdout);
            char line[32];
            if (!fgets(line,sizeof line,stdin) || strcmp(line,"VENDOR_STOPPED\n")) return NO;
            return perform(s);
        },^Snapshot{return scan(NULL);},^{sleep(1);});
    }
}
