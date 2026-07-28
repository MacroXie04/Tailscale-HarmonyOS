/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "go_probe_bridge.h"

#include <array>
#include <cstring>
#include <shared_mutex>
#include <utility>

#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
#include "probe_abi.h"
#endif

#if defined(TS_HARMONY_USE_HILOG)
#include <hilog/log.h>
#endif

namespace tailscale_harmony {
namespace {

#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
constexpr size_t kMaximumDiagnosticLength = 4096;
constexpr uint64_t kMaximumTargetStressIterations = 100000;

std::string BoundedString(const char *value)
{
    if (value == nullptr) {
        return {};
    }
    size_t length = 0;
    while (length < kMaximumDiagnosticLength && value[length] != '\0') {
        ++length;
    }
    return std::string(value, length);
}
#endif

class UnavailableGoProbeApi final : public GoProbeApi {
public:
    GoRuntimeInfo RuntimeInfo() const override
    {
        GoRuntimeInfo info;
        info.mode = "Stub";
        return info;
    }

    bool Start(std::string *error) override
    {
        if (error != nullptr) {
            *error = "GoProbe is unavailable in this Stub build";
        }
        return false;
    }

    bool AttachTunFd(int, std::string *error) override
    {
        return Start(error);
    }

    bool RunStress(uint64_t, std::string *error) override
    {
        return Start(error);
    }

    GoProbeStats Stats() const override
    {
        GoProbeStats stats;
        stats.last_error = "GoProbe is unavailable in this Stub build";
        return stats;
    }

    bool Stop(std::string *error) noexcept override
    {
        if (error != nullptr) {
            error->clear();
        }
        return true;
    }
};

#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)

std::string ResultMessage(ts_probe_result result)
{
    const char *message = ts_probe_result_string(result);
    return message == nullptr ? "unknown GoProbe error" : BoundedString(message);
}

void ProbeLogCallback(
    void *, int32_t level, const char *message, size_t message_length) noexcept
{
    try {
        if (message == nullptr || message_length == 0) {
            return;
        }
        const size_t bounded =
            message_length < kMaximumDiagnosticLength ? message_length : kMaximumDiagnosticLength;
#if defined(TS_HARMONY_USE_HILOG)
        const std::string text(message, bounded);
        const LogLevel log_level =
            level >= 3 ? LOG_ERROR : (level == 2 ? LOG_WARN : LOG_INFO);
        OH_LOG_Print(
            LOG_APP, log_level, 0x0000, "TailnetGoProbe", "%{public}s", text.c_str());
#else
        (void)level;
        (void)bounded;
#endif
    } catch (...) {
        // A C callback must never unwind into Go.
    }
}

int32_t ProbeProtectSocketCallback(void *, int) noexcept
{
    // P1 does not open network sockets. A future engine must route this through
    // VpnConnection.protect and may not continue when protection fails.
    return TS_PROBE_NOT_SUPPORTED;
}

void ProbeStateCallback(void *, const uint8_t *, size_t) noexcept
{
    // State callbacks deliberately remain native-only. Ordinary Node-API must
    // never be called from a Go-created thread.
}

class LinkedGoProbeApi final : public GoProbeApi {
public:
    ~LinkedGoProbeApi() override
    {
        std::string ignored;
        (void)Stop(&ignored);
    }

    GoRuntimeInfo RuntimeInfo() const override
    {
        std::shared_lock<std::shared_mutex> lock(mutex_);
        GoRuntimeInfo info;
        info.mode = "GoProbe";
        info.shared_library_loaded = true;
        info.abi_version = ts_probe_abi_version();
        info.available = info.abi_version == TS_PROBE_ABI_VERSION_CURRENT;
        info.go_version = BoundedString(ts_probe_runtime_version());
        info.target_os = BoundedString(ts_probe_target_os());
        info.target_architecture = BoundedString(ts_probe_target_architecture());
        info.runtime_indicator = BoundedString(ts_probe_runtime_indicator());
        info.build_commit = BoundedString(ts_probe_build_commit());
        info.patch_manifest_hash = BoundedString(ts_probe_patch_manifest_hash());
        return info;
    }

