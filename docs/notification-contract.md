# Engine notification contract

Tailscale backend events cross the Go/native/ArkTS boundary through a
generation-scoped notification channel. This channel replaces
`/localapi/v0/watch-ipn-bus` and carries only a normalized, bounded subset of
`ipn.Notify`.

## Status and evidence boundary

| Capability | Status | Evidence boundary |
| --- | --- | --- |
| Go normalization, coalescing queue, and quiescent stop | Implemented | Host Go tests cover envelope generation, queue pressure, coalescing, stale-generation suppression, and stop. |
| Native callback and ArkTS decoder | Build verified | ABI callback plumbing and strict schema-1 decoding compile for API 21. |
| Login-controller event handling | Build verified | Source review and API 21 `UnitTestBuild` type-check stale-event, auth-URL, backend-state, refresh, and redaction test sources; local Hypium assertions did not execute. |
| Extension-to-UI state projection | Build verified | Same-bundle IPC codec, host/sequence gate, correlation, and truncation test sources type-check; local Hypium assertions did not execute. |
| Production notification delivery on target | Blocked | The VPN extension and production engine did not start on the available emulator. |

The API 21 runtime identity marker contains no notification evidence.

## Delivery path

One running engine generation owns one watcher:

```text
ipnlocal.LocalBackend
  -> WatchNotifications
  -> schema-1 normalization
  -> bounded coalescing queue
  -> state_changed C callback
  -> native thread-safe copy/marshal
  -> ArkTS decoder and generation check
  -> extension LoginController / status refresh
  -> immutable coordinator snapshot
```

The Go watcher requests engine updates plus initial state, preferences, netmap,
health, and rate-limited delivery. The callback can originate on a non-ArkTS
native thread. Its bytes are borrowed only for the callback duration, so the
native bridge must copy them before returning and must not call ordinary
Node-API directly from that thread.

## Envelope

Every event is a UTF-8 JSON object with:

```json
{
  "schema": 1,
  "generation": 1,
  "type": "BackendStateChanged"
}
```

- `schema` is exactly `1`.
- `generation` is a non-negative safe integer.
- `type` is one of the values below.
- event-specific fields are required and type checked.
- the complete payload must be between 1 byte and 16 KiB.

Unknown schema versions, event types, missing fields, invalid primitive types,
negative counters, invalid UTF-8, or oversized payloads fail decoding.

## Event types

| Type | Required fields | Consumer behavior |
| --- | --- | --- |
| `BackendStateChanged` | `state` | Applies an immediate auth transition for starting/device approval or refreshes LocalAPI state. |
| `BrowseToURL` | `url` | Validates the URL against the selected control server before any browser action. |
| `PrefsChanged` | `valid` | Refreshes status, preferences, and profiles. |
| `NetMapChanged` | `present` | Refreshes status, preferences, and profiles. |
| `EngineStatusChanged` | `rxBytes`, `txBytes`, `livePeers`, `liveDERPs` | Accepts bounded non-negative counters; does not by itself prove traffic health. |
| `HealthChanged` | `present` | Refreshes status, preferences, and profiles. |
| `LoginProfilesChanged` | `loginFinished` | Refreshes status, preferences, and profiles. |
| `Error` | `message` | Creates a sanitized control-plane error; the raw message is not surfaced by the login controller. |

The backend state value is restricted to:

```text
NoState
InUseOtherUser
NeedsLogin
NeedsMachineAuth
Stopped
Starting
Running
```

`BrowseToURL.url` is limited to 4096 characters. `Error.message` is redacted
in Go and limited to 1024 characters before it crosses the ABI.

## Queue and backpressure

The Go queue holds at most 64 normalized events.

These state-snapshot events are coalescible:

- `BackendStateChanged`;
- `PrefsChanged`;
- `NetMapChanged`;
- `EngineStatusChanged`;
- `HealthChanged`; and
- `LoginProfilesChanged`.

For a repeated coalescible type, the newest event replaces the older pending
event and is placed at the newest queue position.

`BrowseToURL` and `Error` are non-coalescible because each occurrence can
require an independent action or diagnosis.

When the queue is full:

1. the earliest coalescible event is evicted first;
2. if only non-coalescible events remain, a new coalescible event is dropped;
   and
3. if only non-coalescible events remain and a new non-coalescible event
   arrives, the oldest event is evicted.

This policy bounds memory and favors actionable events. It is not a durable
audit log, and consumers must use LocalAPI refreshes to obtain authoritative
current state.

