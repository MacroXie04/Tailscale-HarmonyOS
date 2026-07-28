/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "tailscale_engine_bridge.h"

#include "tailscale_engine_bridge_core.h"
#include "tailscale_harmony.h"

#include <algorithm>
#include <atomic>
#include <charconv>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <limits>
#include <mutex>
#include <new>
#include <string>
#include <unordered_set>
#include <utility>
#include <vector>

namespace tailscale_harmony
{

struct EngineBridgeEnvironment
{
    napi_env env = nullptr;
    std::atomic<size_t> references{1};
    std::atomic<bool> cleanup_started{false};
};

namespace
{

constexpr size_t kMaximumStateDirectoryLength = 4096U;
#if defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
constexpr size_t kMaximumLogLength = 4096U;
constexpr size_t kMaximumStateEventLength = TS_LOCALAPI_MAX_RESPONSE_LENGTH;
constexpr std::chrono::milliseconds kPlatformRequestTimeout(10000);
#endif

constexpr int32_t kResultOk = TS_RESULT_OK;
constexpr int32_t kResultInvalidState = TS_RESULT_INVALID_STATE;
constexpr int32_t kResultSystemError = TS_RESULT_SYSTEM_ERROR;
#if defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
constexpr int32_t kResultLimitExceeded = TS_RESULT_LIMIT_EXCEEDED;
#endif
constexpr int32_t kResultCancelled = TS_RESULT_CANCELLED;
#if defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
constexpr int32_t kResultPlatformNotReady = TS_RESULT_PLATFORM_NOT_READY;
#endif

void RetainEnvironment(EngineBridgeEnvironment *environment)
{
    if (environment != nullptr)
    {
        environment->references.fetch_add(1, std::memory_order_relaxed);
    }
}

void ReleaseEnvironment(EngineBridgeEnvironment *environment)
{
    if (environment != nullptr &&
        environment->references.fetch_sub(1, std::memory_order_acq_rel) == 1)
    {
        delete environment;
    }
}

const char *ResultName(int32_t result)
{
    switch (result)
    {
    case TS_RESULT_OK:
        return "OK";
    case TS_RESULT_INVALID_ARGUMENT:
        return "INVALID_ARGUMENT";
    case TS_RESULT_INVALID_STATE:
        return "INVALID_STATE";
    case TS_RESULT_ALREADY_RUNNING:
        return "ALREADY_RUNNING";
    case TS_RESULT_NOT_SUPPORTED:
        return "NOT_SUPPORTED";
    case TS_RESULT_SYSTEM_ERROR:
        return "SYSTEM_ERROR";
    case TS_RESULT_OUT_OF_MEMORY:
        return "OUT_OF_MEMORY";
    case TS_RESULT_ABI_MISMATCH:
        return "ABI_MISMATCH";
    case TS_RESULT_LIMIT_EXCEEDED:
        return "LIMIT_EXCEEDED";
    case TS_RESULT_TIMEOUT:
        return "TIMEOUT";
    case TS_RESULT_CANCELLED:
        return "CANCELLED";
    case TS_RESULT_PLATFORM_NOT_READY:
        return "PLATFORM_NOT_READY";
    case TS_RESULT_SECURE_STORE_ERROR:
        return "SECURE_STORE_ERROR";
    default:
        return "UNKNOWN";
    }
}

const char *ResultDescription(int32_t result)
{
    switch (result)
    {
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

bool SetNamedValue(napi_env env, napi_value object, const char *name, napi_value value)
{
    return value != nullptr && napi_set_named_property(env, object, name, value) == napi_ok;
}

bool SetNamedString(napi_env env, napi_value object, const char *name, const std::string &value)
{
    napi_value created = nullptr;
    return napi_create_string_utf8(env, value.c_str(), value.size(), &created) == napi_ok &&
           SetNamedValue(env, object, name, created);
}

bool SetNamedInt32(napi_env env, napi_value object, const char *name, int32_t value)
{
    napi_value created = nullptr;
    return napi_create_int32(env, value, &created) == napi_ok &&
           SetNamedValue(env, object, name, created);
}

bool SetNamedUint32(napi_env env, napi_value object, const char *name, uint32_t value)
{
    napi_value created = nullptr;
    return napi_create_uint32(env, value, &created) == napi_ok &&
           SetNamedValue(env, object, name, created);
}

napi_value CreateUint8Array(napi_env env, const uint8_t *bytes, size_t length)
{
    napi_value array_buffer = nullptr;
    napi_value typed_array = nullptr;
    void *destination = nullptr;
    if (napi_create_arraybuffer(env, length, &destination, &array_buffer) != napi_ok)
    {
        return nullptr;
    }
    if (length != 0 && bytes != nullptr)
    {
        std::memcpy(destination, bytes, length);
    }
    if (napi_create_typedarray(env, napi_uint8_array, length, array_buffer, 0, &typed_array) !=
        napi_ok)
    {
        return nullptr;
    }
    return typed_array;
}

bool SetNamedBytes(napi_env env, napi_value object, const char *name,
                   const std::vector<uint8_t> &bytes)
{
    return SetNamedValue(env, object, name, CreateUint8Array(env, bytes.data(), bytes.size()));
}

napi_value ThrowNativeError(napi_env env, const char *code, const std::string &message)
{
    napi_throw_error(env, code, message.c_str());
    return nullptr;
}

napi_value ThrowTypeError(napi_env env, const std::string &message)
{
    napi_throw_type_error(env, "ERR_INVALID_ARG_TYPE", message.c_str());
    return nullptr;
}

napi_value CreateEngineError(napi_env env, const std::string &operation, int32_t result,
                             uint32_t generation, const std::string &detail)
{
    std::string code_text = "ERR_TS_ENGINE_";
    code_text += ResultName(result);
    std::string message = operation;
    message += ": ";
    message += detail.empty() ? ResultDescription(result) : detail;

    napi_value code = nullptr;
    napi_value text = nullptr;
    napi_value error = nullptr;
    if (napi_create_string_utf8(env, code_text.c_str(), code_text.size(), &code) != napi_ok ||
        napi_create_string_utf8(env, message.c_str(), message.size(), &text) != napi_ok ||
        napi_create_error(env, code, text, &error) != napi_ok ||
        !SetNamedString(env, error, "operation", operation) ||
        !SetNamedInt32(env, error, "resultCode", result) ||
        !SetNamedUint32(env, error, "generation", generation) ||
        !SetNamedString(env, error, "nativeMessage", ResultDescription(result)))
    {
        return nullptr;
    }
    return error;
}

bool ReadString(napi_env env, napi_value value, size_t maximum, std::string *output)
{
    if (output == nullptr)
    {
        return false;
    }
    napi_valuetype type = napi_undefined;
    size_t length = 0;
    if (napi_typeof(env, value, &type) != napi_ok || type != napi_string ||
        napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok || length > maximum)
    {
        return false;
    }
    std::vector<char> buffer(length + 1U, '\0');
    size_t copied = 0;
    if (napi_get_value_string_utf8(env, value, buffer.data(), buffer.size(), &copied) != napi_ok ||
        copied != length ||
        std::find(buffer.begin(), buffer.begin() + static_cast<ptrdiff_t>(length), '\0') !=
            buffer.begin() + static_cast<ptrdiff_t>(length))
    {
        return false;
    }
    output->assign(buffer.data(), length);
    return true;
}

bool ReadUint32(napi_env env, napi_value value, uint32_t minimum, uint32_t maximum,
                uint32_t *output)
{
    napi_valuetype type = napi_undefined;
    double number = 0;
    if (output == nullptr || napi_typeof(env, value, &type) != napi_ok || type != napi_number ||
        napi_get_value_double(env, value, &number) != napi_ok || !std::isfinite(number) ||
        std::floor(number) != number || number < static_cast<double>(minimum) ||
        number > static_cast<double>(maximum))
    {
        return false;
    }
    *output = static_cast<uint32_t>(number);
    return true;
}

bool ReadInt32(napi_env env, napi_value value, int32_t minimum, int32_t maximum, int32_t *output)
{
    napi_valuetype type = napi_undefined;
    double number = 0;
    if (output == nullptr || napi_typeof(env, value, &type) != napi_ok || type != napi_number ||
        napi_get_value_double(env, value, &number) != napi_ok || !std::isfinite(number) ||
        std::floor(number) != number || number < static_cast<double>(minimum) ||
        number > static_cast<double>(maximum))
    {
        return false;
    }
    *output = static_cast<int32_t>(number);
    return true;
}

bool ReadBoolean(napi_env env, napi_value value, bool *output)
{
    napi_valuetype type = napi_undefined;
    return output != nullptr && napi_typeof(env, value, &type) == napi_ok && type == napi_boolean &&
           napi_get_value_bool(env, value, output) == napi_ok;
}

bool ReadUint8Array(napi_env env, napi_value value, size_t maximum, std::vector<uint8_t> *output)
{
    if (output == nullptr)
    {
        return false;
    }
    bool is_typed_array = false;
    napi_typedarray_type array_type = napi_uint8_array;
    size_t length = 0;
    void *data = nullptr;
    napi_value array_buffer = nullptr;
    size_t byte_offset = 0;
    if (napi_is_typedarray(env, value, &is_typed_array) != napi_ok || !is_typed_array ||
        napi_get_typedarray_info(env, value, &array_type, &length, &data, &array_buffer,
                                 &byte_offset) != napi_ok ||
        array_type != napi_uint8_array || length > maximum || (length != 0 && data == nullptr))
    {
        return false;
    }
    if (length == 0)
    {
        output->clear();
        return true;
    }
    const auto *begin = static_cast<const uint8_t *>(data);
    output->assign(begin, begin + length);
    return true;
}

bool ParseRequestId(const std::string &text, uint64_t *id)
{
    if (id == nullptr || text.empty())
    {
        return false;
    }
    uint64_t parsed = 0;
    const char *begin = text.data();
    const char *end = begin + text.size();
    const auto converted = std::from_chars(begin, end, parsed, 10);
    if (converted.ec != std::errc() || converted.ptr != end || parsed == 0)
    {
        return false;
    }
    *id = parsed;
    return true;
}

std::string RequestIdText(uint64_t id)
{
    char buffer[32] = {};
    const auto converted = std::to_chars(buffer, buffer + sizeof(buffer), id, 10);
    if (converted.ec != std::errc())
    {
        return {};
    }
    return std::string(buffer, converted.ptr);
}

class EngineEventDispatcher
{
  public:
    napi_status Register(napi_env env, napi_value handler)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (threadsafe_function_ != nullptr)
        {
            return napi_invalid_arg;
        }
        napi_value name = nullptr;
        if (napi_create_string_utf8(env, "TailscaleHarmonyEngineEvents", NAPI_AUTO_LENGTH, &name) !=
            napi_ok)
        {
            return napi_generic_failure;
        }
        napi_threadsafe_function created = nullptr;
        const napi_status status = napi_create_threadsafe_function(
            env, handler, nullptr, name, 1, 1, nullptr, nullptr, this, CallJavaScript, &created);
        if (status != napi_ok)
        {
            return status;
        }
        if (napi_unref_threadsafe_function(env, created) != napi_ok)
        {
            (void)napi_release_threadsafe_function(created, napi_tsfn_abort);
            return napi_generic_failure;
        }
        threadsafe_function_ = created;
        return napi_ok;
    }

    bool Registered() const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        return threadsafe_function_ != nullptr;
    }

    void SetGeneration(uint32_t generation)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const uint32_t previous = generation_.load(std::memory_order_acquire);
        generation_.store(generation, std::memory_order_release);
        if (generation != previous)
        {
            queue_.Clear();
        }
    }

