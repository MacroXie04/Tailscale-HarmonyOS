# DNS and MagicDNS

## Current support boundary

The implementation supplies global IPv4 DNS configuration and physical DNS
fallback to Tailscale's DNS manager. Executed Go tests cover manager inputs;
ArkTS planner test sources compile but their Hypium assertions did not execute.
No target DNS lookup, MagicDNS lookup, or leak test completed on the current
emulator.

The following limitations are intentional and must be visible to callers:

- true per-domain split DNS is not implemented;
- DNS host overrides are not applied by the HarmonyOS VPN provider;
- IPv6 DNS servers are not installed; and
- changing active DNS after TUN attachment encounters the same unverified
  API 21 replacement limitation as route changes.

## Data flow

Tailscale's platform router in
[`router_dns.go`](../engine/go/tailscale/router_dns.go) receives router and
DNS updates and emits one combined platform callback. The DNS payload can
include activation state, hosts, nameservers, search domains, and match
domains.

The HarmonyOS planner:

- normalizes and deduplicates IPv4 nameservers;
- normalizes and deduplicates search domains;
- bounds nameserver and domain counts;
- installs global nameservers and search domains on `VpnConfig`;
- rejects active DNS if it contains only unusable IPv6 nameservers;
- reports `splitDnsDegraded` when match domains are present; and
- reports `hostsUnsupported` when host overrides are present.

Those degradation flags must reach diagnostics or user-visible status. A
successful global configuration must not be represented as full split-DNS or
host-override support.

## Physical DNS fallback

[`HarmonyNetworkMonitor.ets`](../entry/src/main/ets/network/HarmonyNetworkMonitor.ets)
discovers DNS servers for the selected physical underlay. The coordinator
forwards them through the strict physical-network callback, and Go provides
them as the base resolver configuration to the Tailscale DNS manager.

This base resolver matters when a MagicDNS or tailnet rule does not answer a
query. Host tests demonstrate that the manager accepts a base resolver,
rejects a required fallback when none is available, and accepts a refreshed
base resolver after a network change.

The test establishes manager behavior, not target packet routing. Target
verification still needs to show that fallback queries leave through
protected outer sockets and that tailnet-only queries do not leak to the
physical resolver.

## Split DNS and hosts

The Go callback currently declares that the platform is not a split-DNS
provider. HarmonyOS match domains are preserved for diagnosis but are not
mapped to per-domain OS routing. Host records supplied by Tailscale are also
not installed by the platform provider.

Until those capabilities have real implementations:

- configurations requiring true split DNS must be treated as degraded;
- tests must distinguish MagicDNS success from arbitrary match-domain
  routing;
- host-map behavior must not be advertised; and
- a release decision must explicitly accept or block these gaps.

## IPv6 and default-route safety

IPv6 nameservers are suppressed because the current VPN is IPv4-only. This is
not an IPv6 leak solution. If the physical network offers IPv6 while a full
default route is requested, the VPN broker fails closed rather than allowing
uncaptured IPv6 traffic.

An active DNS plan containing only IPv6 resolvers is rejected. Mixed plans
can use the IPv4 subset but remain subject to the documented degraded IPv6
policy.

## Lifecycle and restoration

DNS configuration belongs to the HarmonyOS VPN connection. During explicit
disconnect, the engine TUN is detached and the engine is stopped before the
OS connection is released. Destroying that connection restores ordinary
system DNS ownership.

After an internal failure, the connection is intentionally retained as a
blackhole until explicit disconnect. This avoids restoring cleartext DNS and
traffic automatically.

Post-attach DNS changes are not silently implemented by destroy/recreate.
Without a target-verified atomic provider, they require fail-closed teardown;
see [VPN reconfiguration](vpn-reconfiguration.md).

## Verification

Executed Go coverage in
[`router_dns_test.go`](../engine/go/tailscale/router_dns_test.go) checks
combined router/DNS callbacks and base DNS behavior. ArkTS route-planner test
sources define IPv4 filtering, normalization, degradation-flag, and unsafe
input cases and compile, but their assertions did not execute.

Target acceptance must cover:

1. A normal public lookup through the configured fallback.
2. A MagicDNS lookup for a real, non-sensitive test node.
3. An NXDOMAIN/negative-result case.
4. Wi-Fi/cellular transition with a changed physical resolver.
5. Packet capture or resolver instrumentation proving no tailnet-only query
   reaches the physical resolver.
6. Explicit disconnect and restoration of system DNS.
7. A required split-DNS configuration producing a clear degraded/unsupported
   result rather than a false success.

All target items remain unverified because the VPN extension never started in
the current target environment.
