# End-to-end validation

## Current result

End-to-end validation has **not passed**.

The current API 21 ARM64 emulator accepted a signed debug HAP, launched the
main application, loaded the page, and emitted the OpenHarmony Go runtime
identity marker:

```text
P2_RUNTIME_IDENTITY_PASS version=go1.26.5-ohos-p1 target=openharmony/arm64 indicator=runtime.IsOpenharmony=true
```

The same run requested the 25-cycle P2 harness and entered
`RequestingAuthorization`, but the emulator did not provide the third-party
VPN authorization dialog/service. `VpnExtensionAbility.onCreate` was never
observed. No real VPN descriptor was created or attached.

That was the historical diagnostic sequence. The production client now has a
UI-process authentication role that is intended to sign in with
`WantRunning=false` before any VPN request. The recorded run did not exercise
that role, so it proves neither success nor failure of login-before-VPN.

The local diagnostic source for that observation is
`build/p2-device-evidence/run.PnKoJM/target-first-process.hilog`. It is a
generated evidence artifact, not a source file to commit, and any shared copy
must be redacted.

The signed diagnostic HAP used for this evidence had SHA-256
`18b9fd02e149b53403a9c12d8fcd3f3ef5e8c538acb38c9c84fb2f7f2b905e28`.

Separately, the production-mode `Tailscale` HAP assembled and was signed with
the local validation profile. Its SHA-256 is
`16df2071a3292fdff092f88f32aecc3936b62e299369adec45c42728ccd21ca1`.
`hap-sign-tool verify-app` succeeded, including code-sign verification for
`libtailscale_harmony.so` and `libts_tailscale.so`. The embedded
`libts_tailscale.so` SHA-256 is
`ee797a7579d2cc0b3b08afb6b83b288ea064e08cdbd2b9ad6798bd5dbf79f4d6`.
The package contains no GoProbe payload or absolute local repository path.
These are packaging and signature results, not installation or runtime
evidence.

The follow-up installation attempt did not produce target evidence:

- `hdc list targets` returned `[Empty]`;
- an explicit `hdc tconn 127.0.0.1:5555` returned a connect failure; and
- the DevEco emulator could not be restored after its project window was
  lost.

The signed production HAP was therefore **not installed or launched**. Only
the earlier signed GoProbe run is device evidence.

## Gate matrix

| Gate | Result | Evidence or blocker |
| --- | --- | --- |
| Signed debug HAP | Passed locally | Signature and native-library packaging verified |
| Application launch/page startup | Observed on API 21 ARM64 target | Main ability/page log markers |
| OpenHarmony Go runtime identity | Observed on target | `P2_RUNTIME_IDENTITY_PASS` |
| P2 TUN traffic | Blocked | No VPN authorization/extension |
| P2 25-cycle lifecycle and stress completion | Blocked | Harness could not pass authorization |
| P2 resource and background/relaunch gates | Blocked | No TUN lifecycle |
| Production engine compile/host tests | Passed | Build/host evidence only |
| Production `Tailscale` signed HAP | Passed locally | HAP/native code signatures and production payload verify; install/runtime remain separate gates |
| Production signed-HAP install and launch | Blocked | No `hdc` target was available and explicit emulator reconnect failed |
| Cross-process command/state/auth bridge | Build verified | Schema and CommonEvent endpoints compile; no target extension process ran |
| Launch/sign-in without VPN authorization | Blocked | No production-mode target run exercised the UI authentication role |
| Authentication-role callback isolation | Blocked | No target evidence that login emitted no TUN/route/DNS/protect callback |
| Real target login and persisted identity | Blocked | No production authentication-role/HUKS session; no structural dependency on VPN permission remains |
| Strict authentication-to-VPN handoff | Blocked | No target teardown/0600 lock/extension recovery evidence |
| Peer-to-peer and DERP traffic | Blocked | No authenticated target session |
| Mandatory socket-protection trace | Blocked | No target outer sockets |
| Network transition and DNS/MagicDNS | Blocked | No integrated VPN session |
| Exit Node routing and leak tests | Blocked | No VPN; IPv6 policy also limits dual-stack use |

“Build passed,” “host test passed,” and “runtime identity observed” are
different claims. None is a substitute for target VPN and traffic evidence.

## Reproducing the target gate

[`test-go-runtime-device.sh`](../scripts/test-go-runtime-device.sh) is the
strict target harness. Its supported entry points are:

```bash
./scripts/test-go-runtime-device.sh --discover
OHOS_GO_PROBE_HAP=/absolute/path/to/signed.hap \
  ./scripts/test-go-runtime-device.sh --preflight
OHOS_GO_PROBE_HAP=/absolute/path/to/signed.hap \
  P2_LIFECYCLE_CYCLES=25 \
  ./scripts/test-go-runtime-device.sh --run
./scripts/test-go-runtime-device.sh \
  --verify-log /absolute/path/to/hilog.txt 25
```

