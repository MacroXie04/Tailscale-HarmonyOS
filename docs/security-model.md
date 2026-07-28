# Security model

## Current posture

The repository contains a production-oriented Tailscale engine and HarmonyOS
platform boundary. Its host and API 21 compile gates pass, but it is not
release-ready and no end-to-end tailnet claim is made.

The narrow API 21 target result is limited to signed diagnostic-HAP launch,
source-built Go runtime load, runtime identity, and target-harness startup. The
tested emulator did not supply the system third-party VPN authorization
component, never invoked the VPN extension's `onCreate`, and issued no TUN
descriptor. HUKS persistence, authentication-role browser login, protected
VPN-role sockets, route/DNS application, packet forwarding, and Exit Node
behavior therefore remain unverified on a target. The missing VPN component
still blocks VPN validation, but login no longer structurally requires VPN
authorization.

Security controls described as “implemented” below are source and
host/compile claims unless a row explicitly says otherwise.

## Protected assets

| Asset | Implemented protection |
| --- | --- |
| Node private key and backend state | HUKS AES-256-GCM master key, authenticated versioned blobs, app-private files, bounded values, atomic replacement |
| Control-plane session state | Same secure-state callback path; no Preferences, plaintext JSON, or source fallback |
| Authentication URL | Strict browser validation, minimum in-memory lifetime, query/fragment redaction |
| TUN packet contents | Native/Go packet buffers only; no ArkTS payload delivery, persistence, or payload logging |
| Outer transport sockets | VPN role: mandatory platform hook to `VpnConnection.protect`; authentication role: physical network only while no app VPN exists, with no protect callback |
| Router, DNS, and physical-network state | Bounded schema-1 messages and strict address/domain validation |
| LocalAPI data | Fixed method/path/body/response/timeout limits and explicit buffer ownership |
| Engine callbacks | Generation scoping, bounded queues, finite completion deadlines, stale-event rejection |
| UI/extension process boundary | Same-bundle CommonEvent targeting and publisher filtering, strict schema-1 decoding, request/host correlation, finite timeouts, bounded snapshots, and no identity transfer |
| Native state ownership | Strict coordinator teardown plus app-private owner-only lock file and exclusive cross-process `fcntl` lock |
| Upstream and toolchain inputs | Exact revisions, checksums, offline build mode, export allowlist, unchanged-submodule checks |

Peer names, device addresses, health state, and LocalAPI responses can still be
personally sensitive even when they are not credentials. Diagnostics must
minimize them.

## Trust boundaries

