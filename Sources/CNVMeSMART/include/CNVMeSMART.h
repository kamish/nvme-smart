#ifndef CNVME_SMART_H
#define CNVME_SMART_H
#include <stdint.h>

/* Raw NVMe log page 0x02 counters. Each uint64_t[2] is a little-endian 128-bit
 * counter: [0] = low word, [1] = high word. */
typedef struct {
    uint8_t  critical_warning;
    uint16_t temperature_kelvin;
    uint8_t  available_spare;
    uint8_t  available_spare_threshold;
    uint8_t  percentage_used;
    uint64_t data_units_read[2];
    uint64_t data_units_written[2];
    uint64_t host_read_commands[2];
    uint64_t host_write_commands[2];
    uint64_t controller_busy_time[2];
    uint64_t power_cycles[2];
    uint64_t power_on_hours[2];
    uint64_t unsafe_shutdowns[2];
    uint64_t media_errors[2];
    uint64_t error_log_entries[2];
} nvme_smart_snapshot_t;

#define NVME_SMART_OK             0
#define NVME_SMART_ERR_NO_DEVICE -1
#define NVME_SMART_ERR_PLUGIN    -2
#define NVME_SMART_ERR_INTERFACE -3
#define NVME_SMART_ERR_READ      -4

/* Reads SMART data for a whole-disk BSD name (e.g. "disk0").
 * out_io_return may be NULL; when non-NULL it receives the underlying IOReturn. */
int nvme_smart_read(const char *bsd_name, nvme_smart_snapshot_t *out, uint32_t *out_io_return);
#endif
