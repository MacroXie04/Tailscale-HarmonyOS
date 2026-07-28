# Security model

## Current posture

The repository contains a production-oriented Tailscale engine and HarmonyOS
platform boundary. Its host and API 21 compile gates pass, but it is not
release-ready and no end-to-end tailnet claim is made.

The narrow API 21 target result is limited to signed diagnostic-HAP launch,
source-built Go runtime load, runtime identity, and target-harness startup. The
tested emulator did not supply the system third-party VPN authorization
component, never invoked the VPN extension's `onCreate`, and issued no TUN
descriptor. HUKS persistence, protected Tailscale sockets, authentication,
route/DNS application, packet forwarding, and Exit Node behavior therefore
remain unverified on a target.

Security controls described as “implemented” below are source and
host/compile claims unless a row explicitly says otherwise.

## Protected assets

| Asset | Implemented protection |
| --- | --- |
| Node private key and backend state | HUKS AES-256-GCM master key, authenticated versioned blobs, app-private files, bounded values, atomic replacement |
| Control-plane session state | Same secure-state callback path; no Preferences, plaintext JSON, or source fallback |
| Authentication URL | Strict browser validation, minimum in-memory lifetime, query/fragment redaction |
| TUN packet contents | Native/Go packet buffers only; no ArkTS payload delivery, persistence, or payload logging |
| Outer transport sockets | Mandatory platform hook to `VpnConnection.protect` before use |
| Router, DNS, and physical-network state | Bounded schema-1 messages and strict address/domain validation |
| LocalAPI data | Fixed method/path/body/response/timeout limits and explicit buffer ownership |
| Engine callbacks | Generation scoping, bounded queues, finite completion deadlines, stale-event rejection |
| UI/extension process boundary | Same-bundle CommonEvent targeting and publisher filtering, strict schema-1 decoding, request/host correlation, finite timeouts, and bounded snapshots |
| Upstream and toolchain inputs | Exact revisions, checksums, offline build mode, export allowlist, unchanged-submodule checks |

Peer names, device addresses, health state, and LocalAPI responses can still be
personally sensitive even when they are not credentials. Diagnostics must
minimize them.

## Trust boundaries

```mermaid
flowchart LR
  User["User and system VPN authorization"]
  UI["UI process / ArkUI"]
  IPC["Bundle-targeted CommonEvent"]
  Extension["VPN extension process / coordinator"]
  Platform["HUKS, NetworkKit, VpnConnection"]
  Native["Node-API / C++ bridge"]
  Go["Go LocalBackend / wgengine"]
  Kernel["HarmonyOS VPN service and kernel"]
  Network["Control, DERP, peers, DNS"]
  Files["App-private encrypted blobs"]

  User --> UI
  UI <--> IPC
  IPC <--> Extension
  Extension <--> Native
  Extension <--> Platform
  Native <--> Go
  Go <--> Network
  Platform <--> Kernel
  Go <--> Kernel
  Platform <--> Files
```

Every value crossing ArkTS/Node-API, C ABI, LocalAPI, backend notification,
router/DNS callback, physical-network snapshot, authentication URL, HUKS
result, or TUN descriptor boundary is treated as untrusted or
capability-bearing.

The C ABI uses opaque handles, fixed-width result codes, sized/versioned
structures, pointer-plus-length buffers, and one `ts_buffer_free` ownership
function. Callback inputs are borrowed only during a callback. Go pointers are
not exposed to C or ArkTS.

## Cross-process application control

HarmonyOS runs the UIAbility and VPN extension in separate processes. The
extension process alone owns the coordinator, native engine, HUKS service,
`VpnConnection`, LocalAPI client, and TUN descriptor. UI-process statics are
not used as a lifecycle or security boundary.

The production bridge uses app-namespaced CommonEvents for commands, state,
authentication requests, and authentication results. Publishers set the
subscriber bundle name, and subscribers require the same publisher bundle
name. This scopes both directions to the installed application bundle. It is
not described as a cryptographic protocol.

Every wire message:

- uses schema version 1 and must fit within 48 KiB;
- has bounded strings and collections and decodes into concrete model classes;
- carries a fresh host ID, correlated request ID, monotonic state sequence, or
  the combination appropriate to that message;
