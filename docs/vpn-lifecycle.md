# VPN lifecycle and TUN ownership

## Scope

The production lifecycle is coordinated by
`TailscaleApplicationCoordinator` and `PlatformVpnBroker`. It is separate from
the historical P0/GoProbe diagnostic lifecycle, which creates only the isolated
`198.18.0.0/15` count-and-drop tunnel.

The production implementation passes host and API 21 compile gates. The tested
API 21 emulator did not provide the third-party VPN authorization component and
never invoked `TailVpnExtensionAbility.onCreate`, so none of the production VPN
or TUN transitions below has target evidence.

## Lifecycle meanings

The application coordinator uses these phases:

| Phase | Meaning |
| --- | --- |
| `New` | No production engine has been initialized |
| `PrimingPlatform` | Callbacks, HUKS, and the pre-TUN socket-protection context are being prepared |
| `CreatedPlatformNotReady` | An engine generation exists, but platform readiness is not yet confirmed |
| `StartingEngine` | The platform is ready and `LocalBackend` is starting |
| `Ready` | Engine, notification watcher, and physical-network monitor are ready for login/backend work |
| `Stopping` | New platform work is disabled and ordered teardown is running |
| `Stopped` | Engine and VPN resources have been released |
| `FailedClosed` | Startup, platform work, or cleanup failed without permitting a positive connectivity claim |

`Ready` does **not** mean authenticated, VPN running, peer reachable, DNS
working, or Exit Node active. Those are separate backend and data-plane states.

The platform VPN broker uses finer-grained phases:

| Phase | Meaning |
| --- | --- |
| `Unprepared` | No protection context |
| `ProtectionReady` | A `VpnConnection` exists for `protect`, but no VPN network has been created |
| `AwaitingTunAttach` | HarmonyOS created an OS-owned TUN; Go attach is deferred until the native operation returns |
| `Running` | The engine owns a duplicate of the active TUN |
| `AwaitingAtomicReplacement` | A separately proven provider prepared a replacement; no API 21 production provider exists today |
| `DisconnectPending` | Explicit user disconnect will run after the native operation returns |
| `FailedClosed` | Forwarding is stopped or blocked while capture is retained where needed to prevent cleartext fail-open |
| `Released` | OS VPN resources are destroyed after engine detach was confirmed |

## Cross-process entry

The Stage Model UIAbility and VPN extension run in separate processes. The UI
therefore cannot hold or call the coordinator directly.

Before requesting `startVpnExtensionAbility`, the UI starts a
`ProductionIpcUiClient` subscribed to same-bundle state and authentication
events. The system may then request VPN authorization and create the extension.
In `Tailscale` mode, `TailVpnExtensionAbility.onCreate` starts the
`ProductionIpcExtensionHost` before coordinator initialization. Only the
extension process owns HUKS, `VpnConnection`, LocalAPI, the native engine, and
the TUN.

After initialization and saved-profile recovery, the extension publishes a
fresh host ID plus a `HostReady` snapshot. The UI accepts only increasing
sequences from that active host and waits at most 10 seconds for a ready or
fail-closed coordinator snapshot. Commands are request-ID correlated,
serialized in the extension, and time bounded. If the UIAbility is recreated
while the extension stays alive, its new subscriber sends a bounded
`RequestSnapshot` discovery command to re-establish the host and current
snapshot. A first observation or replacement host replays the UI's current
foreground state. An extension-local epoch invalidates an asynchronous startup
before `onDestroy` awaits cleanup, preventing a cancelled startup from
publishing a late ready state.

This handoff compiles but has not run on a target. The tested emulator stopped
at VPN authorization before creating either the diagnostic or production
extension lifecycle.

## Ordered production startup

Startup deliberately prepares the outer network path before `LocalBackend` can
open any socket:

1. Register the process-owned native event and platform-request forwarders.
2. Verify that the HUKS-backed state service reports available.
3. Allocate a `VpnConnection` protection context. API 21 permits
   `VpnConnection.protect` before `VpnConnection.create`; this does not create
   a tunnel or bypass system authorization.
