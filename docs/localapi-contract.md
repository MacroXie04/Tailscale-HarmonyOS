# LocalAPI contract

The HarmonyOS client uses Tailscale's LocalAPI as an in-process control
boundary between the current role's ArkTS coordinator and
`ipnlocal.LocalBackend`. Before VPN authorization both run in the UI
authentication process; after **Connect** both run in the extension process.
LocalAPI is not exposed as a network listener, cross-process protocol, or
general-purpose HTTP client.

## Status and evidence boundary

| Capability | Status | Evidence boundary |
| --- | --- | --- |
| C ABI and native/ArkTS transport | Implemented | ABI 1.2 role-aware create and typed callers exist; complete new-flow gate rerun remains. |
| Go LocalAPI handler and validation | Implemented | Host tests cover paths, methods, limits, readiness gates, timeout, cancellation, and response ownership. |
| ArkTS models and login client | Build verified | Source review and API 21 `UnitTestBuild` type-check the endpoint and decoder test sources; local Hypium assertions did not execute. |
| LocalAPI calls in either production role on target | Blocked | No production authentication or VPN-role `LocalBackend` ran on target. |
| Authentication, peer status, or exit-node mutation on target | Blocked | No target LocalAPI request/response evidence exists. |

The API 21 Go runtime probe identity/startup result does not establish that
this LocalAPI transport ran on target.

## Trust boundary

ArkTS supplies a method, origin-form LocalAPI path, optional body, and bounded
timeout. The native bridge copies those values into the versioned C request.
Go validates the request again before invoking the in-process
`localapi.Handler`.

While disconnected, user actions call the UI-process authentication
coordinator directly. After the extension owns the engine, actions cross the
strict schema-1 CommonEvent bridge and are serialized by the extension host.
LocalAPI request/response bodies, native buffers, handler objects, and identity
state never cross that process boundary.

The handler runs as `ipnauth.Self` and permits reads and writes. The ABI adds a
stricter production gate:

- the engine must be in its running phase;
- non-`GET`/`HEAD` requests require role-appropriate platform readiness:
  secure-store services for authentication and the complete callback set for
  VPN; and
- `/localapi/v0/watch-ipn-bus` is always rejected because events use the
  dedicated notification ABI.

No caller may use LocalAPI to bypass VPN readiness, secure storage, or the
generation-scoped notification contract.

## ABI 1.2 request and response

The encoded ABI version is `0x01002000`. Request/response buffer fields retain
the prior bounded contract; ABI 1.2 adds role-aware engine creation.

| Field | Contract |
| --- | --- |
| Method | UTF-8, non-empty, at most 16 bytes; only `GET`, `HEAD`, `POST`, `PATCH`, and `DELETE` |
| Path | UTF-8 origin-form path below `/localapi/v0/`, at most 2048 bytes |
| Body | Borrowed for the call, at most 1 MiB |
| Timeout | 100 through 60,000 ms; ArkTS default is 10,000 ms |
| Status | Integer HTTP status from 100 through 599 on native success |
| Response body | Engine-allocated, at most 4 MiB, binary and not implicitly NUL-terminated |
| Content type | At most 95 bytes plus the fixed terminator |

On `TS_RESULT_OK`, the caller owns `response_body` and releases it exactly once
with `ts_buffer_free`. Request pointers are borrowed only for the duration of
the call and are never retained.

Each request receives a cancellation-aware context with the requested
deadline. Stop cancels all contexts and waits for active calls before
destroying the backend.

## Path and method validation

Both ArkTS and Go reject:

- paths outside `/localapi/v0/`;
- absolute URLs or paths carrying a host;
- NUL, backslash, control, whitespace, or DEL characters;
- invalid percent escaping;
- literal or percent-decoded `.` and `..` segments; and
- oversized methods, paths, bodies, responses, or content types.

Go assigns `Content-Type: application/json` to non-empty request bodies. JSON
endpoints require a response content type beginning with `application/json`.
UTF-8 decoding is fatal rather than replacement-based, and model decoders
require the expected object or array shape.

## Supported typed operations

The current `TailscaleLocalApiClient` intentionally exposes a narrow set.

