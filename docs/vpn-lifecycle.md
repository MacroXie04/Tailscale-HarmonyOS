# VPN lifecycle and TUN ownership

## Scope

The production lifecycle is coordinated by `ProductionRuntime` and one
role-specific `TailscaleApplicationCoordinator`. It is separate from the
historical P0/GoProbe diagnostic lifecycle, which creates only the isolated
`198.18.0.0/15` count-and-drop tunnel.

The established production baseline passes host and API 21 compile gates. The
authentication-before-VPN role and strict cross-process handoff are
implemented in source; their complete gate rerun is not claimed here. The
tested API 21 emulator did not provide the third-party VPN authorization
component and never invoked `TailVpnExtensionAbility.onCreate`, so none of the
production VPN or TUN transitions below has target evidence. That historical
run also did not execute the new authentication role.

## Two-phase production lifecycle

The normal user flow has two mutually exclusive native owners:

1. The UI process owns an `Authentication` engine. It recovers or creates the
   Tailscale identity with `WantRunning=false`. It has no TUN, route/DNS
   adapter, VPN netstack, or `VpnConnection.protect` callback.
2. The signed-in user may select an Exit Node preference while disconnected.
3. Only **Connect** tears down the authentication owner and requests HarmonyOS
   VPN authorization.
4. The extension process then owns a `VPN` engine, recovers the same
   HUKS-backed identity, sets `WantRunning=true`, and applies the protected
   data path.

Both roles use the same app-private state directory, guarded by one
`.tailscale-harmony-engine.lock`. The lock file is opened without following
symlinks, validated as a regular single-link file, forced to mode `0600`, and
held by a non-blocking exclusive `fcntl` write lock until native engine
destroy. A lock conflict fails creation with `AlreadyRunning`; it is never
resolved by copying identity through IPC.

## Lifecycle meanings

The application coordinator uses these phases:

| Phase | Meaning |
| --- | --- |
| `New` | No production engine has been initialized |
| `PrimingPlatform` | Role-appropriate callbacks and HUKS are being prepared; only VPN also primes a socket-protection context |
| `CreatedPlatformNotReady` | An engine generation exists, but platform readiness is not yet confirmed |
| `StartingEngine` | The platform is ready and `LocalBackend` is starting |
| `Ready` | The selected role's engine, notification watcher, and physical-network monitor are ready for backend work |
| `Stopping` | New platform work is disabled and ordered teardown is running |
| `Stopped` | Engine and VPN resources have been released |
| `FailedClosed` | Startup, platform work, or cleanup failed without permitting a positive connectivity claim |

`Ready` does **not** mean authenticated, VPN running, peer reachable, DNS
working, or Exit Node active. An authentication-role coordinator can be
`Ready` while the account is `SignedOut` or `SignedIn` and the VPN is absent.
Those are separate backend and data-plane states.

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
cannot hold or call the extension coordinator directly, but it may own the
separate authentication coordinator while no extension host exists.

On UI startup, `ProductionRuntime` subscribes `ProductionIpcUiClient` and sends
a bounded snapshot discovery request. If an existing extension responds, the
UI treats its snapshot as authoritative and does not create an authentication
engine. If no host is observed, it creates the UI-process authentication
coordinator, acquires the state lock, and recovers the account without
requesting a VPN extension.

**Connect** first calls `prepareVpnHandoff`. The authentication coordinator:

1. confirms a current profile and node key;
2. forces and rereads `WantRunning=false`;
3. quiesces notifications and LocalAPI work;
4. stops and destroys the native engine; and
5. releases process callback ownership and the state-directory lock.

Only a successful cleanup result permits
`startVpnExtensionAbility`. The human-facing system authorization operation
uses a two-minute application deadline rather than the old ten-second
coordinator-attach window. After the system start completes, extension host
readiness is still bounded.

In `Tailscale` mode, `TailVpnExtensionAbility.onCreate` starts
`ProductionIpcExtensionHost` before coordinator initialization. The extension
must acquire the same state lock, recover the HUKS-backed profile, and publish
a fresh host ID plus `HostReady`. The UI then sends `ConnectTailnet`, which
sets `WantRunning=true`. Commands are request-ID correlated, serialized in the
extension, and time bounded.

