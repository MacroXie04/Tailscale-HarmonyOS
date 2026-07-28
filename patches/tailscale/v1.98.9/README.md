# Tailscale v1.98.9 OpenHarmony patch series

The pinned submodule remains byte-for-byte at
`6c167d40fa37aeb51afa7ff336730670ea4762bf`. The engine build copies that
revision to a temporary work tree, validates every patch hash from
`series.json`, applies the series, and validates the resulting Git tree before
compiling.

The series does three narrowly scoped things:

1. classifies the explicit `openharmony` build tag independently from
   `runtime.GOOS == "linux"`, supplies injected/polling netmon and a fail-closed
   socket-protection hook, and excludes Linux netlink, route, `/proc` route,
   `SO_MARK`, and ethtool behavior;
2. selects mobile memory/batching behavior and excludes Linux GRO and peer-MTU
   paths while keeping the injected `router.Router`, `dns.OSConfigurator`,
   userspace WireGuard, netstack, MagicDNS, direct UDP, and DERP components;
3. uses the explicit OpenHarmony platform identity for client-route defaults,
   DNS manager/link-change behavior, encrypted-state host metadata, and
   Exit Node LAN-route discovery without changing behavior on existing OSes.

Do not apply these patches in place to `third_party/tailscale`. Use
`scripts/build-tailscale-engine.sh`, which verifies the pinned commit and
submodule cleanliness before and after every build.