    void Enqueue(EngineEvent event)
    {
        napi_status status = napi_ok;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (threadsafe_function_ == nullptr || event.generation == 0 ||
                event.generation != generation_.load(std::memory_order_acquire))
            {
                return;
            }
            (void)queue_.Push(std::move(event));
            if (dispatch_scheduled_)
            {
                return;
            }
            dispatch_scheduled_ = true;
            status =
                napi_call_threadsafe_function(threadsafe_function_, nullptr, napi_tsfn_nonblocking);
            if (status != napi_ok)
            {
                dispatch_scheduled_ = false;
            }
        }
    }

    void Shutdown()
    {
        napi_threadsafe_function old = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            old = threadsafe_function_;
            threadsafe_function_ = nullptr;
            dispatch_scheduled_ = false;
            generation_.store(0, std::memory_order_release);
            queue_.Clear();
        }
        if (old != nullptr)
        {
            (void)napi_release_threadsafe_function(old, napi_tsfn_abort);
        }
    }

  private:
    static void CallJavaScript(napi_env env, napi_value callback, void *context, void *data)
    {
        (void)data;
        auto *dispatcher = static_cast<EngineEventDispatcher *>(context);
        if (dispatcher == nullptr)
        {
            return;
        }
        std::vector<EngineEvent> events;
        {
            std::lock_guard<std::mutex> lock(dispatcher->mutex_);
            events = dispatcher->queue_.Drain();
            dispatcher->dispatch_scheduled_ = false;
        }
        if (env == nullptr || callback == nullptr)
        {
            return;
        }
        const uint32_t current_generation = dispatcher->generation_.load(std::memory_order_acquire);
        napi_value receiver = nullptr;
        if (napi_get_undefined(env, &receiver) != napi_ok)
        {
            return;
        }
        for (const EngineEvent &event : events)
        {
            if (current_generation == 0 || event.generation != current_generation)
            {
                continue;
            }
            napi_value object = nullptr;
            if (napi_create_object(env, &object) != napi_ok ||
                !SetNamedUint32(env, object, "generation", event.generation))
            {
                continue;
            }
            bool complete = false;
            if (event.type == EngineEventType::Log)
            {
                complete = SetNamedString(env, object, "type", "log") &&
                           SetNamedInt32(env, object, "level", event.log_level) &&
                           SetNamedString(env, object, "message", event.message);
            }
            else
            {
                complete = SetNamedString(env, object, "type", "stateChanged") &&
                           SetNamedBytes(env, object, "payload", event.payload);
            }
            if (!complete)
            {
                continue;
            }
            napi_value ignored = nullptr;
            if (napi_call_function(env, receiver, callback, 1, &object, &ignored) != napi_ok)
            {
                napi_value exception = nullptr;
                (void)napi_get_and_clear_last_exception(env, &exception);
            }
        }
    }

    mutable std::mutex mutex_;
    napi_threadsafe_function threadsafe_function_ = nullptr;
    bool dispatch_scheduled_ = false;
    std::atomic<uint32_t> generation_{0};
    BoundedEngineEventQueue queue_;
};

class PlatformRequestDispatcher
{
  public:
    explicit PlatformRequestDispatcher(PlatformRequestBroker *broker) : broker_(broker) {}

