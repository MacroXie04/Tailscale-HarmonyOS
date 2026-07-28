/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Build-only engine implementation. This file deliberately does not implement
 * a Tailscale data path.
 */

#include "tailscale_harmony.h"

#include <cerrno>
#include <cstddef>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <new>
#include <string>
#include <unistd.h>

struct ts_engine {
    ts_engine(const char *directory, ts_engine_role runtime_role)
        : state_directory(directory), role(runtime_role) {}

    std::mutex mutex;
    ts_platform_callbacks callbacks{};
    std::string state_directory;
    ts_engine_role role = TS_ENGINE_ROLE_VPN;
    bool running = false;
    int tun_fd = -1;
};

namespace {

constexpr char kEngineMode[] = "Stub";
constexpr char kBuildVersion[] = "libtailscale_harmony-stub/0.1.0";
constexpr char kUnsupportedResponse[] =
    "{\"error\":\"Tailscale engine is not integrated\",\"mode\":\"Stub\"}";

uint32_t AbiMajor(uint32_t version)
{
    return (version >> 24U) & 0xFFU;
}

ts_platform_callbacks NormalizeCallbacks(const ts_platform_callbacks *callbacks)
{
    ts_platform_callbacks normalized{};
    normalized.struct_size = sizeof(normalized);
    normalized.abi_version = callbacks->abi_version;

#define TS_COPY_CALLBACK_FIELD(field)                                                        \
    do {                                                                                     \
        if (callbacks->struct_size >=                                                        \
            static_cast<uint32_t>(offsetof(ts_platform_callbacks, field) + sizeof(callbacks->field))) { \
            normalized.field = callbacks->field;                                             \
        }                                                                                    \
    } while (false)

    TS_COPY_CALLBACK_FIELD(context);
    TS_COPY_CALLBACK_FIELD(log_message);
    TS_COPY_CALLBACK_FIELD(protect_socket);
    TS_COPY_CALLBACK_FIELD(request_vpn_reconfigure);
    TS_COPY_CALLBACK_FIELD(secure_store_set);
    TS_COPY_CALLBACK_FIELD(secure_store_get);
    TS_COPY_CALLBACK_FIELD(secure_store_free);
    TS_COPY_CALLBACK_FIELD(state_changed);
    TS_COPY_CALLBACK_FIELD(secure_store_delete);

#undef TS_COPY_CALLBACK_FIELD
    return normalized;
}

int DuplicateDescriptor(int fd)
{
    int duplicate = -1;
    do {
        duplicate = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    } while (duplicate == -1 && errno == EINTR);
    return duplicate;
}

void CloseDescriptor(int *fd)
{
    if (fd != nullptr && *fd != -1) {
        const int descriptor = *fd;
        *fd = -1;
        (void)close(descriptor);
    }
}

} // namespace

