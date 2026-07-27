# Architecture

## Scope and invariants

This repository implements the smallest verifiable path from a HarmonyOS
third-party VPN extension to a native TUN reader. The active engine is a stub.
No component encrypts, forwards, or authenticates traffic.

The design keeps these invariants:

1. Only the VPN lifecycle layer owns the descriptor returned by
   `VpnConnection.create`.
2. Native code receives and owns a `dup` of that descriptor.
3. The native worker is stopped and joined before `VpnConnection.destroy`.
4. No Node-API function or `napi_env` is used by the worker thread.
5. Packet contents never cross into ArkTS and are never logged.
6. UI state comes from one explicit state machine, not independent booleans.
7. A future Go engine is reachable only through a versioned C ABI.

## Component boundaries

```mermaid
flowchart TB
  subgraph Presentation["ArkUI application"]
    UI["Index.ets<br/>status, actions, diagnostics"]
    Controller["VpnController<br/>authorization and stop orchestration"]
    State["VpnStateMachine<br/>single lifecycle state"]
    Secure["SecureStore boundary<br/>unavailable/fail-closed in P0"]
  end

  subgraph Extension["HarmonyOS VPN extension"]
    Ability["TailVpnExtensionAbility<br/>onCreate / onDestroy"]
    Connection["VpnConnection<br/>create / protect / destroy"]
    Config["VpnConfigFactory<br/>198.18.0.0/15 only"]
  end

  subgraph Native["C++ shared library"]
    NAPI["Node-API argument/result marshaling"]
    Worker["TunWorker<br/>dup + pipe2 + poll + thread"]
    Stats["mutex-protected counters"]
    Adapter["Engine ABI adapter"]
    Stub["C ABI stub"]
  end

  subgraph Future["Future, not implemented"]
    Go["Tailscale Go engine"]
    LocalAPI["LocalAPI request/response"]
  end

  UI --> Controller
  UI --> State
  UI --> NAPI
  Controller --> State
  Controller -->|"startVpnExtensionAbility"| Ability
  Ability --> Config
  Ability --> Connection
  Connection -->|"original TUN fd"| NAPI
  NAPI --> Worker
  Worker --> Stats
  UI -->|"poll only"| Stats
  NAPI --> Adapter
  Adapter --> Stub
  Adapter -. "replace after runtime gate" .-> Go
  Go -.-> LocalAPI
  Go -. "platform callbacks" .-> Connection
  Go -. "secure-state callbacks" .-> Secure
```

`VpnRuntime` is an in-process P0 coordinator. It survives UI recreation while
the application process remains alive; it is not durable state. The package
does not request a separate extension process. A target test must confirm the
OS build's actual process/runtime behavior. If it isolates the extension, the
same state contract must be moved behind explicit IPC before P1.

## Installed API contract

The implementation was compiled against the API 21 declarations in DevEco
Studio's installed SDK:

```ts
import { vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';

vpnExtension.startVpnExtensionAbility(want: Want): Promise<void>
vpnExtension.stopVpnExtensionAbility(want: Want): Promise<void>
vpnExtension.createVpnConnection(context: VpnExtensionContext): VpnConnection
VpnConnection.create(config: VpnConfig): Promise<number>
VpnConnection.protect(socketFd: number): Promise<void>
VpnConnection.destroy(): Promise<void>
```

The installed `VpnExtensionAbility` declaration has `context`,
`onCreate(want)`, and `onDestroy()`. It does not have an Android-like
`onRequest`. Consequently, the UI calls `startVpnExtensionAbility`, the system
owns any authorization interaction, and tunnel setup starts from the
extension's `onCreate`.

Only `ohos.permission.INTERNET` is requested. `ohos.permission.MANAGE_VPN` is a
system-level permission and is not added to this third-party application.
Whether a particular target permits third-party VPN execution remains a device
and signing validation item.

## Process and thread model

```mermaid
flowchart LR
  Main["ArkTS event loop<br/>UI and extension callbacks"]
  Napi["Synchronous Node-API calls<br/>validation and snapshots"]
  Reader["One std::thread<br/>poll on TUN dup + cancel pipe"]
  Kernel["Kernel virtual interface"]

  Main --> Napi
  Napi -->|"start / stop / stats"| Reader
  Kernel -->|"packet bytes"| Reader
  Reader -->|"mutex-protected scalar counters"| Napi
  Napi --> Main
```

`startTunReader` validates the JavaScript number as a non-negative integral
file descriptor, duplicates it with close-on-exec semantics, creates a
close-on-exec nonblocking cancellation pipe, then starts one `std::thread`.
Starting a second worker is rejected.

