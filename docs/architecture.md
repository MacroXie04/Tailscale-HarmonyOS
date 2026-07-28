# Architecture

## Scope

The repository contains two deliberately separate application paths:

- `Tailscale` engine mode selects the production client UI and the real
  Tailscale `LocalBackend` integration.
- `Stub` and `GoProbe` modes select the historical P0/P2 diagnostic UI and
  isolated `198.18.0.0/15` count-and-drop tunnel.

The established production baseline is covered by host/API 21 compile gates.
The ArkTS `UnitTestBuild` type-checks its test sources, including the IPC
ordering and codec cases, but local Hypium assertions did not execute. The
new authentication-before-VPN role and strict engine-owner handoff are
implemented in source; their complete gate rerun is not claimed here.

The client is not end-to-end target verified. On the tested API 21 emulator,
the historical diagnostic HAP loaded the Go runtime and began the target
harness, but the system supplied no third-party VPN authorization UI and
never delivered the extension `onCreate`. No production authentication,
HUKS-recovery, TUN, DNS, peer, or Exit Node runtime claim follows from that
result. The missing VPN component remains a blocker for the VPN role, but
login no longer structurally depends on that role.

## System overview

```mermaid
flowchart TB
  subgraph UI["Stage Model UI process"]
    Entry["EntryAbility<br/>UI context and foreground state"]
    Index["Index<br/>engine-mode selection"]
    Client["ProductionClientPage"]
    Diagnostic["P2DiagnosticPage"]
    Runtime["ProductionRuntime<br/>owner selection and state cache"]
    AuthFactory["HarmonyAuthenticationFactory"]
    AuthCoordinator["Authentication coordinator<br/>WantRunning=false"]
    AuthEngine["Role: Authentication<br/>LocalBackend + LocalAPI<br/>no TUN/router/DNS/protect callbacks"]
    AuthBrowser["Foreground browser launcher"]
    Entry --> Runtime
    Entry --> Index
    Index -->|"Tailscale"| Client
    Index -->|"Stub / GoProbe"| Diagnostic
    Client <--> Runtime
    Runtime --> AuthFactory
    AuthFactory --> AuthCoordinator
    AuthCoordinator <--> AuthEngine
    AuthCoordinator <--> AuthBrowser
  end

  State["HUKS-backed app-private state"]
  Lock[".tailscale-harmony-engine.lock<br/>0600 + exclusive fcntl lock"]
  AuthEngine <--> State
  AuthEngine --- Lock

  subgraph Extension["VPN extension process"]
    Ability["TailVpnExtensionAbility"]
    Host["ProductionIpcExtensionHost"]
    Factory["HarmonyProductionFactory"]
    Coordinator["VPN coordinator"]
    Login["LoginController + typed LocalAPI"]
    AppState["ApplicationStateStore"]
    Broker["PlatformVpnBroker"]
    Monitor["HarmonyNetworkMonitor"]
    Store["HuksSecureStore"]
    Connection["VpnConnection"]
    Ability --> Host
    Ability --> Factory
    Factory --> Coordinator
    Host <--> Coordinator
    Coordinator <--> Login
    Coordinator <--> AppState
    Coordinator <--> Broker
    Coordinator <--> Monitor
    Coordinator <--> Store
    Broker <--> Connection
  end

  Ipc["Bundle-targeted CommonEvent<br/>schema-1 VPN command / state / auth"]
  Runtime <--> Ipc
  Ipc <--> Host
  Runtime -. "Connect only:<br/>destroy auth owner, then start" .-> Ability
  Store <--> State

  subgraph Native["VPN native boundary"]
    ArkFacade["NativeEngineBridge"]
    NAPI["C++ Node-API bridge"]
    ABI["C ABI 1.2<br/>Role: VPN"]
  end

  subgraph Engine["Go shared library"]
    Backend["ipnlocal.LocalBackend"]
    Wg["wgengine + magicsock"]
    Netstack["netstack"]
    LocalAPI["localapi.Handler"]
    Notify["generation-scoped notification watcher"]
    Router["callback router + DNS manager"]
    Tun["detachableTUN + fdTUN"]
    Netmon["injected netmon"]
    Socket["OpenHarmony netns protect hook"]
  end

  Coordinator <--> ArkFacade
  ArkFacade <--> NAPI
  NAPI <--> ABI
  ABI <--> Backend
  Backend <--> LocalAPI
  Backend <--> Notify
  Backend <--> Wg
  Wg <--> Netstack
  Wg <--> Router
  Wg <--> Tun
  Backend <--> Netmon
  Socket --> Connection
  ABI --- Lock
```

