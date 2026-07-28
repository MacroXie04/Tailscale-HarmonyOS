# Tailscale-HarmonyOS

An independent HarmonyOS/OpenHarmony port of the Tailscale userspace engine
and the platform services needed by a native Stage Model VPN client.

> This is an independent community project and is not affiliated with,
> endorsed by, or sponsored by Tailscale Inc.

## Validation status

The P2–P6 implementation is present and passes the repository's host and API
21 compile gates. It includes a real `ipnlocal.LocalBackend`, userspace
WireGuard engine, LocalAPI bridge, generation-scoped notifications,
HUKS-backed state, browser login orchestration, a descriptor-backed
`tun.Device`, mandatory outer-socket protection, NetworkKit monitoring,
router/DNS translation, and fail-closed Exit Node policy.

It is **not yet an end-to-end validated Tailscale client**.

The signed API 21 ARM64 emulator run proved that the diagnostic HAP launched,
loaded the source-built Go runtime, reported
`go1.26.5-ohos-p1` with `runtime.IsOpenharmony=true`, and began the target
harness. The run then stopped at `RequestingAuthorization`: that emulator image
does not provide the third-party system VPN authorization dialog/bundle and
never delivered `TailVpnExtensionAbility.onCreate`. There is consequently no
target evidence for VPN creation, a real TUN packet, protected Tailscale
sockets, authentication, MagicDNS, peer traffic, or Exit Node traffic.

Separately, the production-mode `Tailscale` HAP now assembles, is locally
signed for validation, and passes `hap-sign-tool verify-app`, including
code-sign verification for both native libraries. That is not production
distribution signing. It remains packaging evidence only until the exact
artifact is installed and exercised on target, and it does not extend the
diagnostic runtime claim above.

The follow-up production install/launch attempt was blocked because
`hdc list targets` returned no target and an explicit emulator reconnect
failed. The DevEco emulator could not be restored in that session. Do not
claim that the signed production HAP was installed or launched.

The production application path is mode-routed: `Tailscale` renders the
production client page, while `TailVpnExtensionAbility.onCreate` constructs the
production coordinator in HarmonyOS's separate VPN-extension process. A
schema-1, same-bundle CommonEvent bridge carries bounded commands, snapshots,
profile results, and browser-open handshakes between that process and
`ProductionRuntime` in the UI process. `Stub` and `GoProbe` retain the
historical isolated diagnostic path. This wiring is a build claim, not target
proof; the IPC lifecycle and every VPN operation still require target
validation.

| Area | Status | Evidence or blocker |
| --- | --- | --- |
| OHOS Go toolchain and Tailscale engine shared library | Build verified | Offline host tests and strict `openharmony/arm64` build/ABI inspection pass |
| Go shared-runtime load and identity | Device verified, narrow scope | Signed API 21 ARM64 diagnostic HAP loaded and emitted the runtime identity marker |
| Real `LocalBackend`, wgengine, netstack, and LocalAPI | Build verified | Real-backend host lifecycle tests and API 21 compilation pass |
| HUKS state store and production platform bridge | Build verified | Implementation and regression-test sources compile; target persistence is unverified |
| Production ability/UI wiring | Build verified | Engine-mode routing, UI actions, runtime handoff, and extension composition compile |
| Production `Tailscale` HAP packaging | Build verified | Locally signed HAP and both native libraries verify; distribution signing and install/runtime remain separate gates |
| Production `Tailscale` HAP install/launch | Blocked | No local emulator target was available to `hdc`; reconnect failed |
| HarmonyOS VPN authorization and extension `onCreate` | Blocked | Tested emulator image supplies neither the system authorization UI nor extension activation |
| Real Harmony TUN and VPN lifecycle | Blocked | No TUN descriptor was issued; no lifecycle/resource pass marker exists |
| Authentication, MagicDNS, peer traffic, and Exit Node | Blocked | Depend on the unavailable target VPN/TUN gate |
| End-to-end tailnet operation | Blocked | No end-to-end claim is supported |

The complete, row-by-row assessment is in
[docs/porting-status.md](docs/porting-status.md).

## Implemented production boundaries

- A source-built Go 1.26.5 OHOS/ARM64 toolchain and a pinned Tailscale
  `v1.98.9` source tree with a reviewable OpenHarmony patch series.
- A real Go backend built from `tsd.System`, `wgengine`,
  `netstack`, `ipnlocal.LocalBackend`, and an in-process LocalAPI handler.
- A stable C ABI 1.1 and asynchronous C++/Node-API bridge with opaque engine
  generations, bounded buffers, explicit allocation ownership, and
  generation-scoped callback delivery.
- A typed ArkTS LocalAPI client and login controller for profile recovery,
  interactive browser authentication, cancellation, disconnect, and logout.
- A same-bundle cross-process application bridge with strict payload schemas,
  request/host correlation, stale-event rejection, bounded timeouts, duplicate
  command suppression, and latest-wins state coalescing.
