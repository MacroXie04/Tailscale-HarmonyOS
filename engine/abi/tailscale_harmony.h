/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Stable C boundary for a future Tailscale Go runtime. No Go pointer or
 * implementation-specific C++ type is exposed by this header.
 */

#ifndef TAILSCALE_HARMONY_ENGINE_ABI_H
#define TAILSCALE_HARMONY_ENGINE_ABI_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#if defined(TS_HARMONY_BUILDING_LIBRARY)
#define TS_HARMONY_API __declspec(dllexport)
#else
#define TS_HARMONY_API __declspec(dllimport)
#endif
#elif defined(__GNUC__) || defined(__clang__)
#define TS_HARMONY_API __attribute__((visibility("default")))
#else
#define TS_HARMONY_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define TS_HARMONY_ABI_VERSION_MAJOR 1U
#define TS_HARMONY_ABI_VERSION_MINOR 2U
#define TS_HARMONY_ABI_VERSION_PATCH 0U
#define TS_HARMONY_ABI_VERSION_ENCODE(major, minor, patch) \
    ((((uint32_t)(major) & 0xFFU) << 24U) | (((uint32_t)(minor) & 0xFFFU) << 12U) | \
     ((uint32_t)(patch) & 0xFFFU))
#define TS_HARMONY_ABI_VERSION_CURRENT                                              \
    TS_HARMONY_ABI_VERSION_ENCODE(TS_HARMONY_ABI_VERSION_MAJOR,                    \
                                  TS_HARMONY_ABI_VERSION_MINOR,                    \
                                  TS_HARMONY_ABI_VERSION_PATCH)

typedef struct ts_engine ts_engine;

/* Fixed-width values keep the C/Go ABI stable even under enum-size flags. */
typedef int32_t ts_result;
enum ts_result_code {
    TS_RESULT_OK = 0,
    TS_RESULT_INVALID_ARGUMENT = 1,
    TS_RESULT_INVALID_STATE = 2,
    TS_RESULT_ALREADY_RUNNING = 3,
    TS_RESULT_NOT_SUPPORTED = 4,
    TS_RESULT_SYSTEM_ERROR = 5,
    TS_RESULT_OUT_OF_MEMORY = 6,
    TS_RESULT_ABI_MISMATCH = 7,
    TS_RESULT_LIMIT_EXCEEDED = 8,
    TS_RESULT_TIMEOUT = 9,
    TS_RESULT_CANCELLED = 10,
    TS_RESULT_PLATFORM_NOT_READY = 11,
    TS_RESULT_SECURE_STORE_ERROR = 12,
};

/*
 * Runtime roles are explicit because an authentication owner must never
 * acquire an OS VPN, TUN descriptor, route, DNS, or socket-protection
 * callback. The legacy create entry point remains VPN-compatible.
 */
typedef int32_t ts_engine_role;
enum ts_engine_role_code {
    TS_ENGINE_ROLE_AUTHENTICATION = 1,
    TS_ENGINE_ROLE_VPN = 2,
};

typedef int32_t ts_log_level;
enum ts_log_level_code {
    TS_LOG_DEBUG = 0,
    TS_LOG_INFO = 1,
    TS_LOG_WARNING = 2,
    TS_LOG_ERROR = 3,
};

/*
 * Callback inputs are borrowed only for the duration of a callback.
 * Implementations may invoke callbacks from non-ArkTS native threads, so a
 * callback must be thread-safe and must not directly call ordinary Node-API.
 */
typedef void (*ts_log_message_callback)(
    void *context, ts_log_level level, const char *message, size_t message_length);
typedef ts_result (*ts_protect_socket_callback)(void *context, int socket_fd);
typedef ts_result (*ts_request_vpn_reconfigure_callback)(
    void *context,
    const uint8_t *router_config,
    size_t router_config_length,
    const uint8_t *dns_config,
    size_t dns_config_length);
typedef ts_result (*ts_secure_store_set_callback)(
    void *context, const char *key, const uint8_t *value, size_t value_length);

/*
 * On success secure_store_get allocates *value for the engine. The engine
 * releases it exactly once through secure_store_free. Both callbacks must be
 * provided together. This memory must not be Go-managed memory.
 */
typedef ts_result (*ts_secure_store_get_callback)(
    void *context, const char *key, uint8_t **value, size_t *value_length);
