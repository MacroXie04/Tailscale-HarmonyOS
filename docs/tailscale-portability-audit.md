# Tailscale portability audit

## Scope and conclusion

The audited source is the unchanged submodule:

```text
tailscale/tailscale v1.98.9
6c167d40fa37aeb51afa7ff336730670ea4762bf
```

Its `go.mod` declares:

```text
go 1.26.5
```

The generic package graph is substantially compile-portable when the donor's
Linux-compatible OpenHarmony selection is modeled. That is useful compile
evidence, but it is not a functional engine and not runtime evidence.

The first implementation boundary is not a Go type-checking failure. It is
unsafe platform selection: the OHOS Go port intentionally reports
`runtime.GOOS == "linux"` and enables Linux build tags. Unadapted Tailscale code
would therefore attempt Linux netlink, `/proc`, `SO_MARK`,
`SO_BINDTODEVICE`, route, DNS, firewall, and daemon behavior inside a HarmonyOS
VPN extension.

No `LocalBackend` was constructed, no control connection was opened, no DERP
or STUN packet was sent, no WireGuard session ran, and no tailnet
authentication exists.

## Toolchain preflight

| Attempt | Result | Exact diagnostic |
| --- | --- | --- |
| Donor Go 1.24.5 against pinned Tailscale | Blocked by language version | `go: go.mod requires go >= 1.26.5 (running go 1.24.5; GOTOOLCHAIN=local)` |
| Official Go 1.26.5 with `GOOS=openharmony GOARCH=arm64` | Unsupported by official distribution | `go: unsupported GOOS/GOARCH pair openharmony/arm64` |
| Official Go 1.26.5 with donor-equivalent Linux build selection, `CGO_ENABLED=0` | Early progressive package proxy succeeded | No compile error; superseded by the strict target audit |
| Official Go 1.26.5 `GOOS=linux GOARCH=arm64` with the API 21 OHOS Clang external-link proxy | Early command graph linked as an AArch64 OHOS-linked artifact | No link error; proxy only |
| Source-built `go1.26.5-ohos-p1`, `GOOS=openharmony GOARCH=arm64 CGO_ENABLED=1` | All seven cumulative layers compiled and linked with the API 21 NDK wrapper | No compiler/linker error; no fallback |

The `GOOS=linux` proxy was used only before the semantic forward port was
complete. It is never accepted as the production artifact or as OHOS runtime
proof. The final compile audit used the real experimental
`GOOS=openharmony` target.

## Reproduction

The compile module uses a local replacement and leaves the submodule unchanged:

```text
require tailscale.com v1.98.9
replace tailscale.com => ../../../third_party/tailscale
```

It lives under `engine/go/tailscale_compile_probe`. Build tags
`tailscale_probe_layer01` through `tailscale_probe_layer07` select cumulative
imports without changing the pinned module.

The exact strict target validation was:

```sh
TAILSCALE_AUDIT_GOMODCACHE=/private/tmp/tsh-go-mod \
  ./scripts/audit-tailscale-go-portability.sh \
  --mode openharmony \
  --go .cache/toolchains/work/go1.26.5-ohos-p1/bin/go \
  --output build/tailscale-portability-audit/openharmony-final
```

The explicit module cache reused already-downloaded dependencies. The audit
verified the Tailscale commit and clean submodule, required exact Go 1.26.5,
required `openharmony/arm64` in `go tool dist list`, selected the API 21
`aarch64-unknown-linux-ohos-clang` wrapper, used
`GOOS=openharmony GOARCH=arm64 CGO_ENABLED=1`, and disabled fallback.

Results are retained in:

```text
build/tailscale-portability-audit/openharmony-final/results.tsv
build/tailscale-portability-audit/openharmony-final/summary.log
build/tailscale-portability-audit/openharmony-final/logs/
```

All seven results are `PASS`. Each output is an AArch64 ELF executable using
the musl AArch64 interpreter. The binaries were inspected with `file`; they
were not executed on an OHOS target.

The equivalent `--mode host` wiring check also passed all layers. It is only a
host-module sanity check and is not included as OHOS evidence.

## Progressive package results

The compile probe progresses one cumulative layer at a time so a future
failure can be assigned to the first newly imported layer. “Compiled” below
means the source-built OpenHarmony toolchain completed target code generation
and linking; it does not mean its operating-system calls are valid on OHOS.

