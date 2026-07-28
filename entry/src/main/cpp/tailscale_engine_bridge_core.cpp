/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "tailscale_engine_bridge_core.h"

#include <algorithm>
#include <limits>
#include <utility>

namespace tailscale_harmony
{

namespace
{

constexpr int32_t kResultInvalidArgument = 1;
constexpr int32_t kResultSystemError = 5;
constexpr int32_t kResultLimitExceeded = 8;
constexpr int32_t kResultTimeout = 9;
constexpr int32_t kResultCancelled = 10;
constexpr int32_t kResultPlatformNotReady = 11;

} // namespace

void PlatformRequestBroker::SetDispatcher(Dispatcher dispatcher)
{
    if (!dispatcher)
    {
        CancelAll(kResultCancelled);
    }
    std::lock_guard<std::mutex> lock(mutex_);
    dispatcher_ = std::move(dispatcher);
    if (!dispatcher_)
    {
        accepting_ = false;
    }
}

bool PlatformRequestBroker::HasDispatcher() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return static_cast<bool>(dispatcher_);
}

void PlatformRequestBroker::SetAccepting(uint32_t generation, bool accepting)
{
    if (!accepting)
    {
        CancelAll(kResultCancelled);
    }
    std::lock_guard<std::mutex> lock(mutex_);
    generation_ = generation;
    accepting_ = accepting && static_cast<bool>(dispatcher_);
}

bool PlatformRequestBroker::PayloadWithinLimit(const std::vector<uint8_t> &primary,
                                               const std::vector<uint8_t> &secondary)
{
    return primary.size() <= kPlatformRequestMaximumBytes &&
           secondary.size() <= kPlatformRequestMaximumBytes - primary.size();
}

PlatformReply PlatformRequestBroker::Request(uint32_t generation, PlatformRequestType type,
                                             int socket_fd, std::string key,
                                             std::vector<uint8_t> primary,
                                             std::vector<uint8_t> secondary,
                                             std::chrono::milliseconds timeout)
{
    if (!PayloadWithinLimit(primary, secondary) || timeout <= std::chrono::milliseconds::zero())
    {
        return {kResultLimitExceeded, {}};
    }
    if (type == PlatformRequestType::ProtectSocket && socket_fd < 0)
    {
        return {kResultInvalidArgument, {}};
    }

    auto request = std::make_shared<PlatformRequest>();
    Dispatcher dispatcher;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!accepting_ || generation == 0 || generation != generation_ || !dispatcher_)
        {
            return {kResultPlatformNotReady, {}};
        }
        if (pending_.size() >= kPlatformRequestMaximumPending)
        {
            return {kResultLimitExceeded, {}};
        }
        if (next_sequence_ == 0)
        {
            ++next_sequence_;
        }
        request->id =
            (static_cast<uint64_t>(generation) << 32U) | static_cast<uint64_t>(next_sequence_++);
        request->generation = generation;
        request->type = type;
        request->socket_fd = socket_fd;
        request->key = std::move(key);
        request->primary = std::move(primary);
        request->secondary = std::move(secondary);
        pending_.emplace(request->id, request);
        dispatcher = dispatcher_;
    }

    bool dispatched = false;
    try
    {
        dispatched = dispatcher(request);
    }
    catch (...)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pending_.erase(request->id);
        return {kResultSystemError, {}};
    }
    if (!dispatched)
    {
        std::lock_guard<std::mutex> lock(mutex_);
        pending_.erase(request->id);
        return {kResultPlatformNotReady, {}};
    }

    std::unique_lock<std::mutex> completion_lock(request->completion_mutex);
    if (!request->completion_changed.wait_for(completion_lock, timeout,
                                              [&request]() { return request->completed; }))
    {
        completion_lock.unlock();
        {
            std::lock_guard<std::mutex> lock(mutex_);
            pending_.erase(request->id);
        }
        completion_lock.lock();
        if (!request->completed)
        {
            request->completed = true;
            request->cancelled = true;
            request->result_code = kResultTimeout;
            request->response.clear();
        }
    }
    return {request->result_code, std::move(request->response)};
}

bool PlatformRequestBroker::Complete(uint64_t id, int32_t result_code,
                                     std::vector<uint8_t> response)
{
    if (response.size() > kPlatformRequestMaximumBytes)
    {
        return false;
    }

    std::shared_ptr<PlatformRequest> request;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        auto found = pending_.find(id);
        if (found == pending_.end())
        {
            return false;
        }
        request = found->second;
        pending_.erase(found);
    }
    {
        std::lock_guard<std::mutex> completion_lock(request->completion_mutex);
        if (request->completed)
        {
            return false;
        }
        request->completed = true;
        request->result_code = result_code;
        request->response = std::move(response);
    }
    request->completion_changed.notify_all();
    return true;
}

bool PlatformRequestBroker::IsPending(uint64_t id) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return pending_.find(id) != pending_.end();
}

size_t PlatformRequestBroker::PendingCount() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return pending_.size();
}

void PlatformRequestBroker::CancelAll(int32_t result_code)
{
    std::unordered_map<uint64_t, std::shared_ptr<PlatformRequest>> pending;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        accepting_ = false;
        pending.swap(pending_);
    }
    for (const auto &entry : pending)
    {
        const std::shared_ptr<PlatformRequest> &request = entry.second;
        {
            std::lock_guard<std::mutex> completion_lock(request->completion_mutex);
            if (request->completed)
            {
                continue;
            }
            request->completed = true;
            request->cancelled = true;
            request->result_code = result_code;
            request->response.clear();
        }
        request->completion_changed.notify_all();
    }
}

bool BoundedEngineEventQueue::Push(EngineEvent event)
{
    std::lock_guard<std::mutex> lock(mutex_);
    if (event.type == EngineEventType::StateChanged)
    {
        auto existing = std::find_if(events_.rbegin(), events_.rend(),
                                     [&event](const EngineEvent &queued) {
                                         return queued.type == EngineEventType::StateChanged &&
                                                queued.generation == event.generation;
                                     });
        if (existing != events_.rend())
        {
            *existing = std::move(event);
            ++dropped_count_;
            return false;
        }
    }

    if (events_.size() >= kEngineEventMaximumPending)
    {
        auto oldest_log = std::find_if(events_.begin(), events_.end(),
                                       [](const EngineEvent &queued)
                                       { return queued.type == EngineEventType::Log; });
        if (oldest_log != events_.end())
        {
            events_.erase(oldest_log);
        }
        else
        {
            events_.pop_front();
        }
        ++dropped_count_;
    }
    events_.push_back(std::move(event));
    return true;
}

std::vector<EngineEvent> BoundedEngineEventQueue::Drain()
{
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<EngineEvent> drained;
    drained.reserve(events_.size());
    while (!events_.empty())
    {
        drained.push_back(std::move(events_.front()));
        events_.pop_front();
    }
    return drained;
}

size_t BoundedEngineEventQueue::Size() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return events_.size();
}

uint64_t BoundedEngineEventQueue::DroppedCount() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return dropped_count_;
}

void BoundedEngineEventQueue::Clear()
{
    std::lock_guard<std::mutex> lock(mutex_);
    events_.clear();
}

} // namespace tailscale_harmony
