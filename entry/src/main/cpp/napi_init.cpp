/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include <napi/native_api.h>

#include "data_path_manager.h"
#include "engine_abi.h"
#include "tailscale_engine_bridge.h"

#include <atomic>
#include <cerrno>
#include <climits>
#include <cmath>
#include <cstdint>
#include <exception>
#include <mutex>
#include <new>
#include <string>

namespace {

tailscale_harmony::DataPathManager g_data_path_manager;

struct ModuleState {
    std::atomic<size_t> references{1};
    std::atomic<bool> cleanup_started{false};
    tailscale_harmony::EngineBridgeEnvironment *engine_bridge = nullptr;
};

std::mutex g_owner_mutex;
ModuleState *g_data_path_owner = nullptr;

void RetainModuleState(ModuleState *state)
{
    if (state != nullptr) {
        state->references.fetch_add(1, std::memory_order_relaxed);
    }
}

void ReleaseModuleState(ModuleState *state)
{
    if (state != nullptr &&
        state->references.fetch_sub(1, std::memory_order_acq_rel) == 1) {
        delete state;
    }
}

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
        started = g_data_path_manager.StartCppReader(
            static_cast<int>(descriptor_value), &error_code, &error_message);
        if (started) {
            g_data_path_owner = module_state;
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
        if (g_data_path_owner == module_state) {
            std::string ignored;
            (void)g_data_path_manager.StopCppReader(&ignored);
            g_data_path_owner = nullptr;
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
        std::string error_message;
        if (!g_data_path_manager.StopCppReader(&error_message)) {
            return ThrowError(env, "ERR_TUN_STOP_FAILED", error_message);
        }
        g_data_path_owner = nullptr;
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
        const tailscale_harmony::TunStats stats = g_data_path_manager.CppStats();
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

std::string ReaderModeName(tailscale_harmony::DataPathReaderMode mode)
{
    switch (mode) {
        case tailscale_harmony::DataPathReaderMode::CppReader:
            return "CppReader";
        case tailscale_harmony::DataPathReaderMode::GoProbeReader:
            return "GoProbeReader";
        default:
            return "None";
    }
}

napi_value GetGoRuntimeInfo(napi_env env, napi_callback_info info)
{
    (void)info;
    try {
        const tailscale_harmony::GoRuntimeInfo runtime =
            g_data_path_manager.RuntimeInfo();
        napi_value result = nullptr;
        if (napi_create_object(env, &result) != napi_ok ||
            !SetBooleanProperty(env, result, "available", runtime.available) ||
            !SetStringProperty(env, result, "mode", runtime.mode) ||
            !SetCounterProperty(env, result, "abiVersion", runtime.abi_version) ||
            !SetStringProperty(env, result, "goVersion", runtime.go_version) ||
            !SetStringProperty(env, result, "targetOS", runtime.target_os) ||
            !SetStringProperty(
                env, result, "targetArchitecture", runtime.target_architecture) ||
            !SetStringProperty(
                env, result, "runtimeIndicator", runtime.runtime_indicator) ||
            !SetStringProperty(env, result, "buildCommit", runtime.build_commit) ||
            !SetStringProperty(
                env, result, "patchManifestHash", runtime.patch_manifest_hash) ||
            !SetBooleanProperty(
                env, result, "sharedLibraryLoaded", runtime.shared_library_loaded) ||
            !SetStringProperty(
                env, result, "readerMode",
                ReaderModeName(g_data_path_manager.ReaderMode()))) {
            return ThrowError(
                env, "ERR_NATIVE_NAPI", "could not create Go runtime information");
        }
        return result;
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_GO_RUNTIME_INFO", error.what());
    } catch (...) {
        return ThrowError(
            env, "ERR_GO_RUNTIME_INFO", "could not obtain Go runtime information");
    }
}

napi_value AttachTunToGoProbeImpl(napi_env env, napi_callback_info info)
{
    size_t argument_count = 1;
    napi_value arguments[1] = {nullptr};
    if (napi_get_cb_info(
            env, info, &argument_count, arguments, nullptr, nullptr) != napi_ok) {
        return ThrowError(
            env, "ERR_NATIVE_NAPI", "could not read attachTunToGoProbe arguments");
    }
    if (argument_count != 1) {
        return ThrowTypeError(
            env, "attachTunToGoProbe requires one numeric TUN descriptor");
    }
    napi_valuetype type = napi_undefined;
    double descriptor = 0;
    if (napi_typeof(env, arguments[0], &type) != napi_ok ||
        type != napi_number ||
        napi_get_value_double(env, arguments[0], &descriptor) != napi_ok ||
        !std::isfinite(descriptor) || std::floor(descriptor) != descriptor ||
        descriptor < 0 || descriptor > INT_MAX) {
        return ThrowTypeError(env, "tunFd must be a non-negative integer descriptor");
    }

    std::string error_message;
    if (!g_data_path_manager.AttachTunToGoProbe(
            static_cast<int>(descriptor), &error_message)) {
        return ThrowError(env, "ERR_GO_PROBE_ATTACH", error_message);
    }
    napi_value result = nullptr;
    if (napi_get_undefined(env, &result) != napi_ok) {
        return ThrowError(
            env, "ERR_NATIVE_NAPI", "could not complete attachTunToGoProbe");
    }
    return result;
}

napi_value AttachTunToGoProbe(napi_env env, napi_callback_info info)
{
    try {
        return AttachTunToGoProbeImpl(env, info);
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_GO_PROBE_ATTACH", error.what());
    } catch (...) {
        return ThrowError(env, "ERR_GO_PROBE_ATTACH", "unexpected GoProbe attach failure");
    }
}

napi_value GetGoProbeStats(napi_env env, napi_callback_info info)
{
    (void)info;
    try {
        const tailscale_harmony::GoProbeStats stats =
            g_data_path_manager.GoStats();
        napi_value result = nullptr;
        if (napi_create_object(env, &result) != napi_ok ||
            !SetBooleanProperty(env, result, "running", stats.running) ||
            !SetCounterProperty(env, result, "calls", stats.calls) ||
            !SetCounterProperty(
                env, result, "goroutinesStarted", stats.goroutines_started) ||
            !SetCounterProperty(
                env, result, "goroutinesStopped", stats.goroutines_stopped) ||
            !SetCounterProperty(env, result, "allocations", stats.allocations) ||
            !SetCounterProperty(env, result, "gcCycles", stats.gc_cycles) ||
            !SetCounterProperty(env, result, "packetsRead", stats.packets_read) ||
            !SetCounterProperty(env, result, "bytesRead", stats.bytes_read) ||
            !SetCounterProperty(env, result, "ipv4Packets", stats.ipv4_packets) ||
            !SetCounterProperty(env, result, "ipv6Packets", stats.ipv6_packets) ||
            !SetCounterProperty(
                env, result, "malformedPackets", stats.malformed_packets) ||
            !SetIntProperty(
                env, result, "lastErrorCode", stats.last_error_code) ||
            !SetStringProperty(env, result, "lastError", stats.last_error)) {
            return ThrowError(
                env, "ERR_NATIVE_NAPI", "could not create GoProbe statistics");
        }
        return result;
    } catch (const std::exception &error) {
        return ThrowError(env, "ERR_GO_PROBE_STATS", error.what());
    } catch (...) {
        return ThrowError(
            env, "ERR_GO_PROBE_STATS", "could not obtain GoProbe statistics");
    }
}

enum class AsyncGoOperation {
    Start,
    Stress,
    Stop,
};

struct AsyncGoContext {
    napi_env env = nullptr;
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    ModuleState *module_state = nullptr;
    AsyncGoOperation operation = AsyncGoOperation::Start;
    uint64_t iterations = 0;
    bool succeeded = false;
    std::string error;
};

void ExecuteGoOperation(napi_env env, void *data)
{
    (void)env;
    AsyncGoContext *context = static_cast<AsyncGoContext *>(data);
    if (context == nullptr || context->module_state == nullptr) {
        return;
    }
    if (context->module_state->cleanup_started.load(std::memory_order_acquire)) {
        context->error = "native environment cleanup has started";
        return;
    }

    switch (context->operation) {
        case AsyncGoOperation::Start: {
            context->succeeded =
                g_data_path_manager.StartGoProbe(&context->error);
            if (context->succeeded) {
                std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
                if (context->module_state->cleanup_started.load(
                        std::memory_order_acquire)) {
                    std::string stop_error;
                    (void)g_data_path_manager.StopGoProbe(&stop_error);
                    context->succeeded = false;
                    context->error = "native environment cleanup interrupted GoProbe startup";
                } else {
                    g_data_path_owner = context->module_state;
                }
            }
            break;
        }
        case AsyncGoOperation::Stress:
            context->succeeded = g_data_path_manager.RunGoStress(
                context->iterations, &context->error);
            break;
        case AsyncGoOperation::Stop: {
            context->succeeded =
                g_data_path_manager.StopGoProbe(&context->error);
            if (context->succeeded) {
                std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
                // Explicit stop is process-global, matching stopTunReader.
                g_data_path_owner = nullptr;
            }
            break;
        }
    }
}

void CompleteGoOperation(napi_env env, napi_status status, void *data)
{
    AsyncGoContext *context = static_cast<AsyncGoContext *>(data);
    if (context == nullptr) {
        return;
    }

    if (status == napi_ok && context->succeeded) {
        napi_value result = nullptr;
        if (napi_get_undefined(env, &result) == napi_ok) {
            (void)napi_resolve_deferred(env, context->deferred, result);
        }
    } else {
        const std::string message = context->error.empty()
            ? "native GoProbe operation failed"
            : context->error;
        napi_value code = nullptr;
        napi_value text = nullptr;
        napi_value error = nullptr;
        if (napi_create_string_utf8(
                env, "ERR_GO_PROBE_OPERATION", NAPI_AUTO_LENGTH, &code) == napi_ok &&
            napi_create_string_utf8(
                env, message.c_str(), message.size(), &text) == napi_ok &&
            napi_create_error(env, code, text, &error) == napi_ok) {
            (void)napi_reject_deferred(env, context->deferred, error);
        }
    }

    (void)napi_delete_async_work(env, context->work);
    ReleaseModuleState(context->module_state);
    delete context;
}

napi_value QueueGoOperation(
    napi_env env,
    ModuleState *module_state,
    AsyncGoOperation operation,
    uint64_t iterations)
{
    if (module_state == nullptr ||
        module_state->cleanup_started.load(std::memory_order_acquire)) {
        return ThrowError(
            env, "ERR_NATIVE_STATE", "native module state is unavailable");
    }

    AsyncGoContext *context = new (std::nothrow) AsyncGoContext();
    if (context == nullptr) {
        return ThrowError(
            env, "ERR_NATIVE_MEMORY", "could not allocate GoProbe operation");
    }
    context->env = env;
    context->module_state = module_state;
    context->operation = operation;
    context->iterations = iterations;
    RetainModuleState(module_state);

    napi_value promise = nullptr;
    napi_value resource_name = nullptr;
    if (napi_create_promise(env, &context->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(
            env, "TailscaleHarmonyGoProbe", NAPI_AUTO_LENGTH,
            &resource_name) != napi_ok ||
        napi_create_async_work(
            env, nullptr, resource_name, ExecuteGoOperation, CompleteGoOperation,
            context, &context->work) != napi_ok ||
        napi_queue_async_work(env, context->work) != napi_ok) {
        if (context->work != nullptr) {
            (void)napi_delete_async_work(env, context->work);
        }
        ReleaseModuleState(module_state);
        delete context;
        return ThrowError(
            env, "ERR_NATIVE_NAPI", "could not queue the GoProbe operation");
    }
    return promise;
}

napi_value StartGoProbe(napi_env env, napi_callback_info info)
{
    size_t argument_count = 0;
    void *callback_data = nullptr;
    if (napi_get_cb_info(
            env, info, &argument_count, nullptr, nullptr, &callback_data) != napi_ok) {
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not start GoProbe");
    }
    return QueueGoOperation(
        env, static_cast<ModuleState *>(callback_data), AsyncGoOperation::Start, 0);
}

napi_value StopGoProbe(napi_env env, napi_callback_info info)
{
    size_t argument_count = 0;
    void *callback_data = nullptr;
    if (napi_get_cb_info(
            env, info, &argument_count, nullptr, nullptr, &callback_data) != napi_ok) {
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not stop GoProbe");
    }
    return QueueGoOperation(
        env, static_cast<ModuleState *>(callback_data), AsyncGoOperation::Stop, 0);
}

napi_value RunGoStressCycle(napi_env env, napi_callback_info info)
{
    size_t argument_count = 1;
    napi_value arguments[1] = {nullptr};
    void *callback_data = nullptr;
    if (napi_get_cb_info(
            env, info, &argument_count, arguments, nullptr, &callback_data) != napi_ok) {
        return ThrowError(
            env, "ERR_NATIVE_NAPI", "could not read runGoStressCycle arguments");
    }
    napi_valuetype type = napi_undefined;
    double iterations = 0;
    if (argument_count != 1 ||
        napi_typeof(env, arguments[0], &type) != napi_ok ||
        type != napi_number ||
        napi_get_value_double(env, arguments[0], &iterations) != napi_ok ||
        !std::isfinite(iterations) || std::floor(iterations) != iterations ||
        iterations < 1 || iterations > 100000) {
        return ThrowTypeError(
            env, "iterations must be an integer between 1 and 100000");
    }
    return QueueGoOperation(
        env, static_cast<ModuleState *>(callback_data),
        AsyncGoOperation::Stress, static_cast<uint64_t>(iterations));
}

void CleanupEnvironment(void *data)
{
    ModuleState *module_state = static_cast<ModuleState *>(data);
    module_state->cleanup_started.store(true, std::memory_order_release);
    tailscale_harmony::CleanupEngineBridge(module_state->engine_bridge);
    module_state->engine_bridge = nullptr;
    try {
        {
            std::lock_guard<std::mutex> owner_lock(g_owner_mutex);
            // Multiple ArkTS environments may import the process-global native
            // module. Only unloading the environment that started the worker
            // owns the implicit stop; explicit stopTunReader remains
            // process-global.
            if (g_data_path_owner == module_state) {
                g_data_path_manager.StopAll();
                g_data_path_owner = nullptr;
            }
        }
    } catch (...) {
        // Cleanup hooks are foreign noexcept boundaries. The process-global
        // TunWorker destructor remains a final idempotent fallback.
    }
    ReleaseModuleState(module_state);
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
        {"getGoRuntimeInfo", nullptr, GetGoRuntimeInfo, nullptr, nullptr, nullptr, napi_default,
         module_state},
        {"startGoProbe", nullptr, StartGoProbe, nullptr, nullptr, nullptr, napi_default, module_state},
        {"attachTunToGoProbe", nullptr, AttachTunToGoProbe, nullptr, nullptr, nullptr, napi_default,
         module_state},
        {"runGoStressCycle", nullptr, RunGoStressCycle, nullptr, nullptr, nullptr, napi_default,
         module_state},
        {"getGoProbeStats", nullptr, GetGoProbeStats, nullptr, nullptr, nullptr, napi_default,
         module_state},
        {"stopGoProbe", nullptr, StopGoProbe, nullptr, nullptr, nullptr, napi_default, module_state},
    };

    if (napi_add_env_cleanup_hook(env, CleanupEnvironment, module_state) != napi_ok) {
        ReleaseModuleState(module_state);
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not register native cleanup");
    }
    if (napi_define_properties(
            env, exports, sizeof(properties) / sizeof(properties[0]), properties) != napi_ok) {
        if (napi_remove_env_cleanup_hook(env, CleanupEnvironment, module_state) == napi_ok) {
            ReleaseModuleState(module_state);
        }
        return ThrowError(env, "ERR_NATIVE_NAPI", "could not register native module functions");
    }
    if (tailscale_harmony::DefineEngineBridge(
            env, exports, &module_state->engine_bridge) != napi_ok) {
        if (napi_remove_env_cleanup_hook(env, CleanupEnvironment, module_state) == napi_ok) {
            ReleaseModuleState(module_state);
        }
        return ThrowError(
            env, "ERR_NATIVE_NAPI", "could not register native engine functions");
    }
    return exports;
}

} // namespace

NAPI_MODULE(tailscale_harmony, Init)