| Package | Compile status | Failure category | Exact error | Proposed adapter | Upstream modification required |
| ------- | -------------- | ---------------- | ----------- | ---------------- | ------------------------------ |
| `tailscale.com/types/logger` | PASS, layer 01 | None at compile time | — | Use a bounded, redacted logger callback | No |
| `tailscale.com/types/key` | PASS, layer 01 | None at compile time | — | Keep private state behind a future HUKS-backed `StateStore` | No |
| `tailscale.com/tailcfg` | PASS, layer 01 | None at compile time | — | Consume protocol types without OS behavior | No |
| `tailscale.com/types/netmap` | PASS, layer 01 | None at compile time | — | Keep netmap translation behind the stable C ABI | No |
| `tailscale.com/ipn` | PASS, layer 02 | None at compile time | — | Expose only a small versioned state/command surface | No |
| `tailscale.com/net/netmon` | PASS, layer 03 | Network monitor incompatibility | No compile error; selected implementation imports Linux rtnetlink and reads `/proc` | Inject an OHOS network-change source and avoid running Linux rtnetlink/proc logic | Possibly; prefer an injected monitor, otherwise a focused build-tag patch |
| `tailscale.com/net/tstun` | PASS, layer 04 | Missing OHOS implementation | No compile error; no `tun.Device` is backed by the HarmonyOS VPN descriptor | Repository-owned `tun.Device`/wrapper around the duplicated VPN TUN fd | No if the public `tun.Device` contract is sufficient |
| `tailscale.com/wgengine` | PASS, layer 05 | Missing OHOS implementation | No compile error; construction dependencies are absent | Inject TUN, router, DNS, net monitor, dialer, health, and state dependencies | No for interfaces; construction glue remains local |
| `tailscale.com/wgengine/magicsock` | PASS, layer 06 | Linux-only syscall use | No compile error; Linux `netns` uses `SO_MARK` or `SO_BINDTODEVICE` | Route every outer socket through a fail-closed `VpnConnection.protect` callback before network use | Likely a small focused socket-control hook/patch |
| `tailscale.com/net/dns` | PASS transitively | DNS configuration incompatibility | No compile error; Linux selection can modify `resolv.conf`, use NetworkManager/systemd-resolved, or assume Linux files | Inject a callback/no-op OS configurator; let ArkTS own VPN DNS configuration | No if existing configurator interfaces cover the path |
| `tailscale.com/wgengine/router` | PASS transitively | Route configuration incompatibility | No compile error; importing Linux `osrouter` would select Linux route/firewall code | Use `router.CallbackRouter` or a repository OHOS router adapter that emits validated VPN reconfiguration | No if hooks remain sufficient |
| `tailscale.com/ipn/ipnlocal` | PASS, layer 07 | Unsupported GOOS/runtime assumptions | No package compile error; many `runtime.GOOS == "linux"` branches become true | Add an explicit OHOS platform discriminator, disable daemon/server-only features, and inject `tsd.System` dependencies before constructing `LocalBackend` | Likely a small, reviewable platform-classification patch |

The requested dependency layers therefore compile, but package construction
and execution are intentionally stopped at the adapter boundary.

## Why compile success is insufficient

The OHOS Go port uses both of these compatibility mechanisms:

```text
Linux build tags: selected
runtime.GOOS: "linux"
runtime.IsOpenharmony: true
```

Tailscale v1.98.9 does not know about `runtime.IsOpenharmony`. As a result,
both compile-time and run-time Linux branches can activate without a compiler
error. This is more dangerous than a clean unsupported-GOOS failure because it
can produce a binary that appears complete but configures the wrong platform.

The repository must add an explicit OHOS platform decision before
`LocalBackend` construction. It must not infer support from a successful
Linux-tagged build.

## Adapter boundaries

### TUN device

`VpnConnection` remains the owner of the original descriptor. The native
bridge duplicates it, and the future Go engine receives one owned duplicate.
A repository-owned `tun.Device` implementation should:

- read and write only the Go-owned duplicate;
- preserve the original descriptor's ownership;
- avoid concurrent reads by the existing C++ worker;
- provide cancellation that wakes blocked I/O;
- join all workers before returning from close;
- close its duplicate exactly once; and
- expose no packet payload to ArkTS or logs.

P1 proves only a read/count/drop probe. It does not yet satisfy the full
WireGuard `tun.Device` contract.

### Socket protection

`net/netns/netns_linux.go` uses:

```text
SO_MARK
SO_BINDTODEVICE
Linux default-route interface lookup
root/non-root error policy
```

Those mechanisms are not an OHOS VPN recursion boundary. Every control,
DERP, STUN, DNS-bootstrap, peer, and WireGuard UDP/TCP socket must be protected
through `VpnConnection.protect`. Failure to protect must abort that socket and
engine startup.

The smallest likely upstream-facing change is an injectable socket-control
hook selected by the explicit OpenHarmony discriminator. It must be focused,
build-tagged where practical, based on the pinned Tailscale commit, and covered
by tests proving that an unprotected dial cannot proceed.

### Network monitor

The Linux monitor opens `NETLINK_ROUTE` and parses Linux route/address
messages. Polling fallback also reads `/proc/version` and other Linux state.
Compilation does not show whether the OHOS kernel exposes compatible messages,
permissions, or semantics.

