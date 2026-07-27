/*
 * Copyright (c) 2026 Hongzhe Xie
 * SPDX-License-Identifier: BSD-3-Clause
 */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include "probe_shim.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct ts_probe {
    uint64_t id;
};

ts_probe *ts_probe_handle_alloc(uint64_t id)
{
    ts_probe *probe = (ts_probe *)calloc(1, sizeof(*probe));
    if (probe != NULL) {
        probe->id = id;
    }
    return probe;
}

uint64_t ts_probe_handle_id(const ts_probe *probe)
{
    return probe == NULL ? 0 : probe->id;
}

void ts_probe_handle_free(ts_probe *probe)
{
    if (probe != NULL) {
        probe->id = 0;
        free(probe);
    }
}

ts_probe_callbacks *ts_probe_callbacks_clone(const ts_probe_callbacks *callbacks)
{
    ts_probe_callbacks *copy = (ts_probe_callbacks *)calloc(1, sizeof(*copy));
    if (copy == NULL) {
        return NULL;
    }
    copy->struct_size = sizeof(*copy);
    copy->abi_version = TS_PROBE_ABI_VERSION_CURRENT;
    if (callbacks == NULL) {
        return copy;
    }
    const size_t copied =
        callbacks->struct_size < sizeof(*copy) ? callbacks->struct_size : sizeof(*copy);
    memcpy(copy, callbacks, copied);
    copy->struct_size = sizeof(*copy);
    return copy;
}

void ts_probe_callbacks_free(ts_probe_callbacks *callbacks)
{
    if (callbacks != NULL) {
        memset(callbacks, 0, sizeof(*callbacks));
        free(callbacks);
    }
}

void ts_probe_emit_log(
    const ts_probe_callbacks *callbacks,
    int32_t level,
    const char *message,
    size_t message_length)
{
    if (callbacks != NULL && callbacks->log_message != NULL) {
        callbacks->log_message(callbacks->context, level, message, message_length);
    }
}

void ts_probe_emit_state(
    const ts_probe_callbacks *callbacks,
    const uint8_t *state,
    size_t state_length)
{
    if (callbacks != NULL && callbacks->state_changed != NULL) {
        callbacks->state_changed(callbacks->context, state, state_length);
    }
}

int ts_probe_create_cancel_pipe(int descriptors[2])
{
    if (descriptors == NULL) {
        return -EINVAL;
    }
#if defined(__linux__) || defined(__OHOS__)
    if (pipe2(descriptors, O_CLOEXEC | O_NONBLOCK) == 0) {
        return 0;
    }
    return -errno;
#else
    if (pipe(descriptors) != 0) {
        return -errno;
    }
    for (int index = 0; index < 2; ++index) {
        int descriptor_flags = fcntl(descriptors[index], F_GETFD);
        int status_flags = fcntl(descriptors[index], F_GETFL);
        if (descriptor_flags < 0 || status_flags < 0 ||
            fcntl(descriptors[index], F_SETFD, descriptor_flags | FD_CLOEXEC) != 0 ||
            fcntl(descriptors[index], F_SETFL, status_flags | O_NONBLOCK) != 0) {
            int saved_errno = errno;
            close(descriptors[0]);
            close(descriptors[1]);
            descriptors[0] = -1;
            descriptors[1] = -1;
            return -saved_errno;
        }
    }
    return 0;
#endif
}

int ts_probe_signal_cancel(int descriptor)
{
    const uint8_t signal = 1;
    ssize_t result;
    do {
        result = write(descriptor, &signal, sizeof(signal));
    } while (result < 0 && errno == EINTR);
    if (result == (ssize_t)sizeof(signal) || (result < 0 && errno == EAGAIN)) {
        return 0;
    }
    return result < 0 ? -errno : -EIO;
}

int ts_probe_poll_read(
    int tun_fd,
    int cancel_fd,
    uint8_t *buffer,
    size_t buffer_length)
{
    if (tun_fd < 0 || cancel_fd < 0 || buffer == NULL || buffer_length == 0) {
        return -EINVAL;
    }
    struct pollfd descriptors[2] = {
        {.fd = cancel_fd, .events = POLLIN, .revents = 0},
        {.fd = tun_fd, .events = POLLIN, .revents = 0},
    };
    int poll_result;
    do {
        poll_result = poll(descriptors, 2, -1);
    } while (poll_result < 0 && errno == EINTR);
    if (poll_result < 0) {
        return -errno;
    }
    if ((descriptors[0].revents & (POLLIN | POLLERR | POLLHUP | POLLNVAL)) != 0) {
        return 0;
    }
    if ((descriptors[1].revents & POLLNVAL) != 0) {
        return -EBADF;
    }
    if ((descriptors[1].revents & (POLLERR | POLLHUP)) != 0) {
        return -EIO;
    }
    if ((descriptors[1].revents & POLLIN) == 0) {
        return -EAGAIN;
    }

    ssize_t read_result;
    do {
        read_result = read(tun_fd, buffer, buffer_length);
    } while (read_result < 0 && errno == EINTR);
    if (read_result < 0) {
        return -errno;
    }
    if (read_result > INT32_MAX) {
        return -EOVERFLOW;
    }
    return (int)read_result;
}

void ts_probe_close_fd(int descriptor)
{
    if (descriptor >= 0) {
        (void)close(descriptor);
    }
}

const char *ts_probe_result_string_impl(ts_probe_result result)
{
    switch (result) {
        case TS_PROBE_OK:
            return "ok";
        case TS_PROBE_INVALID_ARGUMENT:
            return "invalid argument";
        case TS_PROBE_INVALID_STATE:
            return "invalid state";
        case TS_PROBE_ALREADY_RUNNING:
            return "already running";
        case TS_PROBE_NOT_SUPPORTED:
            return "not supported";
        case TS_PROBE_SYSTEM_ERROR:
            return "system error";
        case TS_PROBE_OUT_OF_MEMORY:
            return "out of memory";
        case TS_PROBE_ABI_MISMATCH:
            return "ABI mismatch";
        case TS_PROBE_PANIC:
            return "panic contained";
        case TS_PROBE_LIMIT_EXCEEDED:
            return "limit exceeded";
        default:
            return "unknown result";
    }
}