4. Create the native engine while `platformReady` remains false. The C ABI
   returns a new opaque generation.
5. Bind the platform broker to that generation and apply the latest
   physical-network/IPv6 policy.
6. Enable platform requests and call `setPlatformReady(true)`.
7. Start the Go backend. The OpenHarmony socket hook is already installed, so
   every initial control, DERP, STUN, DNS-bootstrap, and WireGuard outer socket
   must pass through `VpnConnection.protect`.
8. If backend router/DNS callbacks created an initial OS TUN during start,
   complete the platform callback first, return from the native operation, and
   only then flush the deferred engine TUN attach.
9. Start the generation-scoped notification watcher.
10. Start the Harmony physical-network monitor.
11. Enter `Ready`. Only now may profile recovery or interactive login begin.

Failure at any step invokes bounded cleanup and leaves an explicit
`FailedClosed` result. Browser launch and VPN creation are not prerequisites
for the coordinator's `Ready` phase; they occur later in response to backend
state and route configuration.

## Router callback to initial TUN

The native bridge holds an engine-operation mutex while Go waits for a platform
callback. Calling an engine attach operation from that callback would recurse
into the same mutex. Initial TUN creation is therefore a two-stage transaction:

```mermaid
sequenceDiagram
  participant Go as Go router/DNS adapter
  participant C as C++ bridge
  participant P as PlatformVpnBroker
  participant OS as VpnConnection

  Go->>C: schema-1 router + DNS callback
  C->>P: dispatch bounded platform request
  P->>P: validate a complete VpnRoutePlan
  P->>OS: create(config)
  OS-->>P: original fd A
  P-->>C: callback result OK; record AttachInitialTun
  C-->>Go: platform callback returns
  Note over C,P: enclosing engine/LocalAPI operation returns
  P->>C: engineAttachTun(generation, A, MTU)
  C->>C: duplicate A as CLOEXEC fd B
  C-->>P: attach complete
```

During the gap between OS creation and engine attach, the OS VPN capture is
already active but no Go forwarding path is attached. That state is
fail-closed, not `Running`.

Router and DNS may each publish a consolidated snapshot during initial setup.
Before the first engine attach, a newer validated plan may supersede the staged
one: the broker destroys the un-attached connection, re-primes protection,
creates the consolidated plan, and still defers attach. This is safe initial
staging; it is not evidence that API 21 supports live replacement.

## Descriptor ownership

| Resource | Creator | Owner while active | Release rule |
| --- | --- | --- | --- |
| `VpnConnection` protection context | Harmony provider | `PlatformVpnBroker` | Destroy only after engine detach, stop, or destroy is confirmed |
| Original TUN fd A | `VpnConnection.create` | HarmonyOS / `VpnConnection` | Released through awaited `VpnConnection.destroy`; never closed directly by Go/C++ |
| Duplicate TUN fd B | C ABI `engineAttachTun` | Go `fdTUN` child | Closed synchronously by detach/replacement/engine stop |
| Stable `detachableTUN` | Go backend construction | `wgengine` lifetime | Closed during engine shutdown |
| Cancellable I/O object | `fdTUN` construction | `fdTUN` | Cancelled and joined before detach returns |
| Callback/TUN pending action | Platform broker | Current engine generation | Flushed only after the enclosing native operation returns |

The engine validates the fd and MTU, duplicates with close-on-exec semantics,
and leaves the caller's original descriptor untouched. `fdTUN.Close` closes its
file to unblock I/O and waits for in-flight reads/writes. Detach is synchronous
and idempotent.

The stable `detachableTUN` begins down. Reads wait for a child. Writes while
down are dropped so WireGuard shutdown/reconfiguration cannot block forever.
Closing or replacing an old child wakes a blocked read, which retries against
the current child rather than terminating the stable device.

## Normal explicit disconnect

An inactive router plan is accepted only when an explicit disconnect has been
authorized for the current generation. Normal disconnect proceeds as follows:

1. Ask the backend to set `WantRunning=false` or complete the logout/cancel
   operation.
