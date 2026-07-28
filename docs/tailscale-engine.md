# Tailscale engine integration

This document defines the production Tailscale engine boundary used by the
HarmonyOS application. It describes implemented source contracts and the
evidence available for them; it does not claim a working end-to-end tailnet
client.

## Status and evidence boundary

The status terms below use the vocabulary in
[porting-status.md](porting-status.md).

| Capability | Status | Evidence boundary |
| --- | --- | --- |
| OpenHarmony Go runtime probe identity and startup | Device verified | An API 21 emulator application process loaded the probe and reported `go1.26.5-ohos-p1`, `openharmony/arm64`, and `runtime.IsOpenharmony=true`. |
| OpenHarmony Tailscale shared-library build | Build verified | The pinned Tailscale engine builds as an AArch64 OpenHarmony `c-shared` library with the API 21 NDK. |
| Engine lifecycle, adapter, and ABI behavior | Implemented | Host Go/C/C++ tests exercise lifecycle, LocalAPI, notification, TUN, router/DNS, socket-protection, and platform-callback behavior. |
| Production engine startup inside `TailVpnExtensionAbility` | Blocked | The available emulator did not present the third-party VPN authorization UI and never delivered `TailVpnExtensionAbility.onCreate`. |
| HarmonyOS VPN creation and TUN attachment to the Go engine | Blocked | The extension did not start, so no system TUN descriptor reached the production engine. |
| Authentication-role login and persistence on target | Blocked | No production UI-process authentication engine ran; login no longer structurally depends on extension/TUN authorization. |
| Tailnet connectivity, WireGuard traffic, DERP, MagicDNS, and exit-node traffic on target | Blocked | These data paths still depend on an authorized extension/TUN and have no target execution evidence. |

The device evidence stops after the runtime identity marker and:

```text
VPN state Idle -> RequestingAuthorization:
Waiting for HarmonyOS third-party VPN authorization
```

It contains no production coordinator-ready, TUN-read, lifecycle-pass, login,
tailnet, or traffic marker. The probe result must not be interpreted as proof
that `ipnlocal.LocalBackend` ran on the target.

## Build identity

The production library is built from:

- Go `go1.26.5-ohos-p1`;
- target `openharmony/arm64`;
- Tailscale `v1.98.9`;
- pinned Tailscale commit
  `6c167d40fa37aeb51afa7ff336730670ea4762bf`; and
- the repository's reviewed OpenHarmony patch series and restricted build
  tags.

The current controlled series manifest records patched tree
`fb65a74c28a889625c754826664894ac3ac34a58`. Its mobile-datapath patch has
SHA-256
`e4e0575a5f8db58c15d7cf4bdada8b7af2bbb959e4298f1baee7bfd5dfb650c3`.
That patch selects OpenHarmony route-all client defaults and enables
Tailscale's exit-node LAN-route calculation for the explicit OpenHarmony
platform identity. The build validates both values before compilation; see
the [controlled patch manifest](../patches/tailscale/v1.98.9/series.json).
Earlier P1 artifacts can retain their older tree and artifact hashes as
historical evidence, but those hashes do not identify the current P2-P6
engine source.

The OpenHarmony build produces an AArch64 ELF shared object against the OHOS
musl ABI. Artifact inspection verifies the target format and dynamic
dependencies. Build identity is recorded in generated metadata, while source
pins remain authoritative. Generated library hashes are intentionally not
copied into this document because any rebuild changes them.

## Runtime ownership

The native engine has two mutually exclusive production roles:

- `Authentication` runs in the UI process before VPN authorization. It owns
  control-plane `LocalBackend`, LocalAPI, notifications, and HUKS callbacks
  with `WantRunning=false`, but no TUN, netstack data path, route/DNS adapter,
  or `VpnConnection.protect` callback.
- `VPN` runs in `TailVpnExtensionAbility` only after **Connect**. It retains
  the existing protected socket, router/DNS, netstack, TUN, and fail-closed
  lifecycle.

