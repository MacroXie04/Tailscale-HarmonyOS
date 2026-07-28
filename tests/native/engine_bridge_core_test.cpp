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
#include <thread>
#include <vector>

namespace
{

using namespace std::chrono_literals;
using tailscale_harmony::BoundedEngineEventQueue;
using tailscale_harmony::EngineEvent;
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

void TestEventQueueCoalescesStateAndBoundsLogs()
{
    BoundedEngineEventQueue queue;
    EngineEvent first;
    first.generation = 4;
    first.type = EngineEventType::StateChanged;
    first.payload = {1};
    (void)queue.Push(std::move(first));

    EngineEvent newest;
    newest.generation = 4;
    newest.type = EngineEventType::StateChanged;
    newest.payload = {2, 3};
    (void)queue.Push(std::move(newest));
    Require(queue.Size() == 1, "state snapshots must coalesce");
    std::vector<EngineEvent> drained = queue.Drain();
    Require(drained.size() == 1 && drained[0].payload == std::vector<uint8_t>({2, 3}),
            "coalescing must retain the newest state");

    for (size_t index = 0; index < tailscale_harmony::kEngineEventMaximumPending + 10U; ++index)
    {
        EngineEvent log;
        log.generation = 4;
        log.type = EngineEventType::Log;
        log.message = std::to_string(index);
        (void)queue.Push(std::move(log));
    }
    Require(queue.Size() == tailscale_harmony::kEngineEventMaximumPending,
            "event queue must remain bounded");
    Require(queue.DroppedCount() >= 11, "queue must account for coalesced and dropped events");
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
        {"bounded event queue", TestEventQueueCoalescesStateAndBoundsLogs},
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
