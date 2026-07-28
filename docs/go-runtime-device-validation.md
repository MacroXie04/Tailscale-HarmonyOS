# Go runtime device validation

## Gate status: Blocked

No compatible HarmonyOS/OpenHarmony target is connected. A supported API 21
HarmonyOS system-image payload is now installed locally, but it has not been
provisioned as a Harmony Virtual Device (HVD), booted, or exposed through HDC.
The source-built Go shared library was therefore not installed, loaded, or
called in an OHOS process.

The correct milestone classification is:

```text
Build verified, device validation blocked
```

A HAP build and an AArch64/OHOS ELF inspection are not runtime evidence. No
row in this document is a device pass.

## Target record

| Field | Recorded value |
| --- | --- |
| Device model | Blocked — no connected device |
| System image | Installed but not provisioned: `/Users/hongzhe/Library/Huawei/Sdk/system-image/HarmonyOS-6.0.1/phone_all_arm`; API 21, `arm`, version `6.0.0.112`, guest `HarmonyOS 6.0.0.112(SP3)` |
| Emulator executable | `/Applications/DevEco-Studio.app/Contents/tools/emulator/Emulator`; ARM64 Mach-O; DevEco `6.0.2.642` |
| OS name/version/build | Blocked — no target to query |
| API level | Required: API 21; not confirmed on a running target |
| Architecture | Required: ARM64 / `arm64-v8a`; not confirmed on a running target |
| HDC target identifier | Blocked — none returned |
| HDC tooling | Bundled `3.2.0c`; standalone SDK 20 `3.2.0b`; both return `Connect server failed` |
| Signing capability | `hap-sign-tool.jar` is installed; local signing artifacts exist outside the repository, but tracked `build-profile.json5` has no signing configuration and no signed GoProbe HAP has passed preflight |
| HAP SHA-256 installed | Blocked — no HAP was installed |
| Build-side unsigned GoProbe HAP | `48421be6d46748ebea710022ffe44081d980be790bb4bb1e2b8536561fa74eda`; contains both native bridge and Go probe; not signed, installed, or run |
| Go probe SHA-256 | Build-side artifact: `9ea58f3463889a52eafc851b0e27e9209cae1f32479c339f714e39b9e8a0ddff`; not installed or run |
| Packaged stripped Go probe SHA-256 | `f4842848c74e756024f02c55b0a39d2683222481a8ac557e7be29435dbd28d06`; separately inspected; not installed or run |
| Go version shown in app | Blocked — not observed |
| Go target shown in app | Blocked — not observed |
| Patch manifest shown in app | Blocked — not observed |

The final repository discovery command was:

```sh
./scripts/test-go-runtime-device.sh --discover
```

It exited with status 2 and exact output:

```text
Connect server failed
BLOCKED: no compatible HarmonyOS/OpenHarmony target is connected.
```

The system-image directory is 7.6 GiB and contains `system.img`, `vendor.img`,
`sys_prod.img`, `userdata.img`, and `ramdisk.img` plus vendor signatures. It is
an image payload, not a provisioned emulator. The deployed-device registry
`/Users/hongzhe/.Huawei/Emulator/deployed/phone_config.json` is still zero
bytes, so there is no HVD name or deployed path for the emulator to boot.

Inspection of the installed DevEco device-management implementation found the
runtime command shape used after provisioning:

```text
Emulator -hvd '<name>' -path '<deployed-path>' -t <ide-pipe> -imageRoot <image-root>
```

Those are internal launch arguments: they require an existing HVD plus an IDE
pipe/configuration. HVD creation is exposed through DevEco Studio's device
manager and its `createHvd` workflow; no supported standalone command-line
provisioning entry point or documented headless creation command was found.
The internal arguments were not invoked and no DevEco UI or global emulator
configuration was modified.

No simulator result is substituted for device evidence, and no ordinary Linux
ARM64 execution is accepted as OHOS evidence.

## Required target

Validation needs one of:

- an ARM64 HarmonyOS/OpenHarmony device that supports the API 21 third-party
  VPN extension APIs used by the application; or
- a supported ARM64 system image with equivalent VPN, native-library, and HDC
  behavior.

The target and developer account must permit:

- installation of a locally signed debug HAP;
- declaration and launch of `VpnExtensionAbility`;
- user VPN authorization;
- creation of the isolated `198.18.0.0/15` test tunnel;
- native `arm64-v8a` libraries;
- inspection of application logs and, where policy permits, process
  descriptors, threads, and memory; and
