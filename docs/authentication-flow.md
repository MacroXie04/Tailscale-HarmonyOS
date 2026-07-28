# Authentication and profile flow

Authentication is driven by Tailscale `LocalBackend`, LocalAPI, and normalized
notifications. HarmonyOS opens a validated external browser page; it does not
collect a Tailscale password, auth key, OAuth token, or browser cookie.

The normal production order is:

```text
launch → sign in → SignedIn (VPN disconnected) → choose Exit Node → Connect
       → HarmonyOS VPN authorization → extension recovery → Running
```

Launching the application or pressing **Sign in** must not request HarmonyOS
VPN authorization. Only **Connect** may cross that system boundary.

## Status and evidence boundary

| Capability | Status | Evidence boundary |
| --- | --- | --- |
| Control-server and authentication URL policy | Build verified baseline | Source review and API 21 `UnitTestBuild` type-check scheme, origin, credential, foreground, and redacted-display test sources; local Hypium assertions did not execute. |
| Login, cancellation, logout, recovery, and profile state machines | Build verified baseline | Existing LocalAPI, notification, generation, offline, and key-expiry sources passed the recorded compile gate; local Hypium assertions did not execute. |
| Authentication-before-VPN role and handoff | Build verified | Role-aware engine and lock tests execute on host; `SignedIn`, `WantRunning=false`, strict teardown, and recovery test sources pass API 21 compilation. Hypium assertions and target execution remain unverified. |
| HUKS-backed backend state storage | Build verified baseline | The HUKS AES-256-GCM adapter and callback bridge compile for API 21; target persistence is unverified. |
| Browser login and saved-profile recovery on target | Blocked | No production-mode target run exercised the UI-process authentication role. This is no longer blocked structurally on VPN authorization. |
| Authenticated VPN/tailnet session on target | Blocked | No handoff, VPN approval, device approval, peer status, or traffic evidence exists. |

The historical emulator reached a diagnostic VPN authorization gate and never
started the extension. That result remains valid evidence about that emulator,
but it is not evidence that authentication requires a VPN extension. The new
authentication role did not exist in that run.

## Runtime roles and ownership

At most one production native engine may own the app-private state directory.
The owner is one of:

| Role | Process | Purpose | Explicitly absent |
| --- | --- | --- | --- |
| `Authentication` | UI process | Browser login, saved-profile recovery, profile/Exit Node preference management, HUKS persistence | TUN, OS VPN creation, router/DNS callbacks, `VpnConnection.protect` callbacks |
| `VPN` | `VpnExtensionAbility` process | Protected control/data plane, route/DNS application, TUN ownership, peer and Exit Node traffic | Concurrent UI authentication engine |

The authentication role uses the physical network directly because this
application owns no VPN during that phase. Its Go engine installs no platform
TUN, router, DNS, or netstack data path. Its outer-socket hook returns directly
without invoking the HarmonyOS VPN protection callback. The ArkTS auth-only
provider also rejects any unexpected `create` or `protect` request, so a role
regression fails closed.

Both roles use the same HUKS-backed state callbacks and app-private state
directory. A fixed `.tailscale-harmony-engine.lock` file is opened without
following symlinks, validated as one regular link, forced to owner-only
`0600`, and held with a non-blocking exclusive `fcntl` write lock until engine
destroy. A second UI or extension engine receives `AlreadyRunning`; it does
not read, copy, or transfer identity through IPC.

## Application state vocabulary

The authentication state machine uses:

| State | Meaning |
| --- | --- |
| `SignedOut` | No active authenticated profile is available. |
| `PreparingBackend` | Starting or recovering `LocalBackend` and reading initial state. |
| `WaitingForAuthURL` | Interactive login was requested but no URL has arrived. |
| `OpeningBrowser` | A validated URL is being handed to the foreground browser. |
| `WaitingForAuthorization` | Browser authorization is pending, or a valid URL is waiting for foreground. |
| `WaitingForDeviceApproval` | The control server reports `NeedsMachineAuth`. |
| `SignedIn` | A valid saved identity exists and `WantRunning=false`; the VPN is disconnected. |
| `Connecting` | The VPN role is trying to bring the authenticated tailnet online, or a saved identity is temporarily offline. |
| `Running` | The VPN-role backend is running and the physical network is available. |
| `ReauthenticationRequired` | A saved node key is expired and login must be repeated. |
| `LoggingOut` | LocalAPI logout and applicable runtime cleanup are in progress. |
| `Cancelled` | The user cancelled the interactive flow. |
| `Error` | Validation, browser, LocalAPI, profile, ownership, or backend reconciliation failed. |