## Generation and shutdown rules

There are two deliberate generation domains:

- the native engine generation advances with Go engine lifecycle and is
  authoritative at the Go/C++/coordinator boundary; and
- the logical application generation advances when `LoginController`
  prepares or recovers a backend.

The Go watcher stamps the native generation. The coordinator first rejects an
event unless that native generation is current. For an accepted, bounded JSON
object it rewrites only the `generation` field to the current logical
application generation before delivery to `LoginController`. The controller
then rejects stale logical operations. Events from a stopped engine,
superseded native owner, or prior login/recovery operation are therefore
dropped at the appropriate boundary.

Enabling notifications requires:

- a running engine;
- a registered `state_changed` callback; and
- the current production generation.

Disabling notifications:

1. clears the enabled flag;
2. cancels `WatchNotifications`;
3. waits for the watcher goroutine;
4. clears and closes the pending dispatcher queue; and
5. waits for the dispatcher goroutine.

After disable returns, no notification callback from that watcher may run.
Engine stop disables notifications before cancelling LocalAPI calls or
destroying callback state.

No total ordering is promised across LocalAPI responses, platform callbacks,
and backend notifications. Generation checks and refresh-on-change behavior
are the consistency mechanism.

## Extension-to-UI state projection

The engine notification channel above remains entirely inside the VPN
extension process. After the coordinator reconciles an event, it projects an
immutable snapshot to the separate UI process through
`ProductionIpcExtensionHost`:

```text
coordinator snapshot
  -> schema-1 IPC codec
  -> bundle-targeted CommonEvent state
  -> ProductionIpcUiClient host/sequence gate
  -> concrete decoded models
  -> ProductionRuntime / ProductionClientPage
```

This is a separate bounded channel, not a second `ipn.Notify` watcher. It has:

- a 48 KiB event ceiling, with 40 KiB snapshot and 32 KiB profile bounds;
- a fresh extension host ID and monotonic state sequence;
- random request IDs for command results;
- same-bundle publication and publisher-bundle subscription filtering;
- a 200 ms latest-wins snapshot coalescing window;
- explicit truncation when peer, Exit Node, profile, warning, address, or
  operation collections exceed the wire budget; and
- finite freshness and command timeouts.

Unsolicited non-increasing state and state from an older host are rejected. A
correlated command result that arrives behind a newer snapshot may resolve the
pending request, but its older embedded snapshot is not applied. `HostStopping`
rejects pending UI work. A recreated UI can issue a bounded `RequestSnapshot`
discovery command to an extension that remained alive.

The IPC response cache also holds at most 64 completed command results so a
duplicate request ID cannot repeat a lifecycle mutation. That cache is
distinct from the Go notification queue's 64-event backpressure policy.

## Authentication URL handling

A `BrowseToURL` event carries sensitive control-plane data and is not itself
permission to open a browser.

The authentication controller:

- rejects stale generations;
- validates scheme, credentials, origin, size, and characters;
- retains the URL only in memory for the active generation;
- opens it only while the app is foregrounded;
- otherwise records that authorization is ready to open;
- displays only `scheme://host[:port]/<redacted>`; and
- clears it on success, cancellation, logout, or generation change.

When browser opening is required, the extension sends the validated full URL
through the dedicated same-bundle auth-request event rather than a state
snapshot. The foreground UI rechecks the bounded scheme, calls `openLink`, and
returns only a correlated accepted/rejected auth result. Browser acceptance is
not backend authentication.

See [authentication-flow.md](authentication-flow.md) for the full policy.

## Redaction and diagnostics

Notification payloads can contain authentication URLs and control-plane
messages. The contract therefore requires:

- Go log redaction before emitting `Error`;
- a 1024-character error-message bound;
- no raw error or authentication URL in structured diagnostics;
- no full notification payload in production logs; and
- no request/response bodies in refresh errors.

The login controller converts an engine error event to a fixed, user-facing
control-plane error and does not interpolate `message`.

## Target acceptance

A target run must demonstrate, for the same production engine generation:

1. initial state/prefs/netmap delivery;
2. a validated `BrowseToURL` or signed-out state;
3. refresh after state and profile events;
4. queue behavior without native-thread or Node-API violations;
5. cross-process host discovery, ordering, truncation, and auth handoff;
6. stale engine events and old-host IPC state rejection after restart; and
7. no callbacks after watcher disable and engine stop.

None of those observations occurred in the current emulator run, so target
notification behavior remains `Blocked`.
