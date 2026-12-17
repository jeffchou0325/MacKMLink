#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>

static inline IOReturn getInterface(io_service_t service, IOUSBInterfaceInterface500 ***out) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn rc = IOCreatePlugInInterfaceForService(service, kIOUSBInterfaceUserClientTypeID,
        kIOCFPlugInInterfaceID, &plugin, &score);
    if (rc != kIOReturnSuccess) return rc;
    if (!plugin) return kIOReturnNotFound;
    HRESULT hr = (*plugin)->QueryInterface(plugin,
        CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID500), (LPVOID *)out);
    (*plugin)->Release(plugin);
    return hr == S_OK && *out ? kIOReturnSuccess : kIOReturnUnsupported;
}