    napi_status Register(napi_env env, napi_value handler)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (threadsafe_function_ != nullptr)
        {
            return napi_invalid_arg;
        }
        napi_value name = nullptr;
        if (napi_create_string_utf8(env, "TailscaleHarmonyPlatformRequests", NAPI_AUTO_LENGTH,
                                    &name) != napi_ok)
        {
            return napi_generic_failure;
        }
        napi_threadsafe_function created = nullptr;
        const napi_status status = napi_create_threadsafe_function(
            env, handler, nullptr, name, kPlatformRequestMaximumPending, 1, nullptr, nullptr, this,
            CallJavaScript, &created);
        if (status != napi_ok)
        {
            return status;
        }
        if (napi_unref_threadsafe_function(env, created) != napi_ok)
        {
            (void)napi_release_threadsafe_function(created, napi_tsfn_abort);
            return napi_generic_failure;
        }
        threadsafe_function_ = created;
        return napi_ok;
    }

    bool Registered() const
    {
        std::lock_guard<std::mutex> lock(mutex_);
        return threadsafe_function_ != nullptr;
    }

    bool Dispatch(const std::shared_ptr<PlatformRequest> &request)
    {
        auto *copy = new (std::nothrow) std::shared_ptr<PlatformRequest>(request);
        if (copy == nullptr)
        {
            return false;
        }
        napi_status status = napi_closing;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (threadsafe_function_ != nullptr)
            {
                status = napi_call_threadsafe_function(threadsafe_function_, copy,
                                                       napi_tsfn_nonblocking);
            }
        }
        if (status != napi_ok)
        {
            delete copy;
            return false;
        }
        return true;
    }

    void Shutdown()
    {
        napi_threadsafe_function old = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            old = threadsafe_function_;
            threadsafe_function_ = nullptr;
        }
        if (old != nullptr)
        {
            (void)napi_release_threadsafe_function(old, napi_tsfn_abort);
        }
    }

  private:
    static const char *TypeName(PlatformRequestType type)
    {
        switch (type)
        {
        case PlatformRequestType::ProtectSocket:
            return "protectSocket";
        case PlatformRequestType::VpnReconfigure:
            return "vpnReconfigure";
        case PlatformRequestType::SecureStoreSet:
            return "secureStoreSet";
        case PlatformRequestType::SecureStoreGet:
            return "secureStoreGet";
        case PlatformRequestType::SecureStoreDelete:
            return "secureStoreDelete";
        default:
            return "unknown";
        }
    }

    static void CallJavaScript(napi_env env, napi_value callback, void *context, void *data)
    {
        auto *dispatcher = static_cast<PlatformRequestDispatcher *>(context);
        std::unique_ptr<std::shared_ptr<PlatformRequest>> holder(
            static_cast<std::shared_ptr<PlatformRequest> *>(data));
        if (dispatcher == nullptr || holder == nullptr || !*holder || env == nullptr ||
            callback == nullptr)
        {
            return;
        }
        const std::shared_ptr<PlatformRequest> &request = *holder;
        if (dispatcher->broker_ == nullptr || !dispatcher->broker_->IsPending(request->id))
        {
            return;
        }

        napi_value object = nullptr;
        const std::string id = RequestIdText(request->id);
        bool complete = napi_create_object(env, &object) == napi_ok && !id.empty() &&
                        SetNamedString(env, object, "id", id) &&
                        SetNamedUint32(env, object, "generation", request->generation) &&
                        SetNamedString(env, object, "type", TypeName(request->type));
        switch (request->type)
        {
        case PlatformRequestType::ProtectSocket:
            complete = complete && SetNamedInt32(env, object, "socketFd", request->socket_fd);
            break;
        case PlatformRequestType::VpnReconfigure:
            complete = complete && SetNamedBytes(env, object, "routerConfig", request->primary) &&
                       SetNamedBytes(env, object, "dnsConfig", request->secondary);
            break;
        case PlatformRequestType::SecureStoreSet:
            complete = complete && SetNamedString(env, object, "key", request->key) &&
                       SetNamedBytes(env, object, "value", request->primary);
            break;
        case PlatformRequestType::SecureStoreGet:
        case PlatformRequestType::SecureStoreDelete:
            complete = complete && SetNamedString(env, object, "key", request->key);
            break;
        }
        if (!complete)
        {
            (void)dispatcher->broker_->Complete(request->id, kResultSystemError, {});
            return;
        }

        napi_value receiver = nullptr;
        napi_value ignored = nullptr;
        if (napi_get_undefined(env, &receiver) != napi_ok ||
            napi_call_function(env, receiver, callback, 1, &object, &ignored) != napi_ok)
        {
            napi_value exception = nullptr;
            (void)napi_get_and_clear_last_exception(env, &exception);
            (void)dispatcher->broker_->Complete(request->id, kResultSystemError, {});
        }
    }

    PlatformRequestBroker *broker_ = nullptr;
    mutable std::mutex mutex_;
    napi_threadsafe_function threadsafe_function_ = nullptr;
};

enum class EngineOperation
{
    Create,
    Start,
    SetPlatformReady,
    AttachTun,
    DetachTun,
    LocalApi,
    WatchNotifications,
    NetworkChanged,
    Stop,
    Destroy,
};

struct AsyncEngineContext
{
    EngineBridgeEnvironment *environment = nullptr;
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    EngineOperation operation = EngineOperation::Create;
    uint32_t generation = 0;
    std::string state_directory;
    ts_engine_role runtime_role = TS_ENGINE_ROLE_VPN;
    bool boolean_value = false;
    int32_t descriptor = -1;
    uint32_t mtu = 0;
    std::string method;
    std::string path;
    std::vector<uint8_t> body;
    uint32_t timeout_ms = 0;

    int32_t result_code = kResultSystemError;
    std::string detail;
    uint32_t created_generation = 0;
    int32_t status_code = 0;
    std::string content_type;
    std::vector<uint8_t> response_body;
};

class EngineBridge
{
  public:
    EngineBridge() : platform_dispatcher_(&broker_)
    {
        broker_.SetDispatcher([this](const std::shared_ptr<PlatformRequest> &request)
                              { return platform_dispatcher_.Dispatch(request); });
    }

    bool BindEnvironment(EngineBridgeEnvironment *environment)
    {
        if (environment == nullptr || environment->cleanup_started.load(std::memory_order_acquire))
        {
            return false;
        }
        std::lock_guard<std::mutex> lock(owner_mutex_);
        if (owner_ == nullptr)
        {
            owner_ = environment;
        }
        return owner_ == environment;
    }

    bool CanRegisterHandlers() const
    {
        return active_generation_.load(std::memory_order_acquire) == 0;
    }

    napi_status RegisterEventHandler(EngineBridgeEnvironment *environment, napi_value handler)
    {
        if (!BindEnvironment(environment) || !CanRegisterHandlers())
        {
            return napi_invalid_arg;
        }
        return event_dispatcher_.Register(environment->env, handler);
    }

    napi_status RegisterPlatformHandler(EngineBridgeEnvironment *environment, napi_value handler)
    {
        if (!BindEnvironment(environment) || !CanRegisterHandlers())
        {
            return napi_invalid_arg;
        }
        return platform_dispatcher_.Register(environment->env, handler);
    }

    bool CompletePlatformRequest(uint64_t id, int32_t result_code, std::vector<uint8_t> value)
    {
        return broker_.Complete(id, result_code, std::move(value));
    }

    void Execute(AsyncEngineContext *context)
    {
        if (context == nullptr)
        {
            return;
        }
        if (context->environment == nullptr ||
            context->environment->cleanup_started.load(std::memory_order_acquire))
        {
            context->result_code = kResultCancelled;
            context->detail = "native environment cleanup has started";
            return;
        }
        std::lock_guard<std::mutex> operation_lock(operation_mutex_);
        if (!OwnerMatches(context->environment))
        {
            context->result_code = kResultInvalidState;
            context->detail = "another ArkTS environment owns the engine";
            return;
        }

#if !defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
        context->result_code = TS_RESULT_NOT_SUPPORTED;
        context->detail = "the native module was not built in explicit Tailscale mode";
        return;
#else
        ExecuteTailscale(context);
#endif
    }

