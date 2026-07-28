/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "abi_shim.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct ts_engine {
    uint64_t id;
};

extern char *ts_engine_mode_go(void);
extern char *ts_engine_build_version_go(void);
extern char *ts_result_string_go(ts_result result);
extern ts_result ts_engine_create_go(
    ts_platform_callbacks *callbacks,
    char *state_directory,
    ts_engine **out_engine);
extern ts_result ts_engine_localapi_go(
    ts_engine *engine,
    char *method,
    char *path,
    uint8_t *body,
    size_t body_length,
    uint8_t **response,
    size_t *response_length,
    int *status_code);
extern ts_result ts_engine_localapi_v1_go(
    ts_engine *engine,
    ts_localapi_request *request,
    ts_localapi_response *response);
extern ts_result ts_engine_network_changed_v2_go(
    ts_engine *engine,
    uint8_t *snapshot_json,
    size_t snapshot_json_length);

const char *ts_engine_mode(void)
{
    return ts_engine_mode_go();
}

const char *ts_engine_build_version(void)
{
    return ts_engine_build_version_go();
}

const char *ts_result_string(ts_result result)
{
    return ts_result_string_go(result);
}

ts_result ts_engine_create(
    const ts_platform_callbacks *callbacks,
    const char *state_directory,
    ts_engine **out_engine)
{
    return ts_engine_create_go(
        (ts_platform_callbacks *)callbacks,
        (char *)state_directory,
        out_engine);
}

ts_result ts_engine_localapi(
    ts_engine *engine,
    const char *method,
    const char *path,
    const uint8_t *body,
    size_t body_length,
    uint8_t **response,
    size_t *response_length,
    int *status_code)
{
    return ts_engine_localapi_go(
        engine,
        (char *)method,
        (char *)path,
        (uint8_t *)body,
        body_length,
        response,
        response_length,
        status_code);
}

ts_result ts_engine_localapi_v1(
    ts_engine *engine,
    const ts_localapi_request *request,
    ts_localapi_response *response)
{
    return ts_engine_localapi_v1_go(
        engine, (ts_localapi_request *)request, response);
}

ts_result ts_engine_network_changed_v2(
    ts_engine *engine,
    const uint8_t *snapshot_json,
    size_t snapshot_json_length)
{
    return ts_engine_network_changed_v2_go(
        engine,
        (uint8_t *)snapshot_json,
        snapshot_json_length);
}

ts_engine *ts_harmony_handle_alloc(uint64_t id)
{
    ts_engine *engine = (ts_engine *)calloc(1U, sizeof(*engine));
    if (engine != NULL) {
        engine->id = id;
    }
    return engine;
}

uint64_t ts_harmony_handle_id(const ts_engine *engine)
{
    return engine == NULL ? 0U : engine->id;
}

void ts_harmony_handle_free(ts_engine *engine)
{
    if (engine != NULL) {
        engine->id = 0U;
        free(engine);
    }
}

ts_platform_callbacks *ts_harmony_callbacks_clone(
    const ts_platform_callbacks *callbacks)
{
    ts_platform_callbacks *copy =
        (ts_platform_callbacks *)calloc(1U, sizeof(*copy));
    if (copy == NULL) {
        return NULL;
    }
    copy->struct_size = (uint32_t)sizeof(*copy);
    copy->abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
    if (callbacks != NULL) {
        size_t copy_size = callbacks->struct_size;
        if (copy_size > sizeof(*copy)) {
            copy_size = sizeof(*copy);
        }
        memcpy(copy, callbacks, copy_size);
        copy->struct_size = (uint32_t)sizeof(*copy);
        copy->abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
    }
    return copy;
}

void ts_harmony_callbacks_free(ts_platform_callbacks *callbacks)
{
    free(callbacks);
}

int ts_harmony_callbacks_have_protect(
    const ts_platform_callbacks *callbacks)
{
    return callbacks != NULL && callbacks->protect_socket != NULL;
}

int ts_harmony_callbacks_have_reconfigure(
    const ts_platform_callbacks *callbacks)
{
    return callbacks != NULL && callbacks->request_vpn_reconfigure != NULL;
}

int ts_harmony_callbacks_have_secure_store(
    const ts_platform_callbacks *callbacks)
{
    return callbacks != NULL && callbacks->secure_store_set != NULL &&
           callbacks->secure_store_get != NULL &&
           callbacks->secure_store_free != NULL &&
           callbacks->secure_store_delete != NULL;
}

int ts_harmony_callbacks_have_state_changed(
    const ts_platform_callbacks *callbacks)
{
    return callbacks != NULL && callbacks->state_changed != NULL;
}

