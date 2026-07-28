/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "tailscale_engine_bridge_core.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <exception>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace
{

using namespace std::chrono_literals;
using tailscale_harmony::BoundedEngineEventQueue;
using tailscale_harmony::BuildNormalizedNotificationEvent;
using tailscale_harmony::EngineEvent;
using tailscale_harmony::EngineNotificationKind;
using tailscale_harmony::EngineEventType;
using tailscale_harmony::PlatformReply;
using tailscale_harmony::PlatformRequest;
using tailscale_harmony::PlatformRequestBroker;
using tailscale_harmony::PlatformRequestType;

constexpr int32_t kResultOk = 0;
constexpr int32_t kResultSystemError = 5;
constexpr int32_t kResultTimeout = 9;
constexpr int32_t kResultCancelled = 10;
constexpr int32_t kResultPlatformNotReady = 11;

void Require(bool condition, const std::string &message)
{
    if (!condition)
    {
        throw std::runtime_error(message);
    }
}

std::vector<uint8_t> Bytes(std::string_view value)
{
    return std::vector<uint8_t>(value.begin(), value.end());
}

EngineEvent Notification(uint32_t generation, EngineNotificationKind kind,
                         std::string_view marker)
{
    EngineEvent event;
    event.generation = generation;
    event.type = EngineEventType::StateChanged;
    event.notification_kind = kind;
    event.payload = Bytes(marker);
    return event;
}

void TestBrokerRoundTripCopiesResponse()
{
    PlatformRequestBroker broker;
    std::thread completer;
    broker.SetDispatcher(
        [&broker, &completer](const std::shared_ptr<PlatformRequest> &request)
        {
            completer = std::thread(
                [&broker, request]()
                {
                    std::this_thread::sleep_for(2ms);
                    (void)broker.Complete(request->id, kResultOk, {4, 5, 6});
                });
            return true;
        });
    broker.SetAccepting(7, true);

    PlatformReply reply =
        broker.Request(7, PlatformRequestType::SecureStoreGet, -1, "profile", {}, {}, 1s);
    completer.join();
    Require(reply.result_code == kResultOk, "request must succeed");
    Require(reply.value == std::vector<uint8_t>({4, 5, 6}), "response bytes must cross the broker");
    Require(broker.PendingCount() == 0, "completed request must be removed");
}

void TestBrokerFailsClosedWithoutReadyDispatcher()
{
    PlatformRequestBroker broker;
    PlatformReply no_dispatcher =
        broker.Request(1, PlatformRequestType::ProtectSocket, 4, {}, {}, {}, 10ms);
    Require(no_dispatcher.result_code == kResultPlatformNotReady,
            "missing dispatcher must fail closed");

    broker.SetDispatcher([](const std::shared_ptr<PlatformRequest> &) { return true; });
    broker.SetAccepting(2, true);
    PlatformReply stale =
        broker.Request(1, PlatformRequestType::ProtectSocket, 4, {}, {}, {}, 10ms);
    Require(stale.result_code == kResultPlatformNotReady, "stale generation must fail closed");
}

void TestBrokerTimeoutRemovesRequest()
{
    PlatformRequestBroker broker;
    broker.SetDispatcher([](const std::shared_ptr<PlatformRequest> &) { return true; });
    broker.SetAccepting(3, true);
    PlatformReply reply =
        broker.Request(3, PlatformRequestType::SecureStoreGet, -1, "profile", {}, {}, 5ms);
    Require(reply.result_code == kResultTimeout, "request must time out");
    Require(broker.PendingCount() == 0, "timeout must remove the request");
}

void TestBrokerContainsDispatcherExceptions()
{
    PlatformRequestBroker broker;
    broker.SetDispatcher([](const std::shared_ptr<PlatformRequest> &) -> bool
                         { throw std::runtime_error("synthetic dispatcher failure"); });
    broker.SetAccepting(6, true);
    PlatformReply reply =
        broker.Request(6, PlatformRequestType::ProtectSocket, 7, {}, {}, {}, 20ms);
    Require(reply.result_code == kResultSystemError,
            "dispatcher exception must be contained at the native boundary");
    Require(broker.PendingCount() == 0, "failed dispatch must not leave a pending request");
}

void TestBrokerCancellationWakesWaiter()
{
    PlatformRequestBroker broker;
    std::atomic<bool> dispatched{false};
    broker.SetDispatcher(
        [&dispatched](const std::shared_ptr<PlatformRequest> &)
        {
            dispatched.store(true, std::memory_order_release);
            return true;
        });
    broker.SetAccepting(9, true);

    PlatformReply reply;
    std::thread waiter(
        [&broker, &reply]()
        { reply = broker.Request(9, PlatformRequestType::VpnReconfigure, -1, {}, {1}, {2}, 5s); });
    for (size_t attempt = 0; attempt < 100 && !dispatched.load(std::memory_order_acquire);
         ++attempt)
    {
        std::this_thread::sleep_for(1ms);
    }
    Require(dispatched.load(std::memory_order_acquire),
            "request must reach dispatcher before cancellation");
    broker.CancelAll(kResultCancelled);
    waiter.join();
    Require(reply.result_code == kResultCancelled, "cancellation must wake the native waiter");
    Require(broker.PendingCount() == 0, "cancel must empty pending requests");
}

void TestNormalizedNotificationUsesAuthoritativeHostGeneration()
{
    EngineEvent first_start;
    Require(
        BuildNormalizedNotificationEvent(
            7,
            Bytes(R"({"url":"https://login.tailscale.com/a","type":"BrowseToURL",)"
                  R"("generation":1,"schema":1})"),
            first_start),
        "valid normalized notification must build");
    Require(first_start.generation == 7,
            "native host generation must be authoritative");
    Require(first_start.notification_kind == EngineNotificationKind::BrowseToURL,
            "semantic type must survive envelope validation");
    Require(
        std::string(first_start.payload.begin(), first_start.payload.end()).find(
            R"("generation":7)") != std::string::npos,
        "first-start payload must expose the host generation to ArkTS");

    EngineEvent restarted;
    Require(BuildNormalizedNotificationEvent(
                7,
                Bytes(R"({"schema":1,"generation":3,"type":"BackendStateChanged",)"
                      R"("state":"Running"})"),
                restarted),
            "same-engine Go restart generation must normalize");
    Require(
        std::string(restarted.payload.begin(), restarted.payload.end()).find(
            R"("generation":7)") != std::string::npos,
        "restart payload must retain the current host generation");

    EngineEvent recreated;
    Require(BuildNormalizedNotificationEvent(
                8,
                Bytes(R"({"generation":1,"schema":1,"type":"HealthChanged",)"
                      R"("present":true})"),
                recreated),
            "new Go engine generation must normalize after native recreation");
    Require(recreated.generation == 8 &&
                std::string(recreated.payload.begin(), recreated.payload.end()).find(
                    R"("generation":8)") != std::string::npos,
            "recreated engine payload and outer event must agree");

    EngineEvent future;
    Require(BuildNormalizedNotificationEvent(
                8,
                Bytes(R"({"generation":1,"schema":1,"type":"FutureEdge",)"
                      R"("opaque":{"nested":true}})"),
                future),
            "unknown future notification types must remain deliverable");
    Require(future.notification_kind == EngineNotificationKind::Unknown,
            "unknown future notification must never become coalescible");

    EngineEvent rejected;
    Require(!BuildNormalizedNotificationEvent(
                0, Bytes(R"({"generation":1,"schema":1,"type":"Error"})"), rejected),
            "inactive native generation must reject notifications");
    Require(!BuildNormalizedNotificationEvent(
                8, Bytes(R"({"generation":1,"schema":2,"type":"Error"})"), rejected),
            "unsupported notification schema must be rejected");
    Require(!BuildNormalizedNotificationEvent(
                8,
                Bytes(R"({"generation":1,"generation":2,"schema":1,"type":"Error"})"),
                rejected),
            "ambiguous duplicate generation fields must be rejected");
}

void TestEventQueuePreservesSemanticNotifications()
{
    BoundedEngineEventQueue queue;
    (void)queue.Push(
        Notification(4, EngineNotificationKind::BrowseToURL, "browse-a"));
    (void)queue.Push(Notification(4, EngineNotificationKind::Error, "error-a"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::BackendStateChanged, "state"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::HealthChanged, "health"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::BrowseToURL, "browse-b"));
    (void)queue.Push(Notification(4, EngineNotificationKind::Error, "error-b"));
    (void)queue.Push(Notification(4, EngineNotificationKind::Unknown, "future-a"));
    (void)queue.Push(Notification(4, EngineNotificationKind::Unknown, "future-b"));

    std::vector<EngineEvent> drained = queue.Drain();
    Require(drained.size() == 8,
            "distinct semantics and repeated edge notifications must all survive");
    const std::vector<std::string> expected = {
        "browse-a", "error-a", "state", "health", "browse-b", "error-b",
        "future-a", "future-b"};
    for (size_t index = 0; index < expected.size(); ++index)
    {
        Require(std::string(drained[index].payload.begin(), drained[index].payload.end()) ==
                    expected[index],
                "edge-triggered notification order must be preserved");
    }
}

void TestEventQueueCoalescesOnlyMatchingSnapshots()
{
    BoundedEngineEventQueue queue;
    (void)queue.Push(
        Notification(4, EngineNotificationKind::BackendStateChanged, "state-4-old"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::BrowseToURL, "browse"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::HealthChanged, "health-old"));
    (void)queue.Push(
        Notification(5, EngineNotificationKind::BackendStateChanged, "state-5"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::BackendStateChanged, "state-4-new"));
    (void)queue.Push(
        Notification(4, EngineNotificationKind::HealthChanged, "health-new"));

    std::vector<EngineEvent> drained = queue.Drain();
    Require(drained.size() == 4,
            "only same-generation snapshots of the same semantic type may coalesce");
    const std::vector<std::string> expected = {
        "browse", "state-5", "state-4-new", "health-new"};
    for (size_t index = 0; index < expected.size(); ++index)
    {
        Require(std::string(drained[index].payload.begin(), drained[index].payload.end()) ==
                    expected[index],
                "coalescing must move each newest snapshot to its chronological position");
    }
    Require(queue.DroppedCount() == 2,
            "coalesced snapshots must be counted as backpressure drops");
}

void TestEventQueueBoundsWithoutSacrificingEdgesToSnapshots()
{
    BoundedEngineEventQueue queue;
    for (size_t index = 0; index < tailscale_harmony::kEngineEventMaximumPending; ++index)
    {
        (void)queue.Push(Notification(4, EngineNotificationKind::BrowseToURL,
                                      "browse-" + std::to_string(index)));
    }

    EngineEvent log;
    log.generation = 4;
    log.type = EngineEventType::Log;
    log.message = "low-priority-log";
    Require(!queue.Push(std::move(log)),
            "incoming log must be dropped before queued auth edges");
    Require(!queue.Push(
                Notification(4, EngineNotificationKind::HealthChanged, "health")),
            "incoming snapshot must be dropped before queued auth edges");
    Require(queue.Size() == tailscale_harmony::kEngineEventMaximumPending,
            "event queue must remain bounded");

    (void)queue.Push(Notification(4, EngineNotificationKind::Error, "new-error"));
    std::vector<EngineEvent> drained = queue.Drain();
    Require(drained.size() == tailscale_harmony::kEngineEventMaximumPending,
            "unavoidable edge pressure must still preserve the queue bound");
    Require(std::string(drained.front().payload.begin(), drained.front().payload.end()) ==
                "browse-1",
            "only the oldest edge may be evicted when no lower-priority event exists");
    Require(std::string(drained.back().payload.begin(), drained.back().payload.end()) ==
                "new-error",
            "new edge notification must retain chronological position");
    Require(queue.DroppedCount() == 3,
            "all overflow decisions must be observable in the drop count");

    BoundedEngineEventQueue mixed;
    EngineEvent queued_log;
    queued_log.generation = 4;
    queued_log.type = EngineEventType::Log;
    queued_log.message = "evict-me";
    (void)mixed.Push(std::move(queued_log));
    for (size_t index = 1; index < tailscale_harmony::kEngineEventMaximumPending; ++index)
    {
        (void)mixed.Push(
            Notification(4, EngineNotificationKind::BrowseToURL, "edge"));
    }
    (void)mixed.Push(Notification(4, EngineNotificationKind::Error, "last-error"));
    std::vector<EngineEvent> mixed_drained = mixed.Drain();
    Require(mixed_drained.size() == tailscale_harmony::kEngineEventMaximumPending,
            "mixed queue must remain bounded");
    for (const EngineEvent &event : mixed_drained)
    {
        Require(event.type != EngineEventType::Log,
                "queued logs must be evicted before semantic edges");
    }
}

} // namespace

