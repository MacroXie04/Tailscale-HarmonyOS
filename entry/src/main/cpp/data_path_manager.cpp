/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "data_path_manager.h"

#include <cerrno>
#include <fcntl.h>
#include <utility>
#include <unistd.h>

namespace tailscale_harmony {

DataPathManager::DataPathManager() : DataPathManager(CreateBuildGoProbeApi()) {}

DataPathManager::DataPathManager(std::unique_ptr<GoProbeApi> go_probe)
    : go_probe_(std::move(go_probe))
{
}

DataPathManager::~DataPathManager()
{
    StopAll();
}

bool DataPathManager::StartCppReader(int tun_fd, int *error_code, std::string *error)
{
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (state_ != State::None) {
        if (error_code != nullptr) {
            *error_code = EALREADY;
        }
        if (error != nullptr) {
            *error = BusyMessage(state_);
        }
        return false;
    }

    state_ = State::StartingCpp;
    const bool started = cpp_reader_.Start(tun_fd, error_code, error);
    state_ = started ? State::CppReader : State::None;
    return started;
}

bool DataPathManager::StopCppReader(std::string *error) noexcept
{
    try {
        std::lock_guard<std::mutex> lock(state_mutex_);
        if (state_ == State::None) {
            cpp_reader_.Stop();
            return true;
        }
        if (state_ != State::CppReader) {
            if (error != nullptr) {
                *error = BusyMessage(state_);
            }
            return false;
        }
        state_ = State::StoppingCpp;
        cpp_reader_.Stop();
        state_ = State::None;
        return true;
    } catch (...) {
        if (error != nullptr) {
            try {
                *error = "unexpected failure while stopping the C++ TUN reader";
            } catch (...) {
            }
        }
        return false;
    }
}

TunStats DataPathManager::CppStats() const
{
    return cpp_reader_.GetStats();
}

GoRuntimeInfo DataPathManager::RuntimeInfo() const
{
    return go_probe_->RuntimeInfo();
}

bool DataPathManager::StartGoProbe(std::string *error)
{
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (state_ != State::None) {
        if (error != nullptr) {
            *error = BusyMessage(state_);
        }
        return false;
    }

    const GoRuntimeInfo info = go_probe_->RuntimeInfo();
    if (!info.available || info.mode != "GoProbe") {
        if (error != nullptr) {
            *error = "GoProbe is unavailable in this " + info.mode + " build";
        }
        return false;
    }

    state_ = State::StartingGo;
    const bool started = go_probe_->Start(error);
    state_ = started ? State::GoProbeReader : State::None;
    return started;
}

bool DataPathManager::AttachTunToGoProbe(int tun_fd, std::string *error)
{
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (state_ != State::GoProbeReader) {
        if (error != nullptr) {
            *error = BusyMessage(state_);
        }
        return false;
    }
    if (tun_fd < 0) {
        if (error != nullptr) {
            *error = "the TUN descriptor must be a non-negative open descriptor";
        }
        return false;
    }

    int duplicate = DuplicateDescriptor(tun_fd);
    if (duplicate == -1) {
        const int saved_errno = errno;
        if (error != nullptr) {
            *error = "could not duplicate the TUN descriptor for GoProbe";
        }
        errno = saved_errno;
        return false;
    }

    // The ABI consumes duplicate only on success. C++ closes it on every
    // failure and invalidates its owner after a successful transfer.
    const bool attached = go_probe_->AttachTunFd(duplicate, error);
    if (attached) {
        duplicate = -1;
    }
    CloseDescriptor(&duplicate);
    return attached;
}

bool DataPathManager::RunGoStress(uint64_t iterations, std::string *error)
{
    {
        std::lock_guard<std::mutex> lock(state_mutex_);
        if (state_ != State::GoProbeReader) {
            if (error != nullptr) {
                *error = BusyMessage(state_);
            }
            return false;
        }
    }
    return go_probe_->RunStress(iterations, error);
}

GoProbeStats DataPathManager::GoStats() const
{
    return go_probe_->Stats();
}

bool DataPathManager::StopGoProbe(std::string *error) noexcept
{
    try {
        std::lock_guard<std::mutex> lock(state_mutex_);
        if (state_ == State::None) {
            return go_probe_->Stop(error);
        }
        if (state_ != State::GoProbeReader) {
            if (error != nullptr) {
                *error = BusyMessage(state_);
            }
            return false;
        }

        state_ = State::StoppingGo;
        if (!go_probe_->Stop(error)) {
            state_ = State::GoProbeReader;
            return false;
        }
        state_ = State::None;
        return true;
    } catch (...) {
        if (error != nullptr) {
            try {
                *error = "unexpected failure while stopping GoProbe";
            } catch (...) {
            }
        }
        return false;
    }
}

void DataPathManager::StopAll() noexcept
{
    try {
        std::lock_guard<std::mutex> lock(state_mutex_);
        if (state_ == State::CppReader || state_ == State::StartingCpp ||
            state_ == State::StoppingCpp) {
            state_ = State::StoppingCpp;
            cpp_reader_.Stop();
            state_ = State::None;
        }
        if (state_ == State::GoProbeReader || state_ == State::StartingGo ||
            state_ == State::StoppingGo) {
            state_ = State::StoppingGo;
            std::string ignored;
            if (go_probe_->Stop(&ignored)) {
                state_ = State::None;
            }
        }
    } catch (...) {
        // Process teardown remains a noexcept boundary. Individual native and
        // Go destructors provide their own final idempotent cleanup.
    }
}

DataPathReaderMode DataPathManager::ReaderMode() const
{
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (state_ == State::CppReader || state_ == State::StartingCpp ||
        state_ == State::StoppingCpp) {
        return DataPathReaderMode::CppReader;
    }
    if (state_ == State::GoProbeReader || state_ == State::StartingGo ||
        state_ == State::StoppingGo) {
        return DataPathReaderMode::GoProbeReader;
    }
    return DataPathReaderMode::None;
}

int DataPathManager::DuplicateDescriptor(int fd) noexcept
{
    int duplicate = -1;
    do {
        duplicate = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    } while (duplicate == -1 && errno == EINTR);
    return duplicate;
}

void DataPathManager::CloseDescriptor(int *fd) noexcept
{
    if (fd != nullptr && *fd != -1) {
        const int descriptor = *fd;
        *fd = -1;
        (void)close(descriptor);
    }
}

std::string DataPathManager::BusyMessage(State state)
{
    switch (state) {
        case State::None:
            return "no native data-path reader is active";
        case State::StartingCpp:
            return "the C++ TUN reader is starting";
        case State::CppReader:
            return "the C++ TUN reader is already active";
        case State::StartingGo:
            return "GoProbe is starting";
        case State::GoProbeReader:
            return "the GoProbe TUN reader is already active";
        case State::StoppingCpp:
            return "the C++ TUN reader is stopping";
        case State::StoppingGo:
            return "GoProbe is stopping";
        default:
            return "the native data path is busy";
    }
}

} // namespace tailscale_harmony