void ts_harmony_emit_log(
    const ts_platform_callbacks *callbacks,
    ts_log_level level,
    const char *message,
    size_t message_length)
{
    if (callbacks != NULL && callbacks->log_message != NULL &&
        message != NULL && message_length != 0U) {
        callbacks->log_message(
            callbacks->context, level, message, message_length);
    }
}

ts_result ts_harmony_protect_socket(
    const ts_platform_callbacks *callbacks,
    int socket_fd)
{
    if (callbacks == NULL || callbacks->protect_socket == NULL) {
        return TS_RESULT_PLATFORM_NOT_READY;
    }
    return callbacks->protect_socket(callbacks->context, socket_fd);
}

ts_result ts_harmony_request_vpn_reconfigure(
    const ts_platform_callbacks *callbacks,
    const uint8_t *router_config,
    size_t router_config_length,
    const uint8_t *dns_config,
    size_t dns_config_length)
{
    if (callbacks == NULL || callbacks->request_vpn_reconfigure == NULL) {
        return TS_RESULT_PLATFORM_NOT_READY;
    }
    return callbacks->request_vpn_reconfigure(
        callbacks->context,
        router_config,
        router_config_length,
        dns_config,
        dns_config_length);
}

ts_result ts_harmony_secure_store_set(
    const ts_platform_callbacks *callbacks,
    const char *key,
    const uint8_t *value,
    size_t value_length)
{
    if (callbacks == NULL || callbacks->secure_store_set == NULL) {
        return TS_RESULT_SECURE_STORE_ERROR;
    }
    return callbacks->secure_store_set(
        callbacks->context, key, value, value_length);
}

ts_result ts_harmony_secure_store_get(
    const ts_platform_callbacks *callbacks,
    const char *key,
    uint8_t **value,
    size_t *value_length)
{
    if (value != NULL) {
        *value = NULL;
    }
    if (value_length != NULL) {
        *value_length = 0U;
    }
    if (callbacks == NULL || callbacks->secure_store_get == NULL ||
        value == NULL || value_length == NULL) {
        return TS_RESULT_SECURE_STORE_ERROR;
    }
    return callbacks->secure_store_get(
        callbacks->context, key, value, value_length);
}

void ts_harmony_secure_store_free(
    const ts_platform_callbacks *callbacks,
    void *value,
    size_t value_length)
{
    if (callbacks != NULL && callbacks->secure_store_free != NULL &&
        value != NULL) {
        callbacks->secure_store_free(
            callbacks->context, value, value_length);
    }
}

ts_result ts_harmony_secure_store_delete(
    const ts_platform_callbacks *callbacks,
    const char *key)
{
    if (callbacks == NULL || callbacks->secure_store_delete == NULL) {
        return TS_RESULT_SECURE_STORE_ERROR;
    }
    return callbacks->secure_store_delete(callbacks->context, key);
}

void ts_harmony_emit_state_changed(
    const ts_platform_callbacks *callbacks,
    const uint8_t *json,
    size_t json_length)
{
    if (callbacks != NULL && callbacks->state_changed != NULL &&
        json != NULL && json_length != 0U) {
        callbacks->state_changed(callbacks->context, json, json_length);
    }
}

int ts_harmony_dup_cloexec(int fd)
{
    int duplicated;
    do {
        duplicated = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    } while (duplicated < 0 && errno == EINTR);
    return duplicated < 0 ? -errno : duplicated;
}

const char *ts_harmony_result_string(ts_result result)
{
    switch (result) {
    case TS_RESULT_OK:
        return "ok";
    case TS_RESULT_INVALID_ARGUMENT:
        return "invalid argument";
    case TS_RESULT_INVALID_STATE:
        return "invalid state";
    case TS_RESULT_ALREADY_RUNNING:
        return "already running";
    case TS_RESULT_NOT_SUPPORTED:
        return "not supported";
    case TS_RESULT_SYSTEM_ERROR:
        return "system error";
    case TS_RESULT_OUT_OF_MEMORY:
        return "out of memory";
    case TS_RESULT_ABI_MISMATCH:
        return "ABI mismatch";
    case TS_RESULT_LIMIT_EXCEEDED:
        return "limit exceeded";
    case TS_RESULT_TIMEOUT:
        return "timeout";
    case TS_RESULT_CANCELLED:
        return "cancelled";
    case TS_RESULT_PLATFORM_NOT_READY:
        return "platform not ready";
    case TS_RESULT_SECURE_STORE_ERROR:
        return "secure store error";
    default:
        return "unknown result";
    }
}
