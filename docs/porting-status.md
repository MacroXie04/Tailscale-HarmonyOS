# Porting status

## Status vocabulary

- **Not started** — no implementation or usable design exists.
- **Designed** — the boundary or flow is documented but not implemented.
- **Stubbed** — a buildable boundary explicitly returns unsupported or fails
  closed.
- **Implemented** — source and relevant local tests exist, but the complete
  Harmony target build/runtime claim is not made.
- **Build verified** — compiled with the installed HarmonyOS/OpenHarmony API 21
  toolchain or passed the applicable host/native build gate.
- **Device verified** — exercised on a supported target with recorded evidence;
  any qualifier in the evidence column limits the claim.
- **Blocked** — a concrete external or technical gate prevents validation.

`Blocked` does not erase an implementation claim. For example, the TUN adapter
is implemented and host tested, while its target validation is blocked because
the tested emulator never created a VPN extension or TUN.

## Current evidence boundary

The current rerun passes the Go host tests, strict OpenHarmony ARM64 engine
build and ABI inspection, native C/C++ tests, and API 21 ArkTS
`UnitTestBuild`, including the authentication-before-VPN role, `SignedIn`
state, strict state-lock handoff, and teardown-recovery sources. The ArkTS test
sources type-check, but local Hypium assertions did not execute.

The signed ARM64 API 21 emulator run proved only:

- the diagnostic HAP launched;
- the source-built Go shared runtime loaded;
- runtime identity reported `go1.26.5-ohos-p1`,
  `openharmony/arm64`, and `runtime.IsOpenharmony=true`; and
- the target harness began.

The same run then remained at `RequestingAuthorization`. The emulator image
lacked the third-party system VPN authorization dialog/bundle and never
delivered `TailVpnExtensionAbility.onCreate`. No `P2_TUN_READ_PASS`,
`P2_LIFECYCLE_PASS`, resource sample, or later P4–P6 target marker exists.

That historical diagnostic sequence predates the production login-first flow.
It remains evidence that the emulator cannot validate the VPN role, but it
does not establish that browser login structurally requires VPN authorization.
No target run has exercised the new authentication role.

Only the narrowly qualified Go runtime rows below are device verified.

## Status matrix

