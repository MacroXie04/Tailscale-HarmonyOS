#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

typedef uint32_t (*abi_version_fn)(void);
typedef int (*start_fn)(void);
typedef uint64_t (*ping_fn)(uint64_t);
typedef int (*set_tun_fd_fn)(int);
typedef int (*read_tun_once_fn)(void);
typedef int (*stop_fn)(void);

struct thread_probe {
    ping_fn ping;
    int failed;
};

static void *call_go_from_native_thread(void *opaque)
{
    struct thread_probe *probe = (struct thread_probe *)opaque;
    for (uint64_t value = 1000; value < 1100; ++value) {
        if (probe->ping(value) == 0) {
            probe->failed = 1;
            break;
        }
    }
    return NULL;
}

int main(int argc, char **argv)
{
    int result = 0;
    int started = 0;
    int descriptors[2] = {-1, -1};

    if (argc != 2) {
        fprintf(stderr, "usage: %s /path/to/libts_go_probe.so\n", argv[0]);
        return 64;
    }

    void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }

    abi_version_fn abi_version = (abi_version_fn)dlsym(library, "ts_probe_abi_version");
    start_fn start = (start_fn)dlsym(library, "ts_probe_start");
    ping_fn ping = (ping_fn)dlsym(library, "ts_probe_ping");
    set_tun_fd_fn set_tun_fd =
        (set_tun_fd_fn)dlsym(library, "ts_probe_set_tun_fd");
    read_tun_once_fn read_tun_once =
        (read_tun_once_fn)dlsym(library, "ts_probe_read_tun_once");
    stop_fn stop = (stop_fn)dlsym(library, "ts_probe_stop");
    if (abi_version == NULL || start == NULL || ping == NULL ||
        set_tun_fd == NULL || read_tun_once == NULL || stop == NULL) {
        fprintf(stderr, "required symbol missing: %s\n", dlerror());
        dlclose(library);
        return 2;
    }

    if (abi_version() != 1 || start() != 0) {
        dlclose(library);
        return 3;
    }
    started = 1;

    for (uint64_t i = 0; i < 1000; ++i) {
        if (ping(i) == 0) {
            result = 4;
            goto cleanup;
        }
    }

    if (read_tun_once() != -1 || set_tun_fd(-1) >= 0) {
        result = 5;
        goto cleanup;
    }
    if (pipe(descriptors) != 0 || set_tun_fd(descriptors[0]) != 0) {
        result = 6;
        goto cleanup;
    }

    close(descriptors[0]);
    descriptors[0] = -1;
    const uint8_t ipv4_header[20] = {
        0x45, 0, 0, 20, 0, 0, 0, 0, 64, 17, 0, 0, 198, 18, 0, 1, 198, 18, 0, 2
    };
    if (write(descriptors[1], ipv4_header, sizeof(ipv4_header)) !=
            (ssize_t)sizeof(ipv4_header) ||
        read_tun_once() != (int)sizeof(ipv4_header)) {
        result = 7;
        goto cleanup;
    }

    struct thread_probe thread_probe = {.ping = ping, .failed = 0};
    pthread_t thread;
    if (pthread_create(&thread, NULL, call_go_from_native_thread, &thread_probe) != 0) {
        result = 8;
        goto cleanup;
    }
    if (pthread_join(thread, NULL) != 0 || thread_probe.failed != 0) {
        result = 9;
        goto cleanup;
    }

cleanup:
    if (descriptors[0] >= 0) {
        close(descriptors[0]);
    }
    if (descriptors[1] >= 0) {
        close(descriptors[1]);
    }
    if (started && stop() != 0 && result == 0) {
        result = 10;
    }
    if (dlclose(library) != 0 && result == 0) {
        result = 11;
    }
    return result;
}
