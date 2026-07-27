#ifndef TS_HARMONY_GO_PROBE_ABI_H_
#define TS_HARMONY_GO_PROBE_ABI_H_

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

uint32_t ts_probe_abi_version(void);
int ts_probe_start(void);
uint64_t ts_probe_ping(uint64_t value);
int ts_probe_set_tun_fd(int fd);
int ts_probe_read_tun_once(void);
int ts_probe_stop(void);

#ifdef __cplusplus
}
#endif

#endif