| Capability | Status | Evidence / remaining gate |
| --- | --- | --- |
| Stage Model application and module | Build verified | API 21 production-mode HAP assembly and local signature verification pass; install/runtime remain separate |
| Signed production-mode native payload | Build verified | HAP and code signatures for both native libraries verify; package has no GoProbe payload or absolute local repository path |
| Production signed-HAP install and launch | Blocked | `hdc` reported no target and explicit local emulator reconnect failed; no production install/launch claim |
| Engine-mode UI routing | Build verified | `Tailscale` selects the production page; `Stub`/`GoProbe` select diagnostics |
| Cross-process UI/extension bridge | Build verified | Schema-1 same-bundle CommonEvent endpoints and ordering/truncation test sources type-check; Hypium assertions and target delivery remain unverified |
| Production ArkUI actions and status | Build verified | Login-first, `SignedIn`, profiles, connect/disconnect/logout, peer state, and Exit Node controls pass API 21 source compilation; Hypium assertions and target execution remain |
| UI-process authentication role | Build verified | HUKS/LocalAPI with `WantRunning=false` and no TUN/router/DNS/protect callbacks passes host/native and API 21 compile gates; target execution remains |
| Authentication-to-VPN owner handoff | Build verified | Coordinator teardown, retained cleanup barriers, and the fixed `0600` exclusive `fcntl` lock pass applicable host/native and API 21 compile gates |
| Extension stop recovery | Build verified | Two-minute authorization cleanup and clean/deferred `HostStopping` recovery sources and regression tests compile; target lifecycle execution remains |
| P0/P2 isolated diagnostic path | Build verified | Retained for Stub/GoProbe target gates; it is not a tailnet client |
| Pinned Tailscale core | Implemented | `v1.98.9` at exact locked commit; build verifies unchanged submodule |
| OHOS Go 1.26.5 toolchain | Build verified | Source-built compiler supports strict `openharmony/arm64` |
| OpenHarmony patch provenance/checksums | Build verified | Patch manifest, expected patched tree, and P1 hashes are retained and checked |
| Go ARM64 `c-shared` runtime artifact | Build verified | ELF/ABI/hardening and export inspection pass |
| Signed diagnostic HAP launch | Device verified | Exact signed GoProbe HAP installed and launched on API 21 ARM64 emulator |
| Go shared-library load and runtime identity | Device verified | Narrow marker proves load/identity and harness startup only |
| Go runtime stress on target | Blocked | Stress marker occurs after VPN Running; authorization never reached extension `onCreate` |
| Go TUN read and repeated lifecycle on target | Blocked | No TUN fd, packet marker, lifecycle marker, or resource samples |
| Real Tailscale Go engine build | Build verified | Offline host tests and strict OHOS ARM64 shared-library build pass |
| Stable C ABI 1.2 | Build verified | Role-aware create, engine-lock tests, native header/bridge tests, strict OHOS build, and 19-symbol export inspection pass |
| C++/Node-API production bridge | Build verified | Async generation-checked engine, LocalAPI, notification, platform, TUN, and network calls compile |
| Real `tsd.System` and `ipnlocal.LocalBackend` | Build verified | Real-backend host lifecycle tests pass |
| Userspace WireGuard engine and magicsock | Build verified | Constructed by the real backend; no target network session |
| Client netstack | Build verified | Local/subnet processing and router advertisement disabled |
| Real Tailscale engine startup on API 21 | Blocked | Target run used GoProbe; production engine never ran |
| Typed LocalAPI transport/client | Build verified | Bounded C ABI, Go handler tests, and ArkTS client sources compile |
| LocalAPI write authorization | Implemented | Mutations require role-appropriate callbacks and `platformReady`; authentication uses secure state, VPN requires full callbacks |
| Notification stream | Build verified | Generation-scoped bounded queue; auth/error edges preserved in Go tests |
| Production application state store | Build verified | Structured auth, tailnet, peer, health, and Exit Node snapshots compile |
| Interactive browser login controller | Implemented | Normal login and VPN-role reauthentication both settle with `WantRunning=false`; a new explicit Connect is required |
| Authentication on target | Blocked | No production authentication-role backend/control session ran; this gate no longer depends structurally on extension authorization |
| Profile recovery/switch/logout | Build verified | Typed LocalAPI orchestration exists; target behavior blocked |
| HUKS AES-256-GCM state store | Build verified | Versioned AEAD envelopes and atomic private-file writes compile |
| HUKS missing/corrupt-state fail-closed policy | Build verified | Typed errors and no silent identity replacement in implementation/tests |
| HUKS persistence on target | Blocked | Production extension never initialized; reboot/upgrade/lock tests not run |
| Detachable WireGuard-compatible TUN | Build verified | Go tests cover wait, attach, replace, detach, offsets, and close |
| Cancellable fd-backed TUN I/O | Build verified | Host tests prove blocked read is released and detach waits for I/O |
| TUN descriptor ownership | Build verified | C ABI duplicates CLOEXEC; caller retains original; target TUN unavailable |
| HarmonyOS TUN packet forwarding | Blocked | System never issued a descriptor |
| Pre-TUN socket-protection context | Build verified | Production broker primes `VpnConnection` before engine creation |
| Initial/rebound outer-socket hook | Build verified | OpenHarmony `netns` hook routes socket fds to platform callback |
| `VpnConnection.protect` on target | Blocked | No production engine/VPN callback was exercised |
| Physical network monitor | Build verified | NetworkKit adapter and validated snapshot-v2 propagation compile |
| OHOS netmon behavior | Build verified | Injected/polled monitor replaces Linux netlink/`/proc` fallback |
| Physical-network changes on target | Blocked | No running production engine/VPN session |
| Router/DNS callback schemas | Build verified | Go marshal tests and ArkTS strict decoder/planner compile |
| IPv4 route planner | Build verified | Validates addresses/routes/MTU and produces API 21 `VpnConfig` |
| IPv6 production data path | Stubbed | Inputs are suppressed; `isIPv6Accepted=false` |
| IPv6 default-route leak policy | Build verified | Physical IPv6 plus IPv4 default route is refused/torn down fail closed |
| Initial VPN creation and deferred TUN attach | Build verified | Callback-deadlock-safe broker flow exists; target gate blocked |
| Live route-changing reconfiguration | Blocked | API 21 has no proven atomic provider; production factory rejects replacement fail closed |
| Explicit disconnect and ordered teardown | Build verified | Engine duplicate detaches before OS connection destroy |
| Split DNS match-domain application | Stubbed | API 21 mapping is reported degraded; no false full split-DNS claim |
| DNS host-entry application | Stubbed | Unsupported by proven API 21 path and reported as such |
| Base physical resolvers | Build verified | Validated network snapshots feed callback DNS base config |
| MagicDNS engine integration | Build verified | Tailscale DNS manager/callback path exists; target resolution blocked |
| MagicDNS target resolution | Blocked | No authenticated tailnet or active VPN/DNS configuration |
| Exit Node candidate discovery | Build verified | Typed status parsing and candidate validation compile |
| Exit Node selection/preferences | Implemented | Stable-node and LAN-access preference can be saved while `SignedIn`/disconnected; it is not active-route evidence |
| Exit Node activation policy | Build verified | Requires VPN/default route/protection/peer/data-plane/settled evidence |
| Exit Node public egress | Blocked | No target VPN/peer path; external egress must be verified separately |
| Advertise this device as Exit Node | Stubbed | Client netstack/router mode disabled |
| Subnet-route advertisement | Stubbed | Backend adapter rejects advertised subnet routes |
| Application split tunneling | Not started | No trusted/blocked application production policy |
| Tailnet control connection on target | Blocked | Production engine did not run |
| Peer-to-peer/DERP traffic on target | Blocked | Depends on authorization, TUN, protected sockets, and login |
| End-to-end tailnet client | Blocked | Mandatory VPN/TUN/auth/traffic/DNS gates have no target evidence |
| Production signing/distribution entitlement | Blocked | Local signed diagnostic HAP ran, but target VPN system capability/entitlement remains unresolved |
| Supported emulator system image | Blocked | Tested API 21 image lacks the required third-party VPN authorization component |
| Current local emulator availability | Blocked | No `hdc` target remained available for the signed production-HAP attempt |
| Real-device validation | Blocked | No supported provisioned hardware run is recorded |

