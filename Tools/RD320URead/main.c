#include "Probe.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

// Resolve the Apple Silicon adapter only after explicit live opt-in.
typedef CFTypeRef (*Create)(CFAllocatorRef, io_service_t);
typedef IOReturn (*CopyEDID)(CFTypeRef, CFDataRef *);
typedef IOReturn (*Transfer)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);
typedef struct {
    CFTypeRef av;
    CopyEDID copy;
    Transfer send, read;
    io_service_t service;
    uint64_t id;
    CFDataRef edid;
} Target;

static bool external(io_service_t s) {
    CFTypeRef location=IORegistryEntrySearchCFProperty(s,kIOServicePlane,CFSTR("Location"),
                                                      NULL,kIORegistryIterateRecursively);
    bool yes=location && CFEqual(location,CFSTR("External"));
    if (location) CFRelease(location);
    return yes;
}

// Do not guess between two outputs, or use a default display.
static io_service_t selectExternal(void) {
    io_iterator_t it=0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceNameMatching("DCPAVServiceProxy"),&it))
        return 0;
    io_service_t s, only=0;
    unsigned count=0;
    while ((s=IOIteratorNext(it))) {
        if (external(s) && ++count==1) only=s;
        else IOObjectRelease(s);
    }
    bool valid=IOIteratorIsValid(it) && count==1;
    IOObjectRelease(it);
    if (!valid && only) IOObjectRelease(only);
    return valid ? only : 0;
}

static bool sameTarget(void *context) {
    Target *t=context;
    uint64_t id=0;
    return !IORegistryEntryGetRegistryEntryID(t->service,&id) && id==t->id &&
           IORegistryEntryInPlane(t->service,kIOServicePlane) && external(t->service);
}

static bool sendQuery(void *context, const Packet *p) {
    Target *t=context;
    // This I2C write sends only a Get VCP or Capabilities request.
    uint8_t data[5];
    if (!allowedPacket(p)) return false;
    memcpy(data,p->bytes,p->length);
    usleep(50000);
    return sameTarget(t) && !t->send(t->av,0x37,0x51,data,(uint32_t)p->length);
}

static bool readReply(void *context, uint8_t *data, size_t count) {
    Target *t=context;
    usleep(50000);
    return sameTarget(t) && !t->read(t->av,0x37,0x51,data,(uint32_t)count);
}

static void show(const char *code, Value v) {
    printf("%s %s",code,statusName(v.status));
    if (v.status==INVALID) {
        printf(" reason=%s",issueName(v.issue));
        if (v.issue==BODY_LENGTH || v.issue==BUFFER_LENGTH)
            printf(" bufferBytes=%zu",v.bufferLength);
        if (v.issue==BODY_LENGTH) printf(" declaredBody=%u expectedBody=8",v.bodyLength);
        if (v.issue==WRONG_CONTROL) printf(" echoed=0x%02X",v.echoed);
        if (v.issue==BAD_TYPE) printf(" featureType=0x%02X",(unsigned)v.rejectedFeatureType);
    }
    if (v.status==OK) printf(" current=0x%04X max=0x%04X",v.current,v.maximum);
    puts("");
}

typedef enum { READ_ONCE, OBSERVE_E4, CROSS_E4, CROSS_6B, CROSS_6F, CAPS_ONLY } Mode;

