# VPN routes and reconfiguration

## Current platform limit

Initial route and DNS configuration is implemented. Go marshalling tests
execute on the host; the ArkTS planner/broker test sources compile but their
Hypium assertions did not execute. Live replacement of an already attached
HarmonyOS API 21 VPN is **not supported** by the current provider.

There is no documented in-place update used by this integration and no
target-verified atomic replacement primitive. Consequently, a changed active
configuration after TUN attachment returns an
`AtomicReplacementRequired`-class failure and enters fail-closed teardown. The
implementation must not destroy and recreate the VPN while describing that
gap as atomic reconfiguration.

The current emulator never authorized or created the VPN extension, so neither
initial target configuration nor replacement was exercised.

## Router payload

[`VpnRoutePlanner.ets`](../entry/src/main/ets/vpn/VpnRoutePlanner.ets)
accepts the schema-1 router fields `active`, `localAddrs`, `routes`,
`localRoutes`, `subnetRoutes`, and `mtu`.

The planner:

- requires at least one IPv4 local address when active;
- normalizes and deduplicates IPv4 prefixes;
- recognizes `0.0.0.0/0` as the default route;
- maps local-route exclusions to the HarmonyOS excluded-route flag;
- rejects an excluded default route;
- rejects the same route appearing in both included and excluded sets;
- permits MTUs from 576 through 1500 and defaults to 1280;
- bounds the number of addresses and routes; and
- validates, but does not install, routes advertised by this device.

`subnetRoutes` describes subnet-router advertisement, not routes that a
tailnet client should capture. The current Go marshalling path rejects a
non-empty advertised-subnet configuration because subnet-router service is not
implemented.

The VPN configuration is nonblocking at the OS API level. Fail-closed behavior
is enforced by coordinator state and by retaining packet capture after an
internal failure, not by claiming that `isBlocking` supplies those semantics.

## Combined route and DNS updates

The Go platform router in
[`router_dns.go`](../engine/go/tailscale/router_dns.go) combines the Tailscale
router and DNS views and emits one reconfiguration callback. This prevents an
ArkTS consumer from installing a half-old route/DNS combination.

The platform broker stages OS work while the native operation mutex is held,
returns from the callback, and only then flushes attach/detach work. That
ordering avoids re-entering the native engine from one of its own callbacks.

Before the first TUN attachment, a newer callback can supersede a staged
configuration. The broker may rebuild the not-yet-attached VPN connection and
attach only the latest complete plan. This is initial staging, not evidence of
live atomic replacement.

## Future atomic provider contract

The broker contains an interface and an implemented algorithm for a future
provider that can prove atomic replacement:

1. Prepare an inactive replacement connection.
2. Detach the old Go TUN.
3. Attach the replacement descriptor.
4. Commit the replacement as the active OS VPN.
5. Retire the old connection.

Every failure needs an ownership-aware rollback. ArkTS fake-provider test
sources define the sequencing cases and compile, but their assertions did not
execute; in any event, they cannot prove that an API 21 device offers those
semantics.

Until a provider is implemented and target-verified, active route, address,
MTU, or DNS changes must fail closed instead of performing a traffic-leaking
destroy/recreate transition.

## IPv6 policy

The current VPN data path is IPv4-only:

- IPv6 local addresses, routes, and DNS servers are not installed.
- The route planner reports that IPv6 is not accepted.
- Active DNS with only IPv6 resolvers is rejected.
- If default-route capture is requested while the physical network has IPv6,
  the broker reports an IPv6 leak risk and fails closed.
- If IPv6 appears while default-route capture is active, the session is also
  failed closed.

This means Exit Node default-route mode is not safe on a dual-stack physical
network today. Suppressing IPv6 entries from the VPN does not by itself
prevent IPv6 bypass.

## Failure and disconnect semantics

An internal configuration, TUN, protection, or IPv6-safety failure stops or
detaches the engine while retaining the OS VPN connection as packet capture.
That blackhole is intentional: releasing the connection could restore normal
cleartext routing without user consent.

Only explicit user disconnect or logout authorizes this cleanup order:

1. Stop network monitoring and reject stale callbacks.
2. Mark the platform unavailable and synchronously detach the engine TUN.
3. Stop and destroy the engine.
4. Release and destroy the OS VPN connection, restoring normal routing.

[`PlatformVpnBroker.ets`](../entry/src/main/ets/integration/PlatformVpnBroker.ets)
implements platform staging and ownership. Session ordering is coordinated by
[`VpnSessionCoordinator.ets`](../entry/src/main/ets/vpn/VpnSessionCoordinator.ets).

## Evidence and remaining gate

Executed Go tests cover router/DNS marshalling. ArkTS test sources define cases
for normalization, IPv6 suppression, invalid plans, stale generations,
deferred attachment, failure cleanup, IPv6 leak detection, refusal to perform
unverified API 21 live replacement, and the abstract fake atomic-provider
sequence. Those ArkTS sources compile, but their Hypium assertions did not
execute.

Target acceptance must separately prove:

- the installed OS addresses, included routes, and exclusions;
- normal tailnet route changes before attachment;
- fail-closed behavior for post-attach changes;
- the absence of an IPv6 bypass;
- teardown ordering and route restoration on explicit disconnect; and
- a genuinely atomic replacement only if a concrete target provider is added.

No item in that target list passed in the current emulator run.
