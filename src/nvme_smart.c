// Read-only NVMe SMART reader using Apple's public IOKit interface. Prints key=value lines. No root needed.
#include <stdio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>

int main(void) {
    io_iterator_t it = 0;
    CFMutableDictionaryRef m = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFMutableDictionaryRef p = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(p, CFSTR(kIOPropertyNVMeSMARTCapableKey), kCFBooleanTrue);
    CFDictionarySetValue(m, CFSTR(kIOPropertyMatchKey), p);
    if (IOServiceGetMatchingServices(MACH_PORT_NULL, m, &it)) return 2;
    io_service_t s; int found = 0;
    while (!found && (s = IOIteratorNext(it))) {
        // Skip external drives: only the internal SSD is of interest.
        CFTypeRef pc = IORegistryEntrySearchCFProperty(s, kIOServicePlane, CFSTR("Protocol Characteristics"), kCFAllocatorDefault, 0);
        if (pc && CFGetTypeID(pc) == CFDictionaryGetTypeID()) {
            CFTypeRef loc = CFDictionaryGetValue(pc, CFSTR("Physical Interconnect Location"));
            if (loc && CFEqual(loc, CFSTR("External"))) { IOObjectRelease(s); continue; }
        }
        IOCFPlugInInterface **pl = NULL; SInt32 score = 0;
        if (IOCreatePlugInInterfaceForService(s, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &pl, &score) == 0 && pl) {
            IONVMeSMARTInterface **si = NULL;
            (*pl)->QueryInterface(pl, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&si);
            NVMeSMARTData d = {0};
            if (si && (*si)->SMARTReadData(si, &d) == 0) {
                found = 1;
#define P(k, v) printf(k "=%llu\n", (unsigned long long)(v))
                P("critical_warning", d.CRITICAL_WARNING);
                P("temp_c", d.TEMPERATURE > 273 ? d.TEMPERATURE - 273 : 0);
                P("spare", d.AVAILABLE_SPARE);
                P("spare_threshold", d.AVAILABLE_SPARE_THRESHOLD);
                P("used", d.PERCENTAGE_USED);
                P("read_gb", d.DATA_UNITS_READ[0] * 512 / 1000000);
                P("written_gb", d.DATA_UNITS_WRITTEN[0] * 512 / 1000000);
                P("power_cycles", d.POWER_CYCLES[0]);
                P("power_on_hours", d.POWER_ON_HOURS[0]);
                P("unsafe_shutdowns", d.UNSAFE_SHUTDOWNS[0]);
                P("media_errors", d.MEDIA_ERRORS[0]);
            }
            if (si) (*si)->Release(si);
            IODestroyPlugInInterface(pl);
        }
        IOObjectRelease(s);
    }
    return found ? 0 : 1;
}
