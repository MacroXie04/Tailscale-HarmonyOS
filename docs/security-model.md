# Security model

## Current security posture

P0 creates a local test interface and drops packets. It has no Tailscale
identity, authentication URL, auth key, control-plane session, peer metadata,
WireGuard key, or forwarded payload. It is not suitable for production secrets
or traffic.

## Assets

Future releases must protect:

| Asset | Required protection |
| --- | --- |
| Node private key and identity state | HUKS-backed encryption, app-only access, versioned migration |
| Control-plane credentials/session state | Same secure store; never logs, source, Preferences, or plaintext exports |
| Authentication URL | In-memory minimum lifetime; redact query and fragment |
| Tailnet/device metadata | App sandbox, diagnostic minimization, user-controlled export |
| LocalAPI requests/responses | Size limits, authorization boundary, redact before logging |
| TUN packet contents | Native memory only; no ArkTS delivery, persistence, or payload logs |
| Route/DNS/application policy | Validate as untrusted backend input before OS application |
| Upstream/toolchain dependencies | Exact revisions, package integrity, reviewed update process |

## Trust boundaries

```mermaid
flowchart LR
  User["User + system VPN authorization"]
  Ark["ArkUI / ArkTS<br/>untrusted UI input"]
  Ext["VPN extension<br/>privileged network boundary"]
  Native["Node-API + C++<br/>memory-safety boundary"]
  Go["Future Go engine<br/>not present"]
  OS["HarmonyOS kernel / VPN service"]
  Network["Control, DERP, peers<br/>untrusted network"]
  Store["Future HUKS-backed store"]

  User --> Ark
  Ark --> Ext
  Ext --> Native
  Native -.-> Go
  Ext <--> OS
  Go -.-> Network
  Go -.-> Store
```

Inputs crossing ArkTS/Node-API, C ABI, LocalAPI, control-plane, router/DNS
callbacks, deep links, and storage decoding require validation. The kernel TUN
descriptor is capability-bearing and follows explicit ownership.

## Secure state

`SecureStore.ets` defines a byte-oriented asynchronous interface. P0 binds no
real implementation because it has no key material. `UnavailableSecureStore`:

- reports unavailable;
- rejects read, write, and delete;
- never silently creates a replacement identity;
- never falls back to JSON, Preferences, or source constants.

The production adapter must:

1. encrypt values with a non-exportable HUKS-managed key where supported;
2. authenticate ciphertext and bind it to the bundle/application identity;
3. use versioned records and atomic updates;
4. distinguish missing, corrupted, locked, migrated, and access-denied state;
5. zero transient native plaintext where practical;
6. provide explicit logout/delete behavior;
7. test backup, restore, reinstall, upgrade, lock-screen, and multi-user
   behavior on each supported OS family.

If a record cannot be authenticated or decrypted, the engine stays stopped and
the UI reports recovery action. It must not present an old device identity
while silently generating a new one.

## Control-plane authentication

Authentication is not implemented. The future design accepts a backend-issued
URL as sensitive ephemeral data, opens it with the system browser, and reflects
backend state changes after return. The application must:

- never log, persist, analytics-track, or screenshot the full URL;
- allow cancellation and logout;
- validate deep-link scheme, host, and correlation state;
- prevent arbitrary redirects or JavaScript bridge injection;
- enable a custom control server only through an explicit advanced setting;
- avoid embedding reusable auth keys in a HAP.

TLS certificate behavior and system CA access must be validated through the Go
runtime gate.

## Packet and socket handling

P0 reads at most a bounded native packet buffer, inspects only the IP version
nibble, increments scalar counters, and discards the packet. No payload:

- reaches ArkTS;
- is logged;
- is persisted;
- is sent to analytics;
- is forwarded.

The native worker uses a duplicated close-on-exec descriptor and cancellable
`poll`. Tests cover repeated start/stop, blocked cancellation, worker join,
descriptor leaks, malformed input, and concurrent snapshots. Real-kernel and
malicious-packet behavior remains a device-test requirement.

A future engine introduces outer sockets. Every control-plane HTTPS, DERP,
STUN, endpoint-discovery, WireGuard UDP, and DNS-bootstrap socket must call the
platform `protect_socket` callback, which must reach
`VpnConnection.protect`. If protection fails or cannot be completed before
traffic starts, engine startup fails closed. The TUN descriptor is never
protected.

## Native memory and ABI risks

The C ABI mitigates lifetime ambiguity with opaque handles, fixed-width status
codes, sized buffers, versioned callback structures, and one buffer-free
function. Remaining requirements for the Go implementation are:

- copy any C-owned callback input retained after return;
- never expose a Go pointer to C or ArkTS;
- never return Go-managed memory for arbitrary C lifetime;
- impose response and configuration size limits;
- make callbacks reentrancy-safe and document their thread;
- stop callback production before destroy;
- keep blocking work off the ArkTS main thread;
- fuzz all binary config/state decoders;
- test cgo callbacks during shutdown and process suspension.

The Node-API worker never calls Node-API. Each environment cleanup path stops
and joins owned native work. Multi-environment unload is host-reviewed and
target execution remains outstanding.

## Logging and diagnostics

ArkTS logs use a dedicated redactor before errors enter shared state or UI.
Patterns cover auth keys, common token/query fields, and private-key fields.
Native logs contain lifecycle/error metadata and aggregate counts, never packet
bytes.

No diagnostic export is implemented. If one is added, use an allowlist rather
than trying to redact an arbitrary state dump. Exclude:

- keys and encrypted-state blobs;
- authentication URLs and tokens;
- packet payloads;
- LocalAPI bodies by default;
- personally sensitive peer/device names and addresses unless the user opts in;
- signing information and local file paths.

Redaction is defense in depth, not permission to log secrets.

## Dependency and update integrity

- Tailscale core is pinned by Git submodule commit and
  `UPSTREAM.lock.json`.
- The stable tag and peeled commit are recorded.
- Android reference revision is recorded but not vendored.
- OHPM pins Hypium `1.0.18` and records its SHA-512 integrity.
- Build scripts execute no remote shell pipeline and perform no hidden
  downloads.
- SDK/toolchain versions are reported by `check-environment.sh`; local SDK
  paths and generated output are ignored.

A future custom Go toolchain must be built from pinned source or supplied with
source provenance and cryptographic checksums. Unknown binary toolchains are
not acceptable.

## Failure behavior

| Failure | Required behavior |
| --- | --- |
| VPN authorization/start denied | Explicit `Error`; no tunnel/engine |
| Invalid or incomplete VPN config | Do not call engine or report running |
| Native initialization/dup/thread failure | Stop native work, destroy connection, explicit `Error` |
| TUN read failure | Record sanitized error; stop worker; lifecycle cleanup |
| Socket protection failure | Do not start/continue real engine |
| Secure-state failure | Keep identity engine stopped; no silent replacement |
| Engine crash/stop failure | Transition to error and release VPN resources |
| Callback/config parse failure | Reject update; retain or safely tear down last valid state |
| Process termination | OS reclaims descriptors; reconcile durable backend state on next launch |

The last row is only designed. Robust process-death reconciliation cannot be
claimed before secure storage, a real engine, and target lifecycle evidence.
