/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#include "engine_abi.h"
#include "data_path_manager.h"
#include "probe_abi.h"
#include "tailscale_harmony.h"
#include "tun_worker.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <exception>
#include <fcntl.h>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>
#include <sys/resource.h>
#include <sys/socket.h>
#include <thread>
#include <utility>
#include <vector>
#include <unistd.h>

namespace {

using tailscale_harmony::TunStats;
using tailscale_harmony::TunWorker;
using namespace std::chrono_literals;

class FakeGoProbeApi final : public tailscale_harmony::GoProbeApi {
public:
    ~FakeGoProbeApi() override
    {
        std::string ignored;
        (void)Stop(&ignored);
    }

    tailscale_harmony::GoRuntimeInfo RuntimeInfo() const override
    {
        tailscale_harmony::GoRuntimeInfo info;
        info.available = true;
        info.shared_library_loaded = true;
        info.mode = "GoProbe";
        info.abi_version = 0x01000000U;
        info.go_version = "go-test";
        info.target_os = "openharmony";
        info.target_architecture = "arm64";
        return info;
    }

    bool Start(std::string *error) override
    {
        if (running_) {
            if (error != nullptr) {
                *error = "already running";
            }
            return false;
        }
        running_ = true;
        stats_.running = true;
        stats_.goroutines_started++;
        return true;
    }

    bool AttachTunFd(int owned_fd, std::string *error) override
    {
        if (reject_attach_ || !running_ || owned_fd < 0 || owned_fd_ != -1) {
            if (error != nullptr) {
                *error = "attach rejected";
            }
            return false;
        }
        owned_fd_ = owned_fd;
        return true;
    }

    bool RunStress(uint64_t iterations, std::string *error) override
    {
        if (!running_) {
            if (error != nullptr) {
                *error = "not running";
            }
            return false;
        }
        stats_.calls += iterations;
        return true;
    }

    tailscale_harmony::GoProbeStats Stats() const override
    {
        return stats_;
    }

    bool Stop(std::string *error) noexcept override
    {
        if (owned_fd_ != -1) {
            close(owned_fd_);
            owned_fd_ = -1;
        }
        if (running_) {
            stats_.goroutines_stopped++;
        }
        running_ = false;
        stats_.running = false;
        if (error != nullptr) {
            error->clear();
        }
        return true;
    }

    int OwnedFd() const
    {
        return owned_fd_;
    }

    void SetRejectAttach(bool reject)
    {
        reject_attach_ = reject;
    }

private:
    bool running_ = false;
    bool reject_attach_ = false;
    int owned_fd_ = -1;
    tailscale_harmony::GoProbeStats stats_;
};

class UniqueFd {
public:
    explicit UniqueFd(int fd = -1) : fd_(fd) {}
    ~UniqueFd()
    {
        Reset();
    }

    UniqueFd(const UniqueFd &) = delete;
    UniqueFd &operator=(const UniqueFd &) = delete;

    UniqueFd(UniqueFd &&other) noexcept : fd_(other.Release()) {}
    UniqueFd &operator=(UniqueFd &&other) noexcept
    {
        if (this != &other) {
            Reset(other.Release());
        }
        return *this;
    }

    int Get() const
    {
        return fd_;
    }

    int Release()
    {
        const int released = fd_;
        fd_ = -1;
        return released;
    }

    void Reset(int replacement = -1)
    {
        if (fd_ != -1) {
            close(fd_);
        }
        fd_ = replacement;
    }

private:
    int fd_;
};

struct SocketPair {
    UniqueFd reader;
    UniqueFd writer;
};

[[noreturn]] void Fail(const std::string &message)
{
    throw std::runtime_error(message);
}

void Require(bool condition, const std::string &message)
{
    if (!condition) {
        Fail(message);
    }
}

template <typename Left, typename Right>
void RequireEqual(const Left &left, const Right &right, const std::string &message)
{
    if (!(left == right)) {
        Fail(message + " (actual=" + std::to_string(left) + ", expected=" +
             std::to_string(right) + ")");
    }
}

SocketPair CreateSocketPair()
{
    int descriptors[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_DGRAM, 0, descriptors) != 0) {
        Fail(std::string("socketpair failed: ") + std::strerror(errno));
    }
    return {UniqueFd(descriptors[0]), UniqueFd(descriptors[1])};
}

