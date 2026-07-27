/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TS_HARMONY_GO_PROBE_SHIM_H_
#define TS_HARMONY_GO_PROBE_SHIM_H_

#include "probe_abi.h"

#ifdef __cplusplus
extern "C" {
#endif

ts_probe *ts_probe_handle_alloc(uint64_t id);
uint64_t ts_probe_handle_id(const ts_probe *probe);
void ts_probe_handle_free(ts_probe *probe);

ts_probe_callbacks *ts_probe_callbacks_clone(const ts_probe_callbacks *callbacks);
void ts_probe_callbacks_free(ts_probe_callbacks *callbacks);
void ts_probe_emit_log(
    const ts_probe_callbacks *callbacks,
    int32_t level,
    const char *message,
    size_t message_length);
void ts_probe_emit_state(
    const ts_probe_callbacks *callbacks,
    const uint8_t *state,
    size_t state_length);

int ts_probe_create_cancel_pipe(int descriptors[2]);
int ts_probe_signal_cancel(int descriptor);
int ts_probe_poll_read(
    int tun_fd,
    int cancel_fd,
    uint8_t *buffer,
    size_t buffer_length);
void ts_probe_close_fd(int descriptor);

const char *ts_probe_result_string_impl(ts_probe_result result);

#ifdef __cplusplus
}
#endif

#endif
