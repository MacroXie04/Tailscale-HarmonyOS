#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>

typedef uint32_t (*abi_version_fn)(void);
typedef int (*start_fn)(void);
typedef uint64_t (*ping_fn)(uint64_t);
typedef int (*stop_fn)(void);

int main(int argc, char **argv)
{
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
    stop_fn stop = (stop_fn)dlsym(library, "ts_probe_stop");
    if (abi_version == NULL || start == NULL || ping == NULL || stop == NULL) {
        fprintf(stderr, "required symbol missing: %s\n", dlerror());
        dlclose(library);
        return 2;
    }

    if (abi_version() != 1 || start() != 0) {
        dlclose(library);
        return 3;
    }
    for (uint64_t i = 0; i < 1000; ++i) {
        if (ping(i) == 0) {
            dlclose(library);
            return 4;
        }
    }
    if (stop() != 0) {
        dlclose(library);
        return 5;
    }

    dlclose(library);
    return 0;
}