SocketPair CreateStreamSocketPair()
{
    int descriptors[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, descriptors) != 0) {
        Fail(std::string("stream socketpair failed: ") + std::strerror(errno));
    }
    return {UniqueFd(descriptors[0]), UniqueFd(descriptors[1])};
}

void SendPacket(int fd, const std::vector<uint8_t> &packet)
{
    const ssize_t result = send(fd, packet.data(), packet.size(), 0);
    if (result != static_cast<ssize_t>(packet.size())) {
        Fail(std::string("send failed: ") + std::strerror(errno));
    }
}

template <typename Predicate>
bool WaitUntil(Predicate predicate, std::chrono::milliseconds timeout = 1500ms)
{
    const auto deadline = std::chrono::steady_clock::now() + timeout;
    do {
        if (predicate()) {
            return true;
        }
        std::this_thread::sleep_for(2ms);
    } while (std::chrono::steady_clock::now() < deadline);
    return predicate();
}

size_t CountOpenDescriptors()
{
    rlimit descriptor_limit{};
    if (getrlimit(RLIMIT_NOFILE, &descriptor_limit) != 0) {
        Fail(std::string("getrlimit failed: ") + std::strerror(errno));
    }
    const rlim_t scan_limit =
        descriptor_limit.rlim_cur == RLIM_INFINITY ? 4096 : std::min<rlim_t>(descriptor_limit.rlim_cur, 4096);

    size_t count = 0;
    for (int fd = 0; fd < static_cast<int>(scan_limit); ++fd) {
        errno = 0;
        if (fcntl(fd, F_GETFD) != -1 || errno != EBADF) {
            ++count;
        }
    }
    return count;
}

void TestInvalidDescriptorAndIdempotentStop()
{
    TunWorker worker;
    worker.Stop();
    worker.Stop();

    int error_code = 0;
    std::string error_message;
    Require(!worker.Start(-1, &error_code, &error_message), "Start(-1) must fail");
    RequireEqual(error_code, EBADF, "Start(-1) must return EBADF");
    Require(!error_message.empty(), "invalid descriptor error must be actionable");

    const TunStats stats = worker.GetStats();
    Require(!stats.running, "invalid start must not leave the worker running");
    RequireEqual(stats.last_errno, EBADF, "stats must retain the invalid descriptor errno");
}

void TestStartTwice()
{
    SocketPair sockets = CreateSocketPair();
    TunWorker worker;
    Require(worker.Start(sockets.reader.Get()), "first Start must succeed");

    int error_code = 0;
    std::string error_message;
    Require(!worker.Start(sockets.reader.Get(), &error_code, &error_message), "second Start must fail");
    RequireEqual(error_code, EALREADY, "second Start must return EALREADY");
    Require(!error_message.empty(), "start-twice error must be actionable");
    Require(worker.GetStats().running, "start-twice rejection must not stop the active reader");

    worker.Stop();
    worker.Stop();
}

