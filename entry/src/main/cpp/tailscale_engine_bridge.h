/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TAILSCALE_HARMONY_TAILSCALE_ENGINE_BRIDGE_H
#define TAILSCALE_HARMONY_TAILSCALE_ENGINE_BRIDGE_H

#include <napi/native_api.h>

namespace tailscale_harmony
{

struct EngineBridgeEnvironment;

/*
 * Adds the production engine functions to the module. The returned environment
 * token is owned by the caller and must be passed exactly once to
 * CleanupEngineBridge from the Node-API environment cleanup hook.
 */
napi_status DefineEngineBridge(napi_env env, napi_value exports,
                               EngineBridgeEnvironment **out_environment);

void CleanupEngineBridge(EngineBridgeEnvironment *environment) noexcept;

} // namespace tailscale_harmony

#endif // TAILSCALE_HARMONY_TAILSCALE_ENGINE_BRIDGE_H