The HAP path must be absolute and point to a locally signed artifact. The
script verifies the signature, AArch64 ELF membership, required Go library,
dynamic dependencies, and absence of RPATH/RUNPATH before installation.

The next target must be an API 21+ ARM64 device or system image that includes
and authorizes third-party VPN extensions. Before rerunning the full harness,
first confirm that `hdc` reports the intended target, then confirm that the
system authorization UI appears and that
`VpnExtensionAbility.onCreate` is emitted. If either is missing, record the
environment as blocked and do not reinterpret an application-start marker as
a VPN pass.

## Required P2 evidence

A complete P2 run must produce all strict markers checked by the harness,
including:

- runtime identity;
- real TUN read/write traffic;
- 25 completed lifecycle cycles;
- stress-loop completion at the required call/goroutine/GC thresholds;
- resource-growth acceptance;
- repeated background/foreground acceptance; and
- process relaunch acceptance.

Evidence must show a real OS-provided VPN descriptor. A socketpair, pipe,
ordinary file, host Linux result, or mocked ArkTS callback does not satisfy the
target TUN gate.

## Required P3-P6 scenario

Validate the production `Tailscale` engine with a dedicated test tailnet and
at least two controlled peers. Authentication and persistence can be tested
before the P2 VPN gate; packet-path steps still require P2 to pass:

1. Install a locally signed production-engine HAP on the VPN-capable target.
2. Launch the production page and prove no system VPN authorization request is
   made.
3. Complete interactive login from the UI-process authentication role without
   recording the auth URL or credentials. Confirm `SignedIn`,
   `WantRunning=false`, no TUN, and no route/DNS/protect callback.
4. Choose a controlled Exit Node while disconnected. Confirm only the
   preference changes; there is no default route or active/public-egress
   claim.
5. Relaunch and reboot before connecting, then confirm the same HUKS-backed
   identity and preference without another unintended login.
6. Press **Connect** and prove the authentication coordinator stopped,
   destroyed its engine, and released the fixed owner-only `fcntl` lock before
   VPN authorization began.
7. Deny authorization once and confirm the app restores the signed-in,
   disconnected authentication role only after extension ownership is absent.
   Separately let authorization exceed two minutes, verify the app requests
   extension stop, and confirm recovery occurs only after successful
   `StopExtension` cleanup or a clean `HostStopping` snapshot with lifecycle
   `Stopped`.
8. Approve authorization, confirm the UIAbility and VPN extension have
   distinct process IDs, and observe a fresh `HostReady` snapshot through the
   same-bundle IPC bridge.
9. Confirm the extension acquired the lock, recovered the same profile, set
   `WantRunning=true`, and reached BackendState `Running`; record only
   redacted node/status fields.
10. Trigger extension-owned reauthentication and prove browser success leaves
    `WantRunning=false` until another explicit **Connect**.
11. Trigger successful system extension cleanup and prove its clean
    `HostStopping`/`Stopped` event automatically restores the authentication
    owner. Confirm an unclean host loss does not.
12. Exercise stale, duplicate, old-host, timeout, UI-background, lock-conflict,
    and independent process-restart cases without creating a positive state or
    duplicate lifecycle mutation.
13. Exchange tailnet traffic in both directions with one peer and exercise a
    DERP path distinct from a direct path.
14. Change Wi-Fi/cellular state and verify protected rebind plus traffic
    recovery.
15. Validate public DNS fallback and a MagicDNS name without leaking
    tailnet-only queries.
16. Apply the saved controlled Exit Node and test IPv4 public egress, DNS
    behavior, excluded local routes, and fail-closed protection errors.
17. Test dual-stack physical service and verify the documented IPv6
    fail-closed result rather than bypass.
18. Disconnect explicitly and verify engine/TUN teardown, route restoration,
    system DNS restoration, and no leaked descriptors, locks, or goroutines.

Post-attach route or DNS changes should currently produce a fail-closed
unsupported-reconfiguration result. Do not list live replacement as passed
unless a concrete atomic provider is added and target-verified.

## Evidence handling

Keep the validation bundle useful without making it sensitive:

- include tool versions, target API/ABI, artifact hashes, timestamps, marker
  counts, and pass/fail status;
- redact auth URLs, query strings, tokens, cookies, node keys, tailnet/domain
  names, peer IPs if sensitive, certificate subjects, and user/device names;
- never collect HUKS ciphertext as a convenience attachment;
- never log packet payloads or DNS query contents outside the controlled test
  identifiers; and
- identify whether each result is host, compile, target-observed, or blocked.

## Completion rule

This document may be changed to an end-to-end pass only when the same
reviewable evidence set proves login without VPN authorization,
`WantRunning=false` identity persistence, strict single-engine handoff,
two-minute authorization timeout cleanup, clean `HostStopping` owner recovery,
explicit-connect reauthentication, authorization, real TUN ownership and
traffic, cross-process command/state/auth behavior, persisted identity
recovery, peer traffic, protected VPN-role outer sockets, DNS behavior,
network transition, Exit Node activation, and explicit cleanup. The current
evidence does not meet that rule.