    bool Start(std::string *error) override
    {
        std::unique_lock<std::shared_mutex> lock(mutex_);
        if (probe_ != nullptr) {
            if (error != nullptr) {
                *error = "GoProbe is already running";
            }
            return false;
        }
        if (ts_probe_abi_version() != TS_PROBE_ABI_VERSION_CURRENT) {
            if (error != nullptr) {
                *error = "GoProbe ABI version does not match the native bridge";
            }
            return false;
        }

        ts_probe_callbacks callbacks{};
        callbacks.struct_size = sizeof(callbacks);
        callbacks.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
        callbacks.context = nullptr;
        callbacks.log_message = ProbeLogCallback;
        callbacks.protect_socket = ProbeProtectSocketCallback;
        callbacks.state_changed = ProbeStateCallback;

        ts_probe *created = nullptr;
        ts_probe_result result = ts_probe_create(&callbacks, &created);
        if (result != TS_PROBE_OK || created == nullptr) {
            if (error != nullptr) {
                *error = "could not create GoProbe: " + ResultMessage(result);
            }
            (void)ts_probe_destroy(&created);
            return false;
        }

        result = ts_probe_start(created);
        if (result != TS_PROBE_OK) {
            if (error != nullptr) {
                *error = "could not start GoProbe: " + ResultMessage(result);
            }
            (void)ts_probe_destroy(&created);
            return false;
        }
        probe_ = created;
        if (error != nullptr) {
            error->clear();
        }
        return true;
    }

    bool AttachTunFd(int owned_fd, std::string *error) override
    {
        std::unique_lock<std::shared_mutex> lock(mutex_);
        if (probe_ == nullptr) {
            if (error != nullptr) {
                *error = "GoProbe has not been started";
            }
            return false;
        }
        const ts_probe_result result = ts_probe_set_tun_fd(probe_, owned_fd);
        if (result != TS_PROBE_OK) {
            if (error != nullptr) {
                *error = "could not attach the TUN descriptor to GoProbe: " +
                    ResultMessage(result);
            }
            return false;
        }
        if (error != nullptr) {
            error->clear();
        }
        return true;
    }

    bool RunStress(uint64_t iterations, std::string *error) override
    {
        std::shared_lock<std::shared_mutex> lock(mutex_);
        if (probe_ == nullptr) {
            if (error != nullptr) {
                *error = "GoProbe has not been started";
            }
            return false;
        }
        if (iterations == 0 || iterations > kMaximumTargetStressIterations) {
            if (error != nullptr) {
                *error = "GoProbe stress iterations are outside the bounded range";
            }
            return false;
        }

        std::array<uint8_t, 8> input{};
        for (uint64_t call = 0; call < iterations; ++call) {
            for (size_t index = 0; index < input.size(); ++index) {
                input[index] =
                    static_cast<uint8_t>((call >> (index * 8U)) & 0xFFU);
            }
            uint8_t *echo_output = nullptr;
            size_t echo_output_length = 0;
            const ts_probe_result echo_result = ts_probe_call(
                probe_, TS_PROBE_OPERATION_ECHO, input.data(), input.size(),
                &echo_output, &echo_output_length);
            const bool echo_matches =
                echo_result == TS_PROBE_OK &&
                echo_output_length == input.size() &&
                echo_output != nullptr &&
                std::memcmp(echo_output, input.data(), input.size()) == 0;
            ts_probe_buffer_free(echo_output);
            if (!echo_matches) {
                if (error != nullptr) {
                    *error = echo_result == TS_PROBE_OK
                        ? "GoProbe ABI echo returned invalid data"
                        : "GoProbe ABI echo failed: " + ResultMessage(echo_result);
                }
                return false;
            }
        }

        for (size_t index = 0; index < input.size(); ++index) {
            input[index] =
                static_cast<uint8_t>((iterations >> (index * 8U)) & 0xFFU);
        }
        uint8_t *output = nullptr;
        size_t output_length = 0;
        const ts_probe_result result = ts_probe_call(
            probe_, TS_PROBE_OPERATION_STRESS, input.data(), input.size(), &output,
            &output_length);
        ts_probe_buffer_free(output);
        if (result != TS_PROBE_OK) {
            if (error != nullptr) {
                *error = "GoProbe stress cycle failed: " + ResultMessage(result);
            }
            return false;
        }
        if (output_length != sizeof(uint64_t)) {
            if (error != nullptr) {
                *error = "GoProbe returned an invalid stress-cycle response";
            }
            return false;
        }
        uint8_t *callback_output = nullptr;
        size_t callback_output_length = 0;
        const ts_probe_result callback_result = ts_probe_call(
            probe_, TS_PROBE_OPERATION_CALLBACK, nullptr, 0, &callback_output,
            &callback_output_length);
        ts_probe_buffer_free(callback_output);
        if (callback_result != TS_PROBE_OK || callback_output_length != 0) {
            if (error != nullptr) {
                *error = callback_result == TS_PROBE_OK
                    ? "GoProbe callback cycle returned unexpected data"
                    : "GoProbe callback cycle failed: " +
                        ResultMessage(callback_result);
            }
            return false;
        }
        if (error != nullptr) {
            error->clear();
        }
        return true;
    }

