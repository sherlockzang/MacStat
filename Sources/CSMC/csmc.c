#include "csmc.h"
#include <string.h>
#include <mach/mach.h>

enum {
    kSMCUserClientSelector = 2,
    kSMCReadKey            = 5,
    kSMCWriteKey           = 6,
    kSMCGetKeyFromIndex    = 8,
    kSMCGetKeyInfo         = 9
};

static uint32_t csmc_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8)  |
           ((uint32_t)(uint8_t)s[3]);
}

static kern_return_t csmc_call(io_connect_t conn, const SMCKeyData_t *input, SMCKeyData_t *output) {
    size_t outputSize = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(
        conn,
        kSMCUserClientSelector,
        input,
        sizeof(SMCKeyData_t),
        output,
        &outputSize
    );
}

kern_return_t csmc_open(io_connect_t *conn) {
    if (!conn) return kIOReturnBadArgument;
    *conn = 0;

    CFMutableDictionaryRef matching = IOServiceMatching("AppleSMC");
    if (!matching) return kIOReturnNoResources;

    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, matching);
    if (service == IO_OBJECT_NULL) return kIOReturnNotFound;

    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, conn);
    IOObjectRelease(service);
    return kr;
}

kern_return_t csmc_close(io_connect_t conn) {
    if (conn == 0) return kIOReturnSuccess;
    return IOServiceClose(conn);
}

kern_return_t csmc_get_key_info(io_connect_t conn, uint32_t key, uint32_t *dataType, uint32_t *dataSize, uint8_t *attrs) {
    if (conn == 0) return kIOReturnNotOpen;

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));

    inp.key = key;
    inp.data8 = kSMCGetKeyInfo;

    kern_return_t kr = csmc_call(conn, &inp, &out);
    if (kr != kIOReturnSuccess) return kr;
    if (out.result != 0) return kIOReturnNotFound;

    if (dataType) *dataType = out.keyInfo.dataType;
    if (dataSize) *dataSize = out.keyInfo.dataSize;
    if (attrs) *attrs = out.keyInfo.dataAttributes;
    return kIOReturnSuccess;
}

kern_return_t csmc_read_key(io_connect_t conn, uint32_t key, uint8_t *outBytes, uint32_t *outSize, uint32_t *outType) {
    if (conn == 0 || !outBytes || !outSize) return kIOReturnBadArgument;

    uint32_t dataType = 0;
    uint32_t dataSize = 0;
    kern_return_t kr = csmc_get_key_info(conn, key, &dataType, &dataSize, NULL);
    if (kr != kIOReturnSuccess) return kr;

    if (dataSize > 32) dataSize = 32;
    if (dataSize > *outSize) return kIOReturnNoSpace;

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));

    inp.key = key;
    inp.keyInfo.dataSize = dataSize;
    inp.data8 = kSMCReadKey;

    kr = csmc_call(conn, &inp, &out);
    if (kr != kIOReturnSuccess) return kr;
    if (out.result != 0) return kIOReturnError;

    memcpy(outBytes, out.bytes, dataSize);
    *outSize = dataSize;
    if (outType) *outType = dataType;
    return kIOReturnSuccess;
}

kern_return_t csmc_write_key(io_connect_t conn, uint32_t key, const uint8_t *inBytes, uint32_t inSize) {
    if (conn == 0 || !inBytes || inSize == 0 || inSize > 32) return kIOReturnBadArgument;

    uint32_t dataType = 0;
    uint32_t dataSize = 0;
    kern_return_t kr = csmc_get_key_info(conn, key, &dataType, &dataSize, NULL);
    if (kr != kIOReturnSuccess) return kr;
    if (dataSize != inSize) return kIOReturnBadArgument;

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));

    inp.key = key;
    inp.keyInfo.dataSize = inSize;
    inp.keyInfo.dataType = dataType;
    inp.data8 = kSMCWriteKey;
    memcpy(inp.bytes, inBytes, inSize);

    kr = csmc_call(conn, &inp, &out);
    if (kr != kIOReturnSuccess) return kr;
    if (out.result != 0) return kIOReturnNotPrivileged;
    return kIOReturnSuccess;
}

kern_return_t csmc_get_key_count(io_connect_t conn, uint32_t *count) {
    if (conn == 0 || !count) return kIOReturnBadArgument;

    uint8_t buf[32];
    uint32_t sz = sizeof(buf);
    uint32_t dt = 0;
    kern_return_t kr = csmc_read_key(conn, csmc_fourcc("#KEY"), buf, &sz, &dt);
    if (kr != kIOReturnSuccess || sz < 4) return kr == kIOReturnSuccess ? kIOReturnError : kr;

    *count = ((uint32_t)buf[0] << 24) |
             ((uint32_t)buf[1] << 16) |
             ((uint32_t)buf[2] << 8)  |
             ((uint32_t)buf[3]);
    return kIOReturnSuccess;
}

kern_return_t csmc_get_key_at_index(io_connect_t conn, uint32_t index, uint32_t *outKey) {
    if (conn == 0 || !outKey) return kIOReturnBadArgument;

    SMCKeyData_t inp;
    SMCKeyData_t out;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));

    inp.data8 = kSMCGetKeyFromIndex;
    inp.data32 = index;

    kern_return_t kr = csmc_call(conn, &inp, &out);
    if (kr != kIOReturnSuccess) return kr;
    if (out.result != 0) return kIOReturnNotFound;

    *outKey = out.key;
    return kIOReturnSuccess;
}