- is rejected when stale, implausibly future-dated, from an inactive host, or
  a non-increasing unsolicited state; an older correlated result can resolve a
  pending command but cannot roll UI state backward;
- omits packet data, file descriptors, secure-state values, LocalAPI bodies,
  and detailed native error text; and
- fails closed on publish failure, timeout, malformed input, host restart, or
  missing command result.

Extension commands execute serially. Up to 64 completed command replies are
cached to avoid repeating a lifecycle mutation for a duplicate request ID.
High-frequency snapshots are latest-wins coalesced; truncation is explicit and
the UI can request a fresh authoritative snapshot.

When a UIAbility attaches after an already-running extension, a bounded
`RequestSnapshot` discovery command is the only operation allowed before a
host is observed. Its correlated result establishes the active host. A
`HostStopping` event rejects pending commands and prevents later state from
being presented as live. The first accepted message from a new host causes the
UI's current foreground state to be replayed; an extension-local startup epoch
prevents a destroyed or superseded initialization from publishing late state.

The one sensitive exception is a validated interactive authentication URL.
It crosses only the same-bundle auth-request event, remains in memory, is
bounded to 4096 characters, and is never copied into a state snapshot or
diagnostic detail. The UI requires a foreground ability and rechecks the
allowed scheme before `openLink`; it returns only a correlated success/failure
result. Browser acceptance still is not authentication proof.

These controls are build verified, not target verified. The IPC Hypium test
sources type-check through `UnitTestBuild`, but their assertions did not run.
Target acceptance must exercise separate-process restart, subscriber timing,
duplicate/stale events, publisher filtering, timeouts, background browser
denial, and payload bounds.

## Secure identity state

`HuksSecureStore` is the production `ipn.StateStore` backing:

- a non-exportable HUKS AES-256 key at credential-encrypted storage level;
- AES-GCM with a fresh 96-bit nonce and 128-bit tag per value;
- a versioned envelope whose header and logical state key are authenticated as
  associated data;
- a 16 MiB state-value limit and a 100-byte UTF-8 logical-key limit;
- reversible canonical filename encoding, so logical keys never become raw
  paths;
- app-private encrypted blob files;
- `fsync` followed by same-directory rename as the write commit point; and
- serialized read/write/delete/compare-and-replace operations.

The master key may be created only when no encrypted state exists. If blobs
exist and the key is missing, or if a blob cannot be authenticated, the store
returns a typed reset-required error. Ordinary update and deletion authenticate
the previous value first. `resetState` is the separate, explicitly destructive
recovery operation.

At the Go callback boundary, only `TS_RESULT_INVALID_STATE` means “missing.”
All other read failures are fatal. This prevents a temporary HUKS, storage, or
decryption failure from being interpreted as a fresh installation and silently
rotating the node identity.

The production coordinator refuses initialization when secure storage is
unavailable. The volatile Go memory store exists only for identity-free host
diagnostics while `platformReady` remains false; mutating LocalAPI operations
are rejected in that mode.

Target validation is still required for HUKS key availability, application
upgrade, reboot, device lock/unlock, backup/restore, reinstall, multi-user
behavior, storage exhaustion, interrupted rename, corrupt blob recovery, and
explicit reset UX.

See [HUKS state store](huks-state-store.md).

## Authentication and LocalAPI

Interactive login is driven by backend state and LocalAPI, not by an embedded
auth key. The login controller:

- validates control-server and browser URLs before use;
- permits normal HTTPS URLs and allows local HTTP only behind an explicit
  diagnostic opt-in;
- opens the backend-issued URL through the system link opener;
- keeps login work bound to the current engine generation;
- supports foreground return, URL reopening, cancellation, disconnect, logout,
  and saved-profile recovery; and
- never treats browser launch alone as authenticated state.

Authentication URLs, auth keys, tokens, and fragments must never be logged,
persisted, analytics-tracked, copied into screenshots, or included in
diagnostic exports. Native logging strips URL query/fragment data and caps
messages at 4096 bytes; ArkTS applies a second diagnostic redactor.

