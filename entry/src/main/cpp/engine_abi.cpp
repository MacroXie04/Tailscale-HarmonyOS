/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "engine_abi.h"

#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
#include "probe_abi.h"
#else
#include "tailscale_harmony.h"
#endif

#include <sstream>

namespace tailscale_harmony {

std::string NativeVersion()
{
#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
    const uint32_t version = ts_probe_abi_version();
    const uint32_t major = (version >> 24U) & 0xFFU;
    const uint32_t minor = (version >> 12U) & 0xFFFU;
    const uint32_t patch = version & 0xFFFU;

    std::ostringstream text;
    const char *runtime_version = ts_probe_runtime_version();
    text << "libts_go_probe/"
         << (runtime_version == nullptr ? "unknown" : runtime_version)
         << " (ABI " << major << '.' << minor << '.' << patch << "; GoProbe)";
    return text.str();
#else
    const uint32_t version = ts_abi_version();
    const uint32_t major = (version >> 24U) & 0xFFU;
    const uint32_t minor = (version >> 12U) & 0xFFFU;
    const uint32_t patch = version & 0xFFFU;

    std::ostringstream text;
    text << ts_engine_build_version() << " (ABI " << major << '.' << minor << '.' << patch
         << "; " << ts_engine_mode() << ')';
    return text.str();
#endif
}

std::string EngineMode()
{
#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
    return "GoProbe";
#else
    const char *mode = ts_engine_mode();
    return mode == nullptr ? "Unknown" : mode;
#endif
}

bool NativeSelfTest() noexcept
{
#if defined(TS_HARMONY_ENGINE_MODE_GO_PROBE)
    try {
        if (ts_probe_abi_version() != TS_PROBE_ABI_VERSION_CURRENT) {
            return false;
        }
        ts_probe_callbacks callbacks{};
        callbacks.struct_size = sizeof(callbacks);
        callbacks.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
        ts_probe *probe = nullptr;
        if (ts_probe_create(&callbacks, &probe) != TS_PROBE_OK || probe == nullptr) {
            (void)ts_probe_destroy(&probe);
            return false;
        }
        const bool passed = ts_probe_destroy(&probe) == TS_PROBE_OK && probe == nullptr;
        (void)ts_probe_destroy(&probe);
        return passed;
    } catch (...) {
        return false;
    }
#else
    ts_engine *engine = nullptr;
    uint8_t *response = nullptr;
    size_t response_length = 0;
    int status_code = 0;
    bool passed = false;

    try {
        ts_platform_callbacks callbacks{};
        callbacks.struct_size = sizeof(callbacks);
        callbacks.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;

        if (ts_abi_version() != TS_HARMONY_ABI_VERSION_CURRENT ||
            ts_engine_create(&callbacks, "", &engine) != TS_RESULT_OK || engine == nullptr ||
            ts_engine_start(engine) != TS_RESULT_OK ||
            ts_engine_start(engine) != TS_RESULT_ALREADY_RUNNING) {
            goto cleanup;
        }

        if (ts_engine_localapi(
                engine, "GET", "/localapi/v0/status", nullptr, 0, &response, &response_length,
                &status_code) != TS_RESULT_OK ||
            response == nullptr || response_length == 0 || status_code != 501) {
            goto cleanup;
        }
        ts_buffer_free(response);
        response = nullptr;

        if (ts_engine_stop(engine) != TS_RESULT_OK || ts_engine_stop(engine) != TS_RESULT_OK ||
            ts_engine_destroy(&engine) != TS_RESULT_OK || engine != nullptr ||
            ts_engine_destroy(&engine) != TS_RESULT_OK) {
            goto cleanup;
        }
        passed = true;

    cleanup:
        ts_buffer_free(response);
        (void)ts_engine_destroy(&engine);
        return passed;
    } catch (...) {
        ts_buffer_free(response);
        (void)ts_engine_destroy(&engine);
        return false;
    }
#endif
}

} // namespace tailscale_harmony
