# Mandatory socket protection

## Security invariant

Every outer socket created by the Tailscale engine while an OS VPN captures
traffic must be protected with `VpnConnection.protect(fd)` before connect or
first send. An unavailable, stale, or failed protection callback is fatal. It
must never be ignored or converted into a best-effort warning.

This invariant applies to the `VPN` role. The earlier `Authentication` role
exists only while this application owns no VPN; it uses the physical network
directly and never invokes the protect callback. That role also has no
TUN/router/DNS data path and must be destroyed before VPN authorization.

This prevents the encrypted transport, control, DERP, discovery, and bootstrap
traffic from being routed back into the VPN TUN.

The implementation is present. Executed Go tests cover the process-global
hook; ArkTS broker failure test sources compile but their Hypium assertions did
not execute. Target callbacks were not observed because the current emulator
did not authorize the VPN extension. Mandatory VPN-role protection is
therefore not yet target-proven; the authentication role has also not run on
target.

## Hook path

[`socket_hook_openharmony.go`](../engine/go/tailscale/socket_hook_openharmony.go)
installs the platform callback through Tailscale's `netns` package. The
OpenHarmony upstream patch in
[`0001-openharmony-platform.patch`](../patches/tailscale/v1.98.9/0001-openharmony-platform.patch)
does two important things:

- it disables the Linux `SO_MARK` path that is not the HarmonyOS protection
  mechanism; and
- it invokes the registered protection callback through `RawConn.Control`
  before the socket is used.

In the VPN role, callback errors are returned to the socket creator. The path
is:

`Tailscale netns` -> Go platform callback -> C ABI -> native bridge -> ArkTS
broker -> `VpnConnection.protect(fd)`.

The callback receives only the descriptor and a connection generation. It
does not need packet contents, keys, destinations, or auth tokens.

In the authentication role the same process-global hook explicitly permits
the physical socket without crossing C/ArkTS `protect`. The auth-only ArkTS
provider rejects any unexpected protect request, making accidental VPN
callback use a fail-closed role violation.

## Startup ordering

The VPN session must not start networking before protection is usable. Its
coordinator order is:

1. Verify secure-state availability.
2. Allocate/prime a `VpnConnection` as the protection context.
3. Create the Go engine.
4. Bind the broker to the new engine generation.
5. Mark platform networking ready.
6. Start the engine.

The initial `VpnConnection` exists before it has a TUN solely so
`protect(fd)` can be called. Reversing these steps could permit an initial
control or discovery socket to escape unprotected.

The hook is process-global in Tailscale. The bridge therefore allows exactly
one live engine owner per process, and the app-private `0600` exclusive
`fcntl` lock extends that exclusion across the UI and extension processes. A
second engine cannot replace the callback or access the same state while the
first engine is alive.

## Broker validation

[`PlatformVpnBroker.ets`](../entry/src/main/ets/integration/PlatformVpnBroker.ets)
rejects:

- calls for a stale session generation;
- negative or otherwise invalid descriptors;
- the TUN descriptor itself; and
- calls made while the protection context is unavailable.

If `VpnConnection.protect` returns false or throws, the broker schedules
fail-closed shutdown. The engine is stopped/detached, but the OS VPN capture
is retained as a blackhole until explicit disconnect. Destroying it
automatically would risk restoring cleartext traffic after a protection
failure.

Marking platform networking unavailable also detaches the TUN, tells the Go
backend that the network is down, and disconnects control. Marking it ready
again reapplies physical-network state and requests a rebind.

## Socket coverage

The intended coverage is every Tailscale socket created through `netns`,
including:

- control-plane HTTPS;
- DERP connections;
- STUN and endpoint discovery;
- WireGuard/magicsock UDP;
- DNS bootstrap; and
- rebind-created replacements of those sockets.

That list describes the audited architecture. It is not evidence that every
upstream or target-specific socket path has been observed. Any future direct
use of `net.Dialer`, `net.ListenConfig`, raw syscalls, or a library that
bypasses `netns` needs a security review and a target test.

## Verification

Executed Go tests cover process-global hook ownership. ArkTS test sources
define stale-generation, invalid-descriptor, TUN-descriptor, and fail-closed
broker cases and compile, but their assertions did not execute.
Production-engine compilation verifies that the patched OpenHarmony `netns`
path is linked.

Target acceptance requires instrumentation that records only non-sensitive
socket class, generation, result, and timing:

1. Start from a disconnected process and authorize the VPN.
2. Verify protection precedes every initial control, DERP, STUN, UDP, and DNS
   bootstrap socket use.
3. Trigger Wi-Fi/cellular changes and verify replacement sockets are
   protected before use.
4. Inject a protection failure and verify no cleartext fallback occurs.
5. Confirm the OS VPN remains a blackhole until explicit disconnect.
6. Audit target traces for any outer socket without a preceding successful
   protection event.

Do not log descriptors as durable identifiers, remote query strings, auth
URLs, tokens, packet payloads, or tailnet host names. None of these target
steps completed on the current emulator.
