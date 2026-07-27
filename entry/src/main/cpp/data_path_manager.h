/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TAILSCALE_HARMONY_DATA_PATH_MANAGER_H
#define TAILSCALE_HARMONY_DATA_PATH_MANAGER_H

#include "go_probe_bridge.h"
#include "tun_worker.h"

#include <memory>
#include <mutex>
#include <string>

namespace tailscale_harmony {

enum class DataPathReaderMode {
    None,
    CppReader,
    GoProbeReader,
};

/**
 * Process-global arbitration for the single TUN queue.
 *
 * A C++ reader and a Go reader can never be active concurrently. Transitional
 * states are private so callers cannot start a second mode while a start/stop
 * operation is outside the manager lock.
 */
class DataPathManager final {
public:
    DataPathManager();
    explicit DataPathManager(std::unique_ptr<GoProbeApi> go_probe);
    ~DataPathManager();

    DataPathManager(const DataPathManager &) = delete;
    DataPathManager &operator=(const DataPathManager &) = delete;

    bool StartCppReader(int tun_fd, int *error_code, std::string *error);
    bool StopCppReader(std::string *error) noexcept;
    TunStats CppStats() const;

    GoRuntimeInfo RuntimeInfo() const;
    bool StartGoProbe(std::string *error);
    bool AttachTunToGoProbe(int tun_fd, std::string *error);
    bool RunGoStress(uint64_t iterations, std::string *error);
    GoProbeStats GoStats() const;
    bool StopGoProbe(std::string *error) noexcept;

    void StopAll() noexcept;
    DataPathReaderMode ReaderMode() const;

private:
    enum class State {
        None,
        StartingCpp,
        CppReader,
        StartingGo,
        GoProbeReader,
        StoppingCpp,
        StoppingGo,
    };

    static int DuplicateDescriptor(int fd) noexcept;
    static void CloseDescriptor(int *fd) noexcept;
    static std::string BusyMessage(State state);

    mutable std::mutex state_mutex_;
    State state_ = State::None;
    TunWorker cpp_reader_;
    std::unique_ptr<GoProbeApi> go_probe_;
};

} // namespace tailscale_harmony

#endif // TAILSCALE_HARMONY_DATA_PATH_MANAGER_H