LocalAPI accepts only a relative `/localapi/v0/` path with no dot segments or
backslashes. The ABI bounds method, path, request body, response body, content
type, and timeout. Writes require `platformReady`; the streaming watch endpoint
is prohibited because notifications use a dedicated bounded ABI.

See [authentication flow](authentication-flow.md) and
[LocalAPI contract](localapi-contract.md).

## Packet and descriptor handling

`VpnConnection.create` owns the original TUN descriptor. The engine duplicates
it with close-on-exec semantics and adopts only the duplicate. The stable
detachable Go `tun.Device` can replace its descriptor-backed child without
restarting `wgengine`.

Descriptor reads and writes use cancellable WireGuard I/O. Detach closes the
engine-owned file, waits for in-flight I/O, and is synchronous and idempotent.
The OS-owned descriptor is not destroyed until the caller has confirmed
`setPlatformReady(false)`, engine stop, or engine destroy detached the Go
duplicate. The TUN descriptor itself is never passed to socket protection.

TUN packet bytes do not cross into ArkTS. They must not be logged, persisted,
or sent to analytics. Host tests exercise blocking-read cancellation,
replacement, offsets, detach, and close ownership; malicious-packet and
real-kernel behavior remain target requirements.

## Outer-socket protection

The OpenHarmony Tailscale patch routes engine socket creation through one
process-owned `netns` protection hook. The production coordinator allocates a
`VpnConnection` protection context before engine creation, installs all
platform callbacks, marks the platform ready, and only then starts
`LocalBackend`.

Every initial and rebound control HTTPS, DERP, STUN, endpoint discovery,
DNS-bootstrap, and WireGuard UDP outer socket must call
`VpnConnection.protect`. The hook refuses a socket while `platformReady` is
false. An invalid fd, stale generation, unavailable connection, timeout, or
platform `protect` failure enters a fail-closed path and prevents or stops
engine forwarding.

This ordering is essential: allowing even an initial unprotected connection
before installing a default route can turn that connection into recursive VPN
traffic later.

The implementation and host callback behavior exist, but the tested emulator
never created a VPN session. No target socket-protection claim is made.

See [socket protection](socket-protection.md).

## Route, DNS, and IPv6 policy

Router, DNS, and physical-network messages are bounded JSON envelopes with an
exact schema. Unknown fields, invalid prefixes, unsafe interface names,
multicast/unspecified DNS addresses, inconsistent online/offline state, and
oversized lists are rejected.

The current production route planner is intentionally IPv4-only:

- IPv6 addresses, routes, and resolvers are not installed;
- `isIPv6Accepted` remains false;
- a plan that would leave active DNS with only suppressed IPv6 resolvers is
  rejected; and
- an IPv4 default route is refused if the physical network already has IPv6.
  If physical IPv6 appears while that default route is active or pending, the
  session is torn down fail closed.

This is a leak-prevention policy, not production IPv6 support.

API 21 exposes no documented in-place `VpnConfig` update, and the production
factory does not install an `AtomicVpnReplacementProvider`. A route-changing
live update that would require TUN replacement is therefore rejected. The
implementation does not label ordinary destroy/create as atomic, because that
could briefly restore unprotected physical routing. Explicit disconnect is a
separate authorized operation.

Split-DNS match domains and host records are reported as degraded/unsupported
where API 21 cannot apply them with proven semantics. Subnet routes advertised
by this device are rejected; the client does not act as a subnet or exit-node
router.

See [VPN reconfiguration](vpn-reconfiguration.md) and
[DNS and MagicDNS](dns-and-magicdns.md).

## Exit Node policy

Selecting an Exit Node updates backend preferences, but selection is not
equivalent to active protection. The UI/state layer may report an active Exit
Node only after generation-matched evidence confirms:

- the selected preference is present;
- the VPN session is running;
- the IPv4 default route is active;
- socket protection is ready;
- the selected peer path and data plane are healthy; and
- the applied configuration has settled.

Public-egress verification is tracked separately. Absence of an external IP
check must remain visible and must not be converted into a positive egress
claim. Loss of VPN, protection, route, peer, or data-plane evidence moves the
feature to a degraded or error fail-closed state.

See [Exit Node](exit-node.md).