## Application and ability ownership

`Index.ets` reads the loaded native engine mode:

- `Tailscale` renders `ProductionClientPage`;
- `Stub` or `GoProbe` renders `P2DiagnosticPage`; and
- a mode-detection failure falls back to diagnostics without claiming a
  production engine.

HarmonyOS runs the Stage Model UIAbility and `VpnExtensionAbility` in separate
processes. They share no ArkTS statics, coordinator object, native engine
handle, or file descriptor. They may use the same HUKS-backed app-private
state, but never concurrently: native engine creation holds one exclusive
state-directory lock until destroy.

`EntryAbility` gives the UI-process side of `ProductionRuntime` the foreground
UI context used for system-browser link opening. It starts
`ProductionIpcUiClient` and first performs bounded discovery of an
already-running extension. If no host owns the engine, the UI creates the
authentication coordinator locally, recovers the account with
`WantRunning=false`, and remains disconnected. Browser login, profile
selection, and Exit Node preference operations call that local coordinator
directly.

`TailVpnExtensionAbility.onCreate` selects by native engine mode. In
`Tailscale` mode the extension-process side of `ProductionRuntime` starts a
`ProductionIpcExtensionHost`, creates the VPN-role
`TailscaleApplicationCoordinator` from its `VpnExtensionContext`, initializes
the protected engine, recovers the HUKS-backed saved profile, and publishes a
`HostReady` snapshot. That ability is requested only by **Connect**, after the
authentication coordinator has stopped and destroyed its native engine.
Diagnostic modes retain the isolated P0/GoProbe reader path.

The fixed app-private `.tailscale-harmony-engine.lock` is opened relative to
the validated state directory with `O_NOFOLLOW`, checked as a single-link
regular file, forced to mode `0600`, and held with a non-blocking exclusive
`fcntl` write lock. A lock conflict returns `AlreadyRunning`. This is the
cross-process backstop behind the ordered coordinator handoff; identity bytes
never cross IPC.

The CommonEvent bridge uses four app-namespaced events for commands, state,
authentication requests, and authentication results. Every publisher targets
the application bundle and every subscriber filters `publisherBundleName` to
that same bundle. The wire codec:

- requires schema version 1 and a 48 KiB event ceiling;
- bounds strings and collections, with smaller snapshot/profile fallbacks;
- gives each extension host a fresh ID and monotonic state sequence;
- correlates commands and browser requests with random request IDs;
- rejects stale or future-dated messages outside bounded clock windows;
- serializes coordinator commands and caches 64 duplicate results;
- coalesces high-frequency snapshots on a 200 ms latest-wins window; and
- rebuilds concrete immutable models while omitting TUN descriptors, packet
  data, and detailed native errors.

The UI accepts state only from the active host ID, rejects non-increasing
unsolicited state, and fails pending commands when the host restarts. A
correlated command reply that races behind a newer snapshot may resolve its
pending promise, but its older embedded snapshot is not applied to observers.
If the UIAbility is recreated while the extension remains alive, the new UI
subscriber sends a bounded `RequestSnapshot` discovery command; its correlated
reply establishes the active host and restores the decoded view. A
`HostStopping` event quiesces the client and rejects pending work. Command and
browser operations have finite timeouts. A normal stop first asks the
coordinator to complete ordered cleanup across IPC, then asks HarmonyOS to stop
the extension.

