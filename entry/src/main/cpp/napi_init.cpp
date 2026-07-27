/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include <napi/native_api.h>

#include "engine_abi.h"
#include "tun_worker.h"

#include <cerrno>
#include <cmath>
#include <climits>
#include <exception>
#include <mutex>
#include <new>
#include <string>

namespace {

tailscale_harmony::TunWorker g_tun_worker;

struct ModuleState {
};

std::mutex g_owner_mutex;
ModuleState *g_worker_owner = nullptr;

napi_value ThrowError(napi_env env, const char *code, const std::string &message)
{
    napi_throw_error(env, code, message.c_str());
    return nullptr;
}

napi_value ThrowError(napi_env env, const char *code, const char *message)
{
    napi_throw_error(env, code, message);
    return nullptr;
}

napi_value ThrowTypeError(napi_env env, const std::string &message)
{
    napi_throw_type_error(env, "ERR_INVALID_ARG_TYPE", message.c_str());
    return nullptr;
}

napi_value NativeVersion(napi_env env, napi_callback_info info)
{
    (void)info;
    try {
        const std::string version = tailscale_harmony::NativeVersion();
        napi_value value = nullptr;
        if (napi_create_string_utf8(env, version.c_str(), version.size(), &value) != napi_ok) {
            return ThrowError(env, "ERR_NATIVE_NAPI", "could not create the native version string");
        }
        return value;
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_NATIVE_VERSION", error.what());
    } catch (...) {
        return ThrowError(env, "ERR_NATIVE_VERSION", "could not obtain the native version");
    }
}

napi_value NativeSelfTest(napi_env env, napi_callback_info info)
{
    (void)info;
    napi_value value = nullptr;
    if (napi_get_boolean(env, tailscale_harmony::NativeSelfTest(), &value) != napi_ok) {
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not create the self-test result");
    }
    return value;
}

napi_value StartTunReaderImpl(napi_env env, napi_callback_info info)
{
    size_t argument_count = 1;
    napi_value arguments[1] = {nullptr};
    void *callback_data = nullptr;
    if (napi_get_cb_info(env, info, &argument_count, arguments, nullptr, &callback_data) != napi_ok) {
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not read startTunReader arguments");
    }
    ModuleState *module_state = static_cast<ModuleState *>(callback_data);
    if (module_state == nullptr) {
        return ThrowError(env, "ERR_NATIVE_STATE", "native module state is unavailable");
    }
    if (argument_count != 1) {
        return ThrowTypeError(env, "startTunReader requires one numeric TUN descriptor");
    }

    napi_valuetype argument_type = napi_undefined;
    if (napi_typeof(env, arguments[0], &argument_type) != napi_ok || argument_type != napi_number) {
        return ThrowTypeError(env, "tunFd must be a number");
    }

    double descriptor_value = 0;
    if (napi_get_value_double(env, arguments[0], &descriptor_value) != napi_ok ||
        !std::isfinite(descriptor_value) || std::floor(descriptor_value) != descriptor_value ||
        descriptor_value < 0 || descriptor_value > INT_MAX) {
        return ThrowTypeError(env, "tunFd must be a non-negative integer descriptor");
    }

    int error_code = 0;
    std::string error_message;
    bool started = false;
    {
        std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
        started =
            g_tun_worker.Start(static_cast<int>(descriptor_value), &error_code, &error_message);
        if (started) {
            g_worker_owner = module_state;
        }
    }
    if (!started) {
        const char *code = "ERR_TUN_START_FAILED";
        if (error_code == EALREADY) {
            code = "ERR_TUN_ALREADY_RUNNING";
        } else if (error_code == EBADF) {
            code = "ERR_INVALID_TUN_FD";
        }
        return ThrowError(env, code, error_message);
    }

    napi_value result = nullptr;
    if (napi_get_undefined(env, &result) != napi_ok) {
        std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
        if (g_worker_owner == module_state) {
            g_tun_worker.Stop();
            g_worker_owner = nullptr;
        }
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not complete startTunReader");
    }
    return result;
}

napi_value StartTunReader(napi_env env, napi_callback_info info)
{
    try {
        return StartTunReaderImpl(env, info);
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_TUN_START_FAILED", error.what());
    } catch (...) {
        return ThrowError(env, "ERR_TUN_START_FAILED", "unexpected native start failure");
    }
}

napi_value StopTunReaderImpl(napi_env env, napi_callback_info info)
{
    (void)info;
    {
        std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
        g_tun_worker.Stop();
        g_worker_owner = nullptr;
    }

    napi_value result = nullptr;
    if (napi_get_undefined(env, &result) != napi_ok) {
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not complete stopTunReader");
    }
    return result;
}

napi_value StopTunReader(napi_env env, napi_callback_info info)
{
    try {
        return StopTunReaderImpl(env, info);
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_TUN_STOP_FAILED", error.what());
    } catch (...) {
        return ThrowError(env, "ERR_TUN_STOP_FAILED", "unexpected native stop failure");
    }
}

bool SetBooleanProperty(napi_env env, napi_value object, const char *name, bool input)
{
    napi_value value = nullptr;
    return napi_get_boolean(env, input, &value) == napi_ok &&
           napi_set_named_property(env, object, name, value) == napi_ok;
}

bool SetCounterProperty(napi_env env, napi_value object, const char *name, uint64_t input)
{
    napi_value value = nullptr;
    // ArkTS number has IEEE-754 semantics. Counters are exact through 2^53.
    return napi_create_double(env, static_cast<double>(input), &value) == napi_ok &&
           napi_set_named_property(env, object, name, value) == napi_ok;
}

bool SetIntProperty(napi_env env, napi_value object, const char *name, int input)
{
    napi_value value = nullptr;
    return napi_create_int32(env, input, &value) == napi_ok &&
           napi_set_named_property(env, object, name, value) == napi_ok;
}

bool SetStringProperty(
    napi_env env, napi_value object, const char *name, const std::string &input)
{
    napi_value value = nullptr;
    return napi_create_string_utf8(env, input.c_str(), input.size(), &value) == napi_ok &&
           napi_set_named_property(env, object, name, value) == napi_ok;
}

napi_value GetTunStats(napi_env env, napi_callback_info info)
{
    (void)info;
    try {
        const tailscale_harmony::TunStats stats = g_tun_worker.GetStats();
        napi_value result = nullptr;
        if (napi_create_object(env, &result) != napi_ok ||
            !SetBooleanProperty(env, result, "running", stats.running) ||
            !SetCounterProperty(env, result, "packetsRead", stats.packets_read) ||
            !SetCounterProperty(env, result, "bytesRead", stats.bytes_read) ||
            !SetCounterProperty(env, result, "ipv4Packets", stats.ipv4_packets) ||
            !SetCounterProperty(env, result, "ipv6Packets", stats.ipv6_packets) ||
            !SetCounterProperty(env, result, "malformedPackets", stats.malformed_packets) ||
            !SetIntProperty(env, result, "lastErrno", stats.last_errno) ||
            !SetStringProperty(env, result, "lastError", stats.last_error)) {
            return ThrowError(env, "ERR_NATIVE_NAPI", "could not create the TUN statistics object");
        }
        return result;
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_TUN_STATS", error.what());
    } catch (...) {
        return ThrowError(env, "ERR_TUN_STATS", "could not obtain TUN statistics");
    }
}

void CleanupEnvironment(void *data)
{
    ModuleState *module_state = static_cast<ModuleState *>(data);
    try {
        {
            std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
            // Multiple ArkTS environments may import the process-global native
            // module. Only unloading the environment that started the worker
            // owns the implicit stop; explicit stopTunReader remains
            // process-global.
            if (g_worker_owner == module_state) {
                g_tun_worker.Stop();
                g_worker_owner = nullptr;
            }
        }
    } catch (...) {
        // Cleanup hooks are foreign noexcept boundaries. The process-global
        // TunWorker destructor remains a final idempotent fallback.
    }
    delete module_state;
}

napi_value Init(napi_env env, napi_value exports)
{
    ModuleState *module_state = new (std::nothrow) ModuleState();
    if (module_state == nullptr) {
        return ThrowError(env, "ERR_NATIVE_STATE", "could not allocate native module state");
    }

    const napi_property_descriptor properties[] = {
        {"nativeVersion", nullptr, NativeVersion, nullptr, nullptr, nullptr, napi_default, module_state},
        {"nativeSelfTest", nullptr, NativeSelfTest, nullptr, nullptr, nullptr, napi_default, module_state},
        {"startTunReader", nullptr, StartTunReader, nullptr, nullptr, nullptr, napi_default, module_state},
        {"stopTunReader", nullptr, StopTunReader, nullptr, nullptr, nullptr, napi_default, module_state},
        {"getTunStats", nullptr, GetTunStats, nullptr, nullptr, nullptr, napi_default, module_state},
    };

    if (napi_add_env_cleanup_hook(env, CleanupEnvironment, module_state) != napi_ok) {
        delete module_state;
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not register native cleanup");
    }
    if (napi_define_properties(
            env, exports, sizeof(properties) / sizeof(properties[0]), properties) != napi_ok) {
        if (napi_remove_env_cleanup_hook(env, CleanupEnvironment, module_state) == napi_ok) {
            delete module_state;
        }
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not register native module functions");
    }
    return exports;
}

} // namespace

NAPI_MODULE(tailscale_harmony, Init)