void TestPacketAccountingAndDescriptorOwnership()
{
    SocketPair sockets = CreateSocketPair();
    TunWorker worker;
    Require(worker.Start(sockets.reader.Get()), "packet-accounting Start must succeed");

    // Closing the caller's descriptor proves the worker reads its own duplicate.
    sockets.reader.Reset();

    std::vector<uint8_t> ipv4(20, 0);
    ipv4[0] = 0x45;
    ipv4[2] = 0;
    ipv4[3] = 20;
    std::vector<uint8_t> ipv6(40, 0);
    ipv6[0] = 0x60;
    const std::vector<uint8_t> short_ipv4 = {0x45, 0, 0, 4};
    const std::vector<uint8_t> unsupported = {0x10};
    std::vector<uint8_t> invalid_ipv4_length(20, 0);
    invalid_ipv4_length[0] = 0x45;
    invalid_ipv4_length[3] = 10;
    std::vector<uint8_t> short_ipv6(10, 0);
    short_ipv6[0] = 0x60;
    std::vector<uint8_t> truncated_ipv6_payload(40, 0);
    truncated_ipv6_payload[0] = 0x60;
    truncated_ipv6_payload[5] = 1;
    std::vector<uint8_t> oversized_ipv4_header(20, 0);
    oversized_ipv4_header[0] = 0x46;
    oversized_ipv4_header[3] = 20;

    SendPacket(sockets.writer.Get(), ipv4);
    SendPacket(sockets.writer.Get(), ipv6);
    SendPacket(sockets.writer.Get(), short_ipv4);
    SendPacket(sockets.writer.Get(), unsupported);
    SendPacket(sockets.writer.Get(), invalid_ipv4_length);
    SendPacket(sockets.writer.Get(), short_ipv6);
    SendPacket(sockets.writer.Get(), truncated_ipv6_payload);
    SendPacket(sockets.writer.Get(), oversized_ipv4_header);

    Require(WaitUntil([&worker] { return worker.GetStats().packets_read == 8; }),
            "worker did not account for all packets");
    const TunStats stats = worker.GetStats();
    RequireEqual(stats.packets_read, uint64_t{8}, "total packet count");
    RequireEqual(stats.bytes_read, uint64_t{155}, "total byte count");
    RequireEqual(stats.ipv4_packets, uint64_t{1}, "IPv4 packet count");
    RequireEqual(stats.ipv6_packets, uint64_t{1}, "IPv6 packet count");
    RequireEqual(stats.malformed_packets, uint64_t{6}, "malformed packet count");
    RequireEqual(stats.last_errno, 0, "valid packet reads must not set errno");

    worker.Stop();
    Require(!worker.GetStats().running, "Stop must clear running before it returns");
}

void TestCancellationAndDescriptorCleanup()
{
    SocketPair sockets = CreateSocketPair();
    const size_t baseline = CountOpenDescriptors();

    TunWorker worker;
    Require(worker.Start(sockets.reader.Get()), "cancellation Start must succeed");
    Require(WaitUntil([&worker] { return worker.GetStats().running; }), "worker did not enter running state");
    const size_t while_running = CountOpenDescriptors();
    Require(while_running >= baseline + 3, "worker must own a TUN duplicate and both cancellation pipe ends");

    const auto started = std::chrono::steady_clock::now();
    worker.Stop();
    const auto elapsed = std::chrono::steady_clock::now() - started;
    Require(elapsed < 1s, "Stop must wake a reader blocked in poll");
    RequireEqual(CountOpenDescriptors(), baseline, "Stop must release all worker-owned descriptors");

    worker.Stop();
    RequireEqual(CountOpenDescriptors(), baseline, "repeated Stop must not close caller descriptors");
}

void TestConcurrentStatsReads()
{
    SocketPair sockets = CreateSocketPair();
    TunWorker worker;
    Require(worker.Start(sockets.reader.Get()), "concurrency Start must succeed");

    std::atomic<bool> readers_done{false};
    std::atomic<bool> monotonic{true};
    std::vector<std::thread> readers;
    for (int index = 0; index < 4; ++index) {
        readers.emplace_back([&worker, &readers_done, &monotonic] {
            uint64_t previous = 0;
            while (!readers_done.load(std::memory_order_acquire)) {
                const TunStats stats = worker.GetStats();
                if (stats.packets_read < previous) {
                    monotonic.store(false, std::memory_order_release);
                }
                previous = stats.packets_read;
            }
        });
    }

    std::vector<uint8_t> ipv4(20, 0);
    ipv4[0] = 0x45;
    ipv4[3] = 20;
    std::string send_error;
    for (int packet = 0; packet < 200; ++packet) {
        const auto send_deadline = std::chrono::steady_clock::now() + 1s;
        for (;;) {
            const ssize_t result = send(sockets.writer.Get(), ipv4.data(), ipv4.size(), 0);
            if (result == static_cast<ssize_t>(ipv4.size())) {
                break;
            }
            if ((errno == ENOBUFS || errno == EAGAIN || errno == EINTR) &&
                std::chrono::steady_clock::now() < send_deadline) {
                std::this_thread::sleep_for(1ms);
                continue;
            }
            send_error = std::string("concurrent send failed: ") + std::strerror(errno);
            break;
        }
        if (!send_error.empty()) {
            break;
        }
    }
    const bool received_all =
        WaitUntil([&worker] { return worker.GetStats().packets_read == 200; }, 2500ms);
    readers_done.store(true, std::memory_order_release);
    for (std::thread &reader : readers) {
        reader.join();
    }

    Require(send_error.empty(), send_error);
    Require(received_all, "worker did not receive all packets during concurrent stats reads");
    Require(monotonic.load(std::memory_order_acquire), "concurrent snapshots must never move backward");
    worker.Stop();
}