A clean `HostStopping` snapshot with coordinator lifecycle `Stopped` is also
positive teardown evidence. When system cleanup produces it outside an active
Connect handoff, the UI automatically recreates the authentication owner.
Stopping/failed snapshots without that clean lifecycle never authorize a
second engine.

The first accepted event from a new host also replays the UI-owned foreground
state before browser work is allowed. Within the extension process, a separate
epoch gate invalidates asynchronous startup before destruction awaits cleanup,
so a cancelled startup cannot publish a late host or coordinator reference.
That epoch is local extension ownership, not a UI/extension shared static.

In the normal disconnected flow, the authentication URL stays in the UI
process and the local launcher requires a foreground `UIAbility` before
`openLink`. If an already-running extension needs reauthentication, the full
URL crosses only the same-bundle auth event, remains in memory, and is
validated before leaving the extension. The UI rechecks the bounded scheme and
returns only a correlated accepted/rejected result. Detailed URL contents are
not included in snapshots, command results, or logs.

## Production composition

`HarmonyAuthenticationFactory` constructs in the UI process:

- `NativeProductionEngineBridge` with role `Authentication`;
- `PlatformVpnBroker` with `AuthOnlyVpnConnectionProvider`;
- `SecureStorePlatformService` backed by `HuksSecureStore`;
- `HarmonyNetworkMonitorFactory`;
- a direct foreground `AuthBrowserLauncher`; and
- `TailscaleApplicationCoordinator` in authentication mode.

The authentication native role constructs its control-plane backend and
LocalAPI handler without a TUN, platform router/DNS adapters, netstack data
path, or VPN socket-protection callback. Its auth-only ArkTS provider rejects
unexpected VPN creation/protection callbacks.

`HarmonyProductionFactory` constructs in the extension process:

- `NativeProductionEngineBridge` with role `VPN`;
- `PlatformVpnBroker` with `HarmonyVpnConnectionProvider`;
- `SecureStorePlatformService` backed by `HuksSecureStore`;
- `HarmonyNetworkMonitorFactory`;
- `AuthBrowserLauncher` backed by the foreground UI link opener; and
- `TailscaleApplicationCoordinator`.

The factory intentionally provides no `AtomicVpnReplacementProvider`. API 21
does not document an in-place `VpnConfig` update, and ordinary
destroy/create is not treated as leak-free live replacement.

Each coordinator is the policy owner for its current role. It serializes
initialization, login, profile changes, disconnect/logout, and shutdown and
binds every operation to the current native generation. The authentication
coordinator publishes snapshots directly to `ProductionRuntime`; the VPN
coordinator routes platform callbacks and publishes immutable snapshots
through the extension host.

On **Connect**, the authentication coordinator verifies a current profile and
node key, forces `WantRunning=false`, stops/destroys its engine, and releases
the state lock. Only then may `ProductionRuntime` request system VPN
authorization. The extension acquires the lock, recovers the same encrypted
identity, and processes `ConnectTailnet` to set `WantRunning=true`. If VPN
authorization has not completed after two minutes, the UI requests extension
stop. It may recreate the authentication owner only after a successful
`StopExtension` cleanup result or a clean `HostStopping` snapshot with
lifecycle `Stopped`; unresolved ownership starts no second engine.

The extension also uses explicit-connect login policy. Starting interactive
login or reauthentication there revokes its running allowance and restores
`WantRunning=false`; browser success does not reconnect automatically. A new
**Connect** is required.

## Native boundary

```mermaid
sequenceDiagram
  participant A as ArkTS
  participant N as Node-API bridge
  participant C as C ABI
  participant G as Go engine

  A->>N: asynchronous operation + generation
  N->>N: validate/copy bounded inputs
  N->>C: opaque ts_engine call
  C->>G: engine lifecycle / LocalAPI / TUN
  G-->>C: fixed-width ts_result + owned response
  C-->>N: response pointer + length
  N->>N: copy response; ts_buffer_free
  N-->>A: Promise result
```