    GoProbeStats Stats() const override
    {
        std::shared_lock<std::shared_mutex> lock(mutex_);
        GoProbeStats result;
        if (probe_ == nullptr) {
            return result;
        }

        ts_probe_stats stats{};
        stats.struct_size = sizeof(stats);
        stats.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
        const ts_probe_result status = ts_probe_get_stats(probe_, &stats);
        if (status != TS_PROBE_OK) {
            result.last_error_code = status;
            result.last_error = ResultMessage(status);
            return result;
        }

        result.running = stats.running != 0;
        result.calls = stats.calls;
        result.goroutines_started = stats.goroutines_started;
        result.goroutines_stopped = stats.goroutines_stopped;
        result.allocations = stats.allocations;
        result.gc_cycles = stats.gc_cycles;
        result.packets_read = stats.packets_read;
        result.bytes_read = stats.bytes_read;
        result.ipv4_packets = stats.ipv4_packets;
        result.ipv6_packets = stats.ipv6_packets;
        result.malformed_packets = stats.malformed_packets;
        result.last_error_code = stats.last_error_code;
        if (stats.last_error_code != 0) {
            result.last_error =
                "GoProbe reported error code " +
                std::to_string(stats.last_error_code);
        }
        return result;
    }

    bool Stop(std::string *error) noexcept override
    {
        try {
            std::unique_lock<std::shared_mutex> lock(mutex_);
            if (probe_ == nullptr) {
                if (error != nullptr) {
                    error->clear();
                }
                return true;
            }

            const ts_probe_result stop_result = ts_probe_stop(probe_);
            if (stop_result != TS_PROBE_OK) {
                if (error != nullptr) {
                    *error = "could not stop GoProbe: " + ResultMessage(stop_result);
                }
                return false;
            }
#if defined(TS_HARMONY_USE_HILOG)
            ts_probe_stats stopped_stats{};
            stopped_stats.struct_size = sizeof(stopped_stats);
            stopped_stats.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
            if (ts_probe_get_stats(probe_, &stopped_stats) == TS_PROBE_OK) {
                OH_LOG_Print(
                    LOG_APP, LOG_INFO, 0x0000, "TailnetGoProbe",
                    "P2_STOP_STATS calls=%{public}llu "
                    "goroutines_started=%{public}llu "
                    "goroutines_stopped=%{public}llu "
                    "gc_cycles=%{public}llu packets=%{public}llu "
                    "bytes=%{public}llu last_error=%{public}d",
                    static_cast<unsigned long long>(stopped_stats.calls),
                    static_cast<unsigned long long>(
                        stopped_stats.goroutines_started),
                    static_cast<unsigned long long>(
                        stopped_stats.goroutines_stopped),
                    static_cast<unsigned long long>(stopped_stats.gc_cycles),
                    static_cast<unsigned long long>(stopped_stats.packets_read),
                    static_cast<unsigned long long>(stopped_stats.bytes_read),
                    stopped_stats.last_error_code);
            }
#endif
            const ts_probe_result destroy_result = ts_probe_destroy(&probe_);
            if (destroy_result != TS_PROBE_OK) {
                if (error != nullptr) {
                    *error = "could not destroy GoProbe: " + ResultMessage(destroy_result);
                }
                return false;
            }
            if (error != nullptr) {
                error->clear();
            }
            return true;
        } catch (...) {
            if (error != nullptr) {
                try {
                    *error = "unexpected exception while stopping GoProbe";
                } catch (...) {
                }
            }
            return false;
        }
    }

private:
    mutable std::shared_mutex mutex_;
    ts_probe *probe_ = nullptr;
};

#endif

} // namespace

std::unique_ptr<GoProbeApi> CreateBuildGoProbeApi()
{
#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
    return std::make_unique<LinkedGoProbeApi>();
#else
    return std::make_unique<UnavailableGoProbeApi>();
#endif
}

} // namespace tailscale_harmony
