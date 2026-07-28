# Release and security checklist

## Release status

The client is **not release-ready**. Host tests and production-engine
compilation cover important implementation contracts, and a locally signed API
21 production-mode HAP passes HAP and native-library signature verification.
Separately, an API 21 ARM64 emulator proved a signed diagnostic HAP's
application startup plus OpenHarmony Go runtime identity. The emulator could
not authorize the third-party VPN extension, so real TUN, login, packet, DNS,
network-transition, Exit Node, and end-to-end security gates remain blocked.

A signed debug HAP is validation evidence. It is not production signing,
distribution approval, or a security certification.

The signed production-mode validation HAP was not installed or launched:
`hdc` reported no target and local emulator reconnect failed. Signature
verification must not be presented as target startup.

## Build provenance

[`build-harmony.sh`](../scripts/build-harmony.sh) requires one explicit engine
mode: `Stub`, `GoProbe`, or `Tailscale`. Release automation must select
`Tailscale`; fallback to another mode is not allowed.

The build workflow:

- requires an absolute engine-library path and expected SHA-256;
- copies the verified library into a content-addressed staging directory;
- generates an ignored CMake request;
- resets that request to `Stub` on exit;
- removes stale/failed HAP output;
- verifies packaged library membership, ELF metadata, dependencies, and
  absence of RPATH/RUNPATH;
- rejects tracked signing passwords; and
- verifies that the build did not modify tracked build profiles.

Pinned upstream and toolchain inputs are recorded in `UPSTREAM.lock.json` and
`TOOLCHAINS.lock.json`. The release commit must have the expected submodule
gitlink, a clean submodule, reviewed OpenHarmony patches, and no uncommitted
source changes.

Before publishing:

- [ ] Reproduce all artifacts from a clean checkout.
- [ ] Verify every lock, patch, submodule commit, and artifact hash.
- [ ] Confirm the HAP contains the production engine and no probe/stub
      fallback.
- [ ] Archive a software bill of materials and build-tool versions.
- [ ] Use an approved production signing identity outside the repository.
- [ ] Verify package identity, entitlements, minimum API, and distribution
      profile on the intended channel.

## Signing and secrets

Signing certificates, private keys, keystores, passwords, generated profiles,
auth material, and state files must remain outside Git. The ignore policy
covers common signing extensions and generated build artifacts, but ignores
are not a substitute for a pre-release secret scan.

- [ ] Scan the full reachable Git history and release artifact, not only the
      working tree.
- [ ] Confirm build profiles contain no signing password fields.
- [ ] Rotate and invalidate any credential ever exposed in a log or commit.
- [ ] Keep local validation certificate subject details out of public
      evidence.
- [ ] Verify the release service restricts signing-key access and records
      auditable approvals.

## Identity state

Production state uses a non-exportable HUKS AES-256-GCM key and authenticated,
versioned, atomically replaced files. Missing or corrupt key material fails
closed; explicit reset is the only destructive recovery route. See
[HUKS-backed state store](huks-state-store.md).

- [ ] Verify target HUKS creation, use, lock behavior, and failure mapping.
- [ ] Verify the same Tailscale node identity after process restart and
      device reboot.
- [ ] Verify upgrade preserves identity and uninstall/reset behavior matches
      product policy.
- [ ] Review plaintext lifetime in ArkTS, native, and Go memory. Explicit
      zeroization is not guaranteed by the current implementation.
- [ ] Confirm backups and diagnostics cannot export state or HUKS material.

## Native boundary and memory safety

The release ABI must remain versioned, bounded, and ownership-explicit.
Every returned buffer, callback lifetime, engine handle, and duplicated TUN
descriptor needs one owner and one cleanup path.

- [ ] Run Go tests, ArkTS tests, native foundation tests, sanitizers where
      supported, and the target stress harness.
- [ ] Complete at least 25 target lifecycle cycles and the required
      call/goroutine/GC stress thresholds.
- [ ] Verify close cancels blocking TUN reads and resource counts return
      within limits.
- [ ] Confirm no C++ reader consumes the descriptor while the production Go
      engine owns its duplicate.
- [ ] Fuzz or systematically test bounded JSON, notification, LocalAPI, and
      state-store callback inputs.

## Cross-process application bridge

HarmonyOS runs the UIAbility and VPN extension in separate processes. The UI
uses a schema-1 CommonEvent bridge; it never shares ArkTS statics, native
handles, LocalAPI objects, HUKS state, or TUN descriptors with the extension.
Publishers target this application bundle and subscribers filter for the same
publisher bundle.