void TestRepeatedStartStop()
{
    SocketPair sockets = CreateSocketPair();
    const size_t baseline = CountOpenDescriptors();
    TunWorker worker;
    std::vector<uint8_t> ipv4(20, 0);
    ipv4[0] = 0x45;
    ipv4[3] = 20;

    for (int cycle = 0; cycle < 25; ++cycle) {
        Require(worker.Start(sockets.reader.Get()), "repeated-cycle Start must succeed");
        SendPacket(sockets.writer.Get(), ipv4);
        Require(WaitUntil([&worker] { return worker.GetStats().packets_read == 1; }),
                "repeated-cycle packet was not read");
        worker.Stop();

        const TunStats stats = worker.GetStats();
        Require(!stats.running, "repeated-cycle Stop must join the worker");
        RequireEqual(stats.packets_read, uint64_t{1}, "stats must reset for each cycle");
        RequireEqual(
            CountOpenDescriptors(), baseline, "repeated cycles must not leak native descriptors");
    }
}

void TestNaturalFailureCleanupAndRestart()
{
    SocketPair failed_sockets = CreateStreamSocketPair();
    TunWorker worker;
    Require(worker.Start(failed_sockets.reader.Get()), "failure-path Start must succeed");
    failed_sockets.writer.Reset();

    Require(WaitUntil([&worker] { return !worker.GetStats().running; }),
            "peer close must terminate the worker");
    RequireEqual(worker.GetStats().last_errno, EPIPE, "peer close must report EPIPE");

    int error_code = 0;
    std::string error_message;
    Require(!worker.Start(failed_sockets.reader.Get(), &error_code, &error_message),
            "completed worker must require explicit cleanup");
    RequireEqual(error_code, EALREADY, "completed worker must report awaiting cleanup");
    worker.Stop();

    SocketPair replacement = CreateSocketPair();
    Require(worker.Start(replacement.reader.Get()), "restart after failure cleanup must succeed");
    std::vector<uint8_t> ipv4(20, 0);
    ipv4[0] = 0x45;
    ipv4[3] = 20;
    SendPacket(replacement.writer.Get(), ipv4);
    Require(WaitUntil([&worker] { return worker.GetStats().ipv4_packets == 1; }),
            "restarted worker did not read a packet");
    worker.Stop();
}

ts_result TestSecureStoreGet(void *, const char *, uint8_t **value, size_t *value_length)
{
    if (value != nullptr) {
        *value = nullptr;
    }
    if (value_length != nullptr) {
        *value_length = 0;
    }
    return TS_RESULT_NOT_SUPPORTED;
}

