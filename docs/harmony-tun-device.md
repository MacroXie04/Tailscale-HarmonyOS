# HarmonyOS TUN device

## Evidence status

The Go TUN multiplexer, file-descriptor adapter, ABI plumbing, and host tests
are implemented. No real HarmonyOS VPN file descriptor reached the Go engine
in the current target run: the emulator did not present the third-party VPN
authorization flow, and `VpnExtensionAbility.onCreate` was never observed.

| Claim | Current evidence |
| --- | --- |
| Multiplexer and descriptor lifecycle | Host-tested |
| Native/ArkTS ownership contract | Native host-tested; ArkTS source-reviewed and compile-verified |
| Production engine compiles with the TUN adapter | Compile-verified |
| Target packet read/write and cancellation | Blocked |
| Repeated target attach/detach without leaks | Blocked |

## Stable-device model

[`detachable_tun.go`](../engine/go/tailscale/detachable_tun.go) gives
`wgengine` one stable `tun.Device`. A HarmonyOS VPN descriptor can then be
attached, replaced, or detached without replacing the object held by the
engine.

The multiplexer starts down:

- reads wait for an attached child;
- writes while down are deliberately dropped with success so reconfiguration
  and shutdown cannot deadlock;
- attach publishes an `Up` event;
- detach publishes a `Down` event; and
- the event queue is bounded.

The stable device has no stable `File()` because the underlying descriptor can
change. Code that attempts to treat it as a permanent file descriptor is a
programming error.

## Descriptor ownership

The ownership contract is strict:

| Layer | Ownership |
| --- | --- |
| HarmonyOS `VpnConnection` | Owns the original VPN descriptor |
| Native bridge | Duplicates the original with close-on-exec |
| Go `fdTUN` child | Owns exactly one duplicate |
| Legacy native TUN reader | Must not consume the descriptor in Tailscale mode |

`ts_engine_attach_tun(engine, fd, mtu)` adopts a duplicate, not the original.
The Go duplicate must be closed before the OS connection is destroyed.
`ts_engine_detach_tun` is synchronous so the caller can know when Go no longer
owns the duplicate.

If the bridge cannot prove that detach completed, the platform broker retains
the OS VPN connection instead of releasing packet capture and risking a
cleartext fail-open.

## Packet I/O behavior

The `fdTUN` child:

- rejects invalid descriptors and MTUs outside 576 through 65535;
- preserves the offset/headroom requested by the Tailscale TUN interface;
- performs one packet operation per read or write;
- treats a partial packet write as `io.ErrShortWrite` rather than retrying it
  as a byte stream;
- treats a zero-length successful read as `io.ErrNoProgress`; and
- uses cancellable I/O so close can unblock a pending read.

`Close` marks the child closed, cancels outstanding I/O, waits for in-flight
operations, closes the owned descriptor, and disposes the cancellation
resource. It is idempotent.

## Attach, replace, and detach

Attach and detach are serialized. Replacement makes the new child
authoritative before closing the old child, so an error closing the old
descriptor does not invalidate the new one.

This TUN replacement mechanism is distinct from replacing a live HarmonyOS
VPN configuration. The current API 21 integration has no verified atomic
provider for changing routes or DNS after a TUN is attached; see
[VPN reconfiguration](vpn-reconfiguration.md).

During a deliberate disconnect, the required order is:

1. Stop producing physical-network updates.
2. Mark platform networking unavailable and detach the Go TUN.
3. Stop and destroy the Go engine.
4. Release and destroy the HarmonyOS VPN connection.

On an internal failure, the safe order differs: detach or stop the engine, but
retain OS packet capture as a blackhole until the user explicitly disconnects.

## Verification

[`detachable_tun_test.go`](../engine/go/tailscale/detachable_tun_test.go)
checks waiting and migration, writes while down, replacement despite an old
close error, close unblocking a read, offsets, and packet read/write behavior.
Native foundation tests also check mutual exclusion between descriptor
consumers and ownership cleanup.

Target acceptance requires a VPN-capable API 21+ ARM64 target and must show:

1. The extension receives a real VPN descriptor.
2. The production engine attaches its duplicate.
3. Bidirectional packet counters increase through the Go TUN path.
4. Close unblocks a pending read.
5. Repeated attach/detach and background/foreground cycles complete.
6. Descriptor, thread, goroutine, and memory counts remain within the harness
   thresholds.
7. Engine teardown precedes destruction of the OS-owned descriptor.

None of those target claims passed on the current emulator. The observed Go
runtime identity/startup marker is not TUN evidence.
