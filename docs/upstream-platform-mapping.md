# Upstream platform mapping

## Revisions inspected

| Source | Revision | Role |
| --- | --- | --- |
| `tailscale/tailscale` | tag `v1.98.9`, commit `6c167d40fa37aeb51afa7ff336730670ea4762bf` | Primary Go engine |
| `tailscale/tailscale-android` | commit `d911b8901a40143b8870612a7dc975d6261fcdac` | Android integration reference only |

The core revision is an exact Git submodule pin. The Android source is not
vendored. `UPSTREAM.lock.json` is the source of truth.

At resolution time, `v1.98.9` was the latest non-draft, non-prerelease
Tailscale GitHub release. Its annotated tag object
`4fb758c39ae5b208b974af14ba6bc896a250394c` peels to the pinned commit.

## Android files inspected

The requested `libtailscale/ipn.go` no longer exists at the inspected Android
revision. Its current responsibilities are split across `backend.go`,
`callbacks.go`, and `net.go`; those equivalents were inspected rather than
inventing a stale mapping.

| Android reference | Relevant responsibility | HarmonyOS decision |
| --- | --- | --- |
| `libtailscale/interfaces.go` | Binding boundary: application context, IPN service, VPN builder, callbacks | Stable C ABI plus Node-API; no gomobile Java objects |
| `libtailscale/backend.go` | Backend lifecycle and platform callbacks | Future opaque `ts_engine` lifecycle |
| `libtailscale/callbacks.go` | Backend-to-platform state delivery | Sized C callback table; structured state, no Go pointers |
| `libtailscale/net.go` | Network/platform observations | Future Harmony NetworkKit adapter |
| `libtailscale/vpnfacade.go` | Applies Tailscale router and DNS configuration | Future validated `VpnConfig` replacement callback |
| `android/.../IPNService.kt` | `VpnService` lifecycle, protect, revoke, foreground behavior, package policy, v4/v6 setup | `VpnExtensionAbility`, `VpnConnection.protect`, explicit state machine, system lifecycle |
| `android/.../VPNServiceBuilder.kt` | `VpnService.Builder`, addresses/routes/DNS/MTU, `detachFd` ownership transfer | `VpnConfig` + `VpnConnection.create`; duplicate returned fd instead of transferring it |
| `android/.../App.kt` | Runtime bootstrap, encrypted preferences, network/DNS monitoring, LocalAPI | Stage application context, HUKS-backed store, NetworkKit observers, C ABI LocalAPI |
| `android/.../MainActivity.kt` | Browser authentication and UI return | Future HarmonyOS system browser/deep-link flow |

No Android UI, service class, manifest, encrypted-preferences code, or package
logic was copied.

## Platform replacement matrix

| Android concept | HarmonyOS/OpenHarmony replacement | P0 status | Notes |
| --- | --- | --- | --- |
| `android.net.VpnService` | `VpnExtensionAbility` | Build verified | Declared as extension type `vpn` |
| `VpnService.prepare` / authorization intent | `startVpnExtensionAbility` system authorization flow | Build verified only | Installed API has no separate `prepare` call |
| `VpnService.Builder` | `VpnConfig` + `VpnConnection.create` | Build verified | P0 uses one non-default route and no DNS |
| `ParcelFileDescriptor.detachFd` | VPN-owned fd plus native `dup` | Host tested | Ownership is deliberately not transferred |
| `VpnService.protect(fd)` | `VpnConnection.protect(fd)` | Designed | Mandatory for every future outer socket |
| `onRevoke` / service teardown | `onDestroy` plus explicit stop-before-extension path | Implemented | Device lifecycle behavior still unverified |
| Android package name | HarmonyOS bundle name | Implemented | Working bundle `com.macroxie04.tailscaleharmonyos` |
| Per-app allow/deny lists | `trustedApplications` / `blockedApplications` | Designed | Empty in P0 |
| Android encrypted preferences | `SecureStore` backed by HUKS | Stubbed | P0 adapter rejects all operations |
| Foreground service notification | VPN extension lifecycle and HarmonyOS system VPN UI/notification model | Designed | Do not copy Android notification/service policy |
| Connectivity callbacks | HarmonyOS NetworkKit network/interface observers | Designed | Needed before backend integration |
| Android browser intent | HarmonyOS browser/open-link and deep-link return | Designed | Authentication URL must be redacted |
| gomobile Java bindings | C ABI + Node-API | Build verified with stub | Avoids Java/Kotlin and Go pointer exposure |
| Android LocalAPI wrapper | `ts_engine_localapi` request/response | Stubbed | Binary length-delimited contract |
| Android app files/preferences directory | HarmonyOS application sandbox | Designed | Keys require HUKS, not plaintext files |
| Android SDK/device metadata | HarmonyOS application/OS context adapters | Designed | Expose only data the backend requires |

## VPN configuration mapping

The Android adapter accepts Tailscale `router.Config` and `dns.OSConfig`. The
future HarmonyOS reconfiguration callback must validate and map the same
semantic inputs:

| Tailscale input | HarmonyOS `VpnConfig` field or action |
| --- | --- |
| Local addresses | `addresses` |
| Included routes | `routes` with `isDefaultRoute` derived explicitly |
| Excluded routes | OS support must be verified; otherwise rebuild/route design is blocked |
| DNS resolvers | `dnsAddresses` |
| Search domains | SDK support must be verified before claiming |
| MTU | `mtu` |
| IPv4/IPv6 availability | `isIPv4Accepted` / `isIPv6Accepted` |
| App allow/block policy | `trustedApplications` / `blockedApplications` |
| Runtime change | Controlled stop/destroy/create/rebind sequence unless an in-place API is proven |

P0 does not feed production Tailscale data into this mapper.

## Socket protection

Android's service protects outer sockets so VPN transport traffic does not
re-enter the TUN. HarmonyOS exposes `VpnConnection.protect(fd)` in the installed
SDK. The C callback returns a structured success/failure and must ultimately
await that API for:

- control-plane HTTPS;
- DERP connections;
- STUN and endpoint discovery;
- direct WireGuard UDP;
- DNS bootstrap.

The TUN descriptor itself must never be passed to `protect`. Until all outer
socket creation sites can be covered and a protection failure stops engine
startup, real networking remains blocked.

## Lifecycle differences

Android's foreground-service, notification, `onRevoke`, binder, and process
rules cannot be carried over. HarmonyOS starts the declared VPN extension after
`startVpnExtensionAbility`; the API 21 class offers `onCreate` and `onDestroy`
but no Android-style request callback. P0 therefore uses an application state
machine plus an idempotent extension cleanup delegate.

Target validation must still establish:

- whether the extension shares the expected process/runtime on supported
  commercial HarmonyOS builds;
- authorization persistence and denial behavior;
- system VPN indicator/notification behavior;
- replacement by another VPN;
- termination and reboot callbacks;
- signing or distribution restrictions.

## Upstream update policy

1. Resolve a stable, non-prerelease Tailscale release.
2. Review release notes and ABI-relevant Go changes.
3. Update `UPSTREAM.lock.json` and the submodule gitlink together.
4. Re-run the Go gate, native ABI tests, HAP build, and device lifecycle suite.
5. Keep platform patches outside `third_party/tailscale` until a reviewed fork
   is justified.

Never add a branch-tracking entry for the core submodule and never modify its
working tree directly.