- A bounded notification queue that preserves authentication and error edges
  while coalescing replaceable state snapshots.
- A HUKS AES-256-GCM state store. The master key is non-exportable; blobs are
  authenticated, versioned, app-private, and committed with `fsync` plus
  same-directory rename.
- A stable, detachable WireGuard-compatible TUN multiplexer. The engine owns
  only a close-on-exec duplicate of the descriptor owned by
  `VpnConnection`.
- Mandatory `VpnConnection.protect` handling for initial control, DERP, STUN,
  DNS-bootstrap, and WireGuard outer sockets before VPN routes become active.
- Injected physical-network snapshots for the OHOS network monitor and base
  DNS configuration, without Linux netlink or `/proc` fallbacks.
- Validated schema-1 router and DNS callbacks, IPv4 route construction, and
  controlled degradation where API 21 lacks split-DNS/hosts support.
- A fail-closed Exit Node activation policy. A saved preference alone is not
  shown as active routing.

Client mode does not advertise this device as an exit node or subnet router.
Subnet-route advertisement is rejected. Application split tunneling and
production IPv6 capture are not implemented.

## Security invariants

The production path is designed to stop rather than weaken these invariants:

1. Tailscale identity state is never written to Preferences, JSON, source, or
   logs. A missing or unreadable HUKS key alongside encrypted state does not
   silently create a replacement identity.
2. Authentication URLs are validated before browser launch and their query
   and fragment are redacted at native and ArkTS logging boundaries.
3. TUN packet payloads remain below ArkTS and are never logged or persisted.
4. Every engine-created outer socket must be protected before use. Protection
   failure makes the platform unavailable and tears down forwarding.
5. IPv6 capture is disabled. An IPv4 default route is rejected or torn down if
   the physical network exposes IPv6, preventing an unacknowledged IPv6 leak.
6. API 21 has no proven in-place VPN update. The production factory installs no
   atomic replacement provider, so a live route-changing reconfiguration is
   rejected fail closed; ordinary destroy/create is not presented as atomic.
7. Stale engine generations, expired platform callbacks, invalid route/DNS
   payloads, and incomplete cleanup never produce a `Running` or active Exit
   Node claim.
8. The UI process never owns the engine, TUN descriptor, secure store, or
   LocalAPI. Cross-process messages are same-bundle scoped, bounded, decoded
   into concrete models, and omit packet data, descriptors, and detailed
   native errors.

See [docs/security-model.md](docs/security-model.md) and
[docs/release-security.md](docs/release-security.md).

## Architecture

The production graph is selected only when the packaged native engine reports
`Tailscale` mode. HarmonyOS runs the UI and VPN extension in separate
processes:

```mermaid
flowchart TB
  subgraph UIProcess["UI process"]
    Entry["EntryAbility"]
    Index["Index"]
    UI["ProductionClientPage"]
    Runtime["ProductionRuntime + IPC client"]
    Entry --> Runtime
    Entry --> Index
    Index -->|"Tailscale"| UI
    UI <--> Runtime
  end

  IPC["Bundle-targeted CommonEvent<br/>command / state / auth"]

  subgraph ExtensionProcess["VPN extension process"]
    Ability["TailVpnExtensionAbility"]
    Host["Production IPC host"]
    Factory["HarmonyProductionFactory"]
    Coordinator["TailscaleApplicationCoordinator"]
    Platform["HUKS + VpnConnection + NetworkKit"]
    Bridge["ArkTS / Node-API / C ABI 1.1"]
    Go["Go LocalBackend + wgengine + netstack"]
    LocalAPI["Typed LocalAPI + notifications"]
    TUN["Detachable fd-backed tun.Device"]
    Ability --> Host
    Ability --> Factory
    Host <--> Coordinator
    Factory --> Coordinator
    Coordinator <--> Platform
    Coordinator <--> LocalAPI
    Coordinator <--> Bridge
    Bridge <--> Go
    Go <--> TUN
    TUN <--> Platform
  end

  Runtime -->|"commands / browser results"| IPC
  IPC -->|"state / profile results / browser request"| Runtime
  IPC <--> Host
  Runtime -. "NetworkKit start / stop" .-> Ability
```

The diagnostic entry path remains for `Stub` and `GoProbe`:

```text
Index.ets → P2DiagnosticPage → VpnController
TailVpnExtensionAbility (Stub/GoProbe mode)
          → isolated 198.18.0.0/15 P0 tunnel
          → C++ reader or GoProbe reader (count and drop)
```

That diagnostic path is useful for the Go/TUN runtime gate but is not a
tailnet client. Detailed component and ownership diagrams are in
[docs/architecture.md](docs/architecture.md) and
[docs/vpn-lifecycle.md](docs/vpn-lifecycle.md).

## Prerequisites

The validated build workstation used:

- macOS ARM64;
- DevEco Studio 6.0.1 with HarmonyOS/OpenHarmony API 21;
- Hvigor 6.21.2 and the bundled Node.js/JDK;
- OHOS/BiSheng Clang 15.0.4;
- CMake, Ninja, Git, `jq`, `shasum`, and the SDK LLVM tools; and
- the source-built `go1.26.5-ohos-p1` toolchain.

Other installations can be selected with `DEVECO_STUDIO_HOME`,
`DEVECO_SDK_HOME`, `HVIGORW`, `NODE_HOME`, and `OHOS_NDK_HOME`.

Run the non-mutating environment report first:

```sh
./scripts/check-environment.sh
```

## Initialize pinned sources

```sh
git submodule update --init --recursive third_party/tailscale
./scripts/bootstrap-upstream.sh --verify
```

The Tailscale source is pinned to `v1.98.9` at
`6c167d40fa37aeb51afa7ff336730670ea4762bf`. Build scripts reject a
different submodule revision and do not edit the pinned checkout.

## Build and host verification

Build or verify the source-built target Go toolchain:

```sh
./scripts/build-ohos-go-toolchain.sh --target
./scripts/build-ohos-go-toolchain.sh --verify
```

Run the real-backend host tests, then build the OHOS ARM64 engine:

```sh
./scripts/build-tailscale-engine.sh --mode host
./scripts/build-tailscale-engine.sh --mode openharmony
```

The target build produces `libts_tailscale.so`, its generated header,
`SHA256SUMS`, and build metadata under `build/tailscale-engine/` unless an
alternate output path is selected.

Package a specific engine artifact only with its independently calculated
SHA-256:

```sh
TS_HARMONY_ENGINE_MODE=Tailscale \
TS_HARMONY_TAILSCALE_LIBRARY=/absolute/path/to/libts_tailscale.so \
TS_HARMONY_TAILSCALE_LIBRARY_SHA256=<64-hex-sha256> \
./scripts/build-harmony.sh
```

The wrapper stages a content-addressed copy, verifies the final HAP and
dependency graph, and resets its ignored build request to `Stub` on exit. It
never falls back silently from `Tailscale` mode.

Run repository/native checks and compile the ArkTS test bundle:

```sh
./scripts/verify-repository.sh
./scripts/test-arkts.sh --compile
```

`--compile` checks the test sources but does not execute their assertions.
Runtime tests require a supported interactive DevEco/target environment.

## Target validation

A successful build or signed-HAP preflight is not VPN evidence. Target
acceptance must record, in order:

1. exact target API/ABI and signed artifact identity;
2. extension authorization approval and denial behavior;
3. actual `VpnExtensionAbility.onCreate` delivery;
4. TUN create, duplicate ownership, packet I/O, cancellation, and teardown;
5. HUKS persistence and recovery behavior;
6. protection of every initial and rebound outer socket;
7. login, restart/profile recovery, peer traffic, DNS, and network changes;
8. IPv6 leak and route-replacement fail-closed cases; and
9. Exit Node public-egress evidence and repeated lifecycle resource stability.

The present emulator fails at steps 2–3. Do not treat
`P2_RUNTIME_IDENTITY_PASS` or `P2_HARNESS_BEGIN` as proof of any later step.
See [docs/end-to-end-validation.md](docs/end-to-end-validation.md).

## Documentation

- Engine and bridge:
  [engine](docs/tailscale-engine.md),
  [LocalAPI contract](docs/localapi-contract.md), and
  [notification contract](docs/notification-contract.md).
- Identity and login:
  [HUKS state store](docs/huks-state-store.md) and
  [authentication flow](docs/authentication-flow.md).
- VPN platform:
  [TUN device](docs/harmony-tun-device.md),
  [VPN lifecycle](docs/vpn-lifecycle.md),
  [reconfiguration](docs/vpn-reconfiguration.md), and
  [socket protection](docs/socket-protection.md).
- Network behavior:
  [network monitor](docs/network-monitor.md),
  [DNS and MagicDNS](docs/dns-and-magicdns.md), and
  [Exit Node policy](docs/exit-node.md).
- Validation and release:
  [end-to-end validation](docs/end-to-end-validation.md),
  [release security](docs/release-security.md), and
  [porting status](docs/porting-status.md).
- P1 provenance is retained in
  [the Go toolchain guide](docs/ohos-go-toolchain.md),
  [patch audit](docs/ohos-go-patch-audit.md), and
  [runtime validation plan](docs/go-runtime-device-validation.md).

## Signing, licensing, and branding

The repository intentionally contains no signing identity. Create local
signing configuration appropriate to the target and developer account; never
commit certificates, profiles, passwords, signing paths, or captured identity
metadata.

New project code is distributed under the BSD 3-Clause license. The pinned
Tailscale source remains under its upstream license and copyright. See
[LICENSE](LICENSE), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and the
license inside `third_party/tailscale`.

The project uses its own name and generic artwork. It does not use Tailscale
logos or claim official status.
