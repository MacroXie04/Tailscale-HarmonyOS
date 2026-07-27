# Porting status

Status vocabulary:

- **Not started** — no implementation or usable design yet.
- **Designed** — boundary/flow documented, not implemented.
- **Stubbed** — buildable interface explicitly returns unsupported/fails closed.
- **Implemented** — source and relevant local tests exist, but the complete
  Harmony target build or runtime claim is not made.
- **Build verified** — compiled with the installed HarmonyOS/API 21 toolchain.
- **Device verified** — exercised on a supported target with recorded evidence.
- **Blocked** — a concrete external or technical gate prevents validation.

No row is device verified in this milestone.

| Capability | Status | Evidence / blocker |
| --- | --- | --- |
| Stage Model application/module | Build verified | Debug unsigned HAP assembled |
| ArkUI light/dark diagnostics UI | Build verified | ArkTS compilation succeeds; no target visual QA |
| Explicit VPN state machine | Build verified | Unit sources compile; transition logic locally reviewed |
| Third-party VPN extension declaration | Build verified | `type: "vpn"` accepted by API 21 build |
| VPN authorization initiation | Build verified | Uses installed `startVpnExtensionAbility`; target prompt not observed |
| VPN connection create/destroy | Build verified | Exact installed signatures compile; target not run |
| Narrow `198.18.0.0/15` config | Build verified | No default route/DNS; config tests authored |
| TUN fd delivery from HarmonyOS | Blocked | Requires signed device/system image |
| Native Node-API module | Build verified | Linked into HAP for ARM64 |
| Native fd duplication/ownership | Implemented | Host tests pass; real TUN unavailable |
| Poll/cancellation reader thread | Implemented | Host tests cover blocked cancellation and join |
| Packet/byte/IP-version counters | Implemented | Host packet parsing tests pass |
| Repeated native start/stop | Implemented | Host repeated-cycle/leak tests pass |
| Native environment cleanup | Implemented | Host tested/reviewed; target unload unverified |
| ArkTS test execution | Blocked | Test sources compile; local Hypium runner stalls after `Darwin` |
| C ABI version/error/ownership contract | Build verified | C and C++ smoke/lifecycle tests pass |
| Native engine implementation | Stubbed | Explicit `Stub`; unsupported operations fail structurally |
| Go OHOS shared-library build | Blocked | Go 1.25.6 has no `ohos/arm64`; native build error recorded |
| Experimental Linux/ARM64 ELF | Implemented | Builds/inspects only; explicitly not accepted as OHOS runtime proof |
| Go dynamic load and C call | Blocked | Loader cross-builds; no target execution |
| Go goroutine/GC/repeated calls | Blocked | Probe code exists; no target execution |
| Go TUN fd access/shutdown | Blocked | Probe code exists; no target execution |
| Pinned Tailscale core | Implemented | Submodule `v1.98.9` at exact commit |
| Android platform analysis | Implemented | Reference commit and mappings documented |
| Secure-store interface | Stubbed | Unavailable adapter fails closed; HUKS adapter absent |
| Diagnostic redaction | Build verified | ArkTS source and tests compile |
| Socket protection callback | Designed | ABI callback exists; real engine/socket coverage absent |
| Backend router/DNS mapping | Designed | Required fields/rebuild path documented |
| Authentication/browser flow | Designed | No URL or credentials handled |
| LocalAPI bridge | Stubbed | ABI surface exists; engine returns unsupported |
| Tailscale `LocalBackend` | Not started | Depends on Go gate |
| WireGuard/magicsock/DERP | Not started | Depends on Go gate and socket protection |
| Tailnet connectivity | Not started | No real engine |
| MagicDNS | Not started | No backend or DNS application |
| IPv6 production path | Designed | Disabled in P0 |
| Exit nodes and subnet routes | Not started | No backend |
| Application split tunneling | Designed | SDK fields mapped; empty in P0 |
| Network-change recovery | Designed | Requires NetworkKit adapter and real backend |
| Process/reboot recovery | Designed | Requires secure durable state and target evidence |
| Signing/authorization entitlement | Blocked | No signing identity or target available |
| Simulator verification | Blocked | No compatible system image installed |
| Real-device verification | Blocked | `hdc` had no connected target |

## Milestone assessment

- **P0 implementation:** implemented and build verified, but not device verified.
- **P0 runtime proof:** blocked by target/signing availability.
- **P1 Go feasibility gate:** blocked; it has not passed any target-runtime
  acceptance criterion.
- **Functional Tailscale client:** not started beyond interfaces and platform
  design.

The next status change should come from resolving and running the Go runtime
probe on a supported target, not from adding authentication or peer-list UI.
