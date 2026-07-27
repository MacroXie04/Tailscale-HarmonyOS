/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Host/device loader for the versioned Go probe ABI. It deliberately resolves
 * every symbol through dlopen/dlsym so the test covers the produced shared
 * library rather than a second static copy of the implementation.
 */

#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "../probe_abi.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

typedef struct probe_api {
    uint32_t (*abi_version)(void);
    char *(*runtime_version)(void);
    char *(*target_os)(void);
    char *(*target_architecture)(void);
    char *(*runtime_indicator)(void);
    char *(*build_commit)(void);
    char *(*patch_manifest_hash)(void);
    char *(*result_string)(ts_probe_result);
    ts_probe_result (*create)(ts_probe_callbacks *, ts_probe **);
    ts_probe_result (*start)(ts_probe *);
    ts_probe_result (*call)(
        ts_probe *, uint32_t, uint8_t *, size_t, uint8_t **, size_t *);
    ts_probe_result (*set_tun_fd)(ts_probe *, int);
    ts_probe_result (*get_stats)(ts_probe *, ts_probe_stats *);
    ts_probe_result (*stop)(ts_probe *);
    ts_probe_result (*destroy)(ts_probe **);
    void (*buffer_free)(void *);
} probe_api;

typedef struct callback_observer {
    atomic_uint_fast64_t logs;
    atomic_uint_fast64_t states;
    atomic_uint_fast64_t protects;
    atomic_int callback_error;
} callback_observer;

typedef struct thread_case {
    const probe_api *api;
    ts_probe *probe;
    uint64_t seed;
    atomic_int *failed;
} thread_case;

static void observe_log(
    void *opaque, int32_t level, const char *message, size_t message_length)
{
    callback_observer *observer = (callback_observer *)opaque;
    (void)level;
    if (message == NULL || message_length == 0) {
        atomic_store_explicit(
            &observer->callback_error, 1, memory_order_relaxed);
    }
    atomic_fetch_add_explicit(&observer->logs, 1, memory_order_relaxed);
}

static int32_t observe_protect(void *opaque, int socket_fd)
{
    callback_observer *observer = (callback_observer *)opaque;
    (void)socket_fd;
    atomic_fetch_add_explicit(&observer->protects, 1, memory_order_relaxed);
    return 0;
}

static void observe_state(
    void *opaque, const uint8_t *state, size_t state_length)
{
    callback_observer *observer = (callback_observer *)opaque;
    if (state == NULL || state_length == 0) {
        atomic_store_explicit(
            &observer->callback_error, 1, memory_order_relaxed);
    }
    atomic_fetch_add_explicit(&observer->states, 1, memory_order_relaxed);
}

static int load_symbol(void *library, const char *name, void *destination)
{
    void *symbol;
    const char *error;

    (void)dlerror();
    symbol = dlsym(library, name);
    error = dlerror();
    if (error != NULL || symbol == NULL) {
        fprintf(stderr, "missing symbol %s: %s\n", name,
            error == NULL ? "unknown dlsym error" : error);
        return -1;
    }
    /*
     * POSIX specifies that dlsym results can be converted to function
     * pointers. memcpy avoids compiler diagnostics on platforms that model
     * object and function pointer types separately.
     */
    memcpy(destination, &symbol, sizeof(symbol));
    return 0;
}

#define LOAD_API_SYMBOL(field, symbol_name)                                  \
    do {                                                                      \
        if (load_symbol(library, symbol_name, &api->field) != 0) {            \
            return -1;                                                        \
        }                                                                     \
    } while (0)

static int load_api(void *library, probe_api *api)
{
    memset(api, 0, sizeof(*api));
    LOAD_API_SYMBOL(abi_version, "ts_probe_abi_version");
    LOAD_API_SYMBOL(runtime_version, "ts_probe_runtime_version");
    LOAD_API_SYMBOL(target_os, "ts_probe_target_os");
    LOAD_API_SYMBOL(target_architecture, "ts_probe_target_architecture");
    LOAD_API_SYMBOL(runtime_indicator, "ts_probe_runtime_indicator");
    LOAD_API_SYMBOL(build_commit, "ts_probe_build_commit");
    LOAD_API_SYMBOL(patch_manifest_hash, "ts_probe_patch_manifest_hash");
    LOAD_API_SYMBOL(result_string, "ts_probe_result_string");
    LOAD_API_SYMBOL(create, "ts_probe_create");
    LOAD_API_SYMBOL(start, "ts_probe_start");
    LOAD_API_SYMBOL(call, "ts_probe_call");
    LOAD_API_SYMBOL(set_tun_fd, "ts_probe_set_tun_fd");
    LOAD_API_SYMBOL(get_stats, "ts_probe_get_stats");
    LOAD_API_SYMBOL(stop, "ts_probe_stop");
    LOAD_API_SYMBOL(destroy, "ts_probe_destroy");
    LOAD_API_SYMBOL(buffer_free, "ts_probe_buffer_free");
    return 0;
}