`SignedIn` is intentionally not a connected claim. Peer, DNS, route, and Exit
Node data may be cached or stale in this state.

## Authentication-role startup

When the production page appears, `ProductionRuntime`:

1. subscribes the UI CommonEvent client so an already-running extension can be
   discovered;
2. performs a bounded extension-host discovery;
3. if an extension already owns the engine, uses its authoritative snapshot;
4. otherwise creates `HarmonyAuthenticationFactory` in the UI process;
5. opens the exclusive state-directory lock;
6. initializes HUKS, the authentication-role engine, LocalAPI, notifications,
   and the physical-network monitor; and
7. recovers any saved profile with `WantRunning=false`.

No call to `startVpnExtensionAbility` occurs in this sequence. The resulting
stable state is `SignedOut`, `SignedIn`, `ReauthenticationRequired`,
`WaitingForDeviceApproval`, or a sanitized error.

## First-login sequence

For a new profile:

1. Validate the selected control-server URL in the UI authentication
   coordinator.
2. Clear any URL retained by an older operation.
3. Call `POST /localapi/v0/start` with `ControlURL` and
   `WantRunning=false`.
4. Read preferences, status, current profile, and the profile list.
5. Keep the masked `WantRunning` preference false.
6. Call `POST /localapi/v0/login-interactive`.
7. Read status and wait for `AuthURL` or a `BrowseToURL` notification.
8. Validate the authentication URL against the selected control server.
9. Open it from the foreground UI context in the external browser.
10. Reconcile notifications with fresh LocalAPI status, preferences, and
    profiles until the backend reports a saved identity, machine approval,
    expired key, cancellation, or an error.
11. Publish `SignedIn` only when a node key/current profile exist and
    `WantRunning=false`.

Browser return is not proof of successful login. Authoritative backend
notifications and LocalAPI refreshes establish the result. The implementation
does not consume an authentication secret through a deep link.

If an already-running VPN extension is the current engine owner and requires
reauthentication, its validated URL still crosses the same-bundle,
request-ID-correlated authentication event to the foreground UI. Starting
that interactive flow revokes the extension's previous explicit-connect
allowance and writes `WantRunning=false`. Even a successful extension-owned
reauthentication remains `SignedIn` and disconnected until the user presses
**Connect** again. The normal disconnected first-login path opens the URL
directly inside the UI process and does not need that IPC hop.

## URL policy

Control-server and authentication URLs are bounded to 4096 characters and
must contain no NUL, control, whitespace, DEL, embedded username, or embedded
password.

Production policy requires HTTPS:

- the default control server is
  `https://controlplane.tailscale.com`;
- the default SaaS flow may authenticate on
  `https://login.tailscale.com`;
- a custom control server may open an authentication URL only on the same
  origin; and
- HTTP is allowed only for an explicitly enabled debug flow where both URLs
  use the same loopback origin.

The browser launcher retains the last validated URL only for the active flow,
allowing a deliberate reopen. Diagnostics show only
`scheme://host[:port]/<redacted>` and never a path, query, fragment, or
embedded credential.

## Background and foreground behavior

If a valid URL arrives while the app is backgrounded, the controller does not
open it. It enters `WaitingForAuthorization`, records only that a URL is
available, and waits for an explicit foreground reopen.

Opening the browser moves through `OpeningBrowser` to
`WaitingForAuthorization`. A failed validation, missing foreground context,
timeout, publication failure, or browser rejection moves to `Error` with a
fixed diagnostic that omits URL contents.

## Device approval and key expiry

`NeedsMachineAuth` maps to `WaitingForDeviceApproval`. The client keeps
refreshing the current generation; it does not invent an approval result.

`NeedsLogin` with an existing or expired node key maps to
`ReauthenticationRequired`. In the authentication role, a successfully
approved identity settles at `SignedIn`, not `Running`, because
`WantRunning` remains false.

## Saved-profile recovery

While no extension owns the engine:

1. Start the UI authentication role and acquire the state-directory lock.
2. Read saved preferences from the HUKS-backed store.
3. Validate the stored control URL.
4. Resume the backend with `POST /localapi/v0/start` and an empty object.
5. If the recovered preference says `WantRunning=true`, mask it back to false.
6. Read status and profiles.
7. Reconcile to signed out, signed in, device approval, reauthentication, or
   error without requesting VPN authorization.

If encrypted state exists but the HUKS master key is unavailable, recovery
fails closed. The application must not create a replacement key over existing
ciphertext or silently reset identity state.

## Exit Node preference before connection

After `SignedIn`, the authentication coordinator may list candidates and save
the selected stable node ID and LAN-access preference through typed LocalAPI
updates while `WantRunning=false`. This is only a durable preference:

