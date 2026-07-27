# VPN lifecycle and TUN ownership

## P0 configuration

`VpnConfigFactory.createP0Config` produces:

| Field | Value | Reason |
| --- | --- | --- |
| Interface address | `198.18.0.1/32` | Benchmark/test range, not a tailnet address |
| Included route | `198.18.0.0/15` | Narrow isolated destination |
| Interface name | `vpn-tun` | Value required by the installed SDK contract |
| Gateway | none (`hasGateway: false`) | Point-to-interface route |
| Default route | `false` | P0 must not capture ordinary traffic |
| DNS servers | omitted | P0 must not replace system DNS |
| MTU | 1280 | Conservative first data-path value |
| IPv4 | accepted | Initial packet test |
| IPv6 | rejected | Deferred until a backend provides valid configuration |
| Blocking mode | `false` | Allows cancellable nonblocking worker behavior |
| Trusted/blocked apps | empty | No split-tunnel policy in P0 |

RFC 2544 reserves `198.18.0.0/15` for network-device benchmarking. This
application uses it only as an isolated local test route. A target test must
still check for conflicts with lab infrastructure before starting.

## Ordered startup

1. `VpnController.start` rejects an impossible or repeated start.
2. State becomes `RequestingAuthorization`.
3. `startVpnExtensionAbility(want)` asks HarmonyOS to start the third-party VPN
   extension; the system may display its authorization UI.
4. `TailVpnExtensionAbility.onCreate` registers the P0 stop delegate and moves
   through `StartingExtension` to `CreatingTunnel`.
5. A native self-test must pass.
6. The extension creates its `VpnConnection` from `this.context`.
7. `VpnConnection.create(config)` returns descriptor A.
8. The extension records A and calls `startTunReader(A)`.
9. Native code duplicates A into descriptor B and starts the poll worker.
10. Only after all steps succeed does state become `Running`.

Any error before step 10 moves to `Error`, stops native work, and attempts to
destroy a connection that was actually created. The UI never infers
“connected” from the presence of a descriptor alone.

## Ordered shutdown

1. State becomes `Stopping`.
2. The controller awaits the extension's registered stop delegate.
3. `stopTunReader` signals the cancellation pipe and joins the worker.
4. Native code closes descriptor B and both cancellation-pipe endpoints.
5. The extension awaits `VpnConnection.destroy`, releasing descriptor A
   through the VPN lifecycle.
6. The controller calls `stopVpnExtensionAbility`.
7. State becomes `Idle` only if cleanup and extension stop both succeed.

The controller attempts the system stop even if connection cleanup reports an
error. It retains the first actionable cleanup failure in `Error`. A repeated
stop in `Idle` succeeds without invoking system APIs. Native stop and engine
stub stop/destroy are idempotent.

## Ownership table

| Resource | Created by | Owner | Released by |
| --- | --- | --- | --- |
| `VpnConnection` | HarmonyOS API | `TailVpnExtensionAbility` | awaited `destroy()` |
| Original TUN fd A | `VpnConnection.create` | VPN lifecycle / OS | `VpnConnection.destroy()` |
| Native TUN fd B | native `dup(A)` | `TunWorker` | native stop/failure cleanup |
| Cancellation pipe | `TunWorker` | `TunWorker` | native stop/destructor |
| Reader `std::thread` | `TunWorker` | `TunWorker` | joined by stop/destructor |
| Counter snapshot | `TunWorker` | native module | copied as scalars to ArkTS |

The extension never calls `close(A)` directly and native never closes A.
Packet buffers are temporary native stack/heap storage and are neither logged
nor returned to ArkTS.

## Native I/O behavior

The reader watches descriptor B and the cancellation pipe with `poll`. When a
packet is readable, it performs a bounded read, increments total packets and
bytes, and inspects only the high nibble of the first byte:

- 4: IPv4;
- 6: IPv6;
- anything else or an empty/invalid frame: malformed/unsupported.

P0 drops every packet after accounting. A read error is recorded as sanitized
errno/text and the worker becomes stopped. The lifecycle owner must call
`stopTunReader` to join and reset before a subsequent start.

## System-driven destruction and process loss

`onDestroy` signals the worker immediately and starts idempotent connection
cleanup as a best-effort fallback. HarmonyOS can terminate a process without
allowing arbitrary asynchronous work to complete, so process death ultimately
relies on OS descriptor reclamation. Recovery after process death, reboot,
network change, or extension replacement is not claimed until target tests and
a durable backend reconciliation protocol exist.

## Reconfiguration design

The future backend callback will translate Tailscale router and DNS data into a
validated `VpnConfig`, including addresses, routes, DNS, MTU, IPv4/IPv6, and
application policy. The installed API exposes create/destroy but no proven
in-place update path. Until device evidence establishes otherwise,
reconfiguration must be modeled as:

1. validate a complete replacement config;
2. stop engine packet I/O;
3. destroy the existing connection;
4. create the replacement interface;
5. pass a fresh duplicate to the engine;
6. resume only after socket protection and backend acknowledgement succeed.

An incomplete router or DNS configuration fails closed and never enters
`Running`.
