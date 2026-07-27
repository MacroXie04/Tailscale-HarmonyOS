/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Versioned C boundary for the OHOS Go runtime probe. This interface is a
 * runtime/toolchain validation surface; it is not a Tailscale engine API.
 */

#ifndef TS_HARMONY_GO_PROBE_ABI_H_
#define TS_HARMONY_GO_PROBE_ABI_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define TS_PROBE_ABI_VERSION_MAJOR 1U
#define TS_PROBE_ABI_VERSION_MINOR 0U
#define TS_PROBE_ABI_VERSION_PATCH 0U
#define TS_PROBE_ABI_VERSION_ENCODE(major, minor, patch) \
    ((((uint32_t)(major) & 0xFFU) << 24U) | (((uint32_t)(minor) & 0xFFFU) << 12U) | \
     ((uint32_t)(patch) & 0xFFFU))
#define TS_PROBE_ABI_VERSION_CURRENT \
    TS_PROBE_ABI_VERSION_ENCODE(                                              \
        TS_PROBE_ABI_VERSION_MAJOR, TS_PROBE_ABI_VERSION_MINOR,              \
        TS_PROBE_ABI_VERSION_PATCH)

typedef struct ts_probe ts_probe;
typedef int32_t ts_probe_result;

enum ts_probe_result_code {
    TS_PROBE_OK = 0,
    TS_PROBE_INVALID_ARGUMENT = 1,
    TS_PROBE_INVALID_STATE = 2,
    TS_PROBE_ALREADY_RUNNING = 3,
    TS_PROBE_NOT_SUPPORTED = 4,
    TS_PROBE_SYSTEM_ERROR = 5,
    TS_PROBE_OUT_OF_MEMORY = 6,
    TS_PROBE_ABI_MISMATCH = 7,
    TS_PROBE_PANIC = 8,
    TS_PROBE_LIMIT_EXCEEDED = 9,
};

enum ts_probe_operation {
    TS_PROBE_OPERATION_ECHO = 1,
    TS_PROBE_OPERATION_STRESS = 2,
    TS_PROBE_OPERATION_CALLBACK = 3,
    /* Test-only containment path. No payload or stack trace is returned. */
    TS_PROBE_OPERATION_PANIC_TEST = 0x7FFFFFFF,
};

/*
 * Callback inputs are borrowed for the duration of the call. Callbacks may
 * execute on Go-created threads and must not call ordinary Node-API directly.
 * callback context must remain valid until ts_probe_destroy returns.
 */
typedef void (*ts_probe_log_callback)(
    void *context, int32_t level, const char *message, size_t message_length);
typedef int32_t (*ts_probe_protect_socket_callback)(void *context, int socket_fd);
typedef void (*ts_probe_state_callback)(
    void *context, const uint8_t *state, size_t state_length);

typedef struct ts_probe_callbacks {
    uint32_t struct_size;
    uint32_t abi_version;
    void *context;
    ts_probe_log_callback log_message;
    ts_probe_protect_socket_callback protect_socket;
    ts_probe_state_callback state_changed;
} ts_probe_callbacks;

#define TS_PROBE_CALLBACKS_HEADER_SIZE ((uint32_t)offsetof(ts_probe_callbacks, context))
#define TS_PROBE_CALLBACKS_V1_SIZE ((uint32_t)sizeof(ts_probe_callbacks))

typedef struct ts_probe_stats {
    /*
     * Input: writable capacity of the caller's object. Output: the complete
     * size understood by this library. Bytes beyond the smaller of those two
     * sizes are never touched.
     */
    uint32_t struct_size;
    uint32_t abi_version;
    uint64_t calls;
    uint64_t goroutines_started;
    uint64_t goroutines_stopped;
    uint64_t allocations;
    uint64_t gc_cycles;
    uint64_t packets_read;
    uint64_t bytes_read;
    uint64_t ipv4_packets;
    uint64_t ipv6_packets;
    uint64_t malformed_packets;
    int32_t last_error_code;
    uint8_t running;
    uint8_t reserved[3];
} ts_probe_stats;

#define TS_PROBE_STATS_HEADER_SIZE ((uint32_t)offsetof(ts_probe_stats, calls))
#define TS_PROBE_STATS_V1_SIZE ((uint32_t)sizeof(ts_probe_stats))

uint32_t ts_probe_abi_version(void);
/*
 * String results are immutable, borrowed, NUL-terminated process-lifetime
 * storage. They must not be modified or passed to ts_probe_buffer_free.
 */
char *ts_probe_runtime_version(void);
char *ts_probe_target_os(void);
char *ts_probe_target_architecture(void);
char *ts_probe_runtime_indicator(void);
char *ts_probe_build_commit(void);
char *ts_probe_patch_manifest_hash(void);
char *ts_probe_result_string(ts_probe_result result);

ts_probe_result ts_probe_create(
    ts_probe_callbacks *callbacks,
    ts_probe **out_probe);
ts_probe_result ts_probe_start(ts_probe *probe);

/*
 * input is borrowed for the duration of the call. On success, output is
 * allocated by the probe and must be released exactly once with
 * ts_probe_buffer_free. The maximum accepted input is 1 MiB.
 */
ts_probe_result ts_probe_call(
    ts_probe *probe,
    uint32_t operation,
    uint8_t *input,
    size_t input_length,
    uint8_t **output,
    size_t *output_length);

/*
 * tun_fd must be a C++-owned F_DUPFD_CLOEXEC duplicate. Ownership transfers
 * to Go only on success. On failure, the caller retains and must close it.
 * The Go reader never changes file-status flags shared with the original fd.
 */
ts_probe_result ts_probe_set_tun_fd(ts_probe *probe, int tun_fd);
ts_probe_result ts_probe_get_stats(ts_probe *probe, ts_probe_stats *stats);

/*
 * stop is synchronous and idempotent. It signals cancellation, waits for all
 * probe goroutines, and closes the Go-owned TUN duplicate before returning.
 */
ts_probe_result ts_probe_stop(ts_probe *probe);

/*
 * destroy is idempotent, sets *probe to NULL, and suppresses all later
 * callbacks. Calls using the same handle must be externally serialized with
 * destroy.
 */
ts_probe_result ts_probe_destroy(ts_probe **probe);
void ts_probe_buffer_free(void *buffer);

#ifdef __cplusplus
}
#endif

#endif
