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
| Explicit `Stub` engine mode | Build verified | Default HAP links only the stub; unsupported operations fail structurally |
| Donor Go source provenance | Implemented | Donor tag, commit, tree, upstream base, and original patch commits recorded |
| Donor Go 1.24.5 OHOS toolchain | Build verified | Built from source with official Go 1.22.6 bootstrap |
| Donor OHOS ARM64 `c-shared` | Build verified | AArch64 OHOS/musl shared object built and statically inspected |
| Go 1.26.5 forward-port series | Implemented | Eight logical patches apply to exact official Go 1.26.5 source |
| Required Go 1.26.5 OHOS toolchain | Build verified | Reports `go1.26.5-ohos-p1` and lists `openharmony/arm64` |
| Patch checksum validation | Implemented | SHA-256 manifest and donor commit identities are checked |
| Required-version OHOS `c-shared` probe | Build verified | AArch64 ELF, OHOS note, `libc.so`, TLSDESC, non-executable stack, no text relocations |
| Experimental Linux/ARM64 proxy | Implemented | Retained only as historical compile evidence; not the accepted probe |
| Versioned Go probe C ABI | Implemented | Opaque C allocation/ID handle, bounded buffers, stable results, panic recovery |
| Go probe host lifecycle tests | Implemented | Create/start/call/stats/stop/destroy, callback, allocation, GC, and fd code have local tests |
| Typed GoProbe Node-API surface | Implemented | Runtime info, start, stress, TUN attach, stats, and stop interfaces exist |
| Strict `Stub`/`GoProbe` build selection | Implemented | Serialized, ignored build control forces same-tree reconfiguration; content-addressed input is rehashed; final HAP checks prevent stale-mode packaging |
| GoProbe HAP packaging | Build verified | Unsigned HAP contains the verified Go library and linked bridge with no local runpath; target load remains blocked |
| C++/Go reader mutual exclusion | Implemented | Host tests prevent simultaneous readers and verify fd-transfer ownership |
| Go dynamic load and C call on OHOS | Blocked | No connected target/system image; shared library has not initialized in an OHOS process |
| Go cgo/callback/TLS runtime | Blocked | Compile and ELF evidence exists; no target execution |
| Go goroutine/GC/repeated calls on OHOS | Blocked | Workload exists; no target execution |
| Go TUN fd read/shutdown on OHOS | Blocked | Ownership/cancellation code exists; no real TUN reached Go |
| Go shared-library unload | Designed | ELF is `NODELETE`; runtime is process-lifetime while active probe state is stoppable |
| Pinned Tailscale core | Implemented | Submodule `v1.98.9` at exact commit |
| Progressive Tailscale compile audit | Build verified | Types, IPN, netmon, tstun, wgengine, magicsock, DNS/router, and `ipnlocal` layers compile in the audited configuration |
| HarmonyOS Tailscale TUN adapter | Designed | Future `tun.Device` must own one duplicated VPN descriptor |
| HarmonyOS network monitor adapter | Designed | Must replace Linux rtnetlink/`/proc` behavior |
| HarmonyOS router/DNS adapters | Designed | ArkTS retains VPN route/DNS ownership; Linux OS configurators are forbidden |
| Android platform analysis | Implemented | Reference commit and mappings documented |
| Secure-store interface | Stubbed | Unavailable adapter fails closed; HUKS adapter absent |
| Diagnostic redaction | Build verified | ArkTS source and tests compile |
| Socket protection callback | Designed | Go probe callback exists; real sockets are absent and `VpnConnection.protect` is not wired |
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
- **P1 build-side Go work:** required-version toolchain and OHOS ARM64
  `c-shared` probe are build verified and statically inspected.
- **P1 Go runtime gate:** blocked; the shared library has not passed any
  target-runtime acceptance criterion.
- **Tailscale portability audit:** progressive compile layers pass, while the
  TUN, protected-socket, monitor, route, DNS, storage, and platform
  classification adapters remain unimplemented.
- **Functional Tailscale client:** not started beyond interfaces and platform
  design.

The next status change should come from resolving and running the Go runtime
probe on a supported target, not from adding authentication or peer-list UI.
