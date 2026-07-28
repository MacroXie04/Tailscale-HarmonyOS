# Tailscale-HarmonyOS

An independent, native HarmonyOS/OpenHarmony client foundation for bringing the
Tailscale networking engine to the HarmonyOS Stage Model.

> This is an independent community project and is not affiliated with,
> endorsed by, or sponsored by Tailscale Inc.

The current milestone is the **P1 OHOS-native Go runtime integration gate**.
The project can build an experimental Go 1.26.5 OHOS/ARM64 runtime probe,
package it through a strict `GoProbe` build mode, and compile the pinned
Tailscale dependency layers. It is **not a functional Tailscale client** and
does not connect to a tailnet.

## Current status

| Area | Status | Evidence |
| --- | --- | --- |
| Stage Model application | Build verified | Debug HAP assembled with installed API 21 SDK |
| `VpnExtensionAbility` and safe `VpnConfig` | Build verified | ArkTS compiled against installed SDK declarations |
| C++ TUN descriptor reader | Build verified | Native tests pass; ARM64 library cross-compiles |
| Donor OHOS Go toolchain | Build verified | Pinned Go 1.24.5 donor reproduced from source |
| Required-version OHOS Go toolchain | Build verified | Source-built compiler reports `go1.26.5-ohos-p1` and supports `openharmony/arm64` |
| Go `c-shared` probe | Build verified | AArch64 OHOS ELF, musl dependency, TLSDESC, ABI exports, and hardening inspected |
| GoProbe native/HAP integration | Build verified | Unsigned HAP contains the checksum-verified probe; no silent Stub fallback |
| Go runtime on a target | Blocked | No connected device or compatible system image was available |
| Tailscale compile audit | Build verified | Seven cumulative layers compile for strict `openharmony/arm64` |
| Functional Tailscale engine | Not started | No `LocalBackend`, authentication, protected sockets, or tailnet connection |

A successful HAP build proves source and native-toolchain compatibility; it
does not prove that the Go runtime loads, VPN authorization succeeds, a
virtual interface delivers packets, signing entitlement is sufficient, or
lifecycle behavior works on a target.

## What is implemented

- Third-party VPN startup through the installed
  `@kit.NetworkKit` API and a Stage Model VPN extension.
- An explicit lifecycle:
  `Idle → RequestingAuthorization → StartingExtension → CreatingTunnel →
  Running → Stopping`, with an explicit `Error` state.
- An isolated P0 configuration:
  - virtual address `198.18.0.1/32`;
  - route `198.18.0.0/15`;
  - no default route;
  - no DNS override;
  - IPv4 enabled and IPv6 disabled;
  - MTU 1280.
- A C++ Node-API module that duplicates the VPN-owned TUN descriptor, polls it
  on a native worker thread, exposes thread-safe counters, supports cancellable
  shutdown, joins before teardown, and never sends packet payloads to ArkTS.
- A stable opaque-handle C ABI and an explicitly unsupported native engine
  stub.
- Pinned donor and official Go sources, separately checksum-verified bootstrap
  toolchains, 15 reviewable donor patches, and 8 reviewed Go 1.26.5
  forward-port patches.
- A source-built `go1.26.5-ohos-p1` toolchain and an OHOS ARM64 `c-shared`
  probe with panic containment, cgo callbacks, goroutine/GC stress, bounded
  buffers, runtime diagnostics, TUN polling, cancellation, and explicit
  ownership.
- Strict `Stub` and `GoProbe` builds. `GoProbe` requires an explicit artifact
  and matching SHA-256; it never falls back to `Stub`.
- A typed Node-API/ArkTS GoProbe surface and mutually exclusive
  `CppReader`/`GoProbeReader` ownership.
- A progressive compile probe against the unchanged pinned Tailscale source,
  with concrete TUN, protected-socket, network-monitor, route, DNS, storage,
  and platform-classification adapter boundaries.
- Native ArkUI diagnostics with light/dark resources, accessible controls, and
  no “connected to Tailscale” claim.
