#ifndef CSMC_H
#define CSMC_H

#include <stdint.h>
#include <IOKit/IOKitLib.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t major;
    uint8_t minor;
    uint8_t build;
    uint8_t reserved;
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t must be 80 bytes");

kern_return_t csmc_open(io_connect_t *conn);
kern_return_t csmc_close(io_connect_t conn);
kern_return_t csmc_get_key_info(io_connect_t conn, uint32_t key, uint32_t *dataType, uint32_t *dataSize, uint8_t *attrs);
kern_return_t csmc_read_key(io_connect_t conn, uint32_t key, uint8_t *outBytes, uint32_t *outSize, uint32_t *outType);
kern_return_t csmc_write_key(io_connect_t conn, uint32_t key, const uint8_t *inBytes, uint32_t inSize);
kern_return_t csmc_get_key_count(io_connect_t conn, uint32_t *count);
kern_return_t csmc_get_key_at_index(io_connect_t conn, uint32_t index, uint32_t *outKey);

#ifdef __cplusplus
}
#endif

#endif /* CSMC_H */