The ABI in `engine/abi/tailscale_harmony.h` exposes:

- an opaque `ts_engine`;
- encoded ABI version 1.2;
- role-aware `ts_engine_create_v2` for `Authentication` and `VPN`;
- sized/versioned callback and LocalAPI structures;
- fixed-width result and log codes;
- bounded pointer-plus-length buffers;
- explicit engine-allocated response ownership through `ts_buffer_free`;
- platform-ready, TUN attach/detach, LocalAPI, notification, and physical
  network entry points; and
- idempotent stop/destroy behavior.

The target library exports only the allowlisted ABI symbols. ArkTS never sees a
Go pointer, arbitrary native pointer, or TUN packet payload.

Creation acquires both process-local ownership and the app-private
state-directory `fcntl` lock. Destroy releases them. Authentication accepts
secure-store callbacks but deliberately does not require or call VPN protect
or reconfiguration callbacks; VPN retains the complete platform-service gate.

The C++ bridge owns asynchronous Node-API work, the opaque engine handle,
generation mapping, native-thread-to-ArkTS delivery, platform request
deadlines, and cancellation. Platform callbacks may run on Go/native threads
and do not directly call ordinary Node-API.

## Generation and callback model

Engine creation returns an increasing opaque generation. Every subsequent
ArkTS operation, notification, physical-network update, and platform request
is generation checked.

Native event/platform handlers are process-owned and rebindable only after the
previous owner is released. This lets a stopped extension instance hand
delivery to its successor without registering multiple native callbacks.
An active or create-pending owner cannot be displaced.

Notifications and network updates have independent serialized tails.
Stale-generation events are counted and ignored. Native log callbacks are not
copied into application state because even redacted control-plane logs may
contain user metadata.

The bridge holds an engine-operation mutex while Go waits for a platform
request. A platform handler therefore returns its result without recursively
calling another engine operation. VPN TUN attach/detach is recorded as pending
and flushed only after the enclosing engine or LocalAPI call resolves.

## Go engine composition

Each real cgo engine builds one `tsd.System` containing:

- the HUKS callback `ipn.StateStore` in production;
- a platform `netmon.Monitor` with injected/polled OHOS updates;
- a `tsdial.Dialer`;
- `wgengine.NewUserspaceEngine`;
- `ipnlocal.LocalBackend`; and
- an in-process `localapi.Handler` acting as `ipnauth.Self`.

The VPN role additionally constructs `netstack.Impl`, installs the stable
`detachableTUN`, and supplies platform router, DNS, and reconfiguration
adapters. The authentication role passes nil for those data-path adapters and
does not construct netstack. It can contact the coordination service and use
LocalAPI without acquiring a TUN or emitting route/DNS/protect callbacks.

In the VPN role, the callback router and DNS manager retain complete
configurations and ask ArkTS to apply a bounded schema-1 replacement. The
physical-network snapshot sets the OHOS default-route interface and base DNS
before injecting a netmon event.

Client-only invariants are explicit:

- `netstack.ProcessLocalIPs` is false;
- `netstack.ProcessSubnets` is false;
- `system.NetstackRouter` is false; and
- advertised subnet routes are rejected.

This application can consume an Exit Node; it does not advertise itself as an
Exit Node or subnet router.

The backend may be constructed for identity-free host diagnostics with a
volatile memory store, but only while `platformReady` is false. Production
authentication readiness requires secure state and the explicit
authentication role. Production VPN readiness requires secure state, socket
protection, and reconfiguration callbacks. Mutating LocalAPI calls require the
platform services appropriate to the selected role.

## LocalAPI and notifications

ArkTS talks to `LocalBackend` through a bounded in-process LocalAPI request,
not through unstable Go method calls. While disconnected, the path stays in
the UI process:

```text
ProductionClientPage
  → ProductionRuntime
  → authentication TailscaleApplicationCoordinator
  → TailscaleLocalApiClient
  → NativeEngineLocalApiTransport
  → C ABI
  → localapi.Handler
```

