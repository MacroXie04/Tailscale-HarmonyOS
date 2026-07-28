# Device test plan

## Status

An API 21 HarmonyOS `6.0.0.112(SP3)` phone image is installed at
`/Users/hongzhe/Library/Huawei/Sdk/system-image/HarmonyOS-6.0.1/phone_all_arm`,
and the ARM64 emulator executable is installed at
`/Applications/DevEco-Studio.app/Contents/tools/emulator/Emulator`. No HVD has
been provisioned or booted, `phone_config.json` is empty, and both installed
HDC clients report `Connect server failed`. No real device is connected.
Every case below is therefore **not run**. A successful HAP build, installed
image payload, or host native test does not satisfy a device-verification row.

## Required target and evidence

Use a supported HarmonyOS/OpenHarmony API 21 target on which the application is
legally signed and third-party VPN extensions are available. Record:

- target model, OS/build number, kernel architecture, and API level;
- DevEco Studio, SDK, signing profile class, and HAP commit;
- whether this is a commercial HarmonyOS device or equivalent system image;
- system authorization prompts and VPN indicator behavior;
- sanitized hilog excerpts;
- before/after process thread and file-descriptor counts where accessible;
- UI state/counter observations;
- any policy, entitlement, signing, or permission failure code.

Do not include account identifiers, authentication data, peer metadata, packet
payloads, signing certificates, or private local paths.

## Safe P0 harness

1. Build and sign the debug HAP without changing the route.
2. Install it and launch **Tailnet Client**.
3. Record baseline application thread/fd counts if device tooling permits.
4. Tap **Start Test Tunnel** and answer the system authorization prompt.
5. Wait for **Test Tunnel Running**, **Native reader Active**, and an allocated
   descriptor.
6. Generate a small amount of traffic only toward `198.18.0.2`, for example
   with a target-side diagnostic ping or a tiny test socket.
7. Confirm packet and byte counters increase. A response is not expected: P0
   drops traffic.
8. Confirm an unrelated Internet destination still uses the normal network.
9. Tap **Disconnect**.
10. Confirm state becomes stopped, native reader becomes inactive, descriptor
    becomes released, and counters stop changing.
11. Confirm thread/fd counts return to baseline.
12. Repeat steps 4–11 at least 100 times.

Never install a default route or DNS override for this harness. Before use on a
lab network, confirm `198.18.0.0/15` is not already used by test equipment.

## Cases

| ID | Scenario | Procedure | Expected result |
| --- | --- | --- | --- |
| VPN-01 | First authorization accepted | Fresh install, start, accept prompt | Exactly one prompt; state advances to Running only after TUN/native success |
| VPN-02 | Authorization denied | Fresh authorization state, start, deny | Explicit redacted Error; no fd, worker, route, or running claim |
| VPN-03 | Basic packet count | Run safe harness against `198.18.0.2` | IPv4/packet/byte counters rise; traffic is dropped |
| VPN-04 | Normal disconnect | Disconnect while Running | Worker cancellation/join precedes connection destroy; Idle |
| VPN-05 | Repeated connect/disconnect | 100 cycles | No leaked fd/thread; no duplicate worker; stable UI |
| VPN-06 | Repeated button taps | Rapid start and stop taps | Impossible actions disabled/rejected; one operation in flight |
| VPN-07 | App background/foreground | Background while Running, wait, return | Extension behavior recorded; UI refreshes authoritative state |
| VPN-08 | Rotation/window resize | Rotate/rescale in each state | Controls and diagnostics remain usable; state does not reset |
| VPN-09 | UI process termination | Kill app UI/process using supported tooling | OS cleanup/restart behavior recorded; no stale connected claim |
| VPN-10 | Extension termination | Terminate extension/system revokes it | Native reader stops or process cleanup reclaims it; next launch reconciles/error |
| VPN-11 | Another active VPN | Start with a different VPN active; also activate one during P0 | System conflict/replacement behavior explicit; no simultaneous-running fiction |
| VPN-12 | Wi-Fi network change | Switch Wi-Fi or access point while Running | P0 reader/lifecycle remains safe; no production recovery claim |
| VPN-13 | Wi-Fi to cellular | Transition while Running | Same; record callbacks and route behavior |
| VPN-14 | Airplane/offline | Remove all outer connectivity | Narrow local VPN remains safe; no misleading tailnet status |
| VPN-15 | Malformed packet | Authorized test injector writes empty/unsupported version frame | Malformed counter rises; no crash or payload log |
| VPN-16 | IPv4 | Generate isolated IPv4 traffic | IPv4 counter rises |
| VPN-17 | IPv6 disabled | Attempt IPv6 in P0 | No IPv6 route/capture; counter remains zero unless OS delivers unexpected input |
| VPN-18 | Future IPv6 | After backend-enabled IPv6 exists | Addresses/routes/counters and cleanup verified separately |
| VPN-19 | Descriptor cleanup | Inspect `/proc` or supported debugger before/after cycles | Original and duplicate close; cancellation pipe closes; baseline restored |
| VPN-20 | Low memory | Induce OS low-memory pressure | Termination/recreation behavior explicit; no secret or stale-state corruption |
| VPN-21 | Reboot | Leave Running, reboot, relaunch | OS route removed; app does not claim old tunnel; authorization behavior recorded |
| VPN-22 | Upgrade | Upgrade a signed prior build while stopped and running | State/config migration is safe; no orphan route/process |
| VPN-23 | Native read error | Revoke/close interface under worker | Sanitized actionable error; worker becomes stopped and cleanup is possible |
| VPN-24 | Extension stop failure | Inject/make stop fail where tooling permits | State remains Error; UI offers safe cleanup/retry, not Idle |
| VPN-25 | App uninstall | Uninstall after running | OS removes VPN and all application state |

## Go gate target suite

Only after a source-trusted OHOS Go toolchain exists:

1. Package the probe shared library into a signed test HAP.
2. Load it with `dlopen` from the Node-API module.
3. Verify ABI version and call `ping` at least 10,000 times across GC cycles.
4. Start and stop goroutines repeatedly.
5. Invoke exports from both the owning native thread and supported callback
   contexts.
6. Duplicate the real P0 TUN fd in Go, read the isolated packet, and close only
   the Go duplicate.
7. Stop, unload if supported, and repeat 100 times.
8. Run background, network-transition, low-memory, and reboot cases.
9. Record crash/signal/pthread/loader output and fd/thread counts.

The gate passes only if the actual target runs this suite. Cross-compilation or
ELF inspection alone is insufficient.

## Exit criteria

P0 may be marked `Device verified` for a named target only when VPN-01 through
VPN-07, VPN-09 through VPN-17, VPN-19, VPN-21, VPN-23, and the 100-cycle loop
pass with evidence. Results are target/build-specific; a pass on an
OpenHarmony development board does not automatically cover a commercial
HarmonyOS phone.
