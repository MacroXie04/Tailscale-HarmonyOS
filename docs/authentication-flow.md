# Authentication and profile flow

Authentication is driven by Tailscale `LocalBackend`, LocalAPI, and normalized
notifications. HarmonyOS opens a validated external browser page; it does not
collect a Tailscale password, auth key, OAuth token, or browser cookie.

## Status and evidence boundary

| Capability | Status | Evidence boundary |
| --- | --- | --- |
| Control-server and authentication URL policy | Build verified | Source review and API 21 `UnitTestBuild` type-check scheme, origin, credential, foreground, and redacted-display test sources; local Hypium assertions did not execute. |
| Login, cancellation, logout, recovery, and profile state machines | Build verified | Source review and API 21 `UnitTestBuild` type-check LocalAPI, notification, generation, offline, and key-expiry test sources; local Hypium assertions did not execute. |
| Cross-process browser and command bridge | Build verified | Schema-1 same-bundle command/auth endpoints and IPC test sources type-check; local Hypium assertions and target delivery did not execute. |
| HUKS-backed backend state storage | Build verified | The HUKS AES-256-GCM adapter and callback bridge compile for API 21; secure-store test sources type-check, but local Hypium assertions did not execute. |
| Browser login and saved-profile recovery on target | Blocked | The production VPN extension never started, so no production `LocalBackend`, LocalAPI call, or auth URL was observed. |
| Authenticated tailnet session on target | Blocked | No login completion, device approval, peer status, or traffic evidence exists. |

The target Go runtime identity/startup marker is not authentication evidence.

## Application state vocabulary

The authentication state machine uses:

| State | Meaning |
| --- | --- |
| `SignedOut` | No active authenticated profile is running. |
| `PreparingBackend` | Starting or recovering `LocalBackend` and reading initial state. |
| `WaitingForAuthURL` | Interactive login was requested but no URL has arrived. |
| `OpeningBrowser` | A validated URL is being handed to the foreground browser. |
| `WaitingForAuthorization` | Browser authorization is pending, or a valid URL is waiting for foreground. |
| `WaitingForDeviceApproval` | The control server reports `NeedsMachineAuth`. |
| `Connecting` | A saved or newly authorized identity is starting or temporarily offline. |
| `Running` | Backend state is `Running` and the physical network is available. |
| `ReauthenticationRequired` | A saved node key is expired and login must be repeated. |
| `LoggingOut` | LocalAPI logout and VPN cleanup are in progress. |
| `Cancelled` | The user cancelled the interactive flow. |
| `Error` | Validation, browser, LocalAPI, profile, or backend reconciliation failed. |

These UI states are separate from the Tailscale backend states listed in
[localapi-contract.md](localapi-contract.md).

## Prerequisites

Authentication can begin only when:

- HarmonyOS has started `TailVpnExtensionAbility`;
- the UI has observed a fresh extension host and ready snapshot through the
  same-bundle CommonEvent bridge;
- the production coordinator is ready;
- platform socket protection and secure storage are available;
- notification watching is active;
- the caller is bound to the current engine generation; and
- browser launch, if needed, happens while the app is foregrounded.

This order prevents initial control-plane sockets from bypassing the VPN
protection policy and prevents identity state from falling back to plaintext
or volatile storage.

## First-login sequence

For a new profile:

1. Correlate a bounded UI `SignIn` command to the active extension host.
2. Validate the selected control-server URL in the extension process.
3. Clear any URL retained by an older operation.
4. Call `POST /localapi/v0/start` with `ControlURL` and
   `WantRunning=true`.
5. Read preferences, status, current profile, and the profile list.
6. If the backend is not already running, send a masked
   `WantRunning=true` preference update.
7. Call `POST /localapi/v0/login-interactive`.
8. Read status and wait for `AuthURL` or a `BrowseToURL` notification.
9. Validate the authentication URL against the selected control server.
10. Send a request-ID-correlated auth-open event to the UI process and open it
    in the external browser only while the app is foregrounded.
11. Reconcile notifications with fresh LocalAPI status, preferences, and
    profiles until the backend reports `Running`, `NeedsMachineAuth`, an
    expired key, cancellation, or an error.

Browser return is not treated as proof of successful login. Completion is
inferred from authoritative backend notifications and LocalAPI refreshes.
The current implementation does not consume an authentication secret through
a deep link.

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

Selecting a non-SaaS server produces this trust warning:

```text
This profile uses a non-Tailscale control server. Trust, identity, and
tailnet policy are controlled by that server.
```

The browser launcher retains the last validated URL only for the active flow,
allowing a deliberate reopen. User-visible diagnostics render only:

```text
scheme://host[:port]/<redacted>
```

They never render a path, query, fragment, or embedded credential.

The full validated URL crosses the process boundary only in the targeted
authentication-request event. It is bounded to 4096 characters, is not copied
into application snapshots or command details, and receives only a correlated
accepted/rejected response. File descriptors, LocalAPI bodies, cookies, and
backend state do not accompany it.

## Background and foreground behavior

If a valid URL arrives while the app is backgrounded, the controller does not
open it. It enters `WaitingForAuthorization`, records that a URL is available,
and waits for an explicit foreground reopen.

Opening the browser moves through `OpeningBrowser` to
`WaitingForAuthorization`. The extension's auth request has a finite timeout,
and the UI independently requires a current foreground context before
`openLink`. A failed validation, missing UI handler, background state, timeout,
publication failure, or browser rejection moves to `Error` with a fixed
diagnostic that says URL contents were omitted.

## Device approval and key expiry

`NeedsMachineAuth` maps to `WaitingForDeviceApproval`. The client keeps
refreshing the current generation; it does not invent an approval result.

`NeedsLogin` with an existing/expired node key maps to
`ReauthenticationRequired`. A normal interactive flow can then be started
again. A backend `Running` state becomes application `Running` only while the
physical network is available.

## Saved-profile recovery

On extension restart:

1. Read saved preferences from the secure backend store.
2. Validate the stored control URL using the same production URL policy.
3. Resume the backend with `POST /localapi/v0/start` and an empty object.
4. Read status and profiles.
5. Reconcile the saved profile to signed out, connecting, device approval,
   reauthentication, or running.

If the network is offline, the selected identity and display metadata are
preserved but state becomes `Connecting`; tailnet data is marked stale rather
than presented as current. Network recovery triggers a new status refresh.

If encrypted state exists but the HUKS master key is unavailable, recovery
fails closed. The application must not create a replacement key over existing
ciphertext or silently reset identity state.

## Profile listing and switching

The controller reads both:

- `GET /localapi/v0/profiles/current`; and
- `GET /localapi/v0/profiles/`.

A switch is permitted only to an ID in the just-read profile list. The ID is
bounded and percent-encoded as one path segment before
`POST /localapi/v0/profiles/{id}`.

After switching, the controller rereads status, preferences, and profiles,
revalidates the selected profile's control URL, and reconciles the current
generation. A late result from an older generation or operation is ignored.

## Cancellation

Cancellation:

1. marks the active operation cancelled;
2. clears the retained URL and browser state;
3. enters `Cancelled`; and
4. sends a masked `WantRunning=false` update.

If the backend stop request fails, the state remains `Cancelled` but carries a
sanitized retryable error. Cancellation does not fabricate logout or delete
the saved profile.

## Logout and disconnect

Logout calls `POST /localapi/v0/logout`, clears authentication and tailnet
state, and then performs explicit VPN cleanup. The platform broker authorizes
VPN release only for this user-directed action or an explicit disconnect.

If engine/TUN cleanup cannot be proven, networking remains fail closed rather
than releasing VPN capture into a cleartext path. See
[tailscale-engine.md](tailscale-engine.md).

## Secrets and diagnostics

Security rules are:

- never log LocalAPI request or response bodies;
- never log authentication URLs, tokens, auth keys, cookies, node/private
  keys, or secure-store values;
- never include secure-state keys, paths, plaintext, or raw platform errors;
- do not treat profile display metadata as authentication proof;
- redact engine error notifications before crossing the ABI; and
- use fixed user-facing and technical messages that describe the stage, not
  the secret value.

Tailscale identity state is stored only through the HUKS-backed secure-store
callbacks in production.

## Target acceptance

An end-to-end target claim requires evidence of:

1. extension-owned production engine startup;
2. separate-process host discovery and command/state/auth correlation;
3. protected control-plane sockets;
4. a validated auth URL opened from the foreground;
5. successful reconciliation to `Running` or device approval;
6. restart recovery from HUKS-backed state;
7. cancellation, logout, and profile switching;
8. stale-generation, old-host, and stale-sequence rejection; and
9. VPN cleanup without a fail-open interval.

The available emulator reached none of these authentication gates. They remain
`Blocked`.