static int run(Target *t, Mode mode) {
    bool cross=mode==CROSS_E4 || mode==CROSS_6B || mode==CROSS_6F;
    Query candidate=mode==CROSS_6B ? VCP_6B : mode==CROSS_6F ? VCP_6F : UPSTREAM;
    if (!sameTarget(t) || t->copy(t->av,&t->edid) || !t->edid ||
        CFGetTypeID(t->edid)!=CFDataGetTypeID() ||
        !targetEDID(CFDataGetBytePtr(t->edid),(size_t)CFDataGetLength(t->edid))) {
        puts("RD320U identity unconfirmed, no DDC request");
        return 3;
    }
    Reader r={t,sameTarget,sendQuery,readReply};
    Result result={0};
    CrossResult check={0};
    E4Observation sample={0};
    bool changed=false;
    if (mode==OBSERVE_E4) {
        sample=observeE4(boundExchange,&r);
        changed=sample.result.status==CHANGED;
    } else if (cross) {
        check=crossCheck(boundExchange,&r,candidate);
        for (int i=0;i<CROSS_COUNT;i++) changed |= check.samples[i].status==CHANGED;
    } else if (mode==CAPS_ONLY) {
        result.caps=capabilities(boundExchange,&r);
        changed=result.caps.status==CHANGED;
    } else {
        result=probe(boundExchange,&r);
        changed=result.input.status==CHANGED || result.upstream.status==CHANGED ||
                result.caps.status==CHANGED;
    }
    CFDataRef end=NULL;
    bool valid=sameTarget(t) && !t->copy(t->av,&end) && end && CFEqual(t->edid,end)
               && sameTarget(t);
    if (end) CFRelease(end);
    if (!valid || changed) {
        puts("Identity changed or lost, discarded results");
        return 4;
    }
    if (mode==OBSERVE_E4) {
        Value v=sample.result;
        show("0xE4",v);
        if (v.status==OK)
            printf("featureType=0x%02X\n",(unsigned)sample.featureType);
        else if (v.status==INVALID && v.issue==BAD_TYPE)
            printf("REJECTED observation only: observedMax=0x%04X observedCurrent=0x%04X\n",
                   (unsigned)sample.observedMaximum,(unsigned)sample.observedCurrent);
        return v.status==OK ? 0 : 5;
    }
    if (mode==CAPS_ONLY) {
        Features c=result.caps;
        printf("capabilities %s",statusName(c.status));
        if (c.status==OK && c.hasVCP)
            printf(" vcp=1 listed6B=%d listed6F=%d",c.listed6B,c.listed6F);
        else if (c.status==OK) printf(" vcp=0");
        puts("");
        return c.status==OK && c.hasVCP ? 0 : 5;
    }
    if (cross) {
        const char *code=candidate==VCP_6B ? "6B" : candidate==VCP_6F ? "6F" : "E4";
        static const char *roles[CROSS_COUNT]={"initial","brightness","afterBrightness","input","afterInput"};
        for (int i=0;i<CROSS_COUNT;i++) {
            char label[40];
            snprintf(label,sizeof label,"%d 0x%s %s",i+1,i==1 ? "10" : i==3 ? "60" : code,roles[i]);
            show(label,check.samples[i]);
        }
        printf("%s current=%s max=%s\n",code,patternName(check.current),patternName(check.maximum));
        puts("One observation only. Causation and USB switching unverified.");
        return check.current==INCOMPLETE ? 5 : 0;
    }
    show("0x60",result.input);
    show("0xE4",result.upstream);
    if (result.upstream.status==OK) {
        const char *hint="unknown";
        switch (result.upstream.current) {
        case 2: hint="USB-B"; break;
        case 3: hint="USB-C"; break;
        case 4: hint="Auto"; break;
        }
        printf("Display Pilot mapping (unverified on RD320U): %s\n",hint);
    }
    Features c=result.caps;
    printf("capabilities %s",statusName(c.status));
    if (c.status==OK) {
        printf(" vcp=%d E4=%d",c.hasVCP,c.listed);
        if (c.listed) printf(" value02=%d value03=%d value04=%d",c.typeB,c.typeC,c.automatic);
    }
    puts("\nIndependent USB switching and video retention: untested");
    return result.input.status==OK && result.upstream.status==OK && c.status==OK && c.hasVCP ? 0 : 5;
}

int main(int argc, char **argv) {
    Mode mode;
    if (argc!=2 || geteuid()==0) return 2;
    if (!strcmp(argv[1],"--read-once")) mode=READ_ONCE;
    else if (!strcmp(argv[1],"--observe-e4")) mode=OBSERVE_E4;
    else if (!strcmp(argv[1],"--cross-check")) mode=CROSS_E4;
    else if (!strcmp(argv[1],"--cross-6b")) mode=CROSS_6B;
    else if (!strcmp(argv[1],"--cross-6f")) mode=CROSS_6F;
    else if (!strcmp(argv[1],"--usb-capabilities")) mode=CAPS_ONLY;
    else {
        fputs("Use one fixed read-only mode as a regular user.\n",stderr);
        return 2;
    }
    alarm(15);
    Create create=(Create)dlsym(RTLD_DEFAULT,"IOAVServiceCreateWithService");
    Target t={.copy=(CopyEDID)dlsym(RTLD_DEFAULT,"IOAVServiceCopyEDID"),
              .send=(Transfer)dlsym(RTLD_DEFAULT,"IOAVServiceWriteI2C"),
              .read=(Transfer)dlsym(RTLD_DEFAULT,"IOAVServiceReadI2C")};
    if (!create || !t.copy || !t.send || !t.read) { puts("IOAV unavailable"); return 3; }
    t.service=selectExternal();
    if (!t.service) { puts("Expected one external DCP display service"); return 3; }
    int rc=3;
    if (!IORegistryEntryGetRegistryEntryID(t.service,&t.id) && t.id &&
        (t.av=create(kCFAllocatorDefault,t.service))) rc=run(&t,mode);
    else puts("Display service unavailable");
    if (t.edid) CFRelease(t.edid);
    if (t.av) CFRelease(t.av);
    IOObjectRelease(t.service);
    return rc;
}