    void Cleanup(EngineBridgeEnvironment *environment) noexcept
    {
        try
        {
            if (environment == nullptr || !OwnerMatches(environment))
            {
                return;
            }
            platform_ready_.store(false, std::memory_order_release);
            broker_.SetAccepting(active_generation_.load(std::memory_order_acquire), false);
            broker_.CancelAll(kResultCancelled);
            std::lock_guard<std::mutex> operation_lock(operation_mutex_);
            if (!OwnerMatches(environment))
            {
                return;
            }
#if defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
            if (engine_ != nullptr)
            {
                (void)ts_engine_stop(engine_);
                (void)ts_engine_destroy(&engine_);
            }
#endif
            running_.store(false, std::memory_order_release);
            active_generation_.store(0, std::memory_order_release);
            event_dispatcher_.SetGeneration(0);
            ReleaseSecureAllocations();
            platform_dispatcher_.Shutdown();
            event_dispatcher_.Shutdown();
            {
                std::lock_guard<std::mutex> owner_lock(owner_mutex_);
                if (owner_ == environment)
                {
                    owner_ = nullptr;
                }
            }
        }
        catch (...)
        {
            // Environment cleanup is a noexcept foreign boundary.
        }
    }

  private:
    bool OwnerMatches(EngineBridgeEnvironment *environment) const
    {
        std::lock_guard<std::mutex> lock(owner_mutex_);
        return owner_ == environment;
    }

#if defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
    bool RequireGeneration(uint32_t requested, AsyncEngineContext *context) const
    {
        const uint32_t active = active_generation_.load(std::memory_order_acquire);
        if (engine_ == nullptr || requested == 0 || requested != active)
        {
            context->result_code = kResultInvalidState;
            context->detail = "engine generation is stale or destroyed";
            return false;
        }
        return true;
    }

