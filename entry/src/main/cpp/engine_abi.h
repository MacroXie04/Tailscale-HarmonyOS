/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TAILSCALE_HARMONY_ENGINE_ABI_WRAPPER_H
#define TAILSCALE_HARMONY_ENGINE_ABI_WRAPPER_H

#include <string>

namespace tailscale_harmony {

std::string NativeVersion();
std::string EngineMode();
bool NativeSelfTest() noexcept;

} // namespace tailscale_harmony

#endif // TAILSCALE_HARMONY_ENGINE_ABI_WRAPPER_H
