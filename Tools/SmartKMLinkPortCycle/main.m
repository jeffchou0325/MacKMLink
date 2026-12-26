#import "Cycle.h"
#import <IOKit/IOCFPlugIn.h>
#import <sys/sysctl.h>
#import <mach-o/dyld.h>
#include <fcntl.h>
#include <signal.h>
#include <unistd.h>

static volatile sig_atomic_t interrupted;
static void markStop(int signalNumber) { interrupted=signalNumber; }

static BOOL busy(void) {
    int mib[]={CTL_KERN,KERN_PROC,KERN_PROC_ALL,0};
    size_t size=0;
    if (sysctl(mib,4,NULL,&size,NULL,0) || !size) return YES;
    size+=32*sizeof(struct kinfo_proc);
    NSMutableData *list=[NSMutableData dataWithLength:size];
    if (sysctl(mib,4,list.mutableBytes,&size,NULL,0) || size%sizeof(struct kinfo_proc)) return YES;
    const struct kinfo_proc *items=list.bytes;
    for (size_t i=0;i<size/sizeof(*items);i++) {
        const char *name=items[i].kp_proc.p_comm;
        if (!strcmp(name,"Heartbeat30") || !strcmp(name,"GoBridgeDemonU3")) return YES;
    }
    return NO;
}

static BOOL lockReconnect(void) {
    char path[PATH_MAX];
    uint32_t len=sizeof path;
    if (_NSGetExecutablePath(path,&len)) return NO;
    NSString *root=[@(path) stringByResolvingSymlinksInPath];
    for (int i=0;i<4;i++) root=root.stringByDeletingLastPathComponent;
    for (NSString *name in @[@"KMLink-Reconnect.command",
            @"KMLink Reconnect.app/Contents/Resources/KMLink-Reconnect.command"]) {
        int fd=open([root stringByAppendingPathComponent:name].fileSystemRepresentation,
                    O_RDWR|O_NOFOLLOW|O_CLOEXEC);
        struct flock lock={.l_type=F_WRLCK,.l_whence=SEEK_SET};
        // Keep both descriptors until process exit to match zsystem flock.
        if (fd<0 || fcntl(fd,F_SETLK,&lock)<0) return NO;
    }
    return YES;
}

static Route current(void) {
    @autoreleasepool {
        NSTask *task=[NSTask new];
        task.executableURL=[NSURL fileURLWithPath:@"/usr/sbin/ioreg"];
        task.arguments=@[@"-a",@"-l",@"-p",@"IOService",@"-r",@"-c",@"AppleUSBHostPort"];
        NSPipe *pipe=[NSPipe pipe];
        task.standardOutput=pipe;
        task.standardError=NSFileHandle.fileHandleWithNullDevice;
        if (![task launchAndReturnError:nil]) return (Route){0};
        NSData *data=[pipe.fileHandleForReading readDataToEndOfFile];
        [task waitUntilExit];
        if (task.terminationStatus || task.terminationReason!=NSTaskTerminationReasonExit) return (Route){0};
        id roots=[NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
        if ([roots isKindOfClass:NSDictionary.class]) roots=@[roots];
        if (![roots isKindOfClass:NSArray.class]) return (Route){0};
        return topology(roots);
    }
}

static IOUSBDeviceInterface500 **bindHub(uint64_t hubID) {
    io_service_t service=IOServiceGetMatchingService(kIOMainPortDefault,IORegistryEntryIDMatching(hubID));
    if (!service) return NULL;
    IOCFPlugInInterface **plugin=NULL;
    SInt32 score=0;
    IOReturn rc=IOCreatePlugInInterfaceForService(service,kIOUSBDeviceUserClientTypeID,
                                                  kIOCFPlugInInterfaceID,&plugin,&score);
    IOObjectRelease(service);
    if (rc || !plugin) return NULL;
    IOUSBDeviceInterface500 **dev=NULL;
    HRESULT hr=(*plugin)->QueryInterface(plugin,CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID500),(LPVOID *)&dev);
    (*plugin)->Release(plugin);
    return hr==S_OK ? dev : NULL;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc!=2 || (strcmp(argv[1],"--preflight") && strcmp(argv[1],"--cycle-once"))) return 2;
        BOOL live=!strcmp(argv[1],"--cycle-once");
        if (!getuid() || !geteuid() || getuid()!=geteuid()) return 3;
        if (!lockReconnect()) return 4;
        if (busy()) return 5;
        for (NSNumber *n in @[@(SIGINT),@(SIGTERM),@(SIGHUP),@(SIGQUIT),@(SIGPIPE)])
            if (signal(n.intValue,markStop)==SIG_ERR) return 6;
        Route initial=current();
        if (!initial.target.hubID || initial.recovered || interrupted) {
            puts("PortCycle refused: topology or outage mismatch");
            return 10;
        }
        IOUSBDeviceInterface500 **dev=bindHub(initial.target.hubID);
        if (!dev) return 7;
        __block BOOL offAttempted=NO, onAttempted=NO;
        __block IOReturn offRC=0, onRC=0;
        int rc=cycle(live,^Route{
            Route r=current();
            if (r.target.hubID!=initial.target.hubID) return (Route){0};
            return r;
        },^IOReturn(IOUSBDevRequestTO *req){
            if (req->bmRequestType==0x23) {
                if (!live || req->wIndex!=3 || req->wValue!=8 || req->wLength || req->pData)
                    return kIOReturnBadArgument;
                if (req->bRequest==1 && !offAttempted && !interrupted && !busy() && !interrupted) {
                    offAttempted=YES;
                    offRC=(*dev)->DeviceRequestTO(dev,req);
                    return offRC;
                }
                if (req->bRequest==3 && offAttempted && !onAttempted) {
                    onAttempted=YES;
                    onRC=(*dev)->DeviceRequestTO(dev,req);
                    return onRC;
                }
                return kIOReturnNotPermitted;
            }
            if (!(req->bmRequestType==0xa0 && req->bRequest==6 && req->wValue==0x2900 &&
                  !req->wIndex && req->wLength==DescriptorLimit) &&
                !(req->bmRequestType==0xa3 && !req->bRequest && !req->wValue &&
                  req->wIndex>=1 && req->wIndex<=4 && req->wLength==4)) return kIOReturnBadArgument;
            return (*dev)->DeviceRequestTO(dev,req);
        },^(unsigned ms){ usleep(ms*1000); },^BOOL{ return interrupted!=0; });
        (*dev)->Release(dev);
        printf("PortCycle status=%d mode=%s offAttempted=%d offRC=%08x onAttempted=%d onRC=%08x isolation=unverified\n",
               rc,live?"cycle":"preflight",offAttempted,(unsigned)offRC,onAttempted,(unsigned)onRC);
        return rc;
    }
}
