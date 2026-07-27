/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "engine_abi.h"

#include "tailscale_harmony.h"

#include <sstream>

namespace tailscale_harmony {

std::string NativeVersion()
{
    const uint32_t version = ts_abi_version();
    const uint32_t major = (version >> 24U) & 0xFFU;
    const uint32_t minor = (version >> 12U) & 0xFFFU;
    const uint32_t patch = version & 0xFFFU;

    std::ostringstream text;
    text << ts_engine_build_version() << " (ABI " << major << '.' << minor << '.' << patch
         << "; " << ts_engine_mode() << ')';
    return text.str();
}

std::string EngineMode()
{
    const char *mode = ts_engine_mode();
    return mode == nullptr ? "Unknown" : mode;
}

bool NativeSelfTest() noexcept
{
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
}

} // namespace tailscale_harmony