- Diagnostic redaction and a fail-closed secure-storage boundary.
- A pinned stable Tailscale core submodule and recorded Android integration
  reference.
- Host native tests, ArkTS unit-test sources, environment/build/probe scripts,
  and a target test plan.

## What is not implemented

- Tailscale authentication, `LocalBackend`, LocalAPI, WireGuard, magicsock,
  DERP, control-plane connectivity, or traffic forwarding.
- Tailnet addresses, peer/device status, MagicDNS, exit nodes, subnet routes,
  app split tunneling, or production IPv6.
- A HUKS-backed state store, browser/deep-link authentication, network-change
  monitoring, socket protection wiring, or active VPN reconfiguration.
- Loading or exercising the Go runtime in a HarmonyOS/OpenHarmony process.
- A full WireGuard-compatible Go `tun.Device`; P1 only counts and drops test
  packets.
- Simulator or real-device execution.

Traffic sent into `198.18.0.0/15` is intentionally counted and dropped. Do not
route normal Internet traffic through this proof of concept.

## Architecture

```text
ArkUI screen and VpnController
              │
              ▼
TailVpnExtensionAbility + VpnConnection
              │ owns original TUN fd
              ▼
C++ Node-API + DataPathManager
              │ selects exactly one reader before VPN start
              ├── CppReader: owns dup(TUN fd)
              │      └── poll-based native reader
              └── GoProbeReader: transfers a second dup(TUN fd)
                     └── versioned C ABI ──► Go probe

Future only: versioned C ABI ──► adapted Tailscale engine
```

The VPN layer owns the descriptor returned by `VpnConnection.create`. Native
code owns only a close-on-exec duplicate. In GoProbe mode, the bridge transfers
one duplicate to Go only after the probe accepts it; Go cancels, joins, and
closes that descriptor before `VpnConnection.destroy`. C++ and Go cannot read
the same queue concurrently. The Go shared runtime has `NODELETE` and is
treated as process-lifetime even though its active probe state is stoppable.
See [architecture](docs/architecture.md) and
[VPN lifecycle](docs/vpn-lifecycle.md).

## Prerequisites

The validated workstation had:

- macOS arm64;
- DevEco Studio 6.0.1, build `DS-243.24978.46.36.601260`;
- HarmonyOS/OpenHarmony SDK API 21, version `6.0.1.112` (Release);
- Hvigor `6.21.2`;
- bundled Node.js `18.20.1`;
- OHPM `6.0.1`;
- OHOS/BiSheng Clang `15.0.4`;
- CMake and Ninja from the SDK;
- Java 11;
- official Go `1.22.6` Darwin/ARM64 bootstrap for the donor;
- official Go `1.24.6` Darwin/ARM64 bootstrap for Go 1.26.5;
- CMake 3.20 or newer for host native tests;
- Git with submodule support; and
- `curl`, `tar`, `jq`, `shasum`, and the SDK LLVM inspection tools.

API 21 is the highest stable installed SDK that exposes the required
third-party VPN declarations in this environment. Other installations can be
selected with `DEVECO_STUDIO_HOME`, `DEVECO_SDK_HOME`, `HVIGORW`, and
`NODE_HOME`.

Run the non-mutating environment report first:

```sh
./scripts/check-environment.sh
```

## Initialize the upstream source

For a normal clone:

```sh
git submodule update --init --recursive third_party/tailscale
./scripts/bootstrap-upstream.sh --verify
```

The expected pin is Tailscale `v1.98.9` at
`6c167d40fa37aeb51afa7ff336730670ea4762bf`. The bootstrap script reads
`UPSTREAM.lock.json` and refuses a different revision. It does not track
upstream `main`.

## DevEco Studio setup

1. Open this repository as a DevEco Studio project.
2. Confirm the `default` product resolves HarmonyOS API 21.
3. Let OHPM install only the pinned packages from the lockfiles, or run the
   bundled OHPM explicitly:

   ```sh
   /Applications/DevEco-Studio.app/Contents/tools/ohpm/bin/ohpm install --all
   ```