The worker blocks in `poll`, not an uninterruptible `read`. It watches both the
TUN duplicate and cancellation pipe. Only native memory, descriptors, atomics,
mutexes, and platform logging are touched on that thread. ArkTS polls a scalar
snapshot on its own event loop.

`stopTunReader` signals cancellation, joins the thread, and closes native-owned
descriptors. Repeated stop and stop-without-start are safe.

## VPN lifecycle and errors

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> RequestingAuthorization: Start button
  RequestingAuthorization --> StartingExtension: system starts extension
  StartingExtension --> CreatingTunnel: onCreate
  CreatingTunnel --> Running: create + native start succeed
  RequestingAuthorization --> Error: authorization/start failure
  StartingExtension --> Error: extension initialization failure
  CreatingTunnel --> Error: create/native failure
  Running --> Error: native or system failure
  RequestingAuthorization --> Stopping: user cancellation
  StartingExtension --> Stopping: disconnect
  CreatingTunnel --> Stopping: disconnect
  Running --> Stopping: disconnect
  Error --> Stopping: cleanup
  Error --> RequestingAuthorization: explicit retry
  Stopping --> Idle: cleanup complete
  Stopping --> Error: cleanup failed
```

Invalid transitions return an `OperationResult` failure and are logged. Start
and stop calls are serialized by `VpnController`. Errors are normalized and
redacted before entering shared state. Tunnel-creation failure stops native
work and attempts connection cleanup before retaining an explicit error.

`onDestroy` is a best-effort lifecycle fallback. The deterministic application
path first awaits `stopTunnel`, then asks the system to stop the extension.
Because `onDestroy` itself is synchronous, it cannot be the sole guarantee for
an awaited teardown.

## Descriptor ownership

```mermaid
sequenceDiagram
  participant OS as HarmonyOS VPN service
  participant Ext as VPN extension
  participant N as Native bridge
  participant W as Reader thread

  OS->>Ext: VpnConnection.create(config) returns fd A
  Note over Ext: Ext/VpnConnection owns A
  Ext->>N: startTunReader(A)
  N->>N: fd B = dup(A), CLOEXEC
  N->>W: start with B and cancel pipe
  Note over W: W reads only B
  Ext->>N: stopTunReader()
  N->>W: signal cancellation
  W-->>N: exit
  N->>N: join and close B
  Ext->>OS: await VpnConnection.destroy()
  Note over OS,Ext: OS lifecycle releases A
```

Partial initialization follows the same ownership rule: native closes only
objects it successfully acquired; the extension destroys only its connection.
Neither side closes the other's descriptor.

## C ABI and future Go call path

The ABI in `engine/abi/tailscale_harmony.h` uses:

- an opaque `ts_engine`;
- a constant ABI version;
- sized/versioned callback structures;
- fixed-width status codes;
- pointer-plus-length binary buffers;
- engine-owned response buffers freed by `ts_buffer_free`;
- idempotent stop and destroy.

The Node-API adapter does not expose Go pointers or arbitrary C pointers to
ArkTS. A real engine must copy C-owned callback data it retains and may not
return Go-managed memory for an arbitrary C lifetime.

Potentially blocking `create`, `start`, `localapi`, `stop`, and VPN
reconfiguration work must move off the ArkTS main thread when the real engine
is added. P0 invokes only the fast native TUN controls and snapshots.

## Future authentication flow

```mermaid
sequenceDiagram
  participant UI as ArkUI
  participant API as C ABI / LocalAPI
  participant BE as LocalBackend
  participant Browser as System browser
  participant Control as Control plane

  BE-->>API: state_changed with authentication URL
  API-->>UI: redacted state notification
  UI->>Browser: open URL without logging it
  Browser->>Control: user authentication
  Control-->>BE: backend observes authorization
  BE-->>API: Running / NeedsLogin / error state
  API-->>UI: structured state, never credentials
```

The callback is future design only. It needs cancellation, deep-link return,
logout, and an explicitly enabled custom control server. No reusable auth key
or fake identity belongs in the application.

## Future LocalAPI flow

ArkTS should send a small versioned request containing method, path, and binary
body to `ts_engine_localapi`. The C ABI forwards it to Tailscale's LocalAPI and
returns status, response bytes, and explicit allocation ownership. This keeps
unstable Go method sets out of ArkTS and lets the UI evolve against a narrow
protocol. Response parsing and callback delivery must occur off the UI thread,
with strict size limits and diagnostic redaction.