- traffic generation only toward the isolated benchmark route.

Do not download a large system image or alter global DevEco configuration
without recording its source, checksum, version, and configuration change.

## Signing procedure

Signing is local and target-specific:

1. Configure a debug signing identity in DevEco Studio for the developer
   account and target.
2. Keep keystores, `.p12` files, certificates containing private keys,
   passwords, and account material outside the repository or in ignored local
   configuration.
3. Build the exact `GoProbe` mode HAP; do not install a `Stub` HAP for this
   gate.
4. Record the final HAP SHA-256 without recording a password, key path,
   certificate private material, or account identifier.
5. Verify `git diff` and the secret scan before staging changes.

DevEco can materialize local signing paths and password fields into a build
profile. Such generated values are local state and must never be committed.
The tracked build profile must remain credential-free.

## Preflight commands

From the repository root:

```sh
./scripts/check-environment.sh
./scripts/bootstrap-upstream.sh --verify
./scripts/verify-repository.sh
```

Discover a target:

```sh
<OpenHarmony-SDK>/toolchains/hdc list targets
```

Before installation, verify that the HAP contains both the Node-API library and
the checksum-verified Go probe library for `arm64-v8a`. Then record:

```text
target identifier
device/system-image model
OS version and build
API level
architecture
HAP SHA-256
probe SHA-256
toolchain version
target Go source commit
patch-manifest SHA-256
```

Run strict discovery before preparing a signed package:

```sh
./scripts/test-go-runtime-device.sh --discover
```

With exactly one compatible target connected, validate the target identity,
signed HAP, packaged AArch64 bridge, and required GoProbe dependency without
installing:

```sh
OHOS_GO_PROBE_HAP=/absolute/path/to/signed-goprobe.hap \
  ./scripts/test-go-runtime-device.sh --preflight
```

Then run the complete automated target sequence:

```sh
OHOS_GO_PROBE_HAP=/absolute/path/to/signed-goprobe.hap \
  ./scripts/test-go-runtime-device.sh --run
```

The target runner installs and launches the HAP with an explicit diagnostic
Want, drives 25 create/destroy cycles, generates one real packet only toward
`198.18.0.2`, performs five Home/foreground transitions, samples process file
descriptors, native threads, and resident memory after every stop, then
force-stops and relaunches the process once. Evidence is retained under
`build/p2-device-evidence/`.

The in-app harness makes 10,000 verified C-to-Go echo calls per lifecycle
cycle, exercises the stress and callback operations, starts and joins at least
1,000 short Go goroutines, and forces 100 GC cycles. Standardized markers are
validated for runtime identity, TUN reads, stress thresholds, deterministic
stop counters, lifecycle completion, and crash absence.

The harness fails rather than skipping successfully when there is no exact
target, target ABI/API is unsuitable, the HAP is unsigned, the package is not
a `GoProbe` build, the probe dependency is missing, runtime counters are below
the gate, resources grow monotonically, or expected evidence is absent.
Host-only selection and log-parser regression tests are:

```sh
./tests/scripts/go-runtime-device-harness-test.sh
```

## Acceptance results

| Test | Required observation | P1 result |
| --- | --- | --- |
| Install signed HAP | Exact HAP installs on recorded target | Blocked |
| Launch application | Application reaches diagnostics without loader fault | Blocked |
| Load Go shared library | `sharedLibraryLoaded` is true | Blocked |
| Runtime identity | App reports `go1.26.5-ohos-p1`, OpenHarmony target, ARM64, build commit, patch hash | Blocked |
| ABI preflight | C ABI version matches the C++ bridge | Blocked |
| Simple calls | Repeated bounded C-to-Go calls return correct results | Blocked |
| 10,000 ABI calls | All complete; no crash, timeout, or unbounded growth | Blocked |
| Goroutines | At least 1,000 bounded start/stop operations complete | Blocked |
| Timers/channels/atomics/mutexes | Workload completes from the app's native thread contexts | Blocked |
| Allocations and GC | At least 100 forced GC cycles complete | Blocked |
| cgo | Go-to-C call succeeds | Blocked |
| C callback | Go safely invokes registered C callbacks | Blocked |
| Pthread call into Go | Calls from every C/native thread context in use succeed | Blocked |
| ARM64 TLS | No TLS descriptor, thread-local `g`, or runtime initialization fault | Blocked |
| Signal behavior | No fatal signal registration, alternate-stack, or preemption fault | Blocked |
| VPN authorization | Accept and denial paths both remain explicit | Blocked |
| Another active VPN | Start fails cleanly without a false running state | Blocked |
| Create isolated tunnel | Only `198.18.0.0/15`; no default route or DNS override | Blocked |
| Duplicate TUN fd | Original remains VPN-owned; a close-on-exec duplicate reaches Go | Blocked |
| Single reader | C++ and Go never read the same TUN queue concurrently | Blocked |
| Go packet read | Traffic to an isolated address increments Go counters | Blocked |
| Packet privacy | No payload is logged, persisted, or sent to ArkTS | Blocked |
| Stop cancellation | Go exits poll/read and joins before VPN destruction | Blocked |
| Descriptor close | Go closes only its duplicate; cleanup is idempotent | Blocked |
| 25 VPN cycles | No monotonic descriptor, thread, goroutine, or memory growth | Blocked |
| Five background/foreground cycles | Probe remains valid or stops through documented lifecycle | Blocked |
| Process termination/relaunch | Fresh process loads and initializes cleanly | Blocked |
| Crash/fault review | No loader, runtime, TLS, signal, cgo, or linker fault | Blocked |