typedef void (*ts_secure_store_free_callback)(void *context, void *value, size_t value_length);
typedef ts_result (*ts_secure_store_delete_callback)(void *context, const char *key);
typedef void (*ts_state_changed_callback)(void *context, const uint8_t *json, size_t json_length);

typedef struct ts_platform_callbacks {
    /* Set to sizeof(ts_platform_callbacks). */
    uint32_t struct_size;
    /* Set to TS_HARMONY_ABI_VERSION_CURRENT. */
    uint32_t abi_version;
    void *context;
    ts_log_message_callback log_message;
    ts_protect_socket_callback protect_socket;
    ts_request_vpn_reconfigure_callback request_vpn_reconfigure;
    ts_secure_store_set_callback secure_store_set;
    ts_secure_store_get_callback secure_store_get;
    ts_secure_store_free_callback secure_store_free;
    ts_state_changed_callback state_changed;
    /*
     * Appended in ABI 1.1. A shorter struct remains prefix-compatible. A
     * production Tailscale engine requires this callback before it may erase
     * an authenticated profile deliberately.
     */
    ts_secure_store_delete_callback secure_store_delete;
} ts_platform_callbacks;

#define TS_PLATFORM_CALLBACKS_HEADER_SIZE ((uint32_t)offsetof(ts_platform_callbacks, context))
#define TS_PLATFORM_CALLBACKS_V1_SIZE                                                \
    ((uint32_t)offsetof(ts_platform_callbacks, secure_store_delete))
#define TS_PLATFORM_CALLBACKS_V1_1_SIZE ((uint32_t)sizeof(ts_platform_callbacks))

#define TS_LOCALAPI_MAX_METHOD_LENGTH 16U
#define TS_LOCALAPI_MAX_PATH_LENGTH 2048U
#define TS_LOCALAPI_MAX_BODY_LENGTH (1024U * 1024U)
#define TS_LOCALAPI_MAX_RESPONSE_LENGTH (4U * 1024U * 1024U)
#define TS_LOCALAPI_MIN_TIMEOUT_MS 100U
#define TS_LOCALAPI_MAX_TIMEOUT_MS 60000U
#define TS_LOCALAPI_CONTENT_TYPE_CAPACITY 96U
#define TS_PHYSICAL_NETWORK_MAX_SNAPSHOT_LENGTH (64U * 1024U)

/*
 * Versioned LocalAPI request/response values. Every pointer is borrowed for
 * the duration of ts_engine_localapi_v1. response_body is engine-allocated and
 * must be released exactly once with ts_buffer_free.
 */
typedef struct ts_localapi_request {
    uint32_t struct_size;
    uint32_t abi_version;
    const char *method;
    size_t method_length;
    const char *path;
    size_t path_length;
    const uint8_t *body;
    size_t body_length;
    uint32_t timeout_ms;
} ts_localapi_request;

typedef struct ts_localapi_response {
    uint32_t struct_size;
    uint32_t abi_version;
    int32_t status_code;
    uint8_t *response_body;
    size_t response_body_length;
    char content_type[TS_LOCALAPI_CONTENT_TYPE_CAPACITY];
} ts_localapi_response;

#define TS_LOCALAPI_REQUEST_V1_SIZE ((uint32_t)sizeof(ts_localapi_request))
#define TS_LOCALAPI_RESPONSE_V1_SIZE ((uint32_t)sizeof(ts_localapi_response))

/* Returns the encoded ABI version implemented by the loaded library. */
TS_HARMONY_API uint32_t ts_abi_version(void);

/*
 * Returns process-lifetime, borrowed UTF-8 strings. The current stub reports
 * "Stub"; it must never be presented as a working Tailscale engine.
 */
TS_HARMONY_API const char *ts_engine_mode(void);
TS_HARMONY_API const char *ts_engine_build_version(void);
TS_HARMONY_API const char *ts_result_string(ts_result result);

/*
 * callbacks and state_directory are copied before create returns. Function
 * pointers and callbacks->context are retained by value; the object referenced
 * by context must remain valid until destroy returns. A non-empty
 * state_directory also owns the app-private
 * .tailscale-harmony-engine.lock until destroy, so authentication and VPN
 * processes cannot use the same identity concurrently. A lock conflict
 * returns TS_RESULT_ALREADY_RUNNING. callbacks may be NULL in stub-only
 * operation. *out_engine is NULL on every failure.
 */
TS_HARMONY_API ts_result ts_engine_create(
    const ts_platform_callbacks *callbacks,
    const char *state_directory,
    ts_engine **out_engine);

