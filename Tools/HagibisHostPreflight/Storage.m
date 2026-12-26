#import "Preflight.h"

// No USB adapter here. A diagnostic cannot turn a failed preflight into a pass.
static void findBridge(Node *n, NSMutableArray<Node *> *matches) {
    if (n.kind==Device && n.vendor==0x0ea0 && n.product==0x7301) [matches addObject:n];
    for (Node *child in n.children) findBridge(child,matches);
}

typedef struct {
    unsigned interfaces, optical, direct, block, media, whole, writable, unknownWrite;
    unsigned mounted, rwMount, unmatched, bsdOnly;
    BOOL nestedDevice, attributed;
    uint64_t rejectedNode;
} Facts;

static NSString *field(unsigned value) {
    return value>255 ? @"unknown" : [NSString stringWithFormat:@"0x%02X",value];
}

static void collect(Node *n, Facts *f, NSMutableString *lines, NSDictionary *mounts) {
    if (n.kind==Device) { f->nestedDevice=YES; return; }
    if (n.uid==f->rejectedNode) f->attributed=YES;
    if (n.kind==Interface && n.cls==8) {
        f->interfaces++;
        [lines appendFormat:@"class08 interface=%@ subclass=%@ protocol=%@\n",
            field(n.number),n.subclass ? field(n.subclass.unsignedIntValue) : @"unknown",field(n.protocolCode)];
    }
    f->optical+=n.optical;
    f->direct+=n.directAccess;
    f->block+=n.blockDevice;
    if (n.bsd && !n.media) f->bsdOnly++;
    if (n.media) {
        ++f->media;
        if (n.whole.boolValue) ++f->whole;
        if (!n.writable) ++f->unknownWrite;
        else if (n.writable.boolValue) ++f->writable;
        if (!n.diskName.length || !mounts) ++f->unmatched;
        else {
            NSNumber *readOnly=mounts[n.diskName];
            if (readOnly) {
                ++f->mounted;
                if (!readOnly.boolValue) ++f->rwMount;
            }
        }
    }
    for (Node *child in n.children) collect(child,f,lines,mounts);
}

NSString *storageReport(NSArray<Node *> *roots, Diagnostic rejection, MountSnapshot mounts) {
    if (!rejection.reason || rejection.location!=0x00233000 ||
        (strcmp(rejection.reason,"storageClass") && strcmp(rejection.reason,"bsdNode") &&
         strcmp(rejection.reason,"media"))) return @"storage=notAttributed";
    NSMutableArray<Node *> *matches=[NSMutableArray array];
    for (Node *root in roots) findBridge(root,matches);
    Node *km=matches.firstObject;
    if (matches.count!=1 || km.location!=0x00233000 || km.revision!=0x100 || km.speed!=4)
        return @"storage=bridgeUnconfirmed";
    BOOL vendorInterface=NO;
    for (Node *c in km.children)
        if (c.kind==Interface && c.cls==255 && c.number==5) vendorInterface=YES;
    if (!vendorInterface) return @"storage=bridgeInterfaceUnconfirmed";

    Facts f={.rejectedNode=rejection.rejectedNode,.attributed=km.uid==rejection.rejectedNode};
    NSMutableString *lines=[NSMutableString string];
    NSDictionary *table=mounts();
    for (Node *c in km.children) collect(c,&f,lines,table);
    if (!f.attributed) return @"storage=notAttributed";
    if (f.nestedDevice) return @"storage=nestedDeviceUnconfirmed";
    if (!strcmp(rejection.reason,"storageClass") && !f.interfaces && km.cls!=8)
        return @"storage=classNotAttributed";
    [lines appendFormat:@"bridge=0EA0:7301 deviceClass=%@ storageInterfaces=%u "
        "opticalEvidence=%d directAccessEvidence=%d blockDevices=%u virtualCD=unverified\n",
        field(km.cls),f.interfaces,f.optical!=0,f.direct!=0,f.block];
    [lines appendFormat:@"mediaNodes=%u wholeConfirmed=%u writableConfirmed=%u writableUnknown=%u "
        "bsdOutsideMedia=%u mountTable=%@ directMounts=%u rwMounts=%u unmappedMedia=%u",
        f.media,f.whole,f.writable,f.unknownWrite,f.bsdOnly,table ? @"available" : @"unknown",
        f.mounted,f.rwMount,f.unmatched];
    return lines;
}
