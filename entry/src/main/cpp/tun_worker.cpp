/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "tun_worker.h"

#include <array>
#include <cerrno>
#include <climits>
#include <cstring>
#include <exception>
#include <fcntl.h>
#include <poll.h>
#include <system_error>
#include <unistd.h>

#if defined(TS_HARMONY_USE_HILOG)
#include <hilog/log.h>
#endif

namespace tailscale_harmony {
namespace {

constexpr size_t kMaximumIpPacketSize = 65536;

void LogLifecycle(const char *message)
{
#if defined(TS_HARMONY_USE_HILOG)
    // Lifecycle messages contain no packet data, addresses, or credentials.
    OH_LOG_Print(LOG_APP, LOG_INFO, 0x0000, "TailnetNative", "%{public}s", message);
#else
    (void)message;
#endif
}

#if !defined(__OHOS__)
bool ConfigureCancellationDescriptor(int fd)
{
    const int descriptor_flags = fcntl(fd, F_GETFD);
    if (descriptor_flags == -1 || fcntl(fd, F_SETFD, descriptor_flags | FD_CLOEXEC) == -1) {
        return false;
    }

    const int status_flags = fcntl(fd, F_GETFL);
    return status_flags != -1 && fcntl(fd, F_SETFL, status_flags | O_NONBLOCK) != -1;
}
#endif

bool CreateCancellationPipe(int descriptors[2])
{
#if defined(__OHOS__)
    int pipe_result = -1;
    do {
        pipe_result = pipe2(descriptors, O_CLOEXEC | O_NONBLOCK);
    } while (pipe_result == -1 && errno == EINTR);
    return pipe_result == 0;
#else
    int pipe_result = -1;
    do {
        pipe_result = pipe(descriptors);
    } while (pipe_result == -1 && errno == EINTR);
    if (pipe_result == -1) {
        return false;
    }
    if (ConfigureCancellationDescriptor(descriptors[0]) &&
        ConfigureCancellationDescriptor(descriptors[1])) {
        return true;
    }

    const int saved_errno = errno;
    close(descriptors[0]);
    close(descriptors[1]);
    descriptors[0] = -1;
    descriptors[1] = -1;
    errno = saved_errno;
    return false;
#endif
}

int DuplicateDescriptor(int fd)
{
    int duplicate = -1;
    do {
        duplicate = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    } while (duplicate == -1 && errno == EINTR);
    return duplicate;
}

std::string ErrnoMessage(const char *operation, int error_code)
{
    std::string message(operation);
    message.append(": ");
    message.append(std::strerror(error_code));
    return message;
}

} // namespace

TunWorker::~TunWorker()
{
    Stop();
}

bool TunWorker::Start(int tun_fd, int *error_code, std::string *error_message)
{
    std::lock_guard<std::mutex> lifecycle_lock(lifecycle_mutex_);

    const auto fail = [this, error_code, error_message](int code, const std::string &message) {
        SetError(code, message);
        if (error_code != nullptr) {
            *error_code = code;
        }
        if (error_message != nullptr) {
            *error_message = message;
        }
        return false;
    };

    if (worker_.joinable() || tun_fd_ != -1 || cancel_read_fd_ != -1 || cancel_write_fd_ != -1) {
        return fail(EALREADY, "a TUN reader is already active or awaiting cleanup");
    }
    if (tun_fd < 0) {
        return fail(EBADF, "the TUN descriptor must be a non-negative open descriptor");
    }

    const int duplicate = DuplicateDescriptor(tun_fd);
    if (duplicate == -1) {
        const int saved_errno = errno;
        return fail(saved_errno, ErrnoMessage("could not duplicate the TUN descriptor", saved_errno));
    }

    int cancellation_pipe[2] = {-1, -1};
    if (!CreateCancellationPipe(cancellation_pipe)) {
        const int saved_errno = errno;
        close(duplicate);
        return fail(saved_errno, ErrnoMessage("could not create the cancellation pipe", saved_errno));
    }

    tun_fd_ = duplicate;
    cancel_read_fd_ = cancellation_pipe[0];
    cancel_write_fd_ = cancellation_pipe[1];
    stop_requested_.store(false, std::memory_order_release);
    ResetStats(true);

    try {
        worker_ = std::thread(&TunWorker::Run, this);
    } catch (const std::system_error &error) {
        const int code = error.code().value() == 0 ? EAGAIN : error.code().value();
        CloseDescriptor(&tun_fd_);
        CloseDescriptor(&cancel_read_fd_);
        CloseDescriptor(&cancel_write_fd_);
        SetRunning(false);
        return fail(code, std::string("could not create the TUN worker thread: ") + error.what());
    } catch (const std::exception &error) {
        CloseDescriptor(&tun_fd_);
        CloseDescriptor(&cancel_read_fd_);
        CloseDescriptor(&cancel_write_fd_);
        SetRunning(false);
        return fail(EAGAIN, std::string("could not create the TUN worker thread: ") + error.what());
    } catch (...) {
        CloseDescriptor(&tun_fd_);
        CloseDescriptor(&cancel_read_fd_);
        CloseDescriptor(&cancel_write_fd_);
        SetRunning(false);
        return fail(EAGAIN, "could not create the TUN worker thread");
    }

    if (error_code != nullptr) {
        *error_code = 0;
    }
    if (error_message != nullptr) {
        error_message->clear();
    }
    LogLifecycle("native TUN reader started");
    return true;
}

void TunWorker::Stop() noexcept
{
    // Holding this lock across join serializes concurrent Stop()/Start() calls.
    // Run() never acquires lifecycle_mutex_, so cancellation cannot deadlock.
    std::lock_guard<std::mutex> lifecycle_lock(lifecycle_mutex_);

    if (!worker_.joinable()) {
        CloseDescriptor(&tun_fd_);
        CloseDescriptor(&cancel_read_fd_);
        CloseDescriptor(&cancel_write_fd_);
        stop_requested_.store(false, std::memory_order_release);
        SetRunning(false);
        return;
    }

    stop_requested_.store(true, std::memory_order_release);
    if (cancel_write_fd_ != -1) {
        const uint8_t signal = 1;
        ssize_t write_result = -1;
        do {
            write_result = write(cancel_write_fd_, &signal, sizeof(signal));
        } while (write_result == -1 && errno == EINTR);
        // EAGAIN means a cancellation byte is already pending, which is enough.
    }

    worker_.join();
    CloseDescriptor(&tun_fd_);
    CloseDescriptor(&cancel_read_fd_);
    CloseDescriptor(&cancel_write_fd_);
    stop_requested_.store(false, std::memory_order_release);
    SetRunning(false);
    LogLifecycle("native TUN reader stopped");
}

TunStats TunWorker::GetStats() const
{
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    return stats_;
}

void TunWorker::Run() noexcept
{
    try {
        std::array<uint8_t, kMaximumIpPacketSize> packet{};
        pollfd descriptors[2] = {
            {cancel_read_fd_, POLLIN, 0},
            {tun_fd_, POLLIN, 0},
        };

        while (!stop_requested_.load(std::memory_order_acquire)) {
            descriptors[0].revents = 0;
            descriptors[1].revents = 0;

            int poll_result = -1;
            do {
                poll_result = poll(descriptors, 2, -1);
            } while (poll_result == -1 && errno == EINTR &&
                     !stop_requested_.load(std::memory_order_acquire));

            if (stop_requested_.load(std::memory_order_acquire)) {
                break;
            }
            if (poll_result == -1) {
                const int saved_errno = errno;
                SetWorkerError(
                    saved_errno, "polling the TUN descriptor failed", true);
                break;
            }

            const short cancel_events = descriptors[0].revents;
            if ((cancel_events & (POLLIN | POLLERR | POLLHUP | POLLNVAL)) != 0) {
                break;
            }

            const short tun_events = descriptors[1].revents;
            if ((tun_events & POLLIN) != 0) {
                ssize_t bytes_read = -1;
                do {
                    bytes_read = read(tun_fd_, packet.data(), packet.size());
                } while (bytes_read == -1 && errno == EINTR &&
                         !stop_requested_.load(std::memory_order_acquire));

                if (stop_requested_.load(std::memory_order_acquire)) {
                    break;
                }
                if (bytes_read > 0) {
                    RecordPacket(packet.data(), static_cast<size_t>(bytes_read));
                } else if (bytes_read == 0) {
                    SetWorkerError(EPIPE, "the TUN descriptor reached end-of-file", false);
                    break;
                } else if (errno != EAGAIN && errno != EWOULDBLOCK) {
                    const int saved_errno = errno;
                    SetWorkerError(
                        saved_errno, "reading the TUN descriptor failed", true);
                    break;
                }
            }

            if ((tun_events & POLLNVAL) != 0) {
                SetWorkerError(EBADF, "poll reported an invalid TUN descriptor", false);
                break;
            }
            if ((tun_events & POLLERR) != 0) {
                SetWorkerError(EIO, "poll reported an error on the TUN descriptor", false);
                break;
            }
            if ((tun_events & POLLHUP) != 0) {
                SetWorkerError(EPIPE, "poll reported that the TUN descriptor was closed", false);
                break;
            }
        }
    } catch (...) {
        SetWorkerError(EFAULT, "unexpected exception in the TUN worker", false);
    }

    SetRunning(false);
}

void TunWorker::RecordPacket(const uint8_t *packet, size_t length)
{
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    ++stats_.packets_read;
    stats_.bytes_read += static_cast<uint64_t>(length);

    if (packet == nullptr || length == 0) {
        ++stats_.malformed_packets;
        return;
    }

    const uint8_t version = static_cast<uint8_t>(packet[0] >> 4U);
    if (version == 4U) {
        if (length < 20U) {
            ++stats_.malformed_packets;
            return;
        }
        const size_t header_length = static_cast<size_t>(packet[0] & 0x0FU) * 4U;
        const size_t total_length =
            (static_cast<size_t>(packet[2]) << 8U) | static_cast<size_t>(packet[3]);
        if (header_length < 20U || header_length > length || total_length < header_length ||
            total_length > length) {
            ++stats_.malformed_packets;
            return;
        }
        ++stats_.ipv4_packets;
        return;
    }

    if (version == 6U) {
        if (length < 40U) {
            ++stats_.malformed_packets;
            return;
        }
        const size_t payload_length =
            (static_cast<size_t>(packet[4]) << 8U) | static_cast<size_t>(packet[5]);
        if (payload_length != 0U && payload_length > length - 40U) {
            ++stats_.malformed_packets;
            return;
        }
        ++stats_.ipv6_packets;
        return;
    }

    ++stats_.malformed_packets;
}

void TunWorker::ResetStats(bool running)
{
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    stats_ = TunStats{};
    stats_.running = running;
}

void TunWorker::SetRunning(bool running) noexcept
{
    try {
        std::lock_guard<std::mutex> stats_lock(stats_mutex_);
        stats_.running = running;
    } catch (...) {
        // Teardown and the worker entry point are noexcept boundaries.
    }
}

void TunWorker::SetError(int error_code, const std::string &message)
{
    std::lock_guard<std::mutex> stats_lock(stats_mutex_);
    stats_.last_errno = error_code;
    stats_.last_error = message;
}

void TunWorker::SetWorkerError(
    int error_code, const char *message, bool append_system_error) noexcept
{
    try {
        std::lock_guard<std::mutex> stats_lock(stats_mutex_);
        stats_.last_errno = error_code;
        try {
            stats_.last_error.assign(message == nullptr ? "native TUN worker error" : message);
            if (append_system_error) {
                stats_.last_error.append(": ");
                stats_.last_error.append(std::strerror(error_code));
            }
        } catch (...) {
            // Keep last_errno actionable even under memory pressure.
        }
    } catch (...) {
        // Never let diagnostics terminate the native worker thread.
    }
}

void TunWorker::CloseDescriptor(int *fd) noexcept
{
    if (fd == nullptr || *fd == -1) {
        return;
    }

    // Do not retry close() after EINTR: on several POSIX implementations the
    // descriptor may already have been released and reused by another thread.
    const int descriptor = *fd;
    *fd = -1;
    (void)close(descriptor);
}

} // namespace tailscale_harmony
