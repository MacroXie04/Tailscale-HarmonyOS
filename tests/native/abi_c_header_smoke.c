/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "tailscale_harmony.h"
#include "probe_abi.h"

uint32_t tailscale_harmony_c_header_smoke(void)
{
    ts_engine *engine = NULL;
    ts_platform_callbacks callbacks = {0};
    callbacks.struct_size = (uint32_t)sizeof(callbacks);
    callbacks.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
    (void)engine;
    ts_result (*create_v2)(
        const ts_platform_callbacks *,
        const char *,
        ts_engine_role,
        ts_engine **) = ts_engine_create_v2;
    ts_result (*network_changed_v1)(ts_engine *) = ts_engine_network_changed;
    ts_result (*network_changed_v2)(
        ts_engine *,
        const uint8_t *,
        size_t) = ts_engine_network_changed_v2;
    (void)network_changed_v1;
    (void)network_changed_v2;
    (void)create_v2;
    ts_probe_callbacks probe_callbacks = {0};
    probe_callbacks.struct_size = (uint32_t)sizeof(probe_callbacks);
    probe_callbacks.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    return callbacks.abi_version ^ probe_callbacks.abi_version;
}
