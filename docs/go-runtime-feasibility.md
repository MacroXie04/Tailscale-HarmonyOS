# Go runtime feasibility gate

## Result: Blocked

The installed Go toolchain cannot produce a native `ohos/arm64` C shared
library. A controlled `GOOS=linux` experiment produced an AArch64 ELF through
the OHOS linker, but it was not loaded on a HarmonyOS target and is not accepted
as compatibility evidence.

The application therefore links only the clearly labeled C++ engine stub.

## Environment inspected

| Item | Observed value |
| --- | --- |
| Host | macOS/Darwin arm64 |
| Go | `go version go1.25.6 darwin/arm64` |
| DevEco Studio | 6.0.1, build `DS-243.24978.46.36.601260` |
| SDK | API 21, `6.0.1.112`, Release |
| OHOS Clang | 15.0.4, revision `115b628d33dda4da4b17e14ed69dd8b74c058b48` |
| HarmonyOS BiSheng | 15.0.4 |
| Target triple | `aarch64-linux-ohos` |
| Sysroot | `.../sdk/default/openharmony/native/sysroot` |
| CMake toolchain | `.../native/build/cmake/ohos.toolchain.cmake` |
| libc | OHOS musl-derived `libc.so` for AArch64 |
| Application ABI | `arm64-v8a` |
| Go `ohos/arm64` entry | absent from `go tool dist list` |
| Target | none connected; no equivalent system image installed |

The SDK uses both an OpenHarmony LLVM toolchain and the HarmonyOS BiSheng
compiler path. The HAP build successfully cross-compiles ordinary C++ with
BiSheng; that does not add an OHOS port to the Go runtime.

## Reproducible probe

Run:

```sh
./scripts/probe-go-ohos.sh
```

The script uses an ignored workspace cache and records all output in
`build/go-probe/probe.log`. It exits `2` while the gate is blocked.

### Native target attempt

The exact effective build is:

```sh
GOCACHE=build/go-probe/gocache \
GOTOOLCHAIN=local \
GOOS=ohos \
GOARCH=arm64 \
CGO_ENABLED=1 \
go build -buildmode=c-shared \
  -o build/go-probe/libts_go_probe_native.so \
  ./engine/go/probe
```

Observed error:

```text
-buildmode=c-shared not supported on ohos/arm64
```

Exit status: `1`. Go accepts the environment value far enough to report the
unsupported build mode, but the installed distribution has no `ohos/arm64`
runtime/toolchain target.

### Controlled experimental cross-link

The script also executes this non-success experiment:

```sh
GOCACHE=build/go-probe/gocache \
GOTOOLCHAIN=local \
CGO_ENABLED=1 \
GOOS=linux \
GOARCH=arm64 \
CC="<OHOS clang> --target=aarch64-linux-ohos --sysroot=<OHOS sysroot>" \
CXX="<OHOS clang++> --target=aarch64-linux-ohos --sysroot=<OHOS sysroot>" \
CGO_CFLAGS="--target=aarch64-linux-ohos --sysroot=<OHOS sysroot>" \
CGO_LDFLAGS="--target=aarch64-linux-ohos --sysroot=<OHOS sysroot>" \
go build -buildmode=c-shared -trimpath \
  -o build/go-probe/libts_go_probe_experimental.so \
  ./engine/go/probe
```

Build exit status: `0`. Inspection observed:

```text
ELF 64-bit LSB shared object, ARM aarch64, dynamically linked
OS/ABI: UNIX - System V
Type: DYN
NEEDED: libc.so
FLAGS: SYMBOLIC BIND_NOW
FLAGS_1: NOW NODELETE
LOAD alignment: 0x1000
```

The ELF includes an OHOS identity note because the OHOS linker was used, and
the exported `ts_probe_*` symbols are present. The SDK's relevant native CMake
flags use `-z max-page-size=4096`; the experimental artifact's load segments
are aligned to 4096 bytes. These are static format observations only.

The script also cross-compiles `loader.c` for `aarch64-linux-ohos`; loader build
exit status is `0`. That harness would:

- `dlopen` the shared object;
- resolve the version/start/ping/stop functions;
- make 1,000 calls that allocate memory and request garbage collection;
- run and stop a Go goroutine;
- reject invalid descriptor operations and preserve their negative error;
- pass a pipe read descriptor into Go, close the C original, and prove the Go
  duplicate can still read a bounded IPv4-shaped frame;
- invoke an exported Go function repeatedly from a C-created pthread;
- call `dlclose`.

It was not executed because no target was available.

## Probe coverage

| Requirement | Probe code exists | Executed on OHOS target | Result |
| --- | --- | --- | --- |
| C calls exported Go | Yes | No | Blocked |
| Repeated calls | 1,000-call loader loop | No | Blocked |
| Allocation and GC | `ts_probe_ping` | No | Blocked |
| Goroutine startup/shutdown | `ts_probe_start` / `stop` | No | Blocked |
| Native-thread interaction | pthread harness calls exported Go | No | Blocked |
| Descriptor duplication | pipe harness proves duplicate ownership | No | Blocked |
| Duplicate real TUN fd | `ts_probe_set_tun_fd` | No real TUN | Blocked |
| Read TUN once | `ts_probe_read_tun_once` | No | Blocked |
| Error propagation | negative errno contract | No | Blocked |
| Clean stop | implemented in probe | No | Blocked |
| Dynamic load/unload | loader harness builds | No | Blocked |
| Node-API → C ABI → Go | Not linked into HAP | No | Blocked |

The experimental build deliberately uses no Tailscale packages. Passing this
small gate is a prerequisite to compiling the much larger engine, not proof
that the engine itself is portable.

## Why the Linux target is not viable evidence

`GOOS=linux` selects the Linux Go runtime, syscall tables, signal behavior,
thread bootstrap, network poller, DNS/filesystem assumptions, and build tags.
Changing only the external compiler and sysroot does not review or convert
those runtime decisions for OHOS.

Unresolved runtime risks include:

- pthread creation and TLS initialization against OHOS musl;
- signal masks, alternate stacks, crash handling, and cgo callbacks;
- epoll/eventfd and descriptor semantics;
- `/proc`, filesystem sandbox, certificate store, and resolver behavior;
- dynamic loader handling of Go's `NODELETE` flag;
- network interface, route, UDP, IPv6, and DNS behavior;
- page-size compatibility across supported commercial devices;
- background lifecycle and process suspension;
- Tailscale packages selected by Linux build tags rather than OHOS-specific
  implementations.

Static symbols and a `libc.so` dependency cannot answer these questions.

## Options evaluated

### A. Native OHOS Go port

Not available in Go 1.25.6 on this machine. This remains the preferred route if
an upstream or vendor-maintained source port supports the required Go version,
cgo, shared libraries, signals, threads, network poller, and SDK API 21.

### B. Maintained toolchain patch

No reviewed, source-pinned patch is present in this repository. An arbitrary
binary toolchain would not be acceptable. A candidate must include source
provenance, exact commit, checksums, reproducible build instructions, and an
audit of runtime/platform changes.

### C. Controlled experimental cross-compilation

Static build and ELF inspection succeeded, but every runtime acceptance
criterion is unexecuted. This option is therefore blocked, not passed.

## Concrete next action

The next milestone should address the runtime gate before authentication or
peer UI:

1. Obtain or build from source a maintained Go toolchain with an explicit OHOS
   target; pin its source commit and artifact checksums.
2. Add a target-compatible build tag and C shared/archive build path without
   pretending it is Linux.
3. Install a signed probe HAP on a supported API 21 target or equivalent system
   image.
4. Load the library from the Node-API module and call the C ABI repeatedly.
5. Run GC/goroutine/cgo/thread/signal tests.
6. Pass a duplicated real TUN descriptor into Go, read only the isolated test
   traffic, then stop and unload cleanly.
7. Repeat lifecycle, background, network-transition, and descriptor-leak tests.
8. Only then build the pinned Tailscale engine and triage its OS-specific
   packages.

Until all seven acceptance requirements from the gate are evidenced, the
result remains `Blocked`.
