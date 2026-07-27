# OHOS Go patch audit

## Scope and result

The audit compares:

```text
official Go 1.24.5
9d828e80fa1f3cc52de60428cae446b35b576de8

OpenHarmony donor go1.24.5.ohosv1r1
2d8b23f6923100d8c90d8add9299da2c9d032a20

official target Go 1.26.5
c19862e5f8415b4f24b189d065ed739517c548ba
```

The donor history was separated into 15 logical OHOS patches. Upstream
maintenance and security merges were not reclassified as OHOS work. One
duplicate donor change was omitted: commits `c73f50c9…` and `e9c27230…` have
the same stable patch ID, so only the earlier-integrated copy is retained.

Eight reviewed patches form the Go 1.26.5 forward port. They are sufficient to
build and statically inspect the P1 OHOS ARM64 `c-shared` probe. They are not
evidence that the runtime is safe on a HarmonyOS/OpenHarmony target.

## Donor patch inventory

The patch names below are relative to
`toolchains/ohos-go/patches/donor-go1.24.5`.

| Patch | Runtime area | Required for probe | Required for Tailscale | Forward-port risk | Test coverage |
| ----- | ------------ | -----------------: | ---------------------: | ----------------- | ------------- |
| `0001-platform-support-openharmony-arm64.patch` | `cmd/dist`, build tags, syscall/runtime selection, OHOS ELF note | Yes | Yes | High: broad platform selection | Forward-port toolchain advertises `openharmony/arm64`; real probe cross-links |
| `0002-runtime-is-openharmony-indicator.patch` | `runtime.GOOS`, generated `goos`, `runtime.IsOpenharmony` | Yes | Yes | High: Linux behavior is selected throughout dependencies | Host compiler and generated files build; target behavior blocked |
| `0003-linker-shared-library-gcdata-relocation.patch` | linker support for Go shared-library metadata | No | No for the single P1 `c-shared` artifact | High: linker loader internals changed since 1.24 | Donor `testshared` changes only; dropped from target |
| `0004-cgo-external-link-policy.patch` | cgo and external-link policy | Yes | Yes | High: determines the final ABI/linker | Required-version probe links with the OHOS NDK wrapper |
| `0005-net-prefer-cgo.patch` | resolver selection | No | Yes | Medium: OHOS resolver semantics are unknown | Package compile only; no DNS query on target |
| `0006-runtime-signal-43-policy.patch` | signal registration | Yes | Yes | Critical: accepting one failed `sigaction` may hide an ownership conflict | Build only; no target signal or alternate-stack test |
| `0007-runtime-musl-carchive-argv.patch` | musl `c-shared`/`c-archive` initialization, argv/env | Yes | Yes | Critical: runs during library initialization | Shared object builds; target initialization blocked |
| `0008-enable-carchive-tests.patch` | donor test enablement | No | No | Low as production code; tests may assume donor environment | Donor test-only patch; not forwarded |
| `0009-arm64-general-dynamic-tls.patch` | assembler, linker, ARM64 general-dynamic TLS | Yes | Yes | Critical: bad TLS corrupts per-thread Go state | Forward-port assembler fixtures plus `R_AARCH64_TLSDESC` static evidence |
| `0010-enable-cshared-tests.patch` | donor c-shared test enablement | No | No | Low as production code | Donor test-only patch; not forwarded wholesale |
| `0011-runtime-environ-global.patch` | libc environment recovery for a loaded library | Yes | Yes | High: earliest runtime environment access | Forwarded with Go 1.26 signature adaptation; target execution blocked |
| `0012-linker-respect-ar-environment.patch` | archive tool selection | No for `c-shared` | No for current probe/audit | Medium: global linker behavior | Dropped; no demonstrated need |
| `0013-linker-shlibs-fields.patch` | linker shared-library state | No | No for current single-library model | High: internal data structures changed | Dropped; no demonstrated need |
| `0014-arm64-tlsdesc-stack-safety.patch` | TLS descriptor call frame | Yes | Yes | Critical: return-address/frame corruption | Preserved in target TLS patch; device execution blocked |
| `0015-net-interface-tables-via-libc.patch` | `getifaddrs`, ioctl interface enumeration | No | Yes, but not in donor form | Critical: donor code leaks resources and has incorrect error handling | Rejected; a new implementation and leak tests are required |

The donor patch checksum manifest is
`toolchains/ohos-go/patches/SHA256SUMS`. Validation must use
`shasum -a 256 -c` from the patch directory before applying any patch.
The final checksum-manifest SHA-256 is:

```text
1afe8e26119b5239f519dbbb587a4a10638db15ba714ffd97153479a63ccfab1
```