Both use the same app-private state directory. Engine creation opens the fixed
`.tailscale-harmony-engine.lock` without following symlinks, validates it as a
single-link regular file, forces mode `0600`, and holds an exclusive
non-blocking `fcntl` lock until destroy. A competing role receives
`AlreadyRunning`.

The authentication coordinator must verify `WantRunning=false`, stop and
destroy the engine, and release the lock before `ProductionRuntime` requests
VPN authorization. The extension then acquires the lock and recovers the same
HUKS-backed identity. Identity values never cross CommonEvent.

VPN authorization is bounded to two minutes. On timeout, the UI requests
extension stop and does not create another engine until either
`StopExtension` confirms cleanup or a clean `HostStopping` snapshot reports
lifecycle `Stopped`. The same clean event after system-driven cleanup
automatically restores the authentication owner. Interactive login or
reauthentication inside the extension also resets `WantRunning=false` and
requires another explicit **Connect**.

## Engine contents

One engine generation constructs a `tsd.System` containing:

- a callback-backed secure state store;
- the OpenHarmony physical-network monitor;
- a `tsdial.Dialer`;
- `wgengine.NewUserspaceEngine`;
- `ipnlocal.LocalBackend`; and
- an in-process LocalAPI handler and notification watcher.

The VPN role additionally installs the protected socket path, detachable
HarmonyOS TUN, platform router/DNS callbacks, and Tailscale netstack. The
authentication role omits all of those data-path adapters.

The HarmonyOS application is a client. The netstack is configured with
`ProcessLocalIPs=false`, `ProcessSubnets=false`, and
`NetstackRouter=false`. Subnet-router advertisement and serving as an exit
node are not supported.

The application-facing request and event boundaries are documented in
[localapi-contract.md](localapi-contract.md) and
[notification-contract.md](notification-contract.md).

## Platform readiness and protected sockets

`platformReady` is a role-aware security gate, not a synonym for "Go
started."

- Authentication readiness requires secure-store services and never calls
  TUN/router/DNS/protect callbacks.
- VPN readiness requires socket-protection, VPN-reconfiguration, and
  secure-store platform services.
- OpenHarmony installs a process socket hook before `LocalBackend` starts.
  Every outer control, DERP, STUN, WireGuard, and DNS socket must pass through
  `VpnConnection.protect`.
- A socket open is rejected while platform services are unavailable; there is
  no fallback to an unprotected bind.
- Setting readiness to `false` detaches the TUN, marks the network down, and
  disconnects control.
- Only one engine may own the process-wide OpenHarmony socket hook.

The following protection context applies only to the VPN role. It is allocated
before `VpnConnection.create`.
HarmonyOS permits `protect()` at this stage, allowing initial engine sockets
to be excluded before any VPN route can capture them.

## TUN and route ownership

The HarmonyOS side owns the descriptor returned by `VpnConnection.create`.
The engine duplicates a valid descriptor before an attach call returns, and
the caller retains its original descriptor.

The stable Go `tun.Device` is a multiplexer whose descriptor-backed child can
be attached, detached, or replaced:

- accepted MTU range: 576 through 65535;
- default engine MTU: 1280;
- detach is synchronous and idempotent;
- closing a child cancels blocked reads and waits for in-flight I/O;
- replacing a child closes only the old engine-owned duplicate; and
- writes while the multiplexer is down are dropped so shutdown cannot
  deadlock on a missing TUN.

Router and DNS configuration are serialized as bounded schema-1 JSON and
returned to ArkTS through the platform callback. ArkTS owns conversion to
`VpnConfig`; the Go engine does not use Linux route, DNS, netfilter, or TUN
ioctl configuration.

The platform broker stages OS VPN changes while Go is waiting for the callback
reply. It attaches or replaces the TUN only after the enclosing native
operation releases its engine lock. This prevents callback re-entry
deadlocks.