extern "C" {

uint32_t ts_abi_version(void)
{
    return TS_HARMONY_ABI_VERSION_CURRENT;
}

const char *ts_engine_mode(void)
{
    return kEngineMode;
}

const char *ts_engine_build_version(void)
{
    return kBuildVersion;
}

const char *ts_result_string(ts_result result)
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

ts_result ts_engine_create(
    const ts_platform_callbacks *callbacks,
    const char *state_directory,
    ts_engine **out_engine)
{
    return ts_engine_create_v2(
        callbacks, state_directory, TS_ENGINE_ROLE_VPN, out_engine);
}

ts_result ts_engine_create_v2(
    const ts_platform_callbacks *callbacks,
    const char *state_directory,
    ts_engine_role role,
    ts_engine **out_engine)
{
    if (out_engine == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    *out_engine = nullptr;
    if (state_directory == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    if (role != TS_ENGINE_ROLE_AUTHENTICATION && role != TS_ENGINE_ROLE_VPN) {
        return TS_RESULT_INVALID_ARGUMENT;
    }

    ts_platform_callbacks normalized_callbacks{};
    if (callbacks != nullptr) {
        if (callbacks->struct_size < TS_PLATFORM_CALLBACKS_HEADER_SIZE) {
            return TS_RESULT_ABI_MISMATCH;
        }
        if (AbiMajor(callbacks->abi_version) != TS_HARMONY_ABI_VERSION_MAJOR) {
            return TS_RESULT_ABI_MISMATCH;
        }
        normalized_callbacks = NormalizeCallbacks(callbacks);
        const bool has_get = normalized_callbacks.secure_store_get != nullptr;
        const bool has_free = normalized_callbacks.secure_store_free != nullptr;
        if (has_get != has_free) {
            return TS_RESULT_INVALID_ARGUMENT;
        }
    }

    try {
        ts_engine *created = new ts_engine(state_directory, role);
        if (callbacks != nullptr) {
            created->callbacks = normalized_callbacks;
        }
        *out_engine = created;
        return TS_RESULT_OK;
    } catch (const std::bad_alloc &) {
        return TS_RESULT_OUT_OF_MEMORY;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_start(ts_engine *engine)
{
    if (engine == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }

    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (engine->running) {
            return TS_RESULT_ALREADY_RUNNING;
        }
        engine->running = true;
        return TS_RESULT_OK;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_set_platform_ready(ts_engine *engine, int32_t ready)
{
    if (engine == nullptr || (ready != 0 && ready != 1)) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    return TS_RESULT_NOT_SUPPORTED;
}

ts_result ts_engine_set_tun_fd(ts_engine *engine, int tun_fd)
{
    if (engine == nullptr || tun_fd < 0) {
        return TS_RESULT_INVALID_ARGUMENT;
    }

    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (engine->role == TS_ENGINE_ROLE_AUTHENTICATION) {
            return TS_RESULT_NOT_SUPPORTED;
        }
        if (!engine->running) {
            return TS_RESULT_INVALID_STATE;
        }

        const int duplicate = DuplicateDescriptor(tun_fd);
        if (duplicate == -1) {
            return TS_RESULT_SYSTEM_ERROR;
        }

        CloseDescriptor(&engine->tun_fd);
        engine->tun_fd = duplicate;
        return TS_RESULT_OK;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_attach_tun(ts_engine *engine, int tun_fd, uint32_t mtu)
{
    if (engine == nullptr || tun_fd < 0 || mtu < 576U || mtu > 65535U) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    return ts_engine_set_tun_fd(engine, tun_fd);
}

ts_result ts_engine_detach_tun(ts_engine *engine)
{
    if (engine == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        if (engine->role == TS_ENGINE_ROLE_AUTHENTICATION) {
            return TS_RESULT_NOT_SUPPORTED;
        }
        CloseDescriptor(&engine->tun_fd);
        return TS_RESULT_OK;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_watch_notifications(ts_engine *engine, int32_t enabled)
{
    if (engine == nullptr || (enabled != 0 && enabled != 1)) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    return TS_RESULT_NOT_SUPPORTED;
}

ts_result ts_engine_network_changed(ts_engine *engine)
{
    if (engine == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    return TS_RESULT_NOT_SUPPORTED;
}

ts_result ts_engine_network_changed_v2(
    ts_engine *engine,
    const uint8_t *snapshot_json,
    size_t snapshot_json_length)
{
    if (engine == nullptr || snapshot_json == nullptr || snapshot_json_length == 0U) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    if (snapshot_json_length > TS_PHYSICAL_NETWORK_MAX_SNAPSHOT_LENGTH) {
        return TS_RESULT_LIMIT_EXCEEDED;
    }
    return TS_RESULT_NOT_SUPPORTED;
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
    if (response != nullptr) {
        *response = nullptr;
    }
    if (response_length != nullptr) {
        *response_length = 0;
    }
    if (status_code != nullptr) {
        *status_code = 0;
    }

    if (engine == nullptr || method == nullptr || path == nullptr || response == nullptr ||
        response_length == nullptr || status_code == nullptr || (body_length != 0 && body == nullptr)) {
        return TS_RESULT_INVALID_ARGUMENT;
    }

    try {
        {
            std::lock_guard<std::mutex> lock(engine->mutex);
            if (!engine->running) {
                return TS_RESULT_INVALID_STATE;
            }
        }

        // The stub deliberately ignores request content and exposes no packet
        // or state data. It returns an explicit HTTP-style "not implemented"
        // result.
        (void)body;
        uint8_t *allocated =
            static_cast<uint8_t *>(std::malloc(sizeof(kUnsupportedResponse) - 1U));
        if (allocated == nullptr) {
            return TS_RESULT_OUT_OF_MEMORY;
        }
        std::memcpy(allocated, kUnsupportedResponse, sizeof(kUnsupportedResponse) - 1U);
        *response = allocated;
        *response_length = sizeof(kUnsupportedResponse) - 1U;
        *status_code = 501;
        return TS_RESULT_OK;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_localapi_v1(
    ts_engine *engine,
    const ts_localapi_request *request,
    ts_localapi_response *response)
{
    if (engine == nullptr || request == nullptr || response == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }
    if (request->struct_size < TS_LOCALAPI_REQUEST_V1_SIZE ||
        response->struct_size < TS_LOCALAPI_RESPONSE_V1_SIZE ||
        AbiMajor(request->abi_version) != TS_HARMONY_ABI_VERSION_MAJOR ||
        AbiMajor(response->abi_version) != TS_HARMONY_ABI_VERSION_MAJOR) {
        return TS_RESULT_ABI_MISMATCH;
    }

    response->status_code = 0;
    response->response_body = nullptr;
    response->response_body_length = 0;
    response->content_type[0] = '\0';

    if (request->method == nullptr || request->path == nullptr ||
        request->method_length == 0 ||
        request->method_length > TS_LOCALAPI_MAX_METHOD_LENGTH ||
        request->path_length == 0 ||
        request->path_length > TS_LOCALAPI_MAX_PATH_LENGTH ||
        request->body_length > TS_LOCALAPI_MAX_BODY_LENGTH ||
        (request->body_length != 0 && request->body == nullptr) ||
        request->timeout_ms < TS_LOCALAPI_MIN_TIMEOUT_MS ||
        request->timeout_ms > TS_LOCALAPI_MAX_TIMEOUT_MS ||
        std::memchr(request->method, '\0', request->method_length) != nullptr ||
        std::memchr(request->path, '\0', request->path_length) != nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }

    try {
        const std::string method(request->method, request->method_length);
        const std::string path(request->path, request->path_length);
        int status_code = 0;
        ts_result result = ts_engine_localapi(
            engine,
            method.c_str(),
            path.c_str(),
            request->body,
            request->body_length,
            &response->response_body,
            &response->response_body_length,
            &status_code);
        if (result != TS_RESULT_OK) {
            return result;
        }
        if (response->response_body_length > TS_LOCALAPI_MAX_RESPONSE_LENGTH) {
            ts_buffer_free(response->response_body);
            response->response_body = nullptr;
            response->response_body_length = 0;
            return TS_RESULT_LIMIT_EXCEEDED;
        }
        response->status_code = status_code;
        constexpr char kContentType[] = "application/json";
        std::memcpy(response->content_type, kContentType, sizeof(kContentType));
        return TS_RESULT_OK;
    } catch (const std::bad_alloc &) {
        return TS_RESULT_OUT_OF_MEMORY;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_stop(ts_engine *engine)
{
    if (engine == nullptr) {
        return TS_RESULT_INVALID_ARGUMENT;
    }

    try {
        std::lock_guard<std::mutex> lock(engine->mutex);
        engine->running = false;
        CloseDescriptor(&engine->tun_fd);
        return TS_RESULT_OK;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

ts_result ts_engine_destroy(ts_engine **engine)
{
    if (engine == nullptr || *engine == nullptr) {
        return TS_RESULT_OK;
    }

    try {
        ts_engine *destroyed = *engine;
        const ts_result stop_result = ts_engine_stop(destroyed);
        if (stop_result != TS_RESULT_OK) {
            return stop_result;
        }
        delete destroyed;
        *engine = nullptr;
        return TS_RESULT_OK;
    } catch (...) {
        return TS_RESULT_SYSTEM_ERROR;
    }
}

void ts_buffer_free(void *buffer)
{
    std::free(buffer);
}

} // extern "C"