int main()
{
    const std::vector<std::pair<std::string, std::function<void()>>> tests = {
        {"broker round trip", TestBrokerRoundTripCopiesResponse},
        {"broker fail closed", TestBrokerFailsClosedWithoutReadyDispatcher},
        {"broker timeout", TestBrokerTimeoutRemovesRequest},
        {"broker dispatcher exception", TestBrokerContainsDispatcherExceptions},
        {"broker cancellation", TestBrokerCancellationWakesWaiter},
        {"authoritative notification generation",
         TestNormalizedNotificationUsesAuthoritativeHostGeneration},
        {"semantic notification preservation",
         TestEventQueuePreservesSemanticNotifications},
        {"safe snapshot coalescing", TestEventQueueCoalescesOnlyMatchingSnapshots},
        {"bounded event priority",
         TestEventQueueBoundsWithoutSacrificingEdgesToSnapshots},
    };

    size_t passed = 0;
    for (const auto &test : tests)
    {
        try
        {
            test.second();
            ++passed;
        }
        catch (const std::exception &error)
        {
            std::cerr << "FAIL: " << test.first << ": " << error.what() << '\n';
        }
    }
    std::cout << passed << '/' << tests.size() << " engine bridge core tests passed\n";
    return passed == tests.size() ? 0 : 1;
}
