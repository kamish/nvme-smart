/*
 * Reads the NVMe SMART/Health Information Log (Log Page 0x02) for a local NVMe
 * SSD on macOS via IOKit, without shelling out to smartctl.
 *
 * Uses Apple's own IONVMeSMARTInterface plugin, declared in the SDK:
 *   IOKit/storage/nvme/NVMeSMARTLibExternal.h
 * (the same interface smartmontools' os_darwin.cpp uses internally).
 *
 * Diagnostics are returned as NVME_SMART_ERR_* codes plus the underlying
 * IOReturn; nothing is printed, the Swift layer owns all user-facing text.
 */

#include "CNVMeSMART.h"

#include <assert.h>
#include <stdbool.h>
#include <string.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOBSD.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <CoreFoundation/CoreFoundation.h>

/* The plugin hands back the raw 512-byte log page, so the uint64_t pairs in
 * NVMeSMARTData are only the spec's little-endian 128-bit counters when the
 * host is little-endian too (all Macs that can run this are). */
#if defined(__BIG_ENDIAN__) && __BIG_ENDIAN__
#error "NVMeSMARTData counters are little-endian; big-endian hosts need byte swapping"
#endif
static_assert(sizeof(NVMeSMARTData) == 512, "NVMe SMART log page must be 512 bytes");

/* Walk up the IOService plane from the BSD disk node until we hit a driver
 * that advertises the "NVMe SMART Capable" property (usually the NVMe
 * controller, a couple of levels above the IOMedia/BSD node).
 * Returns a service the caller must IOObjectRelease(), or MACH_PORT_NULL. */
static io_service_t find_smart_service(const char *bsdName)
{
    CFMutableDictionaryRef matcher = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName);
    if (!matcher)
        return MACH_PORT_NULL;

    /* Consumes the matching dictionary. */
    io_service_t node = IOServiceGetMatchingService(kIOMainPortDefault, matcher);
    if (!node)
        return MACH_PORT_NULL;

    for (;;) {
        CFTypeRef cap = IORegistryEntryCreateCFProperty(
            node, CFSTR(kIOPropertyNVMeSMARTCapableKey), kCFAllocatorDefault, 0);
        if (cap) {
            CFRelease(cap);
            return node;
        }

        io_registry_entry_t parent = MACH_PORT_NULL;
        kern_return_t kr = IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent);
        IOObjectRelease(node);
        if (kr != kIOReturnSuccess)
            return MACH_PORT_NULL;
        node = parent;
    }
}

/* Instantiate Apple's NVMe SMART plugin for a service and query the
 * IONVMeSMARTInterface from it.
 *
 * NB: the plugin owns the underlying IOKit connection, so it must stay alive
 * for as long as the interface is used - destroying it early makes any later
 * call fail with a Mach IPC error (e.g. 0x10000003, invalid destination).
 * Hence both handles are returned, and both are released by the caller. */
static int open_smart_interface(io_service_t service,
                               IOCFPlugInInterface ***outPlugin,
                               IONVMeSMARTInterface ***outInterface,
                               uint32_t *outIOReturn)
{
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn kr = IOCreatePlugInInterfaceForService(
        service, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
    if (kr != kIOReturnSuccess || !plugin) {
        if (outIOReturn)
            *outIOReturn = (uint32_t)kr;
        return NVME_SMART_ERR_PLUGIN;
    }

    IONVMeSMARTInterface **smartIf = NULL;
    HRESULT hr = (*plugin)->QueryInterface(
        plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smartIf);
    if (hr != S_OK || !smartIf) {
        if (outIOReturn)
            *outIOReturn = (uint32_t)hr;
        IODestroyPlugInInterface(plugin);
        return NVME_SMART_ERR_INTERFACE;
    }

    *outPlugin = plugin;
    *outInterface = smartIf;
    return NVME_SMART_OK;
}

static void copy_u128(uint64_t dst[2], const uint64_t src[2])
{
    dst[0] = src[0];
    dst[1] = src[1];
}

int nvme_smart_read(const char *bsd_name, nvme_smart_snapshot_t *out, uint32_t *out_io_return)
{
    if (!bsd_name || !out)
        return NVME_SMART_ERR_NO_DEVICE;

    memset(out, 0, sizeof(*out));
    if (out_io_return)
        *out_io_return = 0;

    io_service_t service = find_smart_service(bsd_name);
    if (!service)
        return NVME_SMART_ERR_NO_DEVICE;

    IOCFPlugInInterface **plugin = NULL;
    IONVMeSMARTInterface **smartIf = NULL;
    int status = open_smart_interface(service, &plugin, &smartIf, out_io_return);

    if (status == NVME_SMART_OK) {
        /* Read the 512-byte SMART/Health Information Log (NVMe Log Page 0x02). */
        NVMeSMARTData smart;
        memset(&smart, 0, sizeof(smart));

        IOReturn kr = (*smartIf)->SMARTReadData(smartIf, &smart);
        if (kr == kIOReturnSuccess) {
            out->critical_warning          = smart.CRITICAL_WARNING;
            out->temperature_kelvin        = smart.TEMPERATURE;
            out->available_spare           = smart.AVAILABLE_SPARE;
            out->available_spare_threshold = smart.AVAILABLE_SPARE_THRESHOLD;
            out->percentage_used           = smart.PERCENTAGE_USED;
            copy_u128(out->data_units_read,      smart.DATA_UNITS_READ);
            copy_u128(out->data_units_written,   smart.DATA_UNITS_WRITTEN);
            copy_u128(out->host_read_commands,   smart.HOST_READ_COMMANDS);
            copy_u128(out->host_write_commands,  smart.HOST_WRITE_COMMANDS);
            copy_u128(out->controller_busy_time, smart.CONTROLLER_BUSY_TIME);
            copy_u128(out->power_cycles,         smart.POWER_CYCLES);
            copy_u128(out->power_on_hours,       smart.POWER_ON_HOURS);
            copy_u128(out->unsafe_shutdowns,     smart.UNSAFE_SHUTDOWNS);
            copy_u128(out->media_errors,         smart.MEDIA_ERRORS);
            copy_u128(out->error_log_entries,    smart.NUM_ERROR_INFO_LOG_ENTRIES);
        } else {
            if (out_io_return)
                *out_io_return = (uint32_t)kr;
            status = NVME_SMART_ERR_READ;
        }

        (*smartIf)->Release(smartIf);
        IODestroyPlugInInterface(plugin);
    }

    IOObjectRelease(service);
    return status;
}