## Required test sequence

1. Install and launch the signed `GoProbe` HAP.
2. Record the runtime information before creating a VPN.
3. Run 10,000 lightweight ABI calls.
4. Run 1,000 goroutine start/stop operations and 100 forced GC cycles.
5. Confirm callbacks from Go into C and calls into Go from the application's
   native thread contexts.
6. Request VPN authorization.
7. Confirm the created VPN configuration contains only
   `198.18.0.1/32` and route `198.18.0.0/15`, with no DNS override or
   default route.
8. Confirm `GoProbeReader` was selected before VPN creation.
9. Pass the duplicated real TUN descriptor to Go.
10. Generate traffic only toward an unused address such as `198.18.0.2`.
11. Confirm Go packet and byte counters rise without exposing payload bytes.
12. Stop the tunnel and confirm the Go reader terminates before
    `VpnConnection.destroy`.
13. Repeat the VPN cycle 25 times.
14. Background and foreground the application five times.
15. Terminate and relaunch the process once.
16. Exercise authorization denial and another-active-VPN failure.
17. Collect sanitized lifecycle logs and before/after resource counts.

The probe intentionally counts and drops packets. A timeout to `198.18.0.2`
is expected; counter growth and deterministic cleanup are the evidence. Never
route ordinary Internet traffic into this test tunnel.

## Resource record

No device resource counts were available.

| Resource | Before | Peak | After | Result |
| --- | ---: | ---: | ---: | --- |
| Open file descriptors | Blocked | Blocked | Blocked | Not measured |
| Native threads | Blocked | Blocked | Blocked | Not measured |
| Go goroutines | Blocked | Blocked | Blocked | Not measured |
| Native resident memory | Blocked | Blocked | Blocked | Not measured |
| Go heap allocation | Blocked | Blocked | Blocked | Not measured |
| Go heap objects | Blocked | Blocked | Blocked | Not measured |

At minimum, record counts before the first cycle and after the 25th completed
cleanup. Monotonic descriptor or thread growth is a gate failure.

Use supported Go diagnostics such as `runtime.MemStats`,
`runtime.NumGoroutine`, and bounded `GODEBUG` settings only in a local debug
build. C++ sanitizer results do not instrument the Go runtime and must not be
reported as if they do.

## Logs and crash status

No target runtime log excerpt exists because the probe was never launched on a
target. Consequently:

```text
Go runtime crash status: Not observed
TLS fault status: Not observed
Signal fault status: Not observed
Loader fault status: Not observed
Descriptor/thread leak status: Not measured
```

“Not observed” here means no target execution occurred, not that the fault was
absent.

Logs collected later must contain only bounded version, lifecycle, numeric
error, and aggregate counter data. They must not contain packet payloads,
authentication URLs, keys, tokens, signing paths, passwords, or raw state
buffers.

## Process-lifetime runtime constraint

The generated probe has the ELF `NODELETE` flag. Device tests must stop probe
workers, cancel polling, join goroutines, and close the Go-owned TUN duplicate,
but they must not assume that `dlclose` unloads the Go runtime. A process
termination/relaunch cycle is the test for fresh runtime initialization.

## Gate transition

This document may change from `Blocked` only after attaching the exact target
record, HAP/probe hashes, commands, sanitized logs, stress results, and resource
counts. Build logs or static ELF output alone cannot change the gate.