2. Mark explicit disconnect authorized for this generation.
3. After the enclosing native call returns, detach fd B synchronously.
4. Abort any prepared replacement after its engine duplicate is detached.
5. Await `VpnConnection.destroy`, releasing fd A through the OS lifecycle.
6. Allocate a fresh protection-only `VpnConnection` so a later reconnect can
   still protect sockets before creating a TUN.
7. Return to `ProtectionReady`.

An unsolicited inactive router configuration is not treated as permission to
remove VPN capture. It fails closed.

## Full application shutdown

The UI sends a correlated `StopExtension` command before asking HarmonyOS to
stop the ability. The extension coordinator must confirm the following
serialized, idempotent shutdown:

1. Enter `Stopping`, reject new platform requests, and stop the physical
   network monitor.
2. Wait, with a finite bound, for platform requests and queued notification and
   network work.
3. Disable and quiesce notification watching.
4. Call `setPlatformReady(false)`. Go detaches its TUN duplicate, marks
   MagicSock network-down, and disconnects control.
5. Once detach is confirmed, release the OS VPN connection.
6. Stop the engine, cancelling LocalAPI calls and shutting down
   `LocalBackend`, netstack, monitor, event bus, and socket hook.
7. Destroy the opaque engine and release process handler ownership.
8. If engine stop/destroy and VPN release are confirmed, clear the generation
   and enter `Stopped`.

Teardown operations have a bounded wait and keep their promises so a later
retry can observe completion. If detach, engine destroy, or VPN release cannot
be confirmed, the coordinator reports cleanup incomplete and does not claim
`Stopped`. Only after a successful reply does the UI call
`stopVpnExtensionAbility`. A missing, stale, or timed-out cross-process result
is a cleanup failure, not permission to infer that engine or VPN resources were
released.

## Internal fail-closed teardown

A platform failure is intentionally different from explicit user stop:

1. Stop the network monitor and notification delivery.
2. Mark platform not ready and stop/destroy the engine, preventing forwarding.
3. Retain the active HarmonyOS VPN capture when releasing it would immediately
   restore ordinary physical routing.

The retained VPN becomes a fail-closed packet blackhole until the user
explicitly stops/disconnects or a safe recovery path succeeds. This behavior is
designed to avoid converting a protection, route, or callback failure into
cleartext traffic. It requires target UX and process-death validation.

## Reconfiguration

The production API 21 factory installs no `AtomicVpnReplacementProvider`.
After the engine owns a TUN, a changed active plan is therefore rejected with
`AtomicReplacementRequired`; ordinary destroy/create is never labeled atomic.

A future provider is acceptable only if it can:

1. prepare a second connection without activating its routes;
2. leave the old connection authoritative on prepare failure;
3. detach the old engine duplicate;
4. attach the replacement duplicate;
5. atomically commit replacement routing and retire the old connection; and
6. abort and clean the prepared connection after its duplicate is detached.

Until those semantics are proven on a real target, route-changing live
reconfiguration remains fail-closed. See
[VPN reconfiguration](vpn-reconfiguration.md).

## System destruction and process loss

The ability lifecycle must call coordinator stop before releasing its
`VpnExtensionContext`. The extension publishes `HostStopping`, stops its
CommonEvent host, and rejects late UI commands. `onDestroy` can begin
best-effort async cleanup, but HarmonyOS may terminate the process without
allowing arbitrary promises to finish. The OS ultimately reclaims process
descriptors; the application must reconcile HUKS/backend state and system VPN
state on the next launch. A fresh extension host ID invalidates pending results
and state from the older process.

No clean process-death, reboot, upgrade, or extension-replacement behavior is
claimed until it is exercised on a supported target.

## Target gate

The present target evidence stopped before the first production VPN transition:

- signed HAP verification and Go runtime identity/startup: passed narrowly;
- system VPN authorization UI: unavailable on the tested emulator image;
- VPN extension `onCreate`: not delivered;
- `VpnConnection.create`: not reached;
- TUN fd attach/read/detach: not reached;
- repeated lifecycle/resource sampling: no samples; and
- tailnet, DNS, peer, and Exit Node traffic: not reached.

See [end-to-end validation](end-to-end-validation.md) before changing any of
these statuses.