void TestEngineAbiStubLifecycleAndOwnership()
{
    RequireEqual(ts_abi_version(), TS_HARMONY_ABI_VERSION_CURRENT, "ABI version");
    RequireEqual(
        TS_HARMONY_ABI_VERSION_CURRENT, uint32_t{0x01002000U},
        "ABI 1.2 encoding");
    RequireEqual(
        static_cast<size_t>(TS_PLATFORM_CALLBACKS_V1_SIZE),
        offsetof(ts_platform_callbacks, secure_store_delete),
        "ABI 1.0 callback prefix size");
    RequireEqual(
        static_cast<size_t>(TS_PLATFORM_CALLBACKS_V1_1_SIZE),
        sizeof(ts_platform_callbacks),
        "ABI 1.1 callback size");
    Require(std::string(ts_engine_mode()) == "Stub", "stub must identify itself explicitly");
    Require(std::string(ts_engine_build_version()).find("stub") != std::string::npos,
            "stub build version must be explicit");

    ts_platform_callbacks callbacks{};
    callbacks.struct_size = sizeof(callbacks);
    callbacks.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;

    ts_platform_callbacks invalid_callbacks = callbacks;
    invalid_callbacks.struct_size = TS_PLATFORM_CALLBACKS_HEADER_SIZE - 1U;
    ts_engine *invalid_engine = reinterpret_cast<ts_engine *>(uintptr_t{1});
    RequireEqual(
        ts_engine_create(&invalid_callbacks, "", &invalid_engine), TS_RESULT_ABI_MISMATCH,
        "undersized callback header must be rejected");
    Require(invalid_engine == nullptr, "failed create must clear the output handle");

    invalid_callbacks = callbacks;
    invalid_callbacks.abi_version =
        TS_HARMONY_ABI_VERSION_ENCODE(TS_HARMONY_ABI_VERSION_MAJOR + 1U, 0, 0);
    RequireEqual(
        ts_engine_create(&invalid_callbacks, "", &invalid_engine), TS_RESULT_ABI_MISMATCH,
        "different-major callbacks must be rejected");

    invalid_callbacks = callbacks;
    invalid_callbacks.secure_store_get = TestSecureStoreGet;
    RequireEqual(
        ts_engine_create(&invalid_callbacks, "", &invalid_engine), TS_RESULT_INVALID_ARGUMENT,
        "secure-store get without matching free must be rejected");

    ts_platform_callbacks header_only_callbacks{};
    header_only_callbacks.struct_size = TS_PLATFORM_CALLBACKS_HEADER_SIZE;
    header_only_callbacks.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
    ts_engine *prefix_compatible_engine = nullptr;
    RequireEqual(
        ts_engine_create(&header_only_callbacks, "", &prefix_compatible_engine), TS_RESULT_OK,
        "same-major callback prefix must remain compatible");
    RequireEqual(
        ts_engine_destroy(&prefix_compatible_engine), TS_RESULT_OK,
        "prefix-compatible engine destroy");

    ts_engine *invalid_role_engine = reinterpret_cast<ts_engine *>(uintptr_t{1});
    RequireEqual(
        ts_engine_create_v2(
            &callbacks,
            "",
            static_cast<ts_engine_role>(0),
            &invalid_role_engine),
        TS_RESULT_INVALID_ARGUMENT,
        "versioned create must reject an unknown runtime role");
    Require(
        invalid_role_engine == nullptr,
        "failed role-aware create must clear the output handle");

    ts_engine *authentication_engine = nullptr;
    RequireEqual(
        ts_engine_create_v2(
            &callbacks,
            "",
            TS_ENGINE_ROLE_AUTHENTICATION,
            &authentication_engine),
        TS_RESULT_OK,
        "authentication engine create");
    RequireEqual(
        ts_engine_start(authentication_engine),
        TS_RESULT_OK,
        "authentication engine start");
    RequireEqual(
        ts_engine_attach_tun(authentication_engine, STDIN_FILENO, 1280U),
        TS_RESULT_NOT_SUPPORTED,
        "authentication role must reject TUN attach");
    RequireEqual(
        ts_engine_detach_tun(authentication_engine),
        TS_RESULT_NOT_SUPPORTED,
        "authentication role must reject TUN detach");
    RequireEqual(
        ts_engine_destroy(&authentication_engine),
        TS_RESULT_OK,
        "authentication engine destroy");

    ts_engine *engine = nullptr;
    RequireEqual(ts_engine_create(&callbacks, "", &engine), TS_RESULT_OK, "engine create");
    Require(engine != nullptr, "engine create must return an opaque handle");
    RequireEqual(ts_engine_start(engine), TS_RESULT_OK, "engine start");
    RequireEqual(
        ts_engine_start(engine), TS_RESULT_ALREADY_RUNNING, "engine start must reject a second start");
    RequireEqual(
        ts_engine_set_platform_ready(engine, 1), TS_RESULT_NOT_SUPPORTED,
        "stub must reject platform readiness explicitly");
    RequireEqual(
        ts_engine_watch_notifications(engine, 1), TS_RESULT_NOT_SUPPORTED,
        "stub must reject notification watching explicitly");
    RequireEqual(
        ts_engine_network_changed(engine), TS_RESULT_NOT_SUPPORTED,
        "stub must reject network changes explicitly");
    constexpr char physical_network_json[] =
        "{\"schema\":1,\"available\":true,\"defaultRouteInterface\":\"wlan0\","
        "\"dnsServers\":[\"1.1.1.1\"]}";
    RequireEqual(
        ts_engine_network_changed_v2(
            engine,
            reinterpret_cast<const uint8_t *>(physical_network_json),
            sizeof(physical_network_json) - 1U),
        TS_RESULT_NOT_SUPPORTED,
        "stub must reject physical-network snapshots explicitly");
    RequireEqual(
        ts_engine_network_changed_v2(engine, nullptr, 0U),
        TS_RESULT_INVALID_ARGUMENT,
        "physical-network snapshot bytes are required");
    RequireEqual(
        ts_engine_network_changed_v2(
            engine,
            reinterpret_cast<const uint8_t *>(physical_network_json),
            TS_PHYSICAL_NETWORK_MAX_SNAPSHOT_LENGTH + 1U),
        TS_RESULT_LIMIT_EXCEEDED,
        "physical-network snapshot bound must be enforced");

    uint8_t *response = nullptr;
    size_t response_length = 0;
    int status_code = 0;
    RequireEqual(
        ts_engine_localapi(
            engine, "GET", "/localapi/v0/status", nullptr, 0, &response, &response_length,
            &status_code),
        TS_RESULT_OK, "stub LocalAPI call");
    Require(response != nullptr, "successful LocalAPI call must return an owned response");
    RequireEqual(status_code, 501, "stub LocalAPI status");
    const std::string response_text(reinterpret_cast<char *>(response), response_length);
    Require(response_text.find("\"mode\":\"Stub\"") != std::string::npos,
            "stub LocalAPI response must identify stub mode");
    ts_buffer_free(response);
    response = nullptr;

    ts_localapi_request request{};
    request.struct_size = sizeof(request);
    request.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
    request.method = "GET";
    request.method_length = 3;
    request.path = "/localapi/v0/status";
    request.path_length = std::strlen(request.path);
    request.timeout_ms = 1000;
    ts_localapi_response structured_response{};
    structured_response.struct_size = sizeof(structured_response);
    structured_response.abi_version = TS_HARMONY_ABI_VERSION_CURRENT;
    RequireEqual(
        ts_engine_localapi_v1(engine, &request, &structured_response),
        TS_RESULT_OK,
        "versioned stub LocalAPI call");
    RequireEqual(structured_response.status_code, 501, "versioned stub LocalAPI status");
    Require(
        std::string(structured_response.content_type) == "application/json",
        "versioned LocalAPI content type");
    Require(
        structured_response.response_body != nullptr &&
            structured_response.response_body_length != 0,
        "versioned LocalAPI must return an owned body");
    ts_buffer_free(structured_response.response_body);
    structured_response.response_body = nullptr;

    request.timeout_ms = TS_LOCALAPI_MIN_TIMEOUT_MS - 1U;
    RequireEqual(
        ts_engine_localapi_v1(engine, &request, &structured_response),
        TS_RESULT_INVALID_ARGUMENT,
        "versioned LocalAPI must reject an invalid timeout");
    request.timeout_ms = 1000;

    const size_t baseline = CountOpenDescriptors();
    SocketPair sockets = CreateSocketPair();
    RequireEqual(
        ts_engine_attach_tun(engine, sockets.reader.Get(), 1280U),
        TS_RESULT_OK,
        "attach TUN fd");
    sockets.reader.Reset();
    RequireEqual(
        CountOpenDescriptors(), baseline + 2,
        "engine duplicate must survive caller descriptor close without leaking extras");
    RequireEqual(ts_engine_detach_tun(engine), TS_RESULT_OK, "first TUN detach");
    RequireEqual(ts_engine_detach_tun(engine), TS_RESULT_OK, "second TUN detach");
    RequireEqual(
        CountOpenDescriptors(), baseline + 1,
        "TUN detach must close only the engine duplicate");
    RequireEqual(
        ts_engine_set_tun_fd(engine, sockets.writer.Get()),
        TS_RESULT_OK,
        "legacy set TUN fd compatibility");

    RequireEqual(ts_engine_stop(engine), TS_RESULT_OK, "first engine stop");
    RequireEqual(ts_engine_stop(engine), TS_RESULT_OK, "second engine stop");
    RequireEqual(
        ts_engine_set_tun_fd(engine, sockets.writer.Get()), TS_RESULT_INVALID_STATE,
        "set TUN fd after stop must be rejected");
    RequireEqual(
        CountOpenDescriptors(), baseline + 1, "engine stop must close only the engine TUN duplicate");
    sockets.writer.Reset();
    RequireEqual(CountOpenDescriptors(), baseline, "test peer cleanup");

    RequireEqual(ts_engine_destroy(&engine), TS_RESULT_OK, "first engine destroy");
    Require(engine == nullptr, "destroy must null the opaque handle");
    RequireEqual(ts_engine_destroy(&engine), TS_RESULT_OK, "second engine destroy");
    RequireEqual(ts_engine_destroy(nullptr), TS_RESULT_OK, "destroy(NULL) must be idempotent");

    Require(tailscale_harmony::NativeSelfTest(), "native ABI self-test must pass");
}