#undef LOAD_API_SYMBOL

static int expect_result(
    const probe_api *api,
    const char *operation,
    ts_probe_result actual,
    ts_probe_result expected)
{
    if (actual == expected) {
        return 0;
    }
    fprintf(stderr, "%s: got %d (%s), want %d (%s)\n",
        operation,
        actual,
        api->result_string(actual),
        expected,
        api->result_string(expected));
    return -1;
}

static int all_bytes_equal(
    const uint8_t *bytes, size_t length, uint8_t expected)
{
    size_t index;
    for (index = 0; index < length; ++index) {
        if (bytes[index] != expected) {
            return 0;
        }
    }
    return 1;
}

static void sleep_milliseconds(long milliseconds)
{
    struct timespec requested = {
        .tv_sec = milliseconds / 1000,
        .tv_nsec = (milliseconds % 1000) * 1000000L,
    };
    while (nanosleep(&requested, &requested) != 0 && errno == EINTR) {
    }
}

static int descriptor_is_open(int descriptor)
{
    errno = 0;
    return fcntl(descriptor, F_GETFD) >= 0;
}

static int wait_for_packet(
    const probe_api *api, ts_probe *probe, uint64_t minimum_packets)
{
    int attempt;
    for (attempt = 0; attempt < 200; ++attempt) {
        ts_probe_stats stats;
        memset(&stats, 0, sizeof(stats));
        stats.struct_size = TS_PROBE_STATS_V1_SIZE;
        stats.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
        if (api->get_stats(probe, &stats) != TS_PROBE_OK) {
            return -1;
        }
        if (stats.packets_read >= minimum_packets) {
            return 0;
        }
        sleep_milliseconds(5);
    }
    fprintf(stderr, "timed out waiting for the Go TUN reader\n");
    return -1;
}

static void *run_concurrent_calls(void *opaque)
{
    thread_case *test = (thread_case *)opaque;
    uint64_t iteration;
    for (iteration = 0; iteration < 250; ++iteration) {
        uint64_t input = test->seed + iteration;
        uint8_t *output = NULL;
        size_t output_length = 0;
        ts_probe_result result = test->api->call(
            test->probe,
            TS_PROBE_OPERATION_ECHO,
            (uint8_t *)&input,
            sizeof(input),
            &output,
            &output_length);
        if (result != TS_PROBE_OK || output == NULL ||
            output_length != sizeof(input) ||
            memcmp(output, &input, sizeof(input)) != 0) {
            atomic_store_explicit(test->failed, 1, memory_order_relaxed);
            test->api->buffer_free(output);
            return NULL;
        }
        test->api->buffer_free(output);
    }
    return NULL;
}