On authorization timeout, `ProductionRuntime` requests extension shutdown and
waits for the bounded system stop operation. It recreates the authentication
owner only when either the correlated `StopExtension` command confirmed
coordinator cleanup or a clean `HostStopping` snapshot arrived with lifecycle
`Stopped`. If shutdown cannot be confirmed, the owner remains `None` and
account recovery pauses; the application does not risk a second engine.

The same clean `HostStopping` event can arrive after successful
system-initiated cleanup. Outside an active Connect handoff, the UI
automatically recreates the authentication owner. If the UIAbility is
recreated while the extension stays alive, snapshot discovery instead
re-establishes the current host.

Interactive login or reauthentication inside the extension also enters the
explicit-connect policy: it forces `WantRunning=false` and remains disconnected
after browser success until a new **Connect** action.

This handoff is implemented but has not run on a target. The historical
emulator stopped at VPN authorization in the diagnostic path and never
exercised this login-first production sequence.

## Ordered authentication startup

Authentication startup prepares only the control plane:

1. Register process-owned native event and secure-store request forwarders.
2. Verify the HUKS-backed state service.
3. Create ABI 1.2 role `Authentication`, acquiring the exclusive state lock.
4. Bind the engine generation and mark authentication platform services ready.
5. Start Go `LocalBackend`, LocalAPI, notification watching, and physical
   network monitoring without TUN, router/DNS, netstack, or VPN protect
   callbacks.
6. Recover saved state and force `WantRunning=false`, or allow browser login
   with the same false preference.
7. Enter `SignedIn` only after the node key/current profile is authoritative.

The authentication role uses physical-network sockets directly because this
application owns no VPN. Any ArkTS auth-provider request to create a VPN or
protect a socket is rejected as a role violation.

## Ordered VPN-role startup

Startup deliberately prepares the outer network path before `LocalBackend` can
open any socket:

1. Register the process-owned native event and platform-request forwarders.
2. Verify that the HUKS-backed state service reports available.
3. Allocate a `VpnConnection` protection context. API 21 permits
   `VpnConnection.protect` before `VpnConnection.create`; this does not create
   a tunnel or bypass system authorization.
4. Create ABI 1.2 role `VPN` while `platformReady` remains false. Creation
   acquires the state lock and returns a new opaque generation.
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
11. Enter `Ready`, recover the HUKS-backed profile, and accept
    `ConnectTailnet` so `WantRunning=true`.

Failure at any step invokes bounded cleanup and leaves an explicit
`FailedClosed` result. A recovered profile or browser handoff is not itself
evidence that the VPN/TUN data path is running.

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
7. Destroy the opaque engine, release process handler ownership, and close the
   state-directory lock descriptor.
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
`VpnExtensionContext`. After successful cleanup, the extension publishes
`HostStopping` with lifecycle `Stopped`, stops its CommonEvent host, and
rejects late UI commands. The foreground UI uses that clean event to recover
the authentication owner automatically. A `HostStopping` event without clean
`Stopped` lifecycle is not sufficient ownership evidence.

`onDestroy` can begin best-effort async cleanup, but HarmonyOS may terminate
the process without allowing arbitrary promises to finish. The OS ultimately
reclaims process descriptors; the application must reconcile HUKS/backend
state and system VPN state on the next launch. A fresh extension host ID
invalidates pending results and state from the older process. Process death
closes the `fcntl` lock descriptor in the kernel; the next role must still
reconcile encrypted backend state and any system VPN state rather than
assuming the prior cleanup ran.

No clean process-death, reboot, upgrade, or extension-replacement behavior is
claimed until it is exercised on a supported target.

## Target gate

The present target evidence stopped before the first production VPN transition:

- signed HAP verification and Go runtime identity/startup: passed narrowly;
- production authentication-role startup/login: not exercised;
- launch and sign-in without a VPN prompt: not exercised;
- `WantRunning=false` identity/Exit Node persistence and strict owner handoff:
  not exercised;
- two-minute authorization timeout, cleanup-proven restoration, clean
  `HostStopping` auto-recovery, and explicit-connect extension reauthentication:
  not exercised;
- system VPN authorization UI: unavailable on the tested emulator image;
- VPN extension `onCreate`: not delivered;
- `VpnConnection.create`: not reached;
- TUN fd attach/read/detach: not reached;
- repeated lifecycle/resource sampling: no samples; and
- tailnet, DNS, peer, and Exit Node traffic: not reached.

See [end-to-end validation](end-to-end-validation.md) before changing any of
these statuses.