- no default route is installed;
- no TUN exists;
- the state remains disconnected; and
- the UI must not claim the Exit Node is active or public egress changed.

The VPN role applies and verifies the saved preference only after **Connect**.
See [Exit Node](exit-node.md).

## Connect handoff

**Connect** is the only normal trigger for HarmonyOS VPN authorization:

1. Verify a current profile, node key, and `WantRunning=false`.
2. Persist the current preferences, including any Exit Node selection.
3. Stop the authentication coordinator, cancel LocalAPI work, quiesce
   notifications/callbacks, stop and destroy the native engine, and release
   the state-directory lock.
4. Only after successful teardown, call
   `startVpnExtensionAbility`.
5. After authorization, wait for a fresh extension host and ready VPN
   coordinator.
6. The extension acquires the same lock and recovers the HUKS-backed identity;
   no identity secret crosses CommonEvent.
7. Send `ConnectTailnet`, which sets `WantRunning=true` in the VPN role and
   begins protected route/TUN convergence.

The human-facing authorization operation has a two-minute application
deadline. On timeout, the UI requests extension shutdown and waits for the
system stop operation. It may restore the authentication owner only when
coordinator cleanup was confirmed by a successful `StopExtension` result or
the extension published a clean `HostStopping` snapshot whose lifecycle is
`Stopped`. A timeout without that evidence leaves ownership `None` and reports
cleanup unresolved. That state is a persistent host/epoch quarantine: page
reattachment, a replacement extension, or a late message from a retired host
cannot create an authentication owner or release the barrier. A late rejection
of the matching system start promise may release it as definitive no-start
evidence; a late resolution still waits for matching host teardown.

If authorization is rejected or extension startup is otherwise definitively
stopped, the same single-owner rule applies before account recovery. A clean
system-driven `HostStopping` event with lifecycle `Stopped` also causes the UI
to recreate the authentication owner automatically, provided no Connect
handoff is still in flight. If extension ownership is unresolved, the UI does
not start another engine; the lock and explicit error prevent concurrent state
writers.

For extension-owned reauthentication, the controller writes and rereads
`WantRunning=false` before it opens the browser. If that write fails, the URL
is not opened; the VPN coordinator enters fail-closed teardown instead of
continuing with an unpaused data plane.

## Profile switching, cancellation, and logout

A profile switch is permitted only to an ID in the freshly read profile list.
The ID is bounded and percent-encoded as one path segment. The controller then
rereads status, preferences, and profiles and keeps `WantRunning=false` in the
authentication role.

Cancellation clears the retained URL/browser state and applies a masked
`WantRunning=false`; it does not fabricate logout or delete a saved profile.

Logout calls `POST /localapi/v0/logout`, clears authentication and tailnet
state, and performs cleanup appropriate to the current owner. In the VPN role,
engine/TUN cleanup must be proven before OS capture is released. In the
authentication role, no VPN resource exists.

## Secrets and diagnostics

- Never log LocalAPI request or response bodies.
- Never log authentication URLs, tokens, auth keys, cookies, node/private
  keys, or secure-store values.
- Never include secure-state keys, paths, plaintext, or raw platform errors.
- Never treat profile display metadata as authentication proof.
- Never copy identity bytes through CommonEvent during role handoff.
- Redact engine errors before crossing the ABI.

Tailscale identity state is stored only through HUKS-backed callbacks in
production.

## Target acceptance

An authentication and handoff claim requires evidence that:

1. application launch and **Sign in** do not request VPN authorization;
2. the authentication-role engine emits no TUN, route, DNS, or protect
   callback;
3. a validated URL opens from the foreground and reconciles to `SignedIn`
   with `WantRunning=false`;
4. the identity and selected Exit Node preference recover from HUKS after UI
   process restart;
5. **Connect** fully destroys the authentication owner and releases its lock
   before the extension engine is created;
6. VPN authorization waits for at most two minutes; timeout requests extension
   stop and restores the account only after successful `StopExtension` cleanup
   or a clean `HostStopping` snapshot with lifecycle `Stopped`;
7. a clean system-driven `HostStopping` automatically restores the
   authentication owner, while an unresolved stop leaves no owner;
8. extension-owned reauthentication forces `WantRunning=false` and requires a
   new explicit **Connect**;
9. VPN approval lets the extension recover the same identity and reach
   `Running`;
10. stale-generation, old-host, stale-sequence, and lock-conflict cases do not
   create a positive state; and
11. logout/disconnect cleanup produces no fail-open interval.

The available emulator executed none of these production authentication-role
gates. They remain target-blocked.
