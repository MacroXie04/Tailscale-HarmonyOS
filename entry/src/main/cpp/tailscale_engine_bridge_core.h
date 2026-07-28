/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef TAILSCALE_HARMONY_ENGINE_BRIDGE_CORE_H
#define TAILSCALE_HARMONY_ENGINE_BRIDGE_CORE_H

#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace tailscale_harmony
{

constexpr size_t kPlatformRequestMaximumBytes = 16U * 1024U * 1024U;
constexpr size_t kPlatformRequestMaximumPending = 64U;
constexpr size_t kEngineEventMaximumPending = 128U;

enum class PlatformRequestType
{
    ProtectSocket,
    VpnReconfigure,
    SecureStoreSet,
    SecureStoreGet,
    SecureStoreDelete,
};

struct PlatformRequest
{
    uint64_t id = 0;
    uint32_t generation = 0;
    PlatformRequestType type = PlatformRequestType::ProtectSocket;
    int socket_fd = -1;
    std::string key;
    std::vector<uint8_t> primary;
    std::vector<uint8_t> secondary;

    mutable std::mutex completion_mutex;
    std::condition_variable completion_changed;
    bool completed = false;
    bool cancelled = false;
    int32_t result_code = 5; // TS_RESULT_SYSTEM_ERROR
    std::vector<uint8_t> response;
};

struct PlatformReply
{
    int32_t result_code = 5; // TS_RESULT_SYSTEM_ERROR
    std::vector<uint8_t> value;
};

class PlatformRequestBroker
{
  public:
    using Dispatcher = std::function<bool(const std::shared_ptr<PlatformRequest> &request)>;

    PlatformRequestBroker() = default;
    PlatformRequestBroker(const PlatformRequestBroker &) = delete;
    PlatformRequestBroker &operator=(const PlatformRequestBroker &) = delete;

    void SetDispatcher(Dispatcher dispatcher);
    bool HasDispatcher() const;
    void SetAccepting(uint32_t generation, bool accepting);

    PlatformReply Request(uint32_t generation, PlatformRequestType type, int socket_fd,
                          std::string key, std::vector<uint8_t> primary,
                          std::vector<uint8_t> secondary, std::chrono::milliseconds timeout);

    bool Complete(uint64_t id, int32_t result_code, std::vector<uint8_t> response);
    bool IsPending(uint64_t id) const;
    size_t PendingCount() const;
    void CancelAll(int32_t result_code);

  private:
    static bool PayloadWithinLimit(const std::vector<uint8_t> &primary,
                                   const std::vector<uint8_t> &secondary);

    mutable std::mutex mutex_;
    Dispatcher dispatcher_;
    bool accepting_ = false;
    uint32_t generation_ = 0;
    uint32_t next_sequence_ = 1;
    std::unordered_map<uint64_t, std::shared_ptr<PlatformRequest>> pending_;
};

enum class EngineEventType
{
    Log,
    StateChanged,
};

enum class EngineNotificationKind
{
    Unknown,
    BackendStateChanged,
    BrowseToURL,
    PrefsChanged,
    NetMapChanged,
    EngineStatusChanged,
    HealthChanged,
    LoginProfilesChanged,
    Error,
};

struct EngineEvent
{
    uint32_t generation = 0;
    EngineEventType type = EngineEventType::Log;
    EngineNotificationKind notification_kind = EngineNotificationKind::Unknown;
    int32_t log_level = 0;
    std::string message;
    std::vector<uint8_t> payload;
};

/*
 * Validates the schema-1 normalized notification envelope and binds its
 * embedded generation to the currently active native engine generation.
 * Unknown future notification types remain deliverable but are never
 * coalesced.
 */
bool BuildNormalizedNotificationEvent(uint32_t active_generation,
                                      std::vector<uint8_t> payload,
                                      EngineEvent &event);

/*
 * Native callbacks may outpace ArkTS. Logs are bounded by dropping the oldest
 * queued log. Only idempotent snapshots with the same semantic type and
 * generation are coalesced; edge-triggered notifications such as login URLs
 * and errors retain their order. No borrowed callback memory enters this
 * queue.
 */
class BoundedEngineEventQueue
{
  public:
    bool Push(EngineEvent event);
    std::vector<EngineEvent> Drain();
    size_t Size() const;
    uint64_t DroppedCount() const;
    void Clear();

  private:
    mutable std::mutex mutex_;
    std::deque<EngineEvent> events_;
    uint64_t dropped_count_ = 0;
};

} // namespace tailscale_harmony

#endif // TAILSCALE_HARMONY_ENGINE_BRIDGE_CORE_H