    static void LogCallback(void *opaque, ts_log_level level, const char *message,
                            size_t message_length)
    {
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            if (bridge == nullptr || message == nullptr || message_length == 0)
            {
                return;
            }
            const size_t copied = std::min(message_length, kMaximumLogLength);
            EngineEvent event;
            event.generation = bridge->active_generation_.load(std::memory_order_acquire);
            event.type = EngineEventType::Log;
            event.log_level = level;
            event.message.assign(message, copied);
            bridge->event_dispatcher_.Enqueue(std::move(event));
        }
        catch (...)
        {
            // Logging is best-effort and must not unwind through the Go ABI.
        }
    }

    static void StateChangedCallback(void *opaque, const uint8_t *json, size_t json_length)
    {
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            if (bridge == nullptr || json == nullptr || json_length == 0 ||
                json_length > kMaximumStateEventLength)
            {
                return;
            }
            std::vector<uint8_t> payload(json, json + json_length);
            EngineEvent event;
            if (!BuildNormalizedNotificationEvent(
                    bridge->active_generation_.load(std::memory_order_acquire),
                    std::move(payload), event))
            {
                return;
            }
            bridge->event_dispatcher_.Enqueue(std::move(event));
        }
        catch (...)
        {
            // State delivery is bounded and must not unwind through the Go ABI.
        }
    }

    PlatformReply MakePlatformRequest(PlatformRequestType type, int socket_fd, std::string key,
                                      std::vector<uint8_t> primary, std::vector<uint8_t> secondary)
    {
        const uint32_t generation = active_generation_.load(std::memory_order_acquire);
        if (!platform_ready_.load(std::memory_order_acquire))
        {
            return {kResultPlatformNotReady, {}};
        }
        return broker_.Request(generation, type, socket_fd, std::move(key), std::move(primary),
                               std::move(secondary), kPlatformRequestTimeout);
    }

    static ts_result ProtectSocketCallback(void *opaque, int socket_fd)
    {
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            if (bridge == nullptr)
            {
                return TS_RESULT_PLATFORM_NOT_READY;
            }
            return bridge
                ->MakePlatformRequest(PlatformRequestType::ProtectSocket, socket_fd, {}, {}, {})
                .result_code;
        }
        catch (const std::bad_alloc &)
        {
            return TS_RESULT_OUT_OF_MEMORY;
        }
        catch (...)
        {
            return TS_RESULT_SYSTEM_ERROR;
        }
    }

    static ts_result ReconfigureCallback(void *opaque, const uint8_t *router_config,
                                         size_t router_length, const uint8_t *dns_config,
                                         size_t dns_length)
    {
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            if (bridge == nullptr || router_length > kPlatformRequestMaximumBytes ||
                dns_length > kPlatformRequestMaximumBytes - router_length ||
                (router_length != 0 && router_config == nullptr) ||
                (dns_length != 0 && dns_config == nullptr))
            {
                return TS_RESULT_LIMIT_EXCEEDED;
            }
            std::vector<uint8_t> router;
            std::vector<uint8_t> dns;
            if (router_length != 0)
            {
                router.assign(router_config, router_config + router_length);
            }
            if (dns_length != 0)
            {
                dns.assign(dns_config, dns_config + dns_length);
            }
            return bridge
                ->MakePlatformRequest(PlatformRequestType::VpnReconfigure, -1, {},
                                      std::move(router), std::move(dns))
                .result_code;
        }
        catch (const std::bad_alloc &)
        {
            return TS_RESULT_OUT_OF_MEMORY;
        }
        catch (...)
        {
            return TS_RESULT_SYSTEM_ERROR;
        }
    }

    static bool CopyKey(const char *key, std::string *copied)
    {
        if (key == nullptr || copied == nullptr)
        {
            return false;
        }
        const size_t length = strnlen(key, kMaximumStateDirectoryLength + 1U);
        if (length == 0 || length > kMaximumStateDirectoryLength)
        {
            return false;
        }
        copied->assign(key, length);
        return true;
    }

    static ts_result SecureStoreSetCallback(void *opaque, const char *key, const uint8_t *value,
                                            size_t value_length)
    {
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            std::string key_copy;
            if (bridge == nullptr || !CopyKey(key, &key_copy) ||
                value_length > kPlatformRequestMaximumBytes ||
                (value_length != 0 && value == nullptr))
            {
                return TS_RESULT_INVALID_ARGUMENT;
            }
            std::vector<uint8_t> value_copy;
            if (value_length != 0)
            {
                value_copy.assign(value, value + value_length);
            }
            return bridge
                ->MakePlatformRequest(PlatformRequestType::SecureStoreSet, -1, std::move(key_copy),
                                      std::move(value_copy), {})
                .result_code;
        }
        catch (const std::bad_alloc &)
        {
            return TS_RESULT_OUT_OF_MEMORY;
        }
        catch (...)
        {
            return TS_RESULT_SECURE_STORE_ERROR;
        }
    }

    static ts_result SecureStoreGetCallback(void *opaque, const char *key, uint8_t **value,
                                            size_t *value_length)
    {
        if (value != nullptr)
        {
            *value = nullptr;
        }
        if (value_length != nullptr)
        {
            *value_length = 0;
        }
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            std::string key_copy;
            if (bridge == nullptr || value == nullptr || value_length == nullptr ||
                !CopyKey(key, &key_copy))
            {
                return TS_RESULT_INVALID_ARGUMENT;
            }
            PlatformReply reply = bridge->MakePlatformRequest(PlatformRequestType::SecureStoreGet,
                                                              -1, std::move(key_copy), {}, {});
            if (reply.result_code != TS_RESULT_OK)
            {
                return reply.result_code;
            }
            if (reply.value.size() > kPlatformRequestMaximumBytes)
            {
                return TS_RESULT_LIMIT_EXCEEDED;
            }
            const size_t allocation_size = std::max<size_t>(reply.value.size(), 1U);
            void *allocated = std::malloc(allocation_size);
            if (allocated == nullptr)
            {
                return TS_RESULT_OUT_OF_MEMORY;
            }
            if (!reply.value.empty())
            {
                std::memcpy(allocated, reply.value.data(), reply.value.size());
            }
            try
            {
                std::lock_guard<std::mutex> lock(bridge->allocation_mutex_);
                bridge->secure_allocations_.insert(allocated);
            }
            catch (...)
            {
                std::free(allocated);
                throw;
            }
            *value = static_cast<uint8_t *>(allocated);
            *value_length = reply.value.size();
            return TS_RESULT_OK;
        }
        catch (const std::bad_alloc &)
        {
            return TS_RESULT_OUT_OF_MEMORY;
        }
        catch (...)
        {
            return TS_RESULT_SECURE_STORE_ERROR;
        }
    }

    static void SecureStoreFreeCallback(void *opaque, void *value, size_t value_length)
    {
        (void)value_length;
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            if (bridge == nullptr || value == nullptr)
            {
                return;
            }
            bool owned = false;
            {
                std::lock_guard<std::mutex> lock(bridge->allocation_mutex_);
                const auto found = bridge->secure_allocations_.find(value);
                if (found != bridge->secure_allocations_.end())
                {
                    bridge->secure_allocations_.erase(found);
                    owned = true;
                }
            }
            if (owned)
            {
                std::free(value);
            }
        }
        catch (...)
        {
            // Never unwind through the Go ABI. Retaining an allocation after
            // a lock failure is safer than a possible double free.
        }
    }

    static ts_result SecureStoreDeleteCallback(void *opaque, const char *key)
    {
        try
        {
            auto *bridge = static_cast<EngineBridge *>(opaque);
            std::string key_copy;
            if (bridge == nullptr || !CopyKey(key, &key_copy))
            {
                return TS_RESULT_INVALID_ARGUMENT;
            }
            return bridge
                ->MakePlatformRequest(PlatformRequestType::SecureStoreDelete, -1,
                                      std::move(key_copy), {}, {})
                .result_code;
        }
        catch (const std::bad_alloc &)
        {
            return TS_RESULT_OUT_OF_MEMORY;
        }
        catch (...)
        {
            return TS_RESULT_SECURE_STORE_ERROR;
        }
    }

    void ExecuteTailscale(AsyncEngineContext *context)
    {
        switch (context->operation)
        {
        case EngineOperation::Create:
            ExecuteCreate(context);
            break;
        case EngineOperation::Start:
            if (RequireGeneration(context->generation, context))
            {
                context->result_code = ts_engine_start(engine_);
                if (context->result_code == TS_RESULT_OK)
                {
                    running_.store(true, std::memory_order_release);
                }
            }
            break;
        case EngineOperation::SetPlatformReady:
            ExecuteSetPlatformReady(context);
            break;
        case EngineOperation::AttachTun:
            if (RequireGeneration(context->generation, context))
            {
                context->result_code =
                    ts_engine_attach_tun(engine_, context->descriptor, context->mtu);
            }
            break;
        case EngineOperation::DetachTun:
            if (RequireGeneration(context->generation, context))
            {
                context->result_code = ts_engine_detach_tun(engine_);
            }
            break;
        case EngineOperation::LocalApi:
            ExecuteLocalApi(context);
            break;
        case EngineOperation::WatchNotifications:
            if (RequireGeneration(context->generation, context))
            {
                if (context->boolean_value && !event_dispatcher_.Registered())
                {
                    context->result_code = kResultPlatformNotReady;
                    context->detail =
                        "registerEngineEventHandler must precede notification watching";
                }
                else
                {
                    context->result_code =
                        ts_engine_watch_notifications(engine_, context->boolean_value ? 1 : 0);
                }
            }
            break;
        case EngineOperation::NetworkChanged:
            if (RequireGeneration(context->generation, context))
            {
                context->result_code = ts_engine_network_changed_v2(
                    engine_,
                    context->body.empty() ? nullptr : context->body.data(),
                    context->body.size());
            }
            break;
        case EngineOperation::Stop:
            ExecuteStop(context);
            break;
        case EngineOperation::Destroy:
            ExecuteDestroy(context);
            break;
        }
    }

    void ExecuteCreate(AsyncEngineContext *context)
    {
        if (engine_ != nullptr || active_generation_.load(std::memory_order_acquire) != 0)
        {
            context->result_code = kResultInvalidState;
            context->detail = "an engine generation already exists";
            return;
        }
        if (!platform_dispatcher_.Registered())
        {
            context->result_code = kResultPlatformNotReady;
            context->detail = "registerPlatformRequestHandler must be called before create";
            return;
        }
        uint32_t generation = next_generation_++;
        if (generation == 0)
        {
            generation = next_generation_++;
        }
        active_generation_.store(generation, std::memory_order_release);
        event_dispatcher_.SetGeneration(generation);

        ts_platform_callbacks callbacks{};
        callbacks.struct_size = sizeof(callbacks);
        callbacks.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
        callbacks.context = this;
        callbacks.log_message = LogCallback;
        if (context->runtime_role == TS_ENGINE_ROLE_VPN)
        {
            callbacks.protect_socket = ProtectSocketCallback;
            callbacks.request_vpn_reconfigure = ReconfigureCallback;
        }
        callbacks.secure_store_set = SecureStoreSetCallback;
        callbacks.secure_store_get = SecureStoreGetCallback;
        callbacks.secure_store_free = SecureStoreFreeCallback;
        callbacks.state_changed = StateChangedCallback;
        callbacks.secure_store_delete = SecureStoreDeleteCallback;

        ts_engine *created = nullptr;
        context->result_code =
            ts_engine_create_v2(&callbacks, context->state_directory.c_str(),
                                context->runtime_role, &created);
        if (context->result_code != TS_RESULT_OK || created == nullptr)
        {
            if (context->result_code == TS_RESULT_OK)
            {
                context->result_code = kResultSystemError;
                context->detail = "engine returned a null handle after successful create";
            }
            (void)ts_engine_destroy(&created);
            active_generation_.store(0, std::memory_order_release);
            event_dispatcher_.SetGeneration(0);
            return;
        }
        engine_ = created;
        context->created_generation = generation;
    }

    void ExecuteSetPlatformReady(AsyncEngineContext *context)
    {
        if (!RequireGeneration(context->generation, context))
        {
            return;
        }
        if (context->boolean_value)
        {
            if (!platform_dispatcher_.Registered())
            {
                context->result_code = kResultPlatformNotReady;
                context->detail = "no platform request handler is registered";
                return;
            }
            platform_ready_.store(true, std::memory_order_release);
            broker_.SetAccepting(context->generation, true);
            context->result_code = ts_engine_set_platform_ready(engine_, 1);
            if (context->result_code != TS_RESULT_OK)
            {
                platform_ready_.store(false, std::memory_order_release);
                broker_.SetAccepting(context->generation, false);
            }
            return;
        }

        platform_ready_.store(false, std::memory_order_release);
        broker_.SetAccepting(context->generation, false);
        context->result_code = ts_engine_set_platform_ready(engine_, 0);
    }

    void ExecuteLocalApi(AsyncEngineContext *context)
    {
        if (!RequireGeneration(context->generation, context))
        {
            return;
        }
        ts_localapi_request request{};
        request.struct_size = sizeof(request);
        request.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
        request.method = context->method.data();
        request.method_length = context->method.size();
        request.path = context->path.data();
        request.path_length = context->path.size();
        request.body = context->body.empty() ? nullptr : context->body.data();
        request.body_length = context->body.size();
        request.timeout_ms = context->timeout_ms;

        ts_localapi_response response{};
        response.struct_size = sizeof(response);
        response.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
        context->result_code = ts_engine_localapi_v1(engine_, &request, &response);
        if (context->result_code == TS_RESULT_OK)
        {
            if (response.response_body_length > TS_LOCALAPI_MAX_RESPONSE_LENGTH ||
                (response.response_body_length != 0 && response.response_body == nullptr))
            {
                context->result_code = kResultLimitExceeded;
                context->detail = "LocalAPI response violated the native size contract";
            }
            else
            {
                context->status_code = response.status_code;
                if (response.response_body_length != 0)
                {
                    context->response_body.assign(response.response_body,
                                                  response.response_body +
                                                      response.response_body_length);
                }
                const size_t content_type_length =
                    strnlen(response.content_type, TS_LOCALAPI_CONTENT_TYPE_CAPACITY);
                context->content_type.assign(response.content_type, content_type_length);
            }
        }
        ts_buffer_free(response.response_body);
        response.response_body = nullptr;
    }

    void ExecuteStop(AsyncEngineContext *context)
    {
        if (!RequireGeneration(context->generation, context))
        {
            return;
        }
        platform_ready_.store(false, std::memory_order_release);
        broker_.SetAccepting(context->generation, false);
        broker_.CancelAll(kResultCancelled);
        context->result_code = ts_engine_stop(engine_);
        if (context->result_code == TS_RESULT_OK)
        {
            running_.store(false, std::memory_order_release);
        }
    }

    void ExecuteDestroy(AsyncEngineContext *context)
    {
        if (!RequireGeneration(context->generation, context))
        {
            return;
        }
        platform_ready_.store(false, std::memory_order_release);
        broker_.SetAccepting(context->generation, false);
        broker_.CancelAll(kResultCancelled);
        context->result_code = ts_engine_destroy(&engine_);
        if (context->result_code == TS_RESULT_OK)
        {
            running_.store(false, std::memory_order_release);
            active_generation_.store(0, std::memory_order_release);
            event_dispatcher_.SetGeneration(0);
            ReleaseSecureAllocations();
        }
    }
