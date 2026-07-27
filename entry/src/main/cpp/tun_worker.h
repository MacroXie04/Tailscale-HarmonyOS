/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TAILSCALE_HARMONY_TUN_WORKER_H
#define TAILSCALE_HARMONY_TUN_WORKER_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>

namespace tailscale_harmony {

struct TunStats {
    bool running = false;
    uint64_t packets_read = 0;
    uint64_t bytes_read = 0;
    uint64_t ipv4_packets = 0;
    uint64_t ipv6_packets = 0;
    uint64_t malformed_packets = 0;
    int last_errno = 0;
    std::string last_error;
};

/**
 * Owns one duplicated TUN descriptor and a polling worker thread.
 *
 * Start() never takes ownership of the descriptor supplied by the caller. It
 * duplicates the descriptor before returning and closes only that duplicate.
 * While the worker is active, no other component may read from the same open
 * file description or mutate its file-status flags; the VPN lifecycle layer
 * retains the original descriptor solely to control its lifetime.
 * Stop() is synchronous and idempotent: it wakes poll(), joins the worker, and
 * closes the duplicate and cancellation descriptors before returning.
 */
class TunWorker final {
public:
    TunWorker() = default;
    ~TunWorker();

    TunWorker(const TunWorker &) = delete;
    TunWorker &operator=(const TunWorker &) = delete;
    TunWorker(TunWorker &&) = delete;
    TunWorker &operator=(TunWorker &&) = delete;

    /**
     * Starts a single reader. Returns false when fd duplication, cancellation
     * setup, or thread creation fails, or when a worker still needs Stop().
     * If stats report running=false after an I/O failure, call Stop() to reap
     * the completed thread before starting again.
     */
    bool Start(int tun_fd, int *error_code = nullptr, std::string *error_message = nullptr);

    /**
     * Stops and joins the reader. Calling Stop() before Start() or more than
     * once is safe.
     */
    void Stop() noexcept;

    /**
     * Returns a consistent point-in-time snapshot. Packet payloads are never
     * retained by the worker.
     */
    TunStats GetStats() const;

private:
    void Run() noexcept;
    void RecordPacket(const uint8_t *packet, size_t length);
    void ResetStats(bool running);
    void SetRunning(bool running) noexcept;
    void SetError(int error_code, const std::string &message);
    void SetWorkerError(int error_code, const char *message, bool append_system_error) noexcept;

    static void CloseDescriptor(int *fd) noexcept;

    mutable std::mutex lifecycle_mutex_;
    mutable std::mutex stats_mutex_;
    std::thread worker_;
    int tun_fd_ = -1;
    int cancel_read_fd_ = -1;
    int cancel_write_fd_ = -1;
    std::atomic<bool> stop_requested_{false};
    TunStats stats_;
};

} // namespace tailscale_harmony

#endif // TAILSCALE_HARMONY_TUN_WORKER_H