static int test_null_and_version_guards(const probe_api *api)
{
    ts_probe *probe = (ts_probe *)(uintptr_t)1;
    ts_probe_callbacks callbacks;
    uint8_t byte = 0;
    uint8_t *output = (uint8_t *)(uintptr_t)1;
    size_t output_length = 99;

    if (api->abi_version() != TS_PROBE_ABI_VERSION_CURRENT ||
        api->runtime_version() == NULL || api->target_os() == NULL ||
        api->target_architecture() == NULL ||
        api->runtime_indicator() == NULL || api->build_commit() == NULL ||
        api->patch_manifest_hash() == NULL ||
        strcmp(api->result_string(TS_PROBE_OK), "ok") != 0 ||
        strcmp(api->result_string(INT32_MAX), "unknown result") != 0) {
        fprintf(stderr, "ABI metadata validation failed\n");
        return -1;
    }
    if (expect_result(api, "create(NULL out)", api->create(NULL, NULL),
            TS_PROBE_INVALID_ARGUMENT) != 0) {
        return -1;
    }

    memset(&callbacks, 0, sizeof(callbacks));
    callbacks.struct_size = TS_PROBE_CALLBACKS_HEADER_SIZE - 1;
    callbacks.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (expect_result(api, "create(short callbacks)",
            api->create(&callbacks, &probe), TS_PROBE_ABI_MISMATCH) != 0 ||
        probe != NULL) {
        return -1;
    }

    probe = (ts_probe *)(uintptr_t)1;
    callbacks.struct_size = TS_PROBE_CALLBACKS_V1_SIZE;
    callbacks.abi_version = TS_PROBE_ABI_VERSION_ENCODE(2, 0, 0);
    if (expect_result(api, "create(wrong callbacks ABI)",
            api->create(&callbacks, &probe), TS_PROBE_ABI_MISMATCH) != 0 ||
        probe != NULL) {
        return -1;
    }

    if (expect_result(api, "start(NULL)", api->start(NULL),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        expect_result(api, "stop(NULL)", api->stop(NULL),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        expect_result(api, "set_tun_fd(NULL)", api->set_tun_fd(NULL, 0),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        expect_result(api, "get_stats(NULL)", api->get_stats(NULL, NULL),
            TS_PROBE_INVALID_ARGUMENT) != 0) {
        return -1;
    }
    if (expect_result(api, "call(NULL)",
            api->call(NULL, TS_PROBE_OPERATION_ECHO, &byte, 1,
                &output, &output_length),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        output != NULL || output_length != 0) {
        fprintf(stderr, "call(NULL) did not clear outputs\n");
        return -1;
    }
    if (expect_result(api, "destroy(NULL)", api->destroy(NULL),
            TS_PROBE_OK) != 0) {
        return -1;
    }
    probe = NULL;
    if (expect_result(api, "destroy(pointer-to-NULL)", api->destroy(&probe),
            TS_PROBE_OK) != 0) {
        return -1;
    }
    api->buffer_free(NULL);
    return 0;
}

static int test_stats_bounds(const probe_api *api, ts_probe *probe)
{
    struct partial_stats {
        uint32_t struct_size;
        uint32_t abi_version;
        uint8_t guard[32];
    } partial;
    struct extended_stats {
        ts_probe_stats stats;
        uint8_t extension[64];
    } extended;
    ts_probe_stats invalid;

    memset(&partial, 0xA5, sizeof(partial));
    partial.struct_size = TS_PROBE_STATS_HEADER_SIZE;
    partial.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (expect_result(api, "get_stats(header only)",
            api->get_stats(probe, (ts_probe_stats *)&partial), TS_PROBE_OK) != 0 ||
        partial.struct_size != TS_PROBE_STATS_V1_SIZE ||
        partial.abi_version != TS_PROBE_ABI_VERSION_CURRENT ||
        !all_bytes_equal(partial.guard, sizeof(partial.guard), 0xA5)) {
        fprintf(stderr, "header-only stats write crossed caller capacity\n");
        return -1;
    }

    memset(&extended, 0x5A, sizeof(extended));
    extended.stats.struct_size = (uint32_t)sizeof(extended);
    extended.stats.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (expect_result(api, "get_stats(extended)",
            api->get_stats(probe, &extended.stats), TS_PROBE_OK) != 0 ||
        extended.stats.struct_size != TS_PROBE_STATS_V1_SIZE ||
        extended.stats.abi_version != TS_PROBE_ABI_VERSION_CURRENT ||
        !all_bytes_equal(
            extended.extension, sizeof(extended.extension), 0x5A)) {
        fprintf(stderr, "extended stats write crossed library struct size\n");
        return -1;
    }

    memset(&invalid, 0, sizeof(invalid));
    invalid.struct_size = TS_PROBE_STATS_HEADER_SIZE - 1;
    invalid.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (expect_result(api, "get_stats(short)",
            api->get_stats(probe, &invalid), TS_PROBE_ABI_MISMATCH) != 0) {
        return -1;
    }
    invalid.struct_size = TS_PROBE_STATS_V1_SIZE;
    invalid.abi_version = TS_PROBE_ABI_VERSION_ENCODE(2, 0, 0);
    if (expect_result(api, "get_stats(wrong ABI)",
            api->get_stats(probe, &invalid), TS_PROBE_ABI_MISMATCH) != 0) {
        return -1;
    }
    if (expect_result(api, "get_stats(NULL output)",
            api->get_stats(probe, NULL), TS_PROBE_INVALID_ARGUMENT) != 0) {
        return -1;
    }
    return 0;
}

static int test_call_contract(const probe_api *api, ts_probe *probe)
{
    static const uint8_t input[] = {0x00, 0x7F, 0x80, 0xFF, 0x42};
    uint8_t stress_input[8] = {0};
    uint8_t *output;
    size_t output_length;
    uint64_t iterations = 2000;
    ts_probe_stats stats;

    output = (uint8_t *)(uintptr_t)1;
    output_length = 99;
    if (expect_result(api, "call(NULL input with length)",
            api->call(probe, TS_PROBE_OPERATION_ECHO, NULL, 1,
                &output, &output_length),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        output != NULL || output_length != 0) {
        return -1;
    }
    output = (uint8_t *)(uintptr_t)1;
    output_length = 99;
    if (expect_result(api, "call(over limit)",
            api->call(probe, TS_PROBE_OPERATION_ECHO, (uint8_t *)input,
                1024U * 1024U + 1U, &output, &output_length),
            TS_PROBE_LIMIT_EXCEEDED) != 0 ||
        output != NULL || output_length != 0) {
        return -1;
    }
    if (expect_result(api, "call(NULL output)",
            api->call(probe, TS_PROBE_OPERATION_ECHO, (uint8_t *)input,
                sizeof(input), NULL, &output_length),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        expect_result(api, "call(NULL output length)",
            api->call(probe, TS_PROBE_OPERATION_ECHO, (uint8_t *)input,
                sizeof(input), &output, NULL),
            TS_PROBE_INVALID_ARGUMENT) != 0) {
        return -1;
    }

    output = NULL;
    output_length = 0;
    if (expect_result(api, "echo",
            api->call(probe, TS_PROBE_OPERATION_ECHO, (uint8_t *)input,
                sizeof(input), &output, &output_length),
            TS_PROBE_OK) != 0 ||
        output == NULL || output_length != sizeof(input) ||
        memcmp(output, input, sizeof(input)) != 0) {
        fprintf(stderr, "echo output ownership/content validation failed\n");
        api->buffer_free(output);
        return -1;
    }
    api->buffer_free(output);

    memcpy(stress_input, &iterations, sizeof(iterations));
    output = NULL;
    output_length = 0;
    if (expect_result(api, "stress",
            api->call(probe, TS_PROBE_OPERATION_STRESS, stress_input,
                sizeof(stress_input), &output, &output_length),
            TS_PROBE_OK) != 0 ||
        output == NULL || output_length != sizeof(iterations) ||
        memcmp(output, &iterations, sizeof(iterations)) != 0) {
        api->buffer_free(output);
        return -1;
    }
    api->buffer_free(output);

    output = (uint8_t *)(uintptr_t)1;
    output_length = 99;
    if (expect_result(api, "stress(bad payload)",
            api->call(probe, TS_PROBE_OPERATION_STRESS, stress_input, 1,
                &output, &output_length),
            TS_PROBE_INVALID_ARGUMENT) != 0 ||
        output != NULL || output_length != 0 ||
        expect_result(api, "unsupported operation",
            api->call(probe, 0x12345678U, NULL, 0, &output, &output_length),
            TS_PROBE_NOT_SUPPORTED) != 0) {
        return -1;
    }

    if (expect_result(api, "callback operation",
            api->call(probe, TS_PROBE_OPERATION_CALLBACK, NULL, 0,
                &output, &output_length),
            TS_PROBE_OK) != 0 ||
        expect_result(api, "panic containment",
            api->call(probe, TS_PROBE_OPERATION_PANIC_TEST, NULL, 0,
                &output, &output_length),
            TS_PROBE_PANIC) != 0 ||
        output != NULL || output_length != 0) {
        return -1;
    }

    memset(&stats, 0, sizeof(stats));
    stats.struct_size = TS_PROBE_STATS_V1_SIZE;
    stats.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (api->get_stats(probe, &stats) != TS_PROBE_OK ||
        stats.last_error_code != TS_PROBE_PANIC || stats.running == 0) {
        fprintf(stderr, "panic was not recorded in probe stats\n");
        return -1;
    }

    output = NULL;
    output_length = 0;
    if (expect_result(api, "echo after contained panic",
            api->call(probe, TS_PROBE_OPERATION_ECHO, (uint8_t *)input,
                sizeof(input), &output, &output_length),
            TS_PROBE_OK) != 0) {
        return -1;
    }
    api->buffer_free(output);
    return 0;
}

static int test_concurrent_calls(const probe_api *api, ts_probe *probe)
{
    enum { thread_count = 8 };
    pthread_t threads[thread_count];
    thread_case cases[thread_count];
    atomic_int failed = 0;
    int created = 0;
    int index;

    for (index = 0; index < thread_count; ++index) {
        cases[index].api = api;
        cases[index].probe = probe;
        cases[index].seed = (uint64_t)index << 32;
        cases[index].failed = &failed;
        if (pthread_create(
                &threads[index], NULL, run_concurrent_calls, &cases[index]) != 0) {
            atomic_store_explicit(&failed, 1, memory_order_relaxed);
            break;
        }
        created++;
    }
    for (index = 0; index < created; ++index) {
        if (pthread_join(threads[index], NULL) != 0) {
            atomic_store_explicit(&failed, 1, memory_order_relaxed);
        }
    }
    if (atomic_load_explicit(&failed, memory_order_relaxed) != 0) {
        fprintf(stderr, "concurrent C-to-Go calls failed\n");
        return -1;
    }
    return 0;
}

static int test_fd_ownership_and_cancel(
    const probe_api *api, ts_probe *probe)
{
    static const uint8_t ipv4_header[20] = {
        0x45, 0, 0, 20, 0, 0, 0, 0, 64, 17,
        0, 0, 198, 18, 0, 1, 198, 18, 0, 2,
    };
    int descriptors[2] = {-1, -1};
    int transferred = -1;
    int rejected = -1;
    int result = -1;
    ssize_t written;

    if (pipe(descriptors) != 0) {
        perror("pipe");
        goto cleanup;
    }
    transferred = dup(descriptors[0]);
    if (transferred < 0) {
        perror("dup");
        goto cleanup;
    }
    if (expect_result(api, "set_tun_fd(success)",
            api->set_tun_fd(probe, transferred), TS_PROBE_OK) != 0) {
        goto cleanup;
    }

    rejected = dup(descriptors[0]);
    if (rejected < 0 ||
        expect_result(api, "set_tun_fd(second)",
            api->set_tun_fd(probe, rejected), TS_PROBE_ALREADY_RUNNING) != 0 ||
        !descriptor_is_open(rejected)) {
        fprintf(stderr, "failed TUN transfer consumed caller-owned fd\n");
        goto cleanup;
    }
    close(rejected);
    rejected = -1;

    do {
        written = write(descriptors[1], ipv4_header, sizeof(ipv4_header));
    } while (written < 0 && errno == EINTR);
    if (written != (ssize_t)sizeof(ipv4_header) ||
        wait_for_packet(api, probe, 1) != 0) {
        goto cleanup;
    }

    if (expect_result(api, "stop(cancels reader)", api->stop(probe),
            TS_PROBE_OK) != 0) {
        goto cleanup;
    }
    errno = 0;
    if (descriptor_is_open(transferred) || errno != EBADF) {
        fprintf(stderr, "successful TUN transfer was not closed by Go\n");
        goto cleanup;
    }
    transferred = -1;
    if (!descriptor_is_open(descriptors[0])) {
        fprintf(stderr, "Go closed the caller's original TUN fd\n");
        goto cleanup;
    }
    result = 0;

cleanup:
    if (rejected >= 0) {
        close(rejected);
    }
    if (transferred >= 0 && descriptor_is_open(transferred)) {
        close(transferred);
    }
    if (descriptors[0] >= 0) {
        close(descriptors[0]);
    }
    if (descriptors[1] >= 0) {
        close(descriptors[1]);
    }
    return result;
}

static int run_lifecycle(const probe_api *api)
{
    callback_observer observer;
    ts_probe_callbacks callbacks;
    ts_probe *probe = NULL;
    ts_probe_stats stats;
    int retained_descriptors[2] = {-1, -1};
    int retained = -1;
    uint64_t logs_after_destroy;
    uint64_t states_after_destroy;
    int result = -1;
    int cycle;

    memset(&observer, 0, sizeof(observer));
    memset(&callbacks, 0, sizeof(callbacks));
    callbacks.struct_size = TS_PROBE_CALLBACKS_V1_SIZE;
    callbacks.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    callbacks.context = &observer;
    callbacks.log_message = observe_log;
    callbacks.protect_socket = observe_protect;
    callbacks.state_changed = observe_state;

    if (expect_result(api, "create", api->create(&callbacks, &probe),
            TS_PROBE_OK) != 0 ||
        probe == NULL) {
        goto cleanup;
    }

    if (pipe(retained_descriptors) != 0 ||
        (retained = dup(retained_descriptors[0])) < 0) {
        perror("pipe/dup");
        goto cleanup;
    }
    if (expect_result(api, "set_tun_fd(before start)",
            api->set_tun_fd(probe, retained), TS_PROBE_INVALID_STATE) != 0 ||
        !descriptor_is_open(retained)) {
        fprintf(stderr, "failed TUN transfer did not retain caller ownership\n");
        goto cleanup;
    }
    close(retained);
    retained = -1;
    close(retained_descriptors[0]);
    retained_descriptors[0] = -1;
    close(retained_descriptors[1]);
    retained_descriptors[1] = -1;

    if (test_stats_bounds(api, probe) != 0 ||
        expect_result(api, "start", api->start(probe), TS_PROBE_OK) != 0 ||
        expect_result(api, "start(second)", api->start(probe),
            TS_PROBE_ALREADY_RUNNING) != 0 ||
        test_call_contract(api, probe) != 0 ||
        test_concurrent_calls(api, probe) != 0 ||
        test_fd_ownership_and_cancel(api, probe) != 0) {
        goto cleanup;
    }

    if (expect_result(api, "stop(idempotent)", api->stop(probe),
            TS_PROBE_OK) != 0) {
        goto cleanup;
    }
    memset(&stats, 0, sizeof(stats));
    stats.struct_size = TS_PROBE_STATS_V1_SIZE;
    stats.abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (api->get_stats(probe, &stats) != TS_PROBE_OK ||
        stats.running != 0 ||
        stats.goroutines_started != stats.goroutines_stopped ||
        stats.packets_read < 1 || stats.ipv4_packets < 1) {
        fprintf(stderr, "unexpected final stats after cancellation\n");
        goto cleanup;
    }

    /* A stopped handle can be restarted without reusing stale channels/fds. */
    for (cycle = 0; cycle < 3; ++cycle) {
        if (expect_result(api, "restart", api->start(probe), TS_PROBE_OK) != 0 ||
            expect_result(api, "restop", api->stop(probe), TS_PROBE_OK) != 0) {
            goto cleanup;
        }
    }

    if (atomic_load_explicit(&observer.logs, memory_order_relaxed) < 3 ||
        atomic_load_explicit(&observer.states, memory_order_relaxed) < 3 ||
        atomic_load_explicit(
            &observer.callback_error, memory_order_relaxed) != 0) {
        fprintf(stderr, "callback contract validation failed\n");
        goto cleanup;
    }
    if (expect_result(api, "destroy", api->destroy(&probe),
            TS_PROBE_OK) != 0 ||
        probe != NULL ||
        expect_result(api, "destroy(idempotent)", api->destroy(&probe),
            TS_PROBE_OK) != 0) {
        goto cleanup;
    }
    logs_after_destroy =
        atomic_load_explicit(&observer.logs, memory_order_relaxed);
    states_after_destroy =
        atomic_load_explicit(&observer.states, memory_order_relaxed);
    sleep_milliseconds(20);
    if (logs_after_destroy !=
            atomic_load_explicit(&observer.logs, memory_order_relaxed) ||
        states_after_destroy !=
            atomic_load_explicit(&observer.states, memory_order_relaxed)) {
        fprintf(stderr, "callback occurred after destroy returned\n");
        goto cleanup;
    }
    result = 0;

cleanup:
    if (retained >= 0) {
        close(retained);
    }
    if (retained_descriptors[0] >= 0) {
        close(retained_descriptors[0]);
    }
    if (retained_descriptors[1] >= 0) {
        close(retained_descriptors[1]);
    }
    if (probe != NULL) {
        (void)api->stop(probe);
        (void)api->destroy(&probe);
    }
    return result;
}

int main(int argc, char **argv)
{
    void *library;
    probe_api api;
    int result = 1;

    if (argc != 2) {
        fprintf(stderr, "usage: %s /path/to/libts_go_probe.so\n", argv[0]);
        return 64;
    }
    library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }
    if (load_api(library, &api) != 0) {
        result = 2;
        goto cleanup;
    }
    if (test_null_and_version_guards(&api) != 0) {
        result = 3;
        goto cleanup;
    }
    if (run_lifecycle(&api) != 0) {
        result = 4;
        goto cleanup;
    }
    printf("PASS: Go probe C ABI, callbacks, concurrency, and fd lifecycle\n");
    result = 0;

cleanup:
    if (dlclose(library) != 0) {
        fprintf(stderr, "dlclose failed: %s\n", dlerror());
        if (result == 0) {
            result = 5;
        }
    }
    return result;
}
