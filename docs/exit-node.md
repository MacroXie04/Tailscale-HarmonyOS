# Exit-node contract

This document defines the exit-node candidate, preference, routing, and
fail-closed policy implemented in source. It is a policy/model contract, not a
claim that exit-node selection or traffic works on HarmonyOS.

## Status and evidence boundary

| Capability | Status | Evidence boundary |
| --- | --- | --- |
| Candidate and preference models | Build verified | Source review and API 21 `UnitTestBuild` type-check candidate-bound, selection-mask, and deselection test sources; local Hypium assertions did not execute. |
| Activation and fail-closed policy | Build verified | Source review and API 21 `UnitTestBuild` type-check pending, active, unavailable, unhealthy, and recovery test sources; local Hypium assertions did not execute. |
| Physical IPv4 LAN-exclusion policy | Build verified | Source review and API 21 `UnitTestBuild` type-check validation, deduplication, overlap, bearer, and IPv6-suppression test sources; local Hypium assertions did not execute. |
| Candidate and preference decoding from LocalAPI | Build verified | Status and preference models compile for advertised candidates and current selection; decoder test sources type-check. |
| OpenHarmony route-all and LAN-route backend behavior | Build verified | The controlled Tailscale patch enables mobile route defaults and upstream exit-node LAN-route calculation for the explicit OpenHarmony identity. |
| Sending an exit-node preference through the typed LocalAPI client | Build verified | The client sends all four masked fields and decodes the returned preference. |
| Exit-node UI/runtime controls | Implemented | The UI authentication coordinator can save select/disable/LAN preferences while disconnected; the VPN role retains bounded IPC control after Connect. Complete new-flow gate rerun and target convergence remain. |
| Default-route exit-node traffic on target | Blocked | The emulator never started the VPN extension or supplied a production TUN. |
| Public egress, DNS, LAN access, IPv6 leak, and recovery validation on target | Blocked | No exit-node configuration or traffic was exercised. |

No host public-IP lookup is target evidence, and no current device log proves
exit-node routing.

## Candidate source and validation

LocalAPI status derives candidates from peers that advertise
`ExitNodeOption`. Current selection comes from `ExitNodeStatus.ID` and
preferences decode `ExitNodeID` and `ExitNodeAllowLANAccess`.

The policy accepts only a candidate that:

- advertises exit-node capability;
- has a non-empty stable node ID;
- has at least one valid IP-literal address;
- is online; and
- has a valid, unexpired key.

Candidate bounds are:

| Value | Bound |
| --- | --- |
| Candidate list | 512 |
| Addresses per candidate | 16 |
| Stable node ID | 128 printable ASCII characters |
| Display, DNS, location, or warning text | 256 characters |
| Individual IP literal | 64 characters |

Duplicate stable IDs are rejected. Duplicate addresses are removed. Addresses
must be plain IPv4 or IPv6 literals without a prefix or zone identifier.

Candidates sort by:

1. suggested candidates first;
2. case-insensitive display name; and
3. stable node ID.

The LocalAPI status decoder currently has no suggestion source and initializes
decoded candidates as not suggested. Suggestion ordering applies when a future
trusted source supplies that field.

## Preference update

Selection uses a masked preference update:

```json
{
  "ExitNodeID": "stable-node-id",
  "ExitNodeIDSet": true,
  "ExitNodeAllowLANAccess": false,
  "ExitNodeAllowLANAccessSet": true
}
```

Disablement must clear both values explicitly:

```json
{
  "ExitNodeID": "",
  "ExitNodeIDSet": true,
  "ExitNodeAllowLANAccess": false,
  "ExitNodeAllowLANAccessSet": true
}
```

The `*Set` masks are mandatory. Omitting them could leave a prior preference
active.

The typed LocalAPI client sends these objects and requires a `200` JSON
preference response. An accepted preference response is only control-plane
state; it is not evidence that a default route or packet path is active.

While `SignedIn` and disconnected, the UI calls the authentication coordinator
directly. It validates the candidate/current selection and issues the typed
LocalAPI update with `WantRunning=false`. The preference is persisted through
the same HUKS-backed state used by the later extension.

After **Connect**, selection, disablement, and LAN-access changes use bounded
request-ID-correlated commands to the extension process. In either role an
accepted preference response is only an operation result. The UI must wait for
a newer settled VPN-role snapshot before presenting an active route.

## Activation state

The exit-node activation vocabulary is:

| State | Meaning |
| --- | --- |
| `Disabled` | No requested ID, no backend preference, and no default route. |
| `Selecting` | The request is valid but backend or route convergence is pending; while disconnected it also means the preference is saved for the next Connect. |
| `Active` | Preference, protected VPN route, peer path, and data plane all agree. |
| `DegradedFailClosed` | The selected peer or protected data plane became unavailable. |
| `ErrorFailClosed` | Backend preference or route state contradicts the settled request. |

The policy can recommend:

- `None`;
- `DisableExitNode`; or
- `Disconnect`.