Use HarmonyOS network-change APIs to notify a narrow Go-side monitor adapter.
Do not silently poll Linux `/proc` paths or treat a permission failure as
proof that the network is unchanged.

### Route and VPN reconfiguration

Linux route, policy-rule, nftables, iptables, and sysctl code must not run.
The ArkTS platform layer remains the sole owner of `VpnConfig`. A Go router
adapter should translate validated Tailscale router state into a bounded
versioned callback. ArkTS can then perform an explicit stop/rebuild when the
SDK requires it.

`router.CallbackRouter` is the preferred starting point. Linux `osrouter`
packages must be omitted from the OHOS engine build.

### DNS

Linux DNS managers may edit `/etc/resolv.conf` or talk to NetworkManager and
systemd-resolved. None is appropriate in the application sandbox. Use an
injected DNS configurator that reports desired nameservers, routes, and search
domains to the platform adapter. P1 continues to configure no DNS.

MagicDNS must remain disabled until target tests prove the VPN DNS mapping,
resolver reachability, split-DNS behavior, and rollback.

### State store and platform identity

Inject a `StateStore` backed by a reviewed HUKS adapter before authentication.
Do not use Preferences, JSON, the filesystem, or source constants for node
private state. Also provide explicit platform/device metadata rather than
allowing `runtime.GOOS == "linux"` to imply a Linux daemon.

### Backend system construction

Before `LocalBackend`, construct a deliberately limited system with injected:

- `tun.Device`;
- router;
- DNS configurator;
- network monitor;
- protected dialer/socket hook;
- state store;
- health/event plumbing; and
- a VPN reconfiguration callback.

Features that depend on systemd, Linux firewalling, host forwarding, daemon
signals, or privileged filesystem paths must be omitted, not emulated.

## Expected platform areas

| Area | Audit finding | State |
| --- | --- | --- |
| `runtime.GOOS` assumptions | Reports `linux`; requires explicit OpenHarmony classification | Blocked for runtime |
| Linux build tags | Large package graph compiles, but selects Linux implementations | Compile observed; runtime blocked |
| Android implementations | Not selected; Android VPN/socket behavior cannot be reused by claiming Android | Not applicable |
| Interface enumeration | Donor replacement rejected for leaks; Go/Linux path not target-tested | Blocked |
| Netlink | `netmon` and Linux router paths assume rtnetlink | Blocked |
| Route management | Must remain ArkTS/VPN-owned | Designed |
| DNS configuration | Must use callback/platform adapter, not Linux managers | Designed |
| Socket binding/protection | Linux mark/bind is wrong boundary; `VpnConnection.protect` is mandatory | Blocked |
| `/proc` | Used by runtime fallback and Tailscale/Linux probing; availability/permissions unknown | Blocked |
| sysctl | Linux router/forwarding behavior must be omitted | Not permitted |
| inotify | No target behavior demonstrated | Blocked |
| nftables/iptables | Must never configure the HarmonyOS device | Not permitted |
| systemd/DBus | Application has no system daemon role | Not permitted |
| File permissions/sandbox | No target execution; Linux locations cannot be assumed | Blocked |
| Unix-domain sockets | Compile only; sandbox paths and peer permissions unverified | Blocked |
| Device/OS metadata | Must be supplied explicitly, not inferred as generic Linux | Designed |
| CA certificates | Go/Tailscale certificate discovery has not run on target | Blocked |
| Secure storage | HUKS implementation absent | Blocked |
| TCP/UDP socket behavior | Compiles; socket protection and target networking unverified | Blocked |
| UDP send/receive | No magicsock packet executed | Blocked |
| IPv6 | P0 disables IPv6; no target behavior observed | Blocked |
| Multicast | No target behavior observed | Blocked |
| STUN | Package graph compiles; no protected socket or packet test | Blocked |
| DERP | Package graph compiles; no TLS/CA/protected connection test | Blocked |

## Patch policy

Do not edit the Tailscale submodule in place. Prefer repository-owned adapters
and existing injection hooks. If the OpenHarmony discriminator or socket
protection cannot be expressed externally:

1. create a focused patch against
   `6c167d40fa37aeb51afa7ff336730670ea4762bf`;
2. preserve upstream BSD headers;
3. explain why an external adapter is insufficient;
4. add a compile and fail-closed behavior test;
5. checksum the patch; and
6. keep it separate from the Go toolchain patch series.

No personal Tailscale fork is required by the current compile evidence.

## Audit completion and stop point

The pinned Go requirement is verified, progressive package layers compile,
runtime hazards are classified, and the adapter boundaries are defined.

The audit does not authorize `LocalBackend` integration while device runtime
validation is blocked. The next milestone is execution of the generic Go
runtime probe on a supported API 21 target, including TLS, cgo, callbacks, TUN
ownership, cancellation, and leak checks.