## Callback, concurrency, and shutdown risks

Native callbacks may originate on non-ArkTS threads and never call ordinary
Node-API directly. The C++ bridge transfers bounded requests to the ArkTS event
loop and requires finite completion. Late or stale replies are rejected.

Platform request handlers do not recursively invoke an engine operation. The
native bridge holds its engine-operation mutex while Go waits for a platform
reply, so TUN attach/detach work is deferred until the enclosing engine or
LocalAPI operation has returned. This avoids a callback deadlock.

Notification delivery is generation-scoped. Stopping a watcher waits for it to
quiesce. Auth URL and error edges are not coalesced; replaceable snapshots may
be coalesced in the bounded queue. Destroy disables new platform requests,
cancels LocalAPI calls, waits for callbacks, detaches TUN, shuts down
`LocalBackend`, closes the monitor/event bus, and releases the socket hook.

Process death still depends on OS descriptor reclamation. Durable
reconciliation across kill/reboot has not been target verified.

## Logging and diagnostics

Allowed logs contain lifecycle states, result categories, generation numbers,
bounded aggregate counters, and sanitized error classes. They must not contain:

- HUKS keys, plaintext state, encrypted blobs, or storage paths;
- auth keys, full authentication URLs, tokens, query strings, or fragments;
- packet payloads;
- LocalAPI bodies by default;
- peer/device names and addresses without explicit user consent;
- signing identities, certificate contents, profiles, passwords, or local
  signing paths; or
- arbitrary native memory or descriptor contents.

Redaction is defense in depth, not permission to log sensitive input. A future
diagnostic export must be allowlist-based.

## Dependency and release integrity

- Tailscale core is pinned by submodule, tag, commit, and
  `UPSTREAM.lock.json`.
- The OpenHarmony patch series declares its expected patched Git tree and
  checksums.
- Go toolchain sources, bootstrap artifacts, and P1 runtime artifacts retain
  their recorded hashes in the P1 documentation.
- Engine builds are offline, use the reviewed local module cache, and verify
  the pinned submodule is unchanged.
- The target ELF is checked for AArch64 format and an exact exported-symbol
  allowlist.
- HAP packaging requires an absolute content-addressed engine input and exact
  SHA-256; it does not silently fall back to another engine mode.
- Signing material and signing identities are local-only and must never enter
  the repository or shared evidence.

See [release security](release-security.md).

## Required failure behavior

| Failure | Required behavior |
| --- | --- |
| VPN authorization denied or unavailable | Explicit blocked/error state; no tunnel or connected claim |
| Extension not created | Timeout/blocked evidence; no inferred VPN state |
| Secure-store unavailable/corrupt/key missing | Engine stays stopped; no memory/plaintext fallback or silent identity replacement |
| Initial or rebound socket protection fails | Startup or engine forwarding fails closed; retain OS VPN capture until an explicit stop if releasing it could expose cleartext |
| TUN attach fails or ownership is uncertain | Detach synchronously before destroying the OS connection; otherwise retain fail-closed cleanup state |
| Platform callback expires | Reject the late reply and perform fail-closed disconnect |
| IPC command/auth message is invalid, stale, or times out | Reject it, remove any pending correlation, and do not infer engine, browser, or VPN success |
| Extension host ID changes | Reject older state, fail pending commands, and wait for a fresh ready snapshot |
| Router/DNS payload is invalid | Reject the update; never install a partial plan |
| IPv4 default route plus physical IPv6 | Refuse or tear down the default-route session |
| Live route replacement lacks atomic provider | Reject it; require explicit disconnect |
| Engine generation is stale | Ignore/reject event or operation |
| Exit Node evidence degrades | Remove active claim and enter degraded/error fail-closed state |
| Process terminates | OS reclaims resources; reconcile on next launch, without claiming this is target verified |

## Release boundary

The production entry path is implemented and build verified, but it is not
target verified. Do not release this project as a functional VPN client until
every mandatory gate in
[end-to-end validation](end-to-end-validation.md) passes on a supported,
authorized target. A compile, signed-HAP verification, Go runtime identity
marker, browser launch, saved preference, or UI state is not a substitute for
packet-path evidence.