void TestGoProbeAbiLayout()
{
    RequireEqual(
        TS_PROBE_ABI_VERSION_CURRENT, uint32_t{0x01000000U},
        "GoProbe ABI encoding");
    RequireEqual(
        sizeof(ts_probe_callbacks), size_t{40},
        "GoProbe callback layout on the 64-bit target ABI");
    RequireEqual(
        sizeof(ts_probe_stats), size_t{96},
        "GoProbe stats layout on the 64-bit target ABI");
    RequireEqual(
        static_cast<size_t>(TS_PROBE_CALLBACKS_HEADER_SIZE),
        offsetof(ts_probe_callbacks, context),
        "GoProbe callback header size");
    RequireEqual(
        static_cast<size_t>(TS_PROBE_STATS_HEADER_SIZE),
        offsetof(ts_probe_stats, calls),
        "GoProbe stats header size");
}

void TestDataPathReaderMutualExclusionAndGoOwnership()
{
    {
        tailscale_harmony::DataPathManager stub_manager;
        const tailscale_harmony::GoRuntimeInfo info = stub_manager.RuntimeInfo();
        Require(!info.available, "Stub build must report GoProbe unavailable");
        Require(info.mode == "Stub", "default host build must identify Stub mode");
        std::string error;
        Require(
            !stub_manager.StartGoProbe(&error),
            "Stub build must reject GoProbe start without fallback");
        Require(
            error.find("unavailable") != std::string::npos,
            "Stub rejection must be explicit");
    }

    {
        auto fake = std::make_unique<FakeGoProbeApi>();
        tailscale_harmony::DataPathManager manager(std::move(fake));
        SocketPair sockets = CreateSocketPair();
        int error_code = 0;
        std::string error;
        Require(
            manager.StartCppReader(sockets.reader.Get(), &error_code, &error),
            "C++ reader must start");
        Require(
            !manager.StartGoProbe(&error),
            "GoProbe must be rejected while the C++ reader owns the queue");
        Require(
            manager.ReaderMode() == tailscale_harmony::DataPathReaderMode::CppReader,
            "rejected Go start must preserve C++ mode");
        Require(manager.StopCppReader(&error), "C++ reader stop must succeed");
    }

    const size_t baseline = CountOpenDescriptors();
    SocketPair sockets = CreateSocketPair();
    auto fake = std::make_unique<FakeGoProbeApi>();
    FakeGoProbeApi *fake_observer = fake.get();
    tailscale_harmony::DataPathManager manager(std::move(fake));
    std::string error;

    Require(manager.StartGoProbe(&error), "GoProbe must start");
    int error_code = 0;
    Require(
        !manager.StartCppReader(sockets.reader.Get(), &error_code, &error),
        "C++ reader must be rejected while GoProbe owns the queue");
    RequireEqual(error_code, EALREADY, "mutual-exclusion error code");

    Require(
        manager.AttachTunToGoProbe(sockets.reader.Get(), &error),
        "GoProbe TUN attach must succeed");
    Require(fake_observer->OwnedFd() >= 0, "GoProbe must own the transferred duplicate");
    RequireEqual(
        CountOpenDescriptors(), baseline + 3,
        "attach must add exactly one close-on-exec duplicate");

    sockets.reader.Reset();
    Require(
        fcntl(fake_observer->OwnedFd(), F_GETFD) != -1,
        "Go-owned duplicate must survive caller descriptor close");
    RequireEqual(
        CountOpenDescriptors(), baseline + 2,
        "closing the original must not close the Go-owned duplicate");
    Require(
        manager.RunGoStress(100, &error), "fake Go stress cycle must execute");
    RequireEqual(manager.GoStats().calls, uint64_t{100}, "Go stress call count");

    Require(manager.StopGoProbe(&error), "GoProbe stop must succeed");
    RequireEqual(
        CountOpenDescriptors(), baseline + 1,
        "GoProbe stop must close exactly its transferred descriptor");
    sockets.writer.Reset();
    RequireEqual(CountOpenDescriptors(), baseline, "test peer cleanup");
    Require(
        manager.ReaderMode() == tailscale_harmony::DataPathReaderMode::None,
        "GoProbe stop must release the reader mode");

    const size_t failure_baseline = CountOpenDescriptors();
    SocketPair rejected_sockets = CreateSocketPair();
    auto rejecting_fake = std::make_unique<FakeGoProbeApi>();
    FakeGoProbeApi *rejecting_observer = rejecting_fake.get();
    rejecting_observer->SetRejectAttach(true);
    tailscale_harmony::DataPathManager rejecting_manager(
        std::move(rejecting_fake));
    Require(rejecting_manager.StartGoProbe(&error), "rejecting fake must start");
    Require(
        !rejecting_manager.AttachTunToGoProbe(rejected_sockets.reader.Get(), &error),
        "failed Go attach must be reported");
    RequireEqual(
        CountOpenDescriptors(), failure_baseline + 2,
        "failed Go attach must close the unconsumed C++ duplicate");
    RequireEqual(
        rejecting_observer->OwnedFd(), -1,
        "Go must not own a descriptor after rejected transfer");
    Require(rejecting_manager.StopGoProbe(&error), "rejecting fake stop");
    rejected_sockets.reader.Reset();
    rejected_sockets.writer.Reset();
    RequireEqual(
        CountOpenDescriptors(), failure_baseline,
        "failed-attach test must release all descriptors");
}

} // namespace

