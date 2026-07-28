/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "tailscale_engine_bridge_core.h"

#include <algorithm>
#include <iterator>
#include <limits>
#include <string_view>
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
constexpr size_t kMaximumJSONDepth = 32U;
constexpr size_t kMaximumNotificationTypeLength = 64U;

bool IsJSONWhitespace(uint8_t value)
{
    return value == static_cast<uint8_t>(' ') || value == static_cast<uint8_t>('\t') ||
           value == static_cast<uint8_t>('\n') || value == static_cast<uint8_t>('\r');
}

bool IsJSONDigit(uint8_t value)
{
    return value >= static_cast<uint8_t>('0') && value <= static_cast<uint8_t>('9');
}

int JSONHexValue(uint8_t value)
{
    if (value >= static_cast<uint8_t>('0') && value <= static_cast<uint8_t>('9'))
    {
        return static_cast<int>(value - static_cast<uint8_t>('0'));
    }
    if (value >= static_cast<uint8_t>('a') && value <= static_cast<uint8_t>('f'))
    {
        return static_cast<int>(value - static_cast<uint8_t>('a')) + 10;
    }
    if (value >= static_cast<uint8_t>('A') && value <= static_cast<uint8_t>('F'))
    {
        return static_cast<int>(value - static_cast<uint8_t>('A')) + 10;
    }
    return -1;
}

class JSONCursor
{
  public:
    explicit JSONCursor(const std::vector<uint8_t> &input) : input_(input) {}

    void SkipWhitespace()
    {
        while (offset_ < input_.size() && IsJSONWhitespace(input_[offset_]))
        {
            ++offset_;
        }
    }

    bool Consume(uint8_t value)
    {
        SkipWhitespace();
        if (offset_ >= input_.size() || input_[offset_] != value)
        {
            return false;
        }
        ++offset_;
        return true;
    }

    bool AtEnd()
    {
        SkipWhitespace();
        return offset_ == input_.size();
    }

    size_t Offset() const
    {
        return offset_;
    }

    bool ParseString(std::string *value)
    {
        SkipWhitespace();
        if (offset_ >= input_.size() || input_[offset_] != static_cast<uint8_t>('"'))
        {
            return false;
        }
        ++offset_;
        if (value != nullptr)
        {
            value->clear();
        }
        while (offset_ < input_.size())
        {
            const uint8_t character = input_[offset_++];
            if (character == static_cast<uint8_t>('"'))
            {
                return true;
            }
            if (character < 0x20U)
            {
                return false;
            }
            if (character != static_cast<uint8_t>('\\'))
            {
                if (value != nullptr)
                {
                    if (value->size() >= kMaximumNotificationTypeLength)
                    {
                        return false;
                    }
                    value->push_back(static_cast<char>(character));
                }
                continue;
            }
            if (offset_ >= input_.size())
            {
                return false;
            }
            const uint8_t escaped = input_[offset_++];
            char decoded = '\0';
            bool append_decoded = true;
            switch (escaped)
            {
            case static_cast<uint8_t>('"'):
                decoded = '"';
                break;
            case static_cast<uint8_t>('\\'):
                decoded = '\\';
                break;
            case static_cast<uint8_t>('/'):
                decoded = '/';
                break;
            case static_cast<uint8_t>('b'):
                decoded = '\b';
                break;
            case static_cast<uint8_t>('f'):
                decoded = '\f';
                break;
            case static_cast<uint8_t>('n'):
                decoded = '\n';
                break;
            case static_cast<uint8_t>('r'):
                decoded = '\r';
                break;
            case static_cast<uint8_t>('t'):
                decoded = '\t';
                break;
            case static_cast<uint8_t>('u'):
            {
                uint32_t codepoint = 0;
                for (size_t digit = 0; digit < 4U; ++digit)
                {
                    if (offset_ >= input_.size())
                    {
                        return false;
                    }
                    const int hex = JSONHexValue(input_[offset_++]);
                    if (hex < 0)
                    {
                        return false;
                    }
                    codepoint = (codepoint << 4U) | static_cast<uint32_t>(hex);
                }
                if (codepoint <= 0x7fU)
                {
                    decoded = static_cast<char>(codepoint);
                }
                else
                {
                    append_decoded = false;
                }
                break;
            }
            default:
                return false;
            }
            if (value != nullptr)
            {
                if (!append_decoded || value->size() >= kMaximumNotificationTypeLength)
                {
                    return false;
                }
                value->push_back(decoded);
            }
        }
        return false;
    }