#endif // TS_HARMONY_ENGINE_MODE_TAILSCALE

    void ReleaseSecureAllocations()
    {
        std::unordered_set<void *> allocations;
        {
            std::lock_guard<std::mutex> lock(allocation_mutex_);
            allocations.swap(secure_allocations_);
        }
        for (void *allocation : allocations)
        {
            std::free(allocation);
        }
    }

    mutable std::mutex owner_mutex_;
    EngineBridgeEnvironment *owner_ = nullptr;
    std::mutex operation_mutex_;
#if defined(TS_HARMONY_ENGINE_MODE_TAILSCALE)
    ts_engine *engine_ = nullptr;
    uint32_t next_generation_ = 1;
#endif
    std::atomic<uint32_t> active_generation_{0};
    std::atomic<bool> running_{false};
    std::atomic<bool> platform_ready_{false};
    PlatformRequestBroker broker_;
    EngineEventDispatcher event_dispatcher_;
    PlatformRequestDispatcher platform_dispatcher_;
    std::mutex allocation_mutex_;
    std::unordered_set<void *> secure_allocations_;
};

EngineBridge g_engine_bridge;

const char *OperationName(EngineOperation operation)
{
    switch (operation)
    {
    case EngineOperation::Create:
        return "create";
    case EngineOperation::Start:
        return "start";
    case EngineOperation::SetPlatformReady:
        return "setPlatformReady";
    case EngineOperation::AttachTun:
        return "attachTun";
    case EngineOperation::DetachTun:
        return "detachTun";
    case EngineOperation::LocalApi:
        return "localApi";
    case EngineOperation::WatchNotifications:
        return "watchNotifications";
    case EngineOperation::NetworkChanged:
        return "networkChanged";
    case EngineOperation::Stop:
        return "stop";
    case EngineOperation::Destroy:
        return "destroy";
    default:
        return "unknown";
    }
}

void ExecuteEngineOperation(napi_env env, void *data)
{
    (void)env;
    auto *context = static_cast<AsyncEngineContext *>(data);
    try
    {
        g_engine_bridge.Execute(context);
    }
    catch (const std::bad_alloc &)
    {
        if (context != nullptr)
        {
            context->result_code = TS_RESULT_OUT_OF_MEMORY;
        }
    }
    catch (const std::exception &error)
    {
        if (context != nullptr)
        {
            context->result_code = TS_RESULT_SYSTEM_ERROR;
            try
            {
                context->detail = error.what();
            }
            catch (...)
            {
                context->detail.clear();
            }
        }
    }
    catch (...)
    {
        if (context != nullptr)
        {
            context->result_code = TS_RESULT_SYSTEM_ERROR;
        }
    }
}

void CompleteEngineOperationImpl(napi_env env, napi_status status, void *data)
{
    auto *context = static_cast<AsyncEngineContext *>(data);
    if (context == nullptr)
    {
        return;
    }
    const std::string operation = OperationName(context->operation);
    if (status == napi_ok && context->result_code == kResultOk)
    {
        napi_value result = nullptr;
        bool created = false;
        switch (context->operation)
        {
        case EngineOperation::Create:
            created = napi_create_uint32(env, context->created_generation, &result) == napi_ok;
            break;
        case EngineOperation::LocalApi:
            created = napi_create_object(env, &result) == napi_ok &&
                      SetNamedInt32(env, result, "statusCode", context->status_code) &&
                      SetNamedString(env, result, "contentType", context->content_type) &&
                      SetNamedBytes(env, result, "body", context->response_body);
            break;
        default:
            created = napi_get_undefined(env, &result) == napi_ok;
            break;
        }
        if (created)
        {
            (void)napi_resolve_deferred(env, context->deferred, result);
        }
        else
        {
            napi_value error =
                CreateEngineError(env, operation, kResultSystemError, context->generation,
                                  "could not create the ArkTS operation result");
            if (error != nullptr)
            {
                (void)napi_reject_deferred(env, context->deferred, error);
            }
        }
    }
    else
    {
        int32_t result_code = context->result_code;
        if (status != napi_ok && result_code == kResultOk)
        {
            result_code = kResultCancelled;
        }
        napi_value error =
            CreateEngineError(env, operation, result_code, context->generation, context->detail);
        if (error != nullptr)
        {
            (void)napi_reject_deferred(env, context->deferred, error);
        }
    }

    (void)napi_delete_async_work(env, context->work);
    ReleaseEnvironment(context->environment);
    delete context;
}

void CompleteEngineOperation(napi_env env, napi_status status, void *data)
{
    auto *context = static_cast<AsyncEngineContext *>(data);
    try
    {
        CompleteEngineOperationImpl(env, status, data);
    }
    catch (...)
    {
        if (context != nullptr)
        {
            (void)napi_delete_async_work(env, context->work);
            ReleaseEnvironment(context->environment);
            delete context;
        }
    }
}