API 21 does not expose a verified in-place `VpnConfig` update. A live route or
DNS change therefore requires a verified atomic replacement provider. The
production API 21 factory does not provide one, so unsafe live replacement is
rejected fail closed.

An IPv4 default route is also rejected when the physical network has IPv6
connectivity and the configuration cannot prove equivalent IPv6 capture. This
prevents an IPv6 leak from an IPv4-only VPN plan.

## Network changes

`ts_engine_network_changed_v2` accepts one bounded schema-1 physical-network
snapshot containing:

- availability;
- the default-route interface; and
- validated IP-literal DNS servers.

The engine stores the snapshot before injecting the netmon event. The legacy
signal-only entry point retains the last validated snapshot. Stale engine or
VPN generations are rejected by both the native and ArkTS coordinators.

## Secure state

Authenticated Tailscale state is stored through ABI callbacks backed by
HarmonyOS HUKS:

- a non-exportable AES-256-GCM master key;
- a fresh nonce per value;
- the versioned envelope header and logical key as associated data;
- bounded, reversible logical-key file names rather than raw path segments;
- atomic same-directory replacement; and
- authenticated deletion, with explicit reset kept separate.

If encrypted state exists but the HUKS key is missing or unavailable, startup
fails closed. Secure-store errors omit keys, paths, plaintext, platform error
messages, and stored values.

An identity-free host diagnostic may use a volatile memory store only while
platform readiness remains false. Mutating LocalAPI calls and production
readiness are rejected without secure callbacks.

## Stop and failure semantics

Normal stop is ordered:

1. Disable and quiesce notifications.
2. Cancel LocalAPI calls and wait for them to return.
3. Detach the engine TUN duplicate.
4. Shut down `LocalBackend`.
5. Close the network monitor and event bus.
6. Release the process socket hook.
7. Destroy the engine handle and callback context.
8. Release the HarmonyOS VPN only after engine detachment is confirmed.

Engine stop and destroy are idempotent at the public ABI boundary. Destroy
nulls the caller's handle. Once stop returns, no later platform callback may
use the retained callback context.

An internal failure does not automatically destroy active VPN capture. The
coordinator stops the engine but retains the HarmonyOS VPN as a fail-closed
packet sink. Releasing capture requires successful engine detachment followed
by normal stop, or an explicit user-authorized disconnect/logout.

## C ABI summary

The stable C boundary is ABI 1.2.0 (`0x01002000`). It exposes opaque engine
handles and fixed-width result codes; no Go pointer or C++ implementation type
crosses it.

Major operation groups are:

- role-aware create, start, stop, and destroy;
- set platform readiness;
- attach and detach a TUN;
- start and stop notification watching;
- publish physical-network changes;
- issue bounded LocalAPI requests; and
- free only buffers allocated by the ABI.

Callback inputs are borrowed only for the duration of the callback and may
arrive on non-ArkTS native threads. Native code must copy data and marshal it
to ArkTS; it must not invoke ordinary Node-API directly from those threads.

## Remaining target gates

The next device run can validate authentication before the system VPN gate:

1. UI-process authentication startup without VPN permission or VPN callbacks;
2. browser login to `SignedIn` with `WantRunning=false`;
3. HUKS identity and disconnected Exit Node preference recovery;
4. strict coordinator destroy and state-lock release on **Connect**;
5. VPN approval/denial, two-minute timeout cleanup evidence, and extension
   host readiness;
6. extension recovery of the same identity, explicit-connect
   reauthentication, and protected initial sockets;
7. clean `HostStopping` automatic account-owner recovery;
8. `VpnConnection.create`, TUN attachment, repeated detach, and shutdown;
9. peer and MagicDNS reachability; and
10. Exit Node routing and leak checks.

Until those observations exist, P4-P6 target behavior remains `Blocked`.
