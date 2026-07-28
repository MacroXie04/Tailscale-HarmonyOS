# Physical-network monitor

## Evidence status

The HarmonyOS monitor and strict Go callback parser are implemented. Executed
Go tests cover the parser/application boundary; the ArkTS NetworkKit test
sources compile but their Hypium assertions did not execute. A real
Wi-Fi/cellular transition was not observed in the current target run because
the VPN authorization blocker prevented the integrated session from starting.

The available host evidence does not prove that a particular device image
supplies identical NetworkKit events or timing.

## NetworkKit source

[`HarmonyNetworkMonitor.ets`](../entry/src/main/ets/network/HarmonyNetworkMonitor.ets)
uses NetworkKit's connection APIs and listens for:

- network available;
- capabilities changed;
- connection properties changed;
- network lost; and
- network unavailable.

Startup queries the default network first and then all visible networks. A
candidate is physical Internet only when it has the Internet capability, has
the not-VPN capability, and does not identify itself as a VPN bearer. This
prevents selecting the application's own tunnel as its physical underlay.

Recognized bearers are Wi-Fi, Ethernet, cellular, and other. Candidate
selection and every collection emitted to consumers are deterministically
sorted.

## Snapshot model

An internal snapshot can contain:

- revision and availability;
- platform network ID;
- bearer and interface name;
- interface addresses;
- directly connected routes;
- DNS servers;
- metered state;
- captive-portal and validation state; and
- IPv4 and IPv6 availability.

A directly connected route must belong to the selected interface, be
non-default, not be excluded, and have no gateway. These routes are suitable
for LAN-policy decisions and diagnostics; they are not a license to install
every route reported by NetworkKit into the VPN.

The monitor normalizes, deduplicates, and fingerprints snapshots. Equivalent
events are coalesced, and revision increases only for a meaningful change.
Generation and refresh serials reject late asynchronous results from a
previous start or an older query.

When the selected network disappears, the monitor rediscovers the default and
can switch between cellular and Wi-Fi. If no physical Internet network
remains, it publishes offline state. Start and stop are idempotent, and a
consumer exception does not terminate monitoring.

## Go boundary

The current coordinator forwards a deliberately smaller schema-1 payload:

- `available`;
- `defaultRouteInterface`; and
- `dnsServers`.

It separately forwards physical IPv6 availability to the VPN broker for
fail-closed Exit Node policy. Metered, captive-portal, validation, addresses,
and directly connected routes remain ArkTS-side information today; code must
not imply that the Go engine consumes them.

[`physical_network.go`](../engine/go/tailscale/physical_network.go) uses a
strict bounded JSON decoder. It rejects unknown fields, trailing data,
invalid interface names, and non-literal or unsafe DNS addresses. Online
state requires an interface; offline state requires the interface and DNS
list to be empty.

For an accepted update, Go applies the default-route interface and base DNS
before injecting a netmon event. That ordering lets the engine observe the
new underlay consistently. The OpenHarmony monitor is polling/injection
driven; it does not depend on Linux netlink or `/proc`.

## Effects on the session

A meaningful physical-network update can:

- request a WireGuard/magicsock rebind;
- reconnect or reevaluate control and DERP paths;
- replace the base DNS fallback used by the DNS manager; and
- fail an active default-route session closed if physical IPv6 appears.

All replacement outer sockets remain subject to mandatory protection; see
[Socket protection](socket-protection.md).

Because API 21 live VPN configuration replacement is not currently supported,
a route/DNS plan that changes after TUN attachment may require fail-closed
disconnect instead of transparent reconfiguration.

## Verification

[`HarmonyNetworkMonitor.test.ets`](../entry/src/test/HarmonyNetworkMonitor.test.ets)
defines default-network switching and stale/duplicate event cases; it
type-checks, but its assertions did not execute.
[`physical_network_test.go`](../engine/go/tailscale/physical_network_test.go)
checks strict parsing, validation, application order, and defensive DNS
copies.

Target acceptance requires:

1. Record the initial physical network without including a VPN candidate.
2. Switch Wi-Fi to cellular and back while tailnet traffic is active.
3. Confirm each meaningful transition produces one accepted revision and a
   protected socket rebind.
4. Confirm stale asynchronous results cannot restore a lost network.
5. Confirm offline state stops network use without cleartext fallback.
6. Introduce/remove physical IPv6 during default-route mode and verify
   fail-closed behavior.
7. Verify refreshed physical DNS is used as fallback without leaking
   tailnet-only queries.

These target checks remain blocked; the successful Go runtime startup marker
does not satisfy them.
