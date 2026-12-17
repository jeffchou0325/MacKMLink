#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>

// The SDK exposes these COM identifiers as C macros.
static inline IOReturn connectKM(io_service_t service, IOUSBDeviceInterface500 ***device) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn result = IOCreatePlugInInterfaceForService(service, kIOUSBDeviceUserClientTypeID,
        kIOCFPlugInInterfaceID, &plugin, &score);
    if (result != kIOReturnSuccess) return result;
    if (!plugin) return kIOReturnNotFound;
    HRESULT hr = (*plugin)->QueryInterface(plugin,
        CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID500), (LPVOID *)device);
    (*plugin)->Release(plugin);
    return hr == S_OK && *device ? kIOReturnSuccess : kIOReturnUnsupported;
}