## Go 1.26.5 forward-port series

| Target patch | Decision and semantic adaptation | Evidence | Remaining risk |
| --- | --- | --- | --- |
| `0001-go1.26-add-openharmony-arm64-target-metadata.patch` | Rewrites the broad target/build-tag change for current `cmd/dist`, `internal/platform`, generated `goos`, MIME/timezone, syscall, and command plumbing. Enables cgo and `c-shared` only for ARM64. | Host compiler builds, reports `go1.26.5-ohos-p1`, and lists `openharmony/arm64`. | Wide Linux-compatible build-tag surface is not runtime-audited. |
| `0002-go1.26-port-OHOS-runtime-and-musl-c-shared-startup.patch` | Ports the OHOS entry point, cgo thread startup, musl detection, environment recovery, signal-43 policy, external linking, and 39-bit heap layout. Adapts `getGodebugEarly` to Go 1.26's `(string, bool)` result and returns the value without the `GODEBUG=` prefix. | Toolchain and target shared object build. Static constructors and exported ABI exist. | Initialization, signals, scheduler startup, heap address space, pthread behavior, `/proc` fallback, and callbacks are not device verified. |
| `0003-go1.26-port-arm64-general-dynamic-TLS-for-c-shared.patch` | Ports the GD TLS assembler/linker model and TLS descriptor frame fix. Go 1.26 already assigned optab opcode 108 to BTI, so the port assigns 109 and regenerates `RelocType` strings from the current enum. | Focused assembler fixtures are included; the probe contains a 16-byte TLS segment and `R_AARCH64_TLSDESC`. | Static relocation presence cannot prove correct TLS across Go-created, C-created, and application threads. |
| `0004-go1.26-prefer-the-libc-resolver-on-OpenHarmony.patch` | Preserves the donor resolver preference behind `runtime.IsOpenharmony`, because public `runtime.GOOS` remains `linux`. | `net` and the progressive Tailscale graph compile. | DNS, search domains, system CA roots, captive networks, and network changes are not exercised. |
| `0005-go1.26-keep-openharmony-target-experimental.patch` | Removes the donor's first-class-port claim and marks the target broken/experimental in platform metadata. | Metadata review and successful explicit cross-build. | All builders must continue opting in explicitly; there is no upstream Go support promise. |
| `0006-go1.26-harden-musl-proc-file-descriptor-handling.patch` | Changes the donor's `fd <= 0` check to `fd < 0`, because descriptor 0 is a valid `open(2)` result. | Forward-port builds and code review. | A focused target test that forces descriptor 0 is still required. |
| `0007-go1.26-stamp-the-P1-OpenHarmony-toolchain.patch` | Changes `VERSION` to `go1.26.5-ohos-p1` so the compiler and runtime cannot be mistaken for official Go. | `go version` reports the suffixed version. | Reproducible binary provenance still depends on recording each build input and hash. |
| `0008-go1.26-omit-donor-buildmode-shared-relocation-extens.patch` | Explicitly removes donor `buildmode=shared` GC-relocation reader references that survived the broad initial port but require unrelated loader fields. Retains the OHOS external-link, identity-note, and archive behavior needed by `c-shared`. | Clean Go 1.24.6 bootstrap progressed after the prior exact `SetShlibSymValue`/`addendMap` compile errors were removed. | A future use of Go `buildmode=shared` would require a fresh, complete linker design and tests. |

## Conflict decisions

### Platform metadata

Go 1.26 reorganized target tables and generated platform constants. The donor
diff could not be applied by choosing one side of a conflict. The target patch
was rewritten against Go 1.26's current structures, limited to
`openharmony/arm64`, and followed by an explicit experimental-target patch.

### Runtime environment initialization

Go 1.26 changed `getGodebugEarly` to return `(value, found)`. The donor code
returned a string in the older form. The forward port returns the environment
value after removing `GODEBUG=` and returns the Boolean separately. Returning
the full `NAME=value` string would have silently changed runtime diagnostic
parsing.

The target also treats file descriptor 0 as valid. This fixes an inherited
donor error in the `/proc/self/cmdline` and `/proc/self/environ` fallback.

### ARM64 TLS

The donor added an assembler optab entry numbered 108. Go 1.26 uses that value
for BTI, so preserving the number would select the wrong instruction form.
The target uses 109 and regenerates the relocation-name table from the Go 1.26
enum. The donor stack-space reservation around `__tlsdesc` is retained.

### `buildmode=shared` linker state

A clean build with the minimum supported Go 1.24.6 bootstrap exposed two
leftover references from the donor's unrelated Go shared-library patch:

```text
l.SetShlibSymValue undefined (type *loader.Loader has no field or method SetShlibSymValue)
unknown field addendMap in struct literal of type Shlib
```

Importing the donor's additional loader state would have expanded P1 beyond
the required `buildmode=c-shared` path. Target patch 0008 instead removes the
incomplete relocation reader. This is an explicit negative adaptation, not a
claim that Go `buildmode=shared` works on OHOS.

### Port maturity

The donor metadata treated OpenHarmony as first class. This repository has
only build/link evidence, so the forward port explicitly keeps the target
experimental. A successful device run would not by itself justify changing
that upstream-wide classification.

## Changes not forwarded

### Shared-library linker patches

Donor patches 0003 and 0013 modify Go shared-library metadata and loader
internals. The P1 output is one Go `c-shared` library, not a graph of
`-buildmode=shared` packages. The broad initial platform port retained part of
that reader but not its loader fields; the clean bootstrap exposed the mismatch
above. Target patch 0008 removes those references. The required-version probe
links without them, reducing linker scope and risk.

### Archive-tool override

Donor patch 0012 changes global `ar` selection. The target `c-shared` build did
not require it. It remains available as provenance evidence but is not part of
the target series.

### Test-enablement-only patches

Donor patches 0008 and 0010 relax donor test gating. Their production behavior
is covered by focused target tests and the real probe build; the old gating
diffs were not applied wholesale to a newer Go test suite.

### Interface enumeration

Donor patch 0015 is intentionally excluded. Its OpenHarmony implementation:

- does not call `freeifaddrs`;
- does not close the ioctl socket;
- passes a `getifaddrs` return value to `gai_strerror`, which is the wrong
  error family; and
- duplicates low-level interface parsing already subject to OHOS ABI details.

Tailscale does need reliable interface enumeration. The replacement must be a
small OHOS-specific implementation with explicit `freeifaddrs` and socket
ownership, correct errno handling, bounds-checked sockaddr parsing, and
repeated-call leak tests. The leaking donor implementation must never be
restored merely to make a compile pass.

### Donor maintenance merges

The patch directory intentionally excludes unrelated donor maintenance and
security merge commits. The target starts from official Go 1.26.5 instead of
trying to transplant the donor's older maintenance history. The donor
Go 1.24.5 compiler must not be used for Tailscale v1.98.9; it fails the pinned
module's Go 1.26.5 requirement.

## Runtime-area review

| Area | Current evidence | Required target evidence |
| --- | --- | --- |
| Go library initialization | ELF init arrays and a linked musl startup path | Load in an API 21 process, make repeated calls, relaunch process |
| Dynamic unloading | ELF has `DF_1_NODELETE` | Treat runtime as process-lifetime; stop engine state without `dlclose` assumptions |
| cgo callbacks | ABI code and host tests exist | C-to-Go and Go-to-C calls on every native thread context used by the app |
| pthread integration | `_cgo_sys_thread_start` and related symbols link | Pthread-created calls, background/foreground, suspension, process teardown |
| ARM64 TLS | TLS segment and `R_AARCH64_TLSDESC` observed | Repeated calls from app, C, and Go threads with no TLS corruption |
| Signals/alternate stack | Linux runtime plus OHOS signal-43 exception builds | Inspect signal ownership and alternate stack; no fatal or swallowed signals |
| Scheduler/preemption | Compiles into shared object | Goroutine/timer stress and suspension/resume on target |
| Polling/epoll | Linux/Unix implementation selected | Cancellation and real TUN read under OHOS kernel behavior |
| Monotonic clocks/timers | Linux runtime implementation selected | Timers across sleep, suspend, and resume |
| Entropy/getrandom | Linux implementation selected | Successful secure entropy on target; no weak fallback |
| Resolver | libc resolver is preferred | DNS bootstrap/search/CA behavior and network-change tests |
| Socket APIs | Tailscale packages compile under Linux-compatible selection | Every outer socket protected through `VpnConnection.protect` before use |
| Filesystem and `/proc` | musl startup has `/proc` fallbacks | Missing/restricted `/proc`, app sandbox, CA paths, Unix sockets |
| Process APIs | Linux-compatible files compile | App-process lifecycle only; no daemon/systemd assumptions |
| Interface enumeration | Unsafe donor patch rejected | Leak-free OHOS implementation plus real interface-change tests |

## Gate assessment

The patch series is reviewable and sufficient for the build-side probe. The
runtime remains:

```text
Build verified, device validation blocked
```

No full Tailscale `LocalBackend`, authentication, DERP, WireGuard, or route/DNS
integration may be justified from this patch audit alone.