4. Create a local signing configuration appropriate to the target and
   developer account. Do not commit certificates, passwords, or
   `signing-config.json5`.
5. Select the `entry` module and an authorized HarmonyOS phone, tablet, 2-in-1,
   or supported system image.

The repository intentionally contains no signing identity. Third-party VPN
availability, user authorization, application signing, device policy, and any
required distribution entitlement depend on the target OS build and developer
account. A compile cannot grant them.

## Command-line build and verification

Build and verify the exact source-built target compiler:

```sh
./scripts/build-ohos-go-toolchain.sh --target
./scripts/build-ohos-go-toolchain.sh --verify
```

Build and inspect the real OHOS Go runtime probe:

```sh
./scripts/build-go-runtime-probe.sh
./scripts/inspect-go-shared-library.sh
```

Build the default Stub HAP:

```sh
./scripts/build-harmony.sh
```

Package the checksum-verified probe in an explicit GoProbe HAP:

```sh
./scripts/package-go-runtime-probe.sh
```

The build wrapper keeps the tracked native-build profile at its safe `Stub`
default. A verified probe is first copied to an ignored, checksum-addressed
path under `build/cmake/artifacts/`; the requested mode, staged path, and
SHA-256 then go into `build/cmake/native-engine-request.cmake`. CMake watches
that file so a reused Hvigor/Ninja tree reconfigures when modes change, and a
build-time check hashes the staged input again before linkage. The request is
honored only during a wrapper-controlled build. An exit trap resets it to
`Stub`, checks that Hvigor did not change tracked profiles, scans for signing
passwords, and releases the build lock even on failure.

Before each assembly, the wrapper removes prior generated probe copies and
HAPs. It then verifies that the final archive and bridge match the selected
mode, that the bridge has no local `RPATH`/`RUNPATH`, and that it contains no
repository path. Thus a no-op Stub build cannot retain an older GoProbe.
Consequently, the request file normally says `Stub` after packaging; inspect
the produced HAP and packaging output, not that reset file, to identify the
artifact that was built.

Run repository checks and host native tests:

```sh
./scripts/verify-repository.sh
```

Compile the ArkTS unit-test bundle:

```sh
./scripts/test-arkts.sh --compile
```

This compile-only command does not execute assertions. Actual local execution
uses `./scripts/test-arkts.sh --run` and DevEco's GUI Previewer. In the Codex
sandbox, Previewer exited during GLFW initialization because WindowServer
access was denied; the bundled runner then waited indefinitely. Run the
execution command from DevEco Studio or an interactive desktop Terminal.

Run the strict Tailscale target compile audit:

```sh
./scripts/audit-tailscale-go-portability.sh \
  --mode openharmony \
  --go .cache/toolchains/work/go1.26.5-ohos-p1/bin/go
```

The audit never edits the Tailscale submodule and never falls back to a host or
Linux target. A successful compile is not a working Tailscale engine.

Build logs and probe artifacts are written under `build/`, which is ignored by
Git. Toolchain worktrees are written under `.cache/toolchains/`, which is also
ignored. See [the toolchain guide](docs/ohos-go-toolchain.md) and
[patch audit](docs/ohos-go-patch-audit.md) before distributing any generated
artifact.

## Device test

Target testing must use an isolated address only:

1. Connect a compatible API 21 ARM64 target and confirm it appears in
   `hdc list targets`.
2. Build a locally signed `GoProbe` HAP and record its SHA-256. Do not commit
   credentials or signing paths.
3. Install and launch the exact HAP.
4. Confirm the UI reports the suffixed Go version, `openharmony`, ARM64, ABI
   version, build commit, patch hash, and loaded state.
5. Run 10,000 ABI calls, 1,000 goroutine start/stop operations, and 100 forced
   GC cycles.