napi_value QueueEngineOperation(napi_env env, EngineBridgeEnvironment *environment,
                                AsyncEngineContext *context)
{
    if (environment == nullptr || context == nullptr ||
        environment->cleanup_started.load(std::memory_order_acquire))
    {
        delete context;
        return ThrowNativeError(env, "ERR_TS_ENGINE_INVALID_STATE",
                                "native engine environment is unavailable");
    }
    if (!g_engine_bridge.BindEnvironment(environment))
    {
        delete context;
        return ThrowNativeError(env, "ERR_TS_ENGINE_INVALID_STATE",
                                "another ArkTS environment owns the native engine");
    }

    context->environment = environment;
    RetainEnvironment(environment);
    napi_value promise = nullptr;
    napi_value resource_name = nullptr;
    const std::string name =
        std::string("TailscaleHarmonyEngine.") + OperationName(context->operation);
    if (napi_create_promise(env, &context->deferred, &promise) != napi_ok ||
        napi_create_string_utf8(env, name.c_str(), name.size(), &resource_name) != napi_ok ||
        napi_create_async_work(env, nullptr, resource_name, ExecuteEngineOperation,
                               CompleteEngineOperation, context, &context->work) != napi_ok ||
        napi_queue_async_work(env, context->work) != napi_ok)
    {
        if (context->work != nullptr)
        {
            (void)napi_delete_async_work(env, context->work);
        }
        ReleaseEnvironment(environment);
        delete context;
        return ThrowNativeError(env, "ERR_TS_ENGINE_NAPI",
                                "could not queue the native engine operation");
    }
    return promise;
}

bool ReadCallbackArguments(napi_env env, napi_callback_info info, size_t maximum, size_t *count,
                           napi_value *arguments, EngineBridgeEnvironment **environment)
{
    void *data = nullptr;
    *count = maximum;
    if (napi_get_cb_info(env, info, count, arguments, nullptr, &data) != napi_ok)
    {
        return false;
    }
    *environment = static_cast<EngineBridgeEnvironment *>(data);
    return *environment != nullptr &&
           !(*environment)->cleanup_started.load(std::memory_order_acquire);
}

napi_value EngineCreate(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value arguments[2] = {nullptr, nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    if (!ReadCallbackArguments(env, info, 2, &count, arguments, &environment) ||
        (count != 1 && count != 2))
    {
        return ThrowTypeError(
            env, "engineCreate requires a state-directory string and optional runtime role");
    }
    auto *context = new (std::nothrow) AsyncEngineContext();
    if (context == nullptr)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_OUT_OF_MEMORY",
                                "could not allocate create operation");
    }
    context->operation = EngineOperation::Create;
    if (!ReadString(env, arguments[0], kMaximumStateDirectoryLength, &context->state_directory))
    {
        delete context;
        return ThrowTypeError(env, "stateDirectory must be a bounded string without NUL bytes");
    }
    int32_t runtime_role = TS_ENGINE_ROLE_VPN;
    if (count == 2 &&
        !ReadInt32(env, arguments[1], TS_ENGINE_ROLE_AUTHENTICATION,
                   TS_ENGINE_ROLE_VPN, &runtime_role))
    {
        delete context;
        return ThrowTypeError(
            env, "runtimeRole must be Authentication (1) or Vpn (2)");
    }
    context->runtime_role = static_cast<ts_engine_role>(runtime_role);
    return QueueEngineOperation(env, environment, context);
}

napi_value QueueGenerationOnlyOperation(napi_env env, napi_callback_info info,
                                        EngineOperation operation)
{
    size_t count = 1;
    napi_value arguments[1] = {nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    uint32_t generation = 0;
    if (!ReadCallbackArguments(env, info, 1, &count, arguments, &environment) || count != 1 ||
        !ReadUint32(env, arguments[0], 1, std::numeric_limits<uint32_t>::max(), &generation))
    {
        return ThrowTypeError(env, "operation requires one positive engine generation");
    }
    auto *context = new (std::nothrow) AsyncEngineContext();
    if (context == nullptr)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_OUT_OF_MEMORY",
                                "could not allocate native engine operation");
    }
    context->operation = operation;
    context->generation = generation;
    return QueueEngineOperation(env, environment, context);
}

napi_value EngineStart(napi_env env, napi_callback_info info)
{
    return QueueGenerationOnlyOperation(env, info, EngineOperation::Start);
}

napi_value EngineDetachTun(napi_env env, napi_callback_info info)
{
    return QueueGenerationOnlyOperation(env, info, EngineOperation::DetachTun);
}

napi_value EngineNetworkChanged(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value arguments[2] = {nullptr, nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    uint32_t generation = 0;
    auto *context = new (std::nothrow) AsyncEngineContext();
    if (context == nullptr)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_OUT_OF_MEMORY",
                                "could not allocate network-change operation");
    }
    context->operation = EngineOperation::NetworkChanged;
    if (!ReadCallbackArguments(env, info, 2, &count, arguments, &environment) || count != 2 ||
        !ReadUint32(env, arguments[0], 1, std::numeric_limits<uint32_t>::max(), &generation) ||
        !ReadUint8Array(env, arguments[1], TS_PHYSICAL_NETWORK_MAX_SNAPSHOT_LENGTH,
                        &context->body) ||
        context->body.empty())
    {
        delete context;
        return ThrowTypeError(
            env, "engineNetworkChanged requires generation and a bounded snapshot Uint8Array");
    }
    context->generation = generation;
    return QueueEngineOperation(env, environment, context);
}

napi_value EngineStop(napi_env env, napi_callback_info info)
{
    return QueueGenerationOnlyOperation(env, info, EngineOperation::Stop);
}

napi_value EngineDestroy(napi_env env, napi_callback_info info)
{
    return QueueGenerationOnlyOperation(env, info, EngineOperation::Destroy);
}

napi_value QueueBooleanOperation(napi_env env, napi_callback_info info, EngineOperation operation)
{
    size_t count = 2;
    napi_value arguments[2] = {nullptr, nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    uint32_t generation = 0;
    bool enabled = false;
    if (!ReadCallbackArguments(env, info, 2, &count, arguments, &environment) || count != 2 ||
        !ReadUint32(env, arguments[0], 1, std::numeric_limits<uint32_t>::max(), &generation) ||
        !ReadBoolean(env, arguments[1], &enabled))
    {
        return ThrowTypeError(env, "operation requires a generation and boolean value");
    }
    auto *context = new (std::nothrow) AsyncEngineContext();
    if (context == nullptr)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_OUT_OF_MEMORY",
                                "could not allocate native engine operation");
    }
    context->operation = operation;
    context->generation = generation;
    context->boolean_value = enabled;
    return QueueEngineOperation(env, environment, context);
}

napi_value EngineSetPlatformReady(napi_env env, napi_callback_info info)
{
    return QueueBooleanOperation(env, info, EngineOperation::SetPlatformReady);
}

napi_value EngineWatchNotifications(napi_env env, napi_callback_info info)
{
    return QueueBooleanOperation(env, info, EngineOperation::WatchNotifications);
}

napi_value EngineAttachTun(napi_env env, napi_callback_info info)
{
    size_t count = 3;
    napi_value arguments[3] = {nullptr, nullptr, nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    uint32_t generation = 0;
    int32_t descriptor = -1;
    uint32_t mtu = 0;
    if (!ReadCallbackArguments(env, info, 3, &count, arguments, &environment) || count != 3 ||
        !ReadUint32(env, arguments[0], 1, std::numeric_limits<uint32_t>::max(), &generation) ||
        !ReadInt32(env, arguments[1], 0, std::numeric_limits<int32_t>::max(), &descriptor) ||
        !ReadUint32(env, arguments[2], 576, 65535, &mtu))
    {
        return ThrowTypeError(env, "engineAttachTun requires generation, non-negative descriptor, "
                                   "and MTU 576..65535");
    }
    auto *context = new (std::nothrow) AsyncEngineContext();
    if (context == nullptr)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_OUT_OF_MEMORY",
                                "could not allocate TUN attach operation");
    }
    context->operation = EngineOperation::AttachTun;
    context->generation = generation;
    context->descriptor = descriptor;
    context->mtu = mtu;
    return QueueEngineOperation(env, environment, context);
}