/*
 * ABI 1.2 role-aware create. Authentication runs only the control-plane
 * backend and LocalAPI. VPN preserves the fail-closed platform callback and
 * TUN semantics of ts_engine_create.
 */
TS_HARMONY_API ts_result ts_engine_create_v2(
    const ts_platform_callbacks *callbacks,
    const char *state_directory,
    ts_engine_role role,
    ts_engine **out_engine);

/*
 * A production HarmonyOS caller sets platform_ready to 1 before start. This
 * permits the initial LocalBackend sockets to be protected before any VPN
 * routes exist. Identity-free host diagnostics may omit this step because the
 * OpenHarmony socket hook is not installed there.
 */
TS_HARMONY_API ts_result ts_engine_start(ts_engine *engine);

/*
 * Marks the HarmonyOS platform adapters ready or unavailable. Starting the Go
 * runtime and constructing LocalBackend do not imply that VPN authorization,
 * secure state, socket protection, or a TUN descriptor are ready. Network
 * activity that requires protected outer sockets must fail closed until ready.
 */
TS_HARMONY_API ts_result ts_engine_set_platform_ready(ts_engine *engine, int32_t ready);

/*
 * The engine duplicates tun_fd before returning. The caller retains ownership
 * of tun_fd. The engine must be running. Replacing or stopping the engine
 * closes only the engine duplicate.
 */
TS_HARMONY_API ts_result ts_engine_set_tun_fd(ts_engine *engine, int tun_fd);

/*
 * Attaches or replaces the engine-owned duplicate of tun_fd. mtu must be in
 * the range 576..65535. The caller retains tun_fd. On failure, the previous
 * engine attachment is unchanged. Detach is synchronous and idempotent.
 */
TS_HARMONY_API ts_result ts_engine_attach_tun(ts_engine *engine, int tun_fd, uint32_t mtu);
TS_HARMONY_API ts_result ts_engine_detach_tun(ts_engine *engine);

/*
 * Starts or stops generation-scoped ipn.Notify delivery through
 * callbacks->state_changed. Disabling waits until the watcher is quiescent.
 */
TS_HARMONY_API ts_result ts_engine_watch_notifications(ts_engine *engine, int32_t enabled);

/*
 * Compatibility signal-only entry point. It retains the last validated
 * physical DNS/default-route snapshot, if any.
 */
TS_HARMONY_API ts_result ts_engine_network_changed(ts_engine *engine);

/*
 * Atomically validates and stores a schema-1 physical network snapshot before
 * injecting the change into netmon. The bounded JSON object contains
 * available, defaultRouteInterface, and an IP-literal dnsServers array.
 */
TS_HARMONY_API ts_result ts_engine_network_changed_v2(
    ts_engine *engine,
    const uint8_t *snapshot_json,
    size_t snapshot_json_length);

/*
 * Request inputs are borrowed for this call and are never retained. On
 * TS_RESULT_OK, *response is engine-allocated and is owned by the caller, which
 * must release it exactly once with ts_buffer_free(). The response is binary
 * and is not NUL-terminated unless the protocol payload itself ends in NUL.
 */
TS_HARMONY_API ts_result ts_engine_localapi(
    ts_engine *engine,
    const char *method,
    const char *path,
    const uint8_t *body,
    size_t body_length,
    uint8_t **response,
    size_t *response_length,
    int *status_code);

TS_HARMONY_API ts_result ts_engine_localapi_v1(
    ts_engine *engine,
    const ts_localapi_request *request,
    ts_localapi_response *response);

/*
 * Idempotent for a valid engine; it also closes the engine-owned TUN duplicate.
 * On return, all engine threads are quiescent and no later platform callback
 * will use callbacks->context unless the engine is started again.
 */
TS_HARMONY_API ts_result ts_engine_stop(ts_engine *engine);

/*
 * Destroys **engine and sets *engine to NULL. Passing NULL or a pointer whose
 * value is NULL is successful, making repeated destroy calls safe. On return,
 * all engine threads are quiescent and no later callback will use the retained
 * context. Destroy must not race another call using the same handle.
 */
TS_HARMONY_API ts_result ts_engine_destroy(ts_engine **engine);

/* Frees only buffers returned by this ABI. Passing NULL is safe. */
TS_HARMONY_API void ts_buffer_free(void *buffer);

#ifdef __cplusplus
} // extern "C"
#endif

#endif // TAILSCALE_HARMONY_ENGINE_ABI_H