After the VPN extension owns the engine, user actions use the cross-process
path:

```text
ProductionClientPage
  → ProductionRuntime / ProductionIpcUiClient
  → bundle-targeted CommonEvent command
  → ProductionIpcExtensionHost
  → TailscaleApplicationCoordinator
  → TailscaleLocalApiClient
  → NativeEngineLocalApiTransport
  → C ABI
  → localapi.Handler
```

The LocalAPI boundary validates method, path, body, response, content type, and
timeout. Read requests can support identity-free diagnostics. Authentication
writes require authentication-role platform readiness and secure-store
callbacks; VPN writes require the complete VPN callback set. Streaming watch
requests are rejected because `ipn.Notify` has a dedicated bounded
notification channel.

The notification watcher converts `ipn.Notify` into structured JSON events for
backend state, authentication URL, prefs, netmap, engine counters, health,
profiles, and errors. Authentication and error edges are never coalesced;
replaceable state snapshots may be.

See [LocalAPI contract](localapi-contract.md) and
[notification contract](notification-contract.md).

## Secure state and authentication

The Go `ipn.StateStore` calls through the C ABI into
`SecureStorePlatformService` and `HuksSecureStore`. HUKS owns a non-exportable
AES-256-GCM master key; app-private storage contains only versioned
authenticated ciphertext. A missing state key is distinct from any HUKS,
storage, or authentication failure.

The login controller begins only after the selected role's engine,
notification watcher, secure store, and network monitor are ready. The normal
authentication role validates and opens a backend-issued URL directly from the
foreground UI context while keeping `WantRunning=false`. A VPN-role
reauthentication request uses the same-bundle, request-ID-correlated auth
event. Browser launch is never treated as proof of login; backend
notifications drive the state machine.

The state-directory lock spans engine creation through destroy. Before
**Connect**, the authentication coordinator verifies persisted identity,
stops/destroys its engine, and releases this lock. The VPN extension then
acquires the lock and recovers the identity from HUKS. No private key, token,
or backend-state blob crosses CommonEvent.

See [HUKS state store](huks-state-store.md) and
[authentication flow](authentication-flow.md).

## TUN, routes, DNS, and sockets

This section applies only to the VPN role. `PlatformVpnBroker` creates a
`VpnConnection` before VPN-engine startup solely to make `protect` available.
Backend router/DNS callbacks later create the OS TUN from a validated
`VpnRoutePlan`.

The OS owns the original descriptor. `ts_engine_attach_tun` duplicates it with
close-on-exec semantics and installs an `fdTUN` child under the stable
`detachableTUN`. Cancellable reads/writes and synchronous detach guarantee the
duplicate is closed before the broker destroys the OS connection.

The OpenHarmony `netns` patch routes VPN-role outer sockets to one mandatory
protection hook. It refuses calls before VPN platform readiness and propagates
`VpnConnection.protect` failure. Authentication-role sockets use the physical
network while no app VPN exists and never call the protection callback.

The current route planner installs IPv4 only. IPv6 inputs are suppressed and
reported; an IPv4 default route is rejected or torn down when physical IPv6 is
available. Split-DNS match domains and host entries are surfaced as degraded
when API 21 cannot apply them with proven semantics.

See [Harmony TUN device](harmony-tun-device.md),
[socket protection](socket-protection.md),
[VPN reconfiguration](vpn-reconfiguration.md), and
[DNS and MagicDNS](dns-and-magicdns.md).

## Thread and process model

