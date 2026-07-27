# Tailscale-HarmonyOS

An independent, native HarmonyOS/OpenHarmony client foundation for bringing the
Tailscale networking engine to the HarmonyOS Stage Model.

> This is an independent community project and is not affiliated with,
> endorsed by, or sponsored by Tailscale Inc.

The current milestone is a **P0 TUN data-path proof of concept**. It creates a
narrow test-only virtual interface, duplicates its descriptor into a native
worker, counts packets, and drops them. It is **not a functional Tailscale
client** and does not connect to a tailnet.

## Current status

| Area | Status | Evidence |
| --- | --- | --- |
| Stage Model application | Build verified | Debug HAP assembled with installed API 21 SDK |
| `VpnExtensionAbility` and safe `VpnConfig` | Build verified | ArkTS compiled against installed SDK declarations |
| TUN descriptor reader | Host tested and target-build verified | Native tests pass; OpenHarmony and HarmonyOS ARM64 libraries cross-compile |
| VPN on a target | Not device verified | No connected device or installed system image was available |
| Tailscale Go engine | Blocked | Installed Go 1.25.6 has no `ohos/arm64` build target |
| Engine used by the app | Stub | Clearly identified as `Stub` in the UI |

The generated HAP is unsigned. A successful build proves source and native
toolchain compatibility; it does not prove that VPN authorization, virtual
interface creation, packet delivery, signing entitlement, or lifecycle
behavior works on a target.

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
- Successful loading of a Go runtime on HarmonyOS.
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
C++ Node-API bridge
              │ owns dup(TUN fd)
              ▼
poll-based native reader ──► thread-safe counters

Future only:
Node-API ──► stable C ABI ──► Tailscale Go engine
```

The VPN layer owns the descriptor returned by `VpnConnection.create`. Native
code immediately duplicates it and owns only the duplicate. Stop order is
native cancellation and join, close native duplicate, destroy
`VpnConnection`, then stop the extension. See
[architecture](docs/architecture.md) and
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
- Go `1.25.6` for the feasibility probe;
- CMake 3.20 or newer for host native tests;
- Git with submodule support.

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

Build the unsigned debug HAP:

```sh
./scripts/build-harmony.sh
```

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

Run the Go/OHOS gate:

```sh
./scripts/probe-go-ohos.sh
```

The probe currently exits `2` by design because the result is blocked. A
Linux/ARM64 artifact linked with the OHOS Clang driver is retained only as
experimental evidence and is never treated as HarmonyOS runtime proof.

Build logs and probe artifacts are written under `build/`, which is ignored by
Git. The HAP appears under
`entry/build/default/outputs/default/entry-default-unsigned.hap`.

## Device test

Target testing must use an isolated address only:

1. Install a locally signed debug HAP.
2. Open **Tailnet Client** and tap **Start Test Tunnel**.
3. Accept the system VPN authorization prompt.
4. Confirm the UI reports **Test Tunnel Running** and **Native reader Active**.
5. Generate traffic only toward a non-existent host inside the benchmark
   route, such as `198.18.0.2`.
6. Confirm packet/byte counters rise; ordinary Internet routing must remain
   unchanged.
7. Tap **Disconnect** and confirm the reader stops and descriptor reports
   released.
8. Repeat at least 100 times while checking process file-descriptor and thread
   counts.

Do not interpret a ping timeout as failure: the P0 worker deliberately drops
the packet. The evidence is the counter increase followed by deterministic
cleanup. Full cases and required recordings are in the
[device test plan](docs/device-test-plan.md).

## Security warning

This code is not ready to handle production Tailscale identity material. P0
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

1. Resolve the Go/OHOS runtime gate with a source-built, reviewed OHOS Go port
   or maintained patch; load and exercise the probe on a supported API 21
   target.
2. Prove C ABI calls, repeated goroutine operation, duplicated TUN access,
   shutdown, and unload on that target.
3. Integrate the smallest Tailscale `LocalBackend`/LocalAPI slice behind the
   existing ABI, including mandatory socket protection.
4. Add HUKS-backed storage and browser/deep-link authentication.
5. Map backend router/DNS updates into controlled VPN rebuilds, then add
   network-change recovery.
6. Only after device evidence, add production IPv6, peer state, exit nodes,
   subnet routes, and application split-tunnel policy.

The detailed status matrix is maintained in
[docs/porting-status.md](docs/porting-status.md).
