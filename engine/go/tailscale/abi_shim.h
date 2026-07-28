/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TS_HARMONY_GO_ENGINE_ABI_SHIM_H_
#define TS_HARMONY_GO_ENGINE_ABI_SHIM_H_

#include <stddef.h>
#include <stdint.h>

#include "../../abi/tailscale_harmony.h"

#ifdef __cplusplus
extern "C" {
#endif

ts_engine *ts_harmony_handle_alloc(uint64_t id);
uint64_t ts_harmony_handle_id(const ts_engine *engine);
void ts_harmony_handle_free(ts_engine *engine);

ts_platform_callbacks *ts_harmony_callbacks_clone(
    const ts_platform_callbacks *callbacks);
void ts_harmony_callbacks_free(ts_platform_callbacks *callbacks);

int ts_harmony_callbacks_have_protect(
    const ts_platform_callbacks *callbacks);
int ts_harmony_callbacks_have_reconfigure(
    const ts_platform_callbacks *callbacks);
int ts_harmony_callbacks_have_secure_store(
    const ts_platform_callbacks *callbacks);
int ts_harmony_callbacks_have_state_changed(
    const ts_platform_callbacks *callbacks);

void ts_harmony_emit_log(
    const ts_platform_callbacks *callbacks,
    ts_log_level level,
    const char *message,
    size_t message_length);
ts_result ts_harmony_protect_socket(
    const ts_platform_callbacks *callbacks,
    int socket_fd);
ts_result ts_harmony_request_vpn_reconfigure(
    const ts_platform_callbacks *callbacks,
    const uint8_t *router_config,
    size_t router_config_length,
    const uint8_t *dns_config,
    size_t dns_config_length);
ts_result ts_harmony_secure_store_set(
    const ts_platform_callbacks *callbacks,
    const char *key,
    const uint8_t *value,
    size_t value_length);
ts_result ts_harmony_secure_store_get(
    const ts_platform_callbacks *callbacks,
    const char *key,
    uint8_t **value,
    size_t *value_length);
void ts_harmony_secure_store_free(
    const ts_platform_callbacks *callbacks,
    void *value,
    size_t value_length);
ts_result ts_harmony_secure_store_delete(
    const ts_platform_callbacks *callbacks,
    const char *key);
void ts_harmony_emit_state_changed(
    const ts_platform_callbacks *callbacks,
    const uint8_t *json,
    size_t json_length);

int ts_harmony_dup_cloexec(int fd);
int ts_harmony_engine_lock_acquire(const char *state_directory);
void ts_harmony_engine_lock_release(int lock_fd);
const char *ts_harmony_result_string(ts_result result);

#ifdef __cplusplus
}
#endif

#endif