```mermaid
flowchart LR
  subgraph UI["UI process"]
    UiArk["ArkUI event loop"]
    UiClient["ProductionIpcUiClient"]
    AuthWorker["Authentication Node-API worker"]
    AuthGo["Authentication Go scheduler / LocalBackend"]
    UiArk <--> UiClient
    UiArk --> AuthWorker
    AuthWorker <--> AuthGo
  end

  Bus["CommonEvent service"]

  subgraph Extension["VPN extension process"]
    ExtArk["Extension ArkTS event loop"]
    Host["ProductionIpcExtensionHost"]
    Worker["Node-API async workers"]
    Callback["C++ callback bridge"]
    Go["Go scheduler / LocalBackend"]
    IO["cancellable TUN I/O"]
    Host <--> ExtArk
    ExtArk --> Worker
    Worker <--> Go
    Go --> Callback
    Callback --> ExtArk
    Go <--> IO
  end

  UiClient <--> Bus
  Bus <--> Host
```

- The UI and VPN extension are separate processes joined by bounded,
  same-bundle CommonEvents and system ability lifecycle calls when the
  extension is active. They coordinate durable identity only through the
  HUKS-backed store plus the exclusive native lock.
- ArkUI and authentication-role platform calls run on the UI ArkTS event loop.
  VPN, network, and extension HUKS calls run on the extension ArkTS event loop.
- Potentially blocking engine operations run as native asynchronous work.
- Go owns backend goroutines and waits for bounded platform callback replies.
- The native callback bridge copies borrowed inputs before scheduling ArkTS
  work.
- `fdTUN` tracks in-flight I/O and waits for cancellation during close.
- The Go shared runtime is process-lifetime (`NODELETE`) in whichever process
  loads it; each role's engine state remains explicitly stoppable and
  destroyable. The state-directory lock prevents concurrent role instances.

## Shutdown

Normal authentication-role stop quiesces browser/notification work, cancels
LocalAPI operations, stops `LocalBackend`, destroys the native engine, and
releases callback and state-lock ownership. **Connect** requires that complete
result before requesting the VPN extension.

Normal VPN-role stop first sends a correlated `StopExtension` command and
requires the extension coordinator to confirm ordered cleanup. The coordinator
disables new callbacks, stops the physical monitor, waits for in-flight
platform work, quiesces notifications, marks the platform not ready, detaches
Go's TUN duplicate, releases the OS VPN, stops/destroys `LocalBackend`, and
releases handler and lock ownership. Only then does the UI ask HarmonyOS to
stop the extension. System-driven `onDestroy` runs the same coordinator
cleanup idempotently.

After successful system cleanup, the extension publishes `HostStopping` with
a `Stopped` coordinator snapshot. The UI treats that clean event as proof that
extension ownership ended and automatically starts the disconnected
authentication role. It does not recover an account owner from an unclean or
ambiguous host disappearance.

On an internal route/protection failure, the coordinator stops engine
forwarding but can retain OS VPN capture as a fail-closed blackhole until the
user explicitly stops. This prevents an internal failure from restoring
cleartext physical routing.

Detailed ordering and ownership are in
[VPN lifecycle](vpn-lifecycle.md).

## Evidence boundary and known limitations

Implemented or build-verified architecture is not target behavior. The
following still require a supported authorized target:

- cross-process command/state/auth delivery, host restart, timeout, and
  publisher-bundle filtering;
- authentication-role startup without a VPN prompt or VPN platform callbacks;
- browser login to `SignedIn` with `WantRunning=false`;
- HUKS identity/Exit Node preference recovery across the role handoff;
- exclusive-lock conflict and crash/restart behavior;
- system VPN approval, denial, two-minute timeout, and cleanup-proven
  authentication-owner recovery;
- extension reauthentication requiring another explicit **Connect**;
- clean `HostStopping` automatic recovery and unclean-stop refusal;
- extension `onCreate`/`onDestroy`;
- HUKS persistence and recovery;
- initial and rebound socket protection;
- real TUN packet I/O and cancellation;
- route/DNS application and network changes;
- peer reachability and MagicDNS;
- IPv6 leak tests;
- Exit Node public egress; and
- repeated lifecycle/process-death resource stability.

API 21 also has no proven atomic live route replacement. Application split
tunneling, production IPv6, subnet-route advertisement, and serving as an Exit
Node are outside the current implementation.