int main()
{
    const std::vector<std::pair<const char *, std::function<void()>>> tests = {
        {"invalid descriptor and idempotent stop", TestInvalidDescriptorAndIdempotentStop},
        {"start twice", TestStartTwice},
        {"packet accounting and descriptor ownership", TestPacketAccountingAndDescriptorOwnership},
        {"cancellation and descriptor cleanup", TestCancellationAndDescriptorCleanup},
        {"concurrent stats reads", TestConcurrentStatsReads},
        {"repeated start and stop", TestRepeatedStartStop},
        {"natural failure cleanup and restart", TestNaturalFailureCleanupAndRestart},
        {"engine ABI stub lifecycle and ownership", TestEngineAbiStubLifecycleAndOwnership},
        {"GoProbe C ABI layout", TestGoProbeAbiLayout},
        {"data-path reader mutual exclusion and Go ownership",
         TestDataPathReaderMutualExclusionAndGoOwnership},
    };

    size_t passed = 0;
    for (const auto &test : tests) {
        try {
            test.second();
            ++passed;
            std::cout << "[PASS] " << test.first << '\n';
        } catch (const std::exception &error) {
            std::cerr << "[FAIL] " << test.first << ": " << error.what() << '\n';
        }
    }

    std::cout << passed << '/' << tests.size() << " native tests passed\n";
    return passed == tests.size() ? 0 : 1;
}