| Operation | Request | Expected response |
| --- | --- | --- |
| Read backend/tailnet status | `GET /localapi/v0/status` | `200` JSON object |
| Read preferences | `GET /localapi/v0/prefs` | `200` JSON object |
| Start with selected control server | `POST /localapi/v0/start` | `204` |
| Resume saved backend | `POST /localapi/v0/start` with `{}` | `204` |
| Set running preference | `PATCH /localapi/v0/prefs` | `200` JSON object |
| Set or clear exit-node preference | `PATCH /localapi/v0/prefs` | `200` JSON object |
| Begin browser login | `POST /localapi/v0/login-interactive` | `204` |
| Logout current profile | `POST /localapi/v0/logout` | `204` |
| Read current profile | `GET /localapi/v0/profiles/current` | `200` JSON object |
| List profiles | `GET /localapi/v0/profiles/` | `200` JSON array |
| Switch profile | `POST /localapi/v0/profiles/{encoded-id}` | `204` |

The normal login-before-VPN start body is:

```json
{
  "UpdatePrefs": {
    "ControlURL": "https://controlplane.tailscale.com",
    "WantRunning": false
  }
}
```

The authentication role keeps the running preference false with a masked
update:

```json
{
  "WantRunning": false,
  "WantRunningSet": true
}
```

Only an explicit `ConnectTailnet` in the VPN role sends the same masked update
with `WantRunning=true`. Starting interactive login or reauthentication in
that extension revokes the allowance and returns the preference to false;
browser success never reconnects automatically.

Exit-node selection and disablement use a separate masked update:

```json
{
  "ExitNodeID": "stable-node-id-or-empty",
  "ExitNodeIDSet": true,
  "ExitNodeAllowLANAccess": false,
  "ExitNodeAllowLANAccessSet": true
}
```

The stable node ID is empty when disabling; otherwise it must be at most 128
printable ASCII characters.

Profile IDs must be non-empty, at most 128 characters, contain no NUL, and be
percent-encoded as one path segment.

## Decoded model bounds

Model decoding treats LocalAPI output as untrusted even though it is
in-process.

| Model value | Bound |
| --- | --- |
| General string | 4096 characters |
| Profile ID | 128 characters |
| Local or peer address list | 64 items |
| Peer map | 10,000 peers |
| Health warnings | 256 items |
| Login profiles | 256 items |

The accepted backend state vocabulary is:

```text
NoState
InUseOtherUser
NeedsLogin
NeedsMachineAuth
Stopped
Starting
Running
```

Status decoding provides node-key presence, an authentication URL, local and
peer addresses, self, tailnet metadata, health, and exit-node candidates.
Preferences decode control URL, running/logged-out flags, corporate DNS, exit
node ID, and LAN-access preference.

Unknown backend states, malformed maps, invalid primitive types, invalid UTF-8,
or values beyond a bound fail the whole decode. Partial untrusted data is not
silently accepted.

## Result and error mapping

Native result codes are stable across C, C++, and ArkTS:

| Value | Meaning |
| --- | --- |
| 0 | OK |
| 1 | Invalid argument |
| 2 | Invalid state |
| 3 | Already running |
| 4 | Not supported |
| 5 | System error |
| 6 | Out of memory |
| 7 | ABI mismatch |
| 8 | Limit exceeded |
| 9 | Timeout |
| 10 | Cancelled |
| 11 | Platform not ready |
| 12 | Secure-store error |

ArkTS maps these to stable `TSH-LOCALAPI-*` error codes covering invalid
requests, limits, ABI mismatch, native state, unsupported operations, timeout,
cancellation, platform readiness, secure storage, HTTP status, content type,
UTF-8, JSON, and malformed models.

HTTP failure messages include the status code but not the response body.
Server errors are marked retryable; callers decide whether a user action is
safe to retry.

## Redaction and logging

Request and response bodies can contain authentication URLs, profile data,
node identity, and network metadata. Therefore:

- structured diagnostics explicitly say that request and response bodies are
  omitted;
- transport errors never interpolate either body;
- authentication URLs are validated and displayed only in redacted form;
- tokens, keys, cookies, credentials, and raw browser URLs must not be logged;
  and
- native callback data is copied only as needed and released according to ABI
  ownership.

Tests may use synthetic secret-like values to prove redaction, but production
logs and documentation must never contain real credentials.

## Exit-node boundary

The typed client sends the four required masked exit-node fields and decodes
the returned preferences. Candidate validity, activation, route convergence,
and public-egress evidence are higher-level responsibilities; an accepted
preference response alone is not proof that exit-node traffic is active. See
[exit-node.md](exit-node.md).

## Target acceptance

Target validation requires the production extension to start, after which a
test may prove:

1. cross-process UI command correlation without duplicate mutation;
2. read-only status and preference calls;
3. platform-ready write gating;
4. interactive login and notification-driven refresh;
5. profile recovery and switching;
6. cancellation during engine stop; and
7. response ownership under repeated calls.

Until then, target LocalAPI behavior remains `Blocked`.