    bool ParseUnsigned(uint64_t &value)
    {
        SkipWhitespace();
        if (offset_ >= input_.size() || !IsJSONDigit(input_[offset_]))
        {
            return false;
        }
        if (input_[offset_] == static_cast<uint8_t>('0') && offset_ + 1U < input_.size() &&
            IsJSONDigit(input_[offset_ + 1U]))
        {
            return false;
        }
        uint64_t parsed = 0;
        while (offset_ < input_.size() && IsJSONDigit(input_[offset_]))
        {
            const uint64_t digit =
                static_cast<uint64_t>(input_[offset_] - static_cast<uint8_t>('0'));
            if (parsed > (std::numeric_limits<uint64_t>::max() - digit) / 10U)
            {
                return false;
            }
            parsed = parsed * 10U + digit;
            ++offset_;
        }
        value = parsed;
        return true;
    }

    bool SkipValue(size_t depth)
    {
        if (depth > kMaximumJSONDepth)
        {
            return false;
        }
        SkipWhitespace();
        if (offset_ >= input_.size())
        {
            return false;
        }
        switch (input_[offset_])
        {
        case static_cast<uint8_t>('"'):
            return ParseString(nullptr);
        case static_cast<uint8_t>('{'):
            return SkipObject(depth + 1U);
        case static_cast<uint8_t>('['):
            return SkipArray(depth + 1U);
        case static_cast<uint8_t>('t'):
            return ConsumeLiteral("true");
        case static_cast<uint8_t>('f'):
            return ConsumeLiteral("false");
        case static_cast<uint8_t>('n'):
            return ConsumeLiteral("null");
        default:
            return SkipNumber();
        }
    }

  private:
    bool ConsumeLiteral(std::string_view literal)
    {
        if (literal.size() > input_.size() - offset_)
        {
            return false;
        }
        for (size_t index = 0; index < literal.size(); ++index)
        {
            if (input_[offset_ + index] != static_cast<uint8_t>(literal[index]))
            {
                return false;
            }
        }
        offset_ += literal.size();
        return true;
    }

    bool SkipNumber()
    {
        if (offset_ >= input_.size())
        {
            return false;
        }
        if (input_[offset_] == static_cast<uint8_t>('-'))
        {
            ++offset_;
        }
        if (offset_ >= input_.size())
        {
            return false;
        }
        if (input_[offset_] == static_cast<uint8_t>('0'))
        {
            ++offset_;
            if (offset_ < input_.size() && IsJSONDigit(input_[offset_]))
            {
                return false;
            }
        }
        else
        {
            if (!IsJSONDigit(input_[offset_]))
            {
                return false;
            }
            while (offset_ < input_.size() && IsJSONDigit(input_[offset_]))
            {
                ++offset_;
            }
        }
        if (offset_ < input_.size() && input_[offset_] == static_cast<uint8_t>('.'))
        {
            ++offset_;
            if (offset_ >= input_.size() || !IsJSONDigit(input_[offset_]))
            {
                return false;
            }
            while (offset_ < input_.size() && IsJSONDigit(input_[offset_]))
            {
                ++offset_;
            }
        }
        if (offset_ < input_.size() &&
            (input_[offset_] == static_cast<uint8_t>('e') ||
             input_[offset_] == static_cast<uint8_t>('E')))
        {
            ++offset_;
            if (offset_ < input_.size() &&
                (input_[offset_] == static_cast<uint8_t>('+') ||
                 input_[offset_] == static_cast<uint8_t>('-')))
            {
                ++offset_;
            }
            if (offset_ >= input_.size() || !IsJSONDigit(input_[offset_]))
            {
                return false;
            }
            while (offset_ < input_.size() && IsJSONDigit(input_[offset_]))
            {
                ++offset_;
            }
        }
        return true;
    }