6. Accept the system VPN authorization prompt.
7. Confirm the UI reports **Test Tunnel Running** and **GoProbeReader**.
8. Generate traffic only toward a non-existent host inside the benchmark
   route, such as `198.18.0.2`.
9. Confirm Go packet/byte counters rise; ordinary Internet routing must remain
   unchanged.
10. Tap **Disconnect** and confirm the Go reader stops, joins, and releases its
    duplicate before VPN destruction.
11. Repeat at least 25 VPN cycles while checking file descriptors, native
    threads, goroutines, native memory, and Go heap.

Target discovery currently fails closed because no provisioned target is
connected:

```sh
./scripts/test-go-runtime-device.sh --discover
```

When a compatible target and signed GoProbe HAP are available, run the strict
preflight and automated target suite:

```sh
OHOS_GO_PROBE_HAP=/absolute/path/to/signed-goprobe.hap \
  ./scripts/test-go-runtime-device.sh --preflight
OHOS_GO_PROBE_HAP=/absolute/path/to/signed-goprobe.hap \
  ./scripts/test-go-runtime-device.sh --run
```

The runner performs the required 10,000-call runtime workload, 25 VPN
create/destroy cycles, real isolated-route TUN read, five background/foreground
transitions, resource sampling, and one force-stop/relaunch. Follow
[the Go runtime device validation plan](docs/go-runtime-device-validation.md).

The original P0 C++ reader can still be tested separately:

1. Install a locally signed Stub debug HAP.
2. Open **Tailnet Client** and tap **Start Test Tunnel**.
3. Accept the system VPN authorization prompt.
4. Confirm the UI reports **Test Tunnel Running** and **Native reader Active**.
5. Generate traffic only toward a non-existent host inside the benchmark
   route, such as `198.18.0.2`.
6. Confirm packet/byte counters rise; ordinary Internet routing must remain
   unchanged.
7. Tap **Disconnect** and confirm the reader stops and descriptor reports
   released.
8. Repeat while checking process file-descriptor and thread counts.

Do not interpret a ping timeout as failure: the P0 worker deliberately drops
the packet. The evidence is the counter increase followed by deterministic
cleanup. Full cases and required recordings are in the
[device test plan](docs/device-test-plan.md).

## Security warning

This code is not ready to handle production Tailscale identity material. P1
stores no keys. `UnavailableSecureStore` rejects every operation until a
reviewed HUKS-backed implementation is supplied. Never put auth keys, node
private keys, authentication URLs, or control-plane tokens in source,
Preferences, JSON, build scripts, screenshots, or logs.

Before enabling a real engine, socket protection must be verified for every
outer control, DERP, STUN, DNS-bootstrap, and WireGuard transport socket.
Failure to protect any such socket must fail closed to avoid VPN recursion.
See the [security model](docs/security-model.md).

## Licensing and branding

New project code is distributed under the BSD 3-Clause license. The pinned
Tailscale source remains under its upstream license and copyright. See
[LICENSE](LICENSE), [third-party notices](THIRD_PARTY_NOTICES.md), and the
license within `third_party/tailscale`.

The project uses its own text label and generic icon. It does not use Tailscale
logos or claim official status.

## Roadmap

1. Load and exercise the source-built Go probe on a supported API 21 target;
   prove cgo, callbacks, ARM64 TLS, repeated goroutine/GC operation, duplicated
   TUN access, deterministic shutdown, and stable resource counts.
2. Implement the smallest protected-socket, TUN, network-monitor, router, DNS,
   state-store, and platform-classification adapters identified by the compile
   audit.
3. Integrate the smallest Tailscale `LocalBackend`/LocalAPI slice behind the
   existing ABI, including mandatory socket protection.
4. Add HUKS-backed storage and browser/deep-link authentication.
5. Map backend router/DNS updates into controlled VPN rebuilds, then add
   network-change recovery.
6. Only after device evidence, add production IPv6, peer state, exit nodes,
   subnet routes, and application split-tunnel policy.

The detailed status matrix is maintained in
[docs/porting-status.md](docs/porting-status.md).