napi_value EngineLocalApi(napi_env env, napi_callback_info info)
{
    size_t count = 5;
    napi_value arguments[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    uint32_t generation = 0;
    uint32_t timeout = 0;
    auto *context = new (std::nothrow) AsyncEngineContext();
    if (context == nullptr)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_OUT_OF_MEMORY",
                                "could not allocate LocalAPI operation");
    }
    context->operation = EngineOperation::LocalApi;
    if (!ReadCallbackArguments(env, info, 5, &count, arguments, &environment) || count != 5 ||
        !ReadUint32(env, arguments[0], 1, std::numeric_limits<uint32_t>::max(), &generation) ||
        !ReadString(env, arguments[1], TS_LOCALAPI_MAX_METHOD_LENGTH, &context->method) ||
        context->method.empty() ||
        !ReadString(env, arguments[2], TS_LOCALAPI_MAX_PATH_LENGTH, &context->path) ||
        context->path.empty() ||
        !ReadUint8Array(env, arguments[3], TS_LOCALAPI_MAX_BODY_LENGTH, &context->body) ||
        !ReadUint32(env, arguments[4], TS_LOCALAPI_MIN_TIMEOUT_MS, TS_LOCALAPI_MAX_TIMEOUT_MS,
                    &timeout))
    {
        delete context;
        return ThrowTypeError(env, "engineLocalApi requires generation, bounded method/path, "
                                   "Uint8Array body, and timeout 100..60000ms");
    }
    context->generation = generation;
    context->timeout_ms = timeout;
    return QueueEngineOperation(env, environment, context);
}

napi_value RegisterEngineEventHandler(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value arguments[1] = {nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    napi_valuetype type = napi_undefined;
    if (!ReadCallbackArguments(env, info, 1, &count, arguments, &environment) || count != 1 ||
        napi_typeof(env, arguments[0], &type) != napi_ok || type != napi_function)
    {
        return ThrowTypeError(env, "registerEngineEventHandler requires one function");
    }
    const napi_status status = g_engine_bridge.RegisterEventHandler(environment, arguments[0]);
    if (status != napi_ok)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_INVALID_STATE",
                                "event handler is already registered or an engine exists");
    }
    napi_value result = nullptr;
    if (napi_get_undefined(env, &result) != napi_ok)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_NAPI",
                                "could not complete event handler registration");
    }
    return result;
}

napi_value RegisterPlatformRequestHandler(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value arguments[1] = {nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    napi_valuetype type = napi_undefined;
    if (!ReadCallbackArguments(env, info, 1, &count, arguments, &environment) || count != 1 ||
        napi_typeof(env, arguments[0], &type) != napi_ok || type != napi_function)
    {
        return ThrowTypeError(env, "registerPlatformRequestHandler requires one function");
    }
    const napi_status status = g_engine_bridge.RegisterPlatformHandler(environment, arguments[0]);
    if (status != napi_ok)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_INVALID_STATE",
                                "platform handler is already registered or an engine exists");
    }
    napi_value result = nullptr;
    if (napi_get_undefined(env, &result) != napi_ok)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_NAPI",
                                "could not complete platform handler registration");
    }
    return result;
}

napi_value CompletePlatformRequest(napi_env env, napi_callback_info info)
{
    size_t count = 3;
    napi_value arguments[3] = {nullptr, nullptr, nullptr};
    EngineBridgeEnvironment *environment = nullptr;
    std::string id_text;
    uint64_t id = 0;
    int32_t result_code = 0;
    std::vector<uint8_t> value;
    if (!ReadCallbackArguments(env, info, 3, &count, arguments, &environment) ||
        (count != 2 && count != 3) || !g_engine_bridge.BindEnvironment(environment) ||
        !ReadString(env, arguments[0], 31, &id_text) || !ParseRequestId(id_text, &id) ||
        !ReadInt32(env, arguments[1], TS_RESULT_OK, TS_RESULT_SECURE_STORE_ERROR, &result_code))
    {
        return ThrowTypeError(env, "completePlatformRequest requires a request ID, result code, "
                                   "and optional Uint8Array value");
    }
    if (count == 3 && !ReadUint8Array(env, arguments[2], kPlatformRequestMaximumBytes, &value))
    {
        return ThrowTypeError(env, "platform response value must be a bounded Uint8Array");
    }
    napi_value result = nullptr;
    if (napi_get_boolean(env,
                         g_engine_bridge.CompletePlatformRequest(id, result_code, std::move(value)),
                         &result) != napi_ok)
    {
        return ThrowNativeError(env, "ERR_TS_ENGINE_NAPI",
                                "could not create platform completion result");
    }
    return result;
}

} // namespace

napi_status DefineEngineBridge(napi_env env, napi_value exports,
                               EngineBridgeEnvironment **out_environment)
{
    if (env == nullptr || exports == nullptr || out_environment == nullptr)
    {
        return napi_invalid_arg;
    }
    *out_environment = nullptr;
    auto *environment = new (std::nothrow) EngineBridgeEnvironment();
    if (environment == nullptr)
    {
        return napi_generic_failure;
    }
    environment->env = env;

    const napi_property_descriptor properties[] = {
        {"engineCreate", nullptr, EngineCreate, nullptr, nullptr, nullptr, napi_default,
         environment},
        {"engineStart", nullptr, EngineStart, nullptr, nullptr, nullptr, napi_default, environment},
        {"engineSetPlatformReady", nullptr, EngineSetPlatformReady, nullptr, nullptr, nullptr,
         napi_default, environment},
        {"engineAttachTun", nullptr, EngineAttachTun, nullptr, nullptr, nullptr, napi_default,
         environment},
        {"engineDetachTun", nullptr, EngineDetachTun, nullptr, nullptr, nullptr, napi_default,
         environment},
        {"engineLocalApi", nullptr, EngineLocalApi, nullptr, nullptr, nullptr, napi_default,
         environment},
        {"engineWatchNotifications", nullptr, EngineWatchNotifications, nullptr, nullptr, nullptr,
         napi_default, environment},
        {"engineNetworkChanged", nullptr, EngineNetworkChanged, nullptr, nullptr, nullptr,
         napi_default, environment},
        {"engineStop", nullptr, EngineStop, nullptr, nullptr, nullptr, napi_default, environment},
        {"engineDestroy", nullptr, EngineDestroy, nullptr, nullptr, nullptr, napi_default,
         environment},
        {"registerEngineEventHandler", nullptr, RegisterEngineEventHandler, nullptr, nullptr,
         nullptr, napi_default, environment},
        {"registerPlatformRequestHandler", nullptr, RegisterPlatformRequestHandler, nullptr,
         nullptr, nullptr, napi_default, environment},
        {"completePlatformRequest", nullptr, CompletePlatformRequest, nullptr, nullptr, nullptr,
         napi_default, environment},
    };
    const napi_status status = napi_define_properties(
        env, exports, sizeof(properties) / sizeof(properties[0]), properties);
    if (status != napi_ok)
    {
        ReleaseEnvironment(environment);
        return status;
    }
    *out_environment = environment;
    return napi_ok;
}

void CleanupEngineBridge(EngineBridgeEnvironment *environment) noexcept
{
    if (environment == nullptr)
    {
        return;
    }
    environment->cleanup_started.store(true, std::memory_order_release);
    g_engine_bridge.Cleanup(environment);
    ReleaseEnvironment(environment);
}

} // namespace tailscale_harmony