    bool SkipObject(size_t depth)
    {
        if (depth > kMaximumJSONDepth || !Consume(static_cast<uint8_t>('{')))
        {
            return false;
        }
        SkipWhitespace();
        if (offset_ < input_.size() && input_[offset_] == static_cast<uint8_t>('}'))
        {
            ++offset_;
            return true;
        }
        for (;;)
        {
            if (!ParseString(nullptr) || !Consume(static_cast<uint8_t>(':')) ||
                !SkipValue(depth))
            {
                return false;
            }
            SkipWhitespace();
            if (offset_ < input_.size() && input_[offset_] == static_cast<uint8_t>('}'))
            {
                ++offset_;
                return true;
            }
            if (offset_ >= input_.size() || input_[offset_] != static_cast<uint8_t>(','))
            {
                return false;
            }
            ++offset_;
        }
    }

    bool SkipArray(size_t depth)
    {
        if (depth > kMaximumJSONDepth || !Consume(static_cast<uint8_t>('[')))
        {
            return false;
        }
        SkipWhitespace();
        if (offset_ < input_.size() && input_[offset_] == static_cast<uint8_t>(']'))
        {
            ++offset_;
            return true;
        }
        for (;;)
        {
            if (!SkipValue(depth))
            {
                return false;
            }
            SkipWhitespace();
            if (offset_ < input_.size() && input_[offset_] == static_cast<uint8_t>(']'))
            {
                ++offset_;
                return true;
            }
            if (offset_ >= input_.size() || input_[offset_] != static_cast<uint8_t>(','))
            {
                return false;
            }
            ++offset_;
        }
    }

    const std::vector<uint8_t> &input_;
    size_t offset_ = 0;
};

EngineNotificationKind NotificationKindFromName(const std::string &name)
{
    if (name == "BackendStateChanged")
    {
        return EngineNotificationKind::BackendStateChanged;
    }
    if (name == "BrowseToURL")
    {
        return EngineNotificationKind::BrowseToURL;
    }
    if (name == "PrefsChanged")
    {
        return EngineNotificationKind::PrefsChanged;
    }
    if (name == "NetMapChanged")
    {
        return EngineNotificationKind::NetMapChanged;
    }
    if (name == "EngineStatusChanged")
    {
        return EngineNotificationKind::EngineStatusChanged;
    }
    if (name == "HealthChanged")
    {
        return EngineNotificationKind::HealthChanged;
    }
    if (name == "LoginProfilesChanged")
    {
        return EngineNotificationKind::LoginProfilesChanged;
    }
    if (name == "Error")
    {
        return EngineNotificationKind::Error;
    }
    return EngineNotificationKind::Unknown;
}

bool IsCoalescibleNotification(EngineNotificationKind kind)
{
    switch (kind)
    {
    case EngineNotificationKind::BackendStateChanged:
    case EngineNotificationKind::PrefsChanged:
    case EngineNotificationKind::NetMapChanged:
    case EngineNotificationKind::EngineStatusChanged:
    case EngineNotificationKind::HealthChanged:
    case EngineNotificationKind::LoginProfilesChanged:
        return true;
    case EngineNotificationKind::Unknown:
    case EngineNotificationKind::BrowseToURL:
    case EngineNotificationKind::Error:
        return false;
    }
    return false;
}