## Milestone assessment

### P1 — OHOS Go runtime

- Build-side toolchain, patch, probe, and ELF evidence remains preserved in the
  P1 documents.
- The newer API 21 emulator run advances only shared-library load/runtime
  identity and harness startup to **Device verified**.
- Stress, TUN, repeated lifecycle, and process-restart acceptance remain
  **Blocked** because the system VPN gate stopped the harness.

### P2 — real engine and native bridge

- The real backend, C ABI, native bridge, LocalAPI handler, and notification
  transport are **Build verified**.
- Real `LocalBackend` startup and traffic on a HarmonyOS target are
  **Blocked**.

### P3 — identity and authentication

- The established HUKS, typed LocalAPI/login, and profile/logout baseline is
  **Build verified**.
- The UI-process authentication role, `WantRunning=false` `SignedIn` state,
  disconnected Exit Node preference, and strict engine-owner handoff are
  **Implemented** and await the complete gate rerun.
- Target HUKS persistence and control-plane authentication are **Blocked**,
  but they can now be validated before system VPN authorization.

### P4 — Harmony TUN and VPN policy

- Descriptor-backed TUN, socket protection, router planning, deferred attach,
  teardown, and route-replacement refusal are **Build verified**.
- System VPN authorization, extension callbacks, TUN creation, and protected
  packet forwarding are **Blocked**.

### P5 — physical network and DNS

- NetworkKit snapshots, injected netmon state, base DNS, router/DNS callbacks,
  and explicit degradation rules are **Build verified**.
- Target network switching and MagicDNS resolution are **Blocked**.

### P6 — Exit Node

- Candidate selection and fail-closed activation evidence are
  **Build verified**.
- Default-route traffic, leak tests, and public-egress proof are **Blocked**.

## Next status change

The next meaningful evidence must come from a supported target image or real
device that:

1. launches production `Tailscale` mode without requesting VPN permission;
2. completes browser login in the UI authentication role with
   `WantRunning=false`, recovers the same HUKS identity after relaunch, and
   saves an Exit Node preference while disconnected;
3. proves the authentication role emitted no TUN, route, DNS, or protect
   callback;
4. proves **Connect** destroyed the UI coordinator and released the exclusive
   lock before requesting VPN authorization;
5. records VPN approval, denial, and the two-minute timeout; timeout recovery
   must require successful `StopExtension` cleanup or clean
   `HostStopping`/`Stopped`;
6. recovers the same identity in the extension, creates/transfers a real TUN,
   and verifies the CommonEvent bridge;
7. proves extension reauthentication stays at `WantRunning=false` pending a
   new **Connect**, and clean system `HostStopping` automatically restores the
   authentication owner;
8. verifies protected sockets, peer traffic, DNS, and network changes; and
9. proves fail-closed IPv6/route-change behavior and Exit Node egress.

Until those gates pass, UI state, compiler success, or a saved backend
preference must not be reported as an end-to-end connection.