```mermaid
flowchart LR
  User["User and system VPN authorization"]
  UI["UI process / ArkUI"]
  Auth["Authentication-role coordinator<br/>no VPN platform authority"]
  IPC["Bundle-targeted CommonEvent"]
  Extension["VPN-role extension / coordinator"]
  Platform["HUKS + NetworkKit"]
  VpnPlatform["VpnConnection"]
  Native["Node-API / C++ bridge"]
  Go["Go LocalBackend / wgengine"]
  Kernel["HarmonyOS VPN service and kernel"]
  Network["Control, DERP, peers, DNS"]
  Files["App-private encrypted blobs"]
  Lock["0600 state-directory fcntl lock"]

  User --> UI
  UI <--> Auth
  UI <--> IPC
  IPC <--> Extension
  Auth <--> Native
  Auth <--> Platform
  Extension <--> Native
  Extension <--> Platform
  Extension <--> VpnPlatform
  Native <--> Go
  Go <--> Network
  VpnPlatform <--> Kernel
  Go <--> Kernel
  Platform <--> Files
  Native --- Lock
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
current native owner is role-dependent:

- while disconnected, the UI process may own an authentication coordinator,
  LocalAPI client, native engine, and HUKS service;
- that role owns no `VpnConnection`, TUN descriptor, route/DNS callback, or
  socket-protection callback;
- after **Connect**, only the extension process may own the VPN coordinator,
  native engine, HUKS service, `VpnConnection`, LocalAPI client, and TUN; and
- UI-process statics are not used as a cross-process exclusion boundary.

Before system VPN startup, the authentication coordinator must verify
`WantRunning=false`, stop/destroy its engine, and release all callbacks. Native
creation independently acquires
`.tailscale-harmony-engine.lock`: `O_NOFOLLOW`, regular single-link
validation, forced owner-only `0600`, and a non-blocking exclusive `fcntl`
write lock held until destroy. A conflict fails with `AlreadyRunning`.
Identity state remains in HUKS-backed storage and is never sent to the
extension.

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

`HostStopping` authorizes automatic authentication-owner recovery only when
its coordinator snapshot has lifecycle `Stopped`. That clean state is proof
that system cleanup released the extension engine. An ambiguous host loss,
`Stopping`, or failed-closed snapshot does not authorize a second owner.
Unresolved authorization cleanup is retained as a monotonic host/epoch
quarantine across UIAbility detach and reattach. Cleanup from a replacement or
retired host cannot consume that quarantine; only definitive no-start evidence
or clean teardown for the matching lifecycle can release it.

The normal login-before-VPN URL stays within the UI process, remains in
memory, and is bounded to 4096 characters. If the extension later requires
reauthentication, the validated URL crosses only the same-bundle auth-request
event. In both cases the UI requires a foreground ability, rechecks the
allowed scheme before `openLink`, and never copies URL details into a snapshot
or diagnostic. Before opening the URL, it persists `WantRunning=false`. A
failure to persist that pause blocks the browser and fails the VPN coordinator
closed. Browser acceptance still is not authentication proof.

The established IPC controls are build verified, not target verified. The IPC
Hypium test sources type-check through `UnitTestBuild`, but their assertions
did not run. The new role handoff passes the current host, native, and API 21
compile gates. Target acceptance must also exercise separate-process restart,
subscriber timing, duplicate/stale events, publisher filtering, timeouts,
background browser denial, payload bounds, and lock contention.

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

Both production roles use this store. The exclusive native state-directory
lock prevents their LocalBackends and secure-store callbacks from operating
concurrently. The lock file contains no key, token, identity, or ownership
metadata; the open descriptor is the capability, and process death releases
the kernel lock.

Target validation is still required for HUKS key availability, application
upgrade, reboot, device lock/unlock, backup/restore, reinstall, multi-user
behavior, storage exhaustion, interrupted rename, corrupt blob recovery, and
explicit reset UX.

See [HUKS state store](huks-state-store.md).

## Authentication and LocalAPI

Interactive login is driven by backend state and LocalAPI, not by an embedded
auth key. The login controller:

- starts and keeps authentication `WantRunning=false`;
- validates control-server and browser URLs before use;
- permits normal HTTPS URLs and allows local HTTP only behind an explicit
  diagnostic opt-in;
- opens the backend-issued URL through the system link opener;
- keeps login work bound to the current engine generation;
- supports foreground return, URL reopening, cancellation, disconnect, logout,
  and saved-profile recovery; and
- never treats browser launch alone as authenticated state;
- publishes `SignedIn` only for a saved identity while VPN remains
  disconnected; and
- requires **Connect** before the extension may set `WantRunning=true`.

The same explicit-connect rule applies when an already-running extension needs
interactive login or reauthentication. Beginning that browser flow revokes the
previous running allowance and persists `WantRunning=false`; successful
authentication does not reconnect until another **Connect**.

Exit Node selection in `SignedIn` is a saved preference only. It creates no
TUN/default route and cannot become an active or public-egress claim until the
VPN role confirms the protected data path.

Authentication URLs, auth keys, tokens, and fragments must never be logged,
persisted, analytics-tracked, copied into screenshots, or included in
diagnostic exports. Native logging strips URL query/fragment data and caps
messages at 4096 bytes; ArkTS applies a second diagnostic redactor.

LocalAPI accepts only a relative `/localapi/v0/` path with no dot segments or
backslashes. The ABI bounds method, path, request body, response body, content
type, and timeout. Writes require role-appropriate `platformReady`: secure
state for authentication, and the full protection/reconfiguration/secure
callback set for VPN. The streaming watch endpoint is prohibited because
notifications use a dedicated bounded ABI.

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
process-owned `netns` hook. Its behavior is role-specific:

- authentication owns no app VPN, so its control-plane sockets use the
  physical network directly and the hook never invokes
  `VpnConnection.protect`; and
- VPN allocates a `VpnConnection` protection context before engine creation,
  installs all platform callbacks, marks the platform ready, and only then
  starts `LocalBackend`.

Every initial and rebound VPN-role control HTTPS, DERP, STUN, endpoint discovery,
DNS-bootstrap, and WireGuard UDP outer socket must call
`VpnConnection.protect`. The hook refuses a socket while `platformReady` is
false. An invalid fd, stale generation, unavailable connection, timeout, or
platform `protect` failure enters a fail-closed path and prevents or stops
engine forwarding.

This VPN-role ordering is essential: allowing even an initial unprotected
connection before installing a default route can turn that connection into
recursive VPN traffic later. It does not apply to the earlier authentication
owner, which must be fully destroyed before any app VPN route is requested.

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

After `SignedIn`, selecting an Exit Node may update backend preferences in the
authentication role while `WantRunning=false`. No VPN permission, TUN, or
route is created by that operation, and selection is not equivalent to active
protection. The UI/state layer may report an active Exit Node only after
**Connect** hands ownership to the VPN role and generation-matched evidence
confirms:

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
`LocalBackend`, closes the monitor/event bus, releases the socket hook, and
closes the state-lock descriptor. Authentication handoff requires this destroy
result before extension startup. It has no TUN or OS VPN resource to release.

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
| VPN authorization denied after **Connect** | No tunnel or connected claim; restore the HUKS-backed `SignedIn` role only when extension ownership is absent |
| VPN authorization exceeds two minutes | Request extension stop; restore the account only after successful `StopExtension` cleanup or clean `HostStopping` with lifecycle `Stopped` |
| Clean system `HostStopping` with lifecycle `Stopped` | Treat extension ownership as released and automatically recover the authentication owner outside an active Connect handoff |
| Extension ownership unresolved or host stop unclean | Do not restart authentication or create a second engine; report cleanup/ownership error |
| Authentication/VPN state lock conflict | Engine creation fails with `AlreadyRunning`; never bypass the lock or copy identity through IPC |
| Authentication role emits TUN/route/DNS/protect work | Reject the operation as a role violation; do not request VPN authorization implicitly |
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

The established production entry path is build verified, and the
authentication-before-VPN changes are implemented in source, but the combined
flow is not target verified. Do not release this project as a functional VPN
client until every mandatory gate in
[end-to-end validation](end-to-end-validation.md) passes on a supported,
authorized target. A compile, signed-HAP verification, Go runtime identity
marker, browser launch, `SignedIn` state, saved Exit Node preference, or UI
state is not a substitute for packet-path evidence.