The current evaluator emits `None` for stable states and
`DisableExitNode` for its failure states. `Disconnect` is reserved in the
vocabulary for higher-level explicit cleanup; the evaluator does not emit it
today.

## Evidence required for `Active`

`Active` requires all of:

1. the requested stable ID is still advertised;
2. the candidate remains online and key-valid;
3. backend preferences confirm the same stable ID;
4. the HarmonyOS VPN is running;
5. a default route is applied;
6. mandatory socket protection is ready;
7. the selected peer path is healthy; and
8. the data plane is healthy.

Before configuration settles, missing preference confirmation or a missing
default route remains `Selecting`. After settlement, disagreement becomes a
fail-closed error.

`publicEgressVerified` is tracked separately. An activation can be `Active`
while saying public egress has not yet been verified; it must not be presented
as a successful public-IP change until a target traffic test proves it.

With `WantRunning=false`, a confirmed non-empty preference remains
`Selecting` with no active route, data plane, or public-egress claim. Pressing
**Connect** performs the authentication-to-VPN owner handoff; only the VPN role
may turn that saved preference into the evidence sequence above.

## Disable and failure behavior

If no node is requested, both the backend exit-node preference and default
route must be absent. Residual preference or route state is
`ErrorFailClosed`.

If the selected node disappears, goes offline, expires, or loses a healthy
path, the policy enters `DegradedFailClosed` and recommends disablement. It
does not silently fall back to the physical default route.

Disablement is complete only after:

- the masked preference clears the exit-node ID and LAN-access flag;
- router state removes the VPN default route; and
- the VPN coordinator confirms a safe resulting configuration.

If TUN detach or VPN replacement cannot be proven, the OS VPN remains
installed as a fail-closed packet sink. Explicit disconnect/logout is the only
normal user-authorized path that may release capture after engine detachment.

## LAN-access exclusions

The controlled Tailscale patch treats the explicit OpenHarmony identity as a
platform that supports upstream exit-node LAN-route calculation. During
`LocalBackend` reconfiguration:

- internal virtual/guest interface prefixes are placed in `LocalRoutes`;
- when LAN access is enabled, external physical-interface prefixes are also
  placed in `LocalRoutes`; and
- when LAN access is disabled, those external prefixes are added to captured
  `Routes` instead, preventing an unintended physical-LAN bypass.

The Go router callback serializes `LocalRoutes` in its bounded schema-1
payload. The ArkTS route planner validates each prefix and emits it as a
HarmonyOS `RouteInfo` with `isExcludedRoute=true`. It rejects an excluded
IPv4 default route, rejects a prefix that is both included and excluded,
deduplicates routes, and applies the overall 1024-route bound.

IPv6 local, included, and excluded routes are deliberately suppressed and set
the plan's `ipv6Suppressed` flag. They are not presented as working IPv6 LAN
bypass.

The repository also contains a stricter standalone
`PhysicalLanRoutePolicy`. Given a validated non-cellular physical-network
snapshot, it accepts at most 32 directly connected IPv4 `/8` through `/31`
prefixes that contain an interface address, rejects reserved and
`100.64.0.0/10` overlap, and suppresses IPv6. Its ArkTS test sources
type-check, but it is not the current source of `LocalRoutes` consumed by the
production Go-to-router path. It must not be cited as applied target
filtering.

## Default-route and IPv6 safety

The VPN route planner and platform broker reject an IPv4-only default route
when the physical network also has IPv6 connectivity. Without equivalent IPv6
capture, accepting that plan could leak traffic outside the exit node.

API 21 also lacks a verified in-place VPN route update. A live default-route
transition requires a verified atomic replacement provider. The production
factory does not currently supply one, so an unsafe live change is rejected
fail closed.

These restrictions are intentional safety gates, not evidence that exit-node
routing works.

## Remaining integration and verification gates

The source path now includes typed preference updates, disconnected selection,
and production UI/runtime controls. It still must:

1. keep status, preference, VPN, route, peer, and data-plane observations
   generation-matched before reporting `Active`;
2. implement safe API 21 route transition semantics or keep live changes
   unavailable;
3. surface fail-closed recovery actions consistently;
4. prove the production `LocalRoutes` set on a supported target; and
5. verify that asynchronous refreshes cannot turn a saved preference into a
   false active or public-egress claim.

## Target acceptance

A target exit-node claim requires:

1. signing in without VPN authorization and selecting an advertised stable ID
   while disconnected;
2. observing backend preference confirmation with `WantRunning=false`, no
   TUN/default route, and no active claim;
3. pressing **Connect** and recovering that preference in the VPN role;
4. applying protected IPv4 and IPv6-safe default routing;
5. verifying socket protection for outer transport;
6. verifying public egress through the selected peer;
7. verifying DNS behavior;
8. testing LAN access both disabled and enabled;
9. testing candidate loss, key expiry, network changes, and app restart; and
10. proving disable/logout leaves no stale route and no fail-open interval.

All target exit-node gates are currently `Blocked`.