The bridge bounds each event to 48 KiB, correlates operations by random request
ID, scopes state to an extension host ID and monotonic sequence, rejects stale
timestamps, serializes mutations, and uses finite timeouts. Snapshot messages
can contain peer, tailnet, profile, and health metadata and therefore remain
privacy-sensitive even though detailed native errors and secret state are
omitted.

- [ ] Confirm distinct UI and extension process IDs on every supported target.
- [ ] Exercise subscriber setup before extension launch and a missed/late
      `HostReady` event.
- [ ] Reject wrong-publisher, malformed, oversized, stale, future-dated,
      duplicate, out-of-order, and old-host messages.
- [ ] Kill and restart each process independently; pending commands must fail
      and old snapshots must not become current.
- [ ] Exercise command publication failure, timeout, response-cache pressure,
      and snapshot coalescing/truncation.
- [ ] Verify an auth request opens only in the foreground UI, expires
      fail-closed, and leaves no raw URL in logs, snapshots, recents, or crash
      reports.
- [ ] Confirm stop waits for the extension's ordered engine/VPN cleanup result
      before invoking the system ability stop.

## VPN fail-closed policy

Mandatory properties are:

- outer sockets are protected before connect/first send;
- protection failure is fatal;
- engine failure does not release OS packet capture automatically;
- explicit disconnect detaches/stops the engine before destroying the VPN;
- stale generations cannot mutate a newer session; and
- post-attach configuration changes do not use a non-atomic destroy/recreate
  path.

The current API 21 provider does not support verified live route/DNS
replacement. Such a change must fail closed until a concrete atomic provider
passes target tests. See [VPN reconfiguration](vpn-reconfiguration.md) and
[Socket protection](socket-protection.md).

- [ ] Trace every control, DERP, STUN, WireGuard UDP, bootstrap DNS, and
      rebind-created outer socket on target.
- [ ] Inject protection, callback, TUN, and configuration failures and prove
      there is no cleartext fallback.
- [ ] Verify the retained blackhole is released only by explicit user action.
- [ ] Validate route exclusions and restoration from OS-visible state.

## IPv6, DNS, and network changes

The current tunnel is IPv4-only. A physical IPv6 path during default-route
mode is treated as a leak risk and fails closed. This restriction blocks a
general claim of dual-stack Exit Node support.

Global IPv4 DNS and base fallback are implemented. True split DNS, platform
host overrides, and IPv6 DNS are not. See
[DNS and MagicDNS](dns-and-magicdns.md) and
[Physical-network monitor](network-monitor.md).

- [ ] Test Wi-Fi, Ethernet where available, cellular, offline, captive, and
      physical DNS changes.
- [ ] Prove rebind-created sockets are protected.
- [ ] Prove MagicDNS queries do not leak to the physical resolver.
- [ ] Surface split-DNS and host-override degradation accurately.
- [ ] Test physical IPv6 appearance before and during Exit Node use.
- [ ] Do not approve dual-stack release until IPv6 capture is implemented or
      a product-level fail-closed limitation is accepted and enforced.

## Logging and diagnostics

ArkTS diagnostics redact auth-key forms, token/key query parameters, and
known JSON secret fields. The Go log callback removes URL query/fragment
content and bounds messages. Session state does not copy native log text into
application state.

Packet payloads, secure-state plaintext, private keys, auth URLs, access
tokens, session secrets, DNS payloads, and user-specific tailnet identifiers
must not be logged.

- [ ] Run adversarial redaction tests with encoded/mixed-case secrets.
- [ ] Inspect target hilog, crash reports, telemetry, and support bundles.
- [ ] Confirm logs have bounded retention and an owner-approved privacy
      classification.
- [ ] Keep diagnostic markers useful by recording phase, category,
      generation, and pass/fail without raw platform messages or secrets.

## Required release gates

Release approval requires all of the following, with evidence labeled by
environment:

- [ ] Reproducible production-engine build and signed release HAP.
- [ ] VPN-capable API 21+ ARM64 target authorization.
- [ ] Real TUN traffic, cancellation, stress, background, and relaunch pass.
- [ ] Real interactive authentication and persisted HUKS-backed identity.
- [ ] Direct and DERP peer traffic.
- [ ] Complete protected-socket trace and failure injection.
- [ ] Network transition plus DNS/MagicDNS leak tests.
- [ ] Exit Node routing, exclusions, IPv6 policy, and explicit cleanup.
- [ ] Independent review of supply chain, native boundary, secrets, logging,
      and user-visible limitations.

The detailed current matrix and continuation procedure are in
[End-to-end validation](end-to-end-validation.md). Until those boxes are
supported by target evidence, release notes must say the gates are blocked,
not passed.