bool ParseNormalizedNotificationEnvelope(const std::vector<uint8_t> &payload,
                                         uint64_t &generation,
                                         size_t &generation_begin,
                                         size_t &generation_end,
                                         EngineNotificationKind &kind)
{
    JSONCursor cursor(payload);
    if (!cursor.Consume(static_cast<uint8_t>('{')))
    {
        return false;
    }

    bool have_schema = false;
    bool have_generation = false;
    bool have_type = false;
    uint64_t schema = 0;
    uint64_t parsed_generation = 0;
    std::string type;

    cursor.SkipWhitespace();
    if (cursor.Consume(static_cast<uint8_t>('}')))
    {
        return false;
    }
    for (;;)
    {
        std::string key;
        if (!cursor.ParseString(&key) || !cursor.Consume(static_cast<uint8_t>(':')))
        {
            return false;
        }
        if (key == "schema")
        {
            if (have_schema || !cursor.ParseUnsigned(schema))
            {
                return false;
            }
            have_schema = true;
        }
        else if (key == "generation")
        {
            if (have_generation)
            {
                return false;
            }
            cursor.SkipWhitespace();
            generation_begin = cursor.Offset();
            if (!cursor.ParseUnsigned(parsed_generation))
            {
                return false;
            }
            generation_end = cursor.Offset();
            have_generation = true;
        }
        else if (key == "type")
        {
            if (have_type || !cursor.ParseString(&type))
            {
                return false;
            }
            have_type = true;
        }
        else if (!cursor.SkipValue(1U))
        {
            return false;
        }

        cursor.SkipWhitespace();
        if (cursor.Consume(static_cast<uint8_t>('}')))
        {
            break;
        }
        if (!cursor.Consume(static_cast<uint8_t>(',')))
        {
            return false;
        }
    }
    if (!cursor.AtEnd() || !have_schema || schema != 1U || !have_generation ||
        parsed_generation == 0U || !have_type || type.empty())
    {
        return false;
    }
    generation = parsed_generation;
    kind = NotificationKindFromName(type);
    return true;
}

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

bool BuildNormalizedNotificationEvent(uint32_t active_generation,
                                      std::vector<uint8_t> payload,
                                      EngineEvent &event)
{
    uint64_t source_generation = 0;
    size_t generation_begin = 0;
    size_t generation_end = 0;
    EngineNotificationKind kind = EngineNotificationKind::Unknown;
    if (active_generation == 0U ||
        !ParseNormalizedNotificationEnvelope(payload, source_generation, generation_begin,
                                             generation_end, kind))
    {
        return false;
    }

    /*
     * The Go backend generation is local to one engineState and changes on
     * each start/stop, while the native generation is process-monotonic and is
     * the token exposed to ArkTS. Notification shutdown is synchronous, so a
     * callback reaching here belongs to the active native engine. Rewrite the
     * inner envelope to that authoritative host generation before delivery.
     */
    const std::string authoritative_generation = std::to_string(active_generation);
    const auto begin =
        payload.begin() + static_cast<std::vector<uint8_t>::difference_type>(generation_begin);
    const auto end =
        payload.begin() + static_cast<std::vector<uint8_t>::difference_type>(generation_end);
    std::vector<uint8_t> normalized;
    normalized.reserve(payload.size() - (generation_end - generation_begin) +
                       authoritative_generation.size());
    normalized.insert(normalized.end(), payload.begin(), begin);
    normalized.insert(normalized.end(), authoritative_generation.begin(),
                      authoritative_generation.end());
    normalized.insert(normalized.end(), end, payload.end());

    EngineEvent built;
    built.generation = active_generation;
    built.type = EngineEventType::StateChanged;
    built.notification_kind = kind;
    built.payload = std::move(normalized);
    event = std::move(built);
    return true;
}

bool BoundedEngineEventQueue::Push(EngineEvent event)
{
    std::lock_guard<std::mutex> lock(mutex_);
    const bool incoming_coalescible =
        event.type == EngineEventType::StateChanged &&
        IsCoalescibleNotification(event.notification_kind);
    if (incoming_coalescible)
    {
        auto existing = std::find_if(events_.rbegin(), events_.rend(),
                                     [&event](const EngineEvent &queued) {
                                         return queued.type == EngineEventType::StateChanged &&
                                                queued.generation == event.generation &&
                                                queued.notification_kind ==
                                                    event.notification_kind;
                                     });
        if (existing != events_.rend())
        {
            events_.erase(std::next(existing).base());
            events_.push_back(std::move(event));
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
            auto oldest_snapshot =
                std::find_if(events_.begin(), events_.end(),
                             [](const EngineEvent &queued)
                             {
                                 return queued.type == EngineEventType::StateChanged &&
                                        IsCoalescibleNotification(queued.notification_kind);
                             });
            if (oldest_snapshot != events_.end())
            {
                events_.erase(oldest_snapshot);
            }
            else if (incoming_coalescible || event.type == EngineEventType::Log)
            {
                ++dropped_count_;
                return false;
            }
            else
            {
                events_.pop_front();
            }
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
