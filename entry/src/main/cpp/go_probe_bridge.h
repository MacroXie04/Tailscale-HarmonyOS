/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TAILSCALE_HARMONY_GO_PROBE_BRIDGE_H
#define TAILSCALE_HARMONY_GO_PROBE_BRIDGE_H

#include <cstdint>
#include <memory>
#include <string>

namespace tailscale_harmony {

struct GoRuntimeInfo {
    bool available = false;
    bool shared_library_loaded = false;
    std::string mode = "Stub";
    uint32_t abi_version = 0;
    std::string go_version;
    std::string target_os;
    std::string target_architecture;
    std::string runtime_indicator;
    std::string build_commit;
    std::string patch_manifest_hash;
};

struct GoProbeStats {
    bool running = false;
    uint64_t calls = 0;
    uint64_t goroutines_started = 0;
    uint64_t goroutines_stopped = 0;
    uint64_t allocations = 0;
    uint64_t gc_cycles = 0;
    uint64_t packets_read = 0;
    uint64_t bytes_read = 0;
    uint64_t ipv4_packets = 0;
    uint64_t ipv6_packets = 0;
    uint64_t malformed_packets = 0;
    int32_t last_error_code = 0;
    std::string last_error;
};

/**
 * Injectable boundary used by DataPathManager.
 *
 * AttachTunFd consumes owned_fd only on success. On failure the caller retains
 * ownership. Implementations must make Stop synchronous and idempotent.
 */
class GoProbeApi {
public:
    virtual ~GoProbeApi() = default;

    virtual GoRuntimeInfo RuntimeInfo() const = 0;
    virtual bool Start(std::string *error) = 0;
    virtual bool AttachTunFd(int owned_fd, std::string *error) = 0;
    virtual bool RunStress(uint64_t iterations, std::string *error) = 0;
    virtual GoProbeStats Stats() const = 0;
    virtual bool Stop(std::string *error) noexcept = 0;
};

std::unique_ptr<GoProbeApi> CreateBuildGoProbeApi();

} // namespace tailscale_harmony

#endif // TAILSCALE_HARMONY_GO_PROBE_BRIDGE_H
