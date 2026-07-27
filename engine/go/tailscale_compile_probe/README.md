# Tailscale compile probe

This module progressively imports the unchanged, pinned Tailscale v1.98.9
source through build tags `tailscale_probe_layer01` to
`tailscale_probe_layer07`. It is a compile/link audit only: it does not create
`LocalBackend`, open sockets, configure routes or DNS, authenticate, or run on
a target.

Run the strict OpenHarmony audit from the repository root:

```sh
./scripts/audit-tailscale-go-portability.sh \
  --mode openharmony \
  --go .cache/toolchains/work/go1.26.5-ohos-p1/bin/go
```

The runner verifies the exact submodule commit and Go baseline, uses the local
`replace` directive, refuses a target fallback, and records each cumulative
layer under `build/tailscale-portability-audit/`. See
`docs/tailscale-portability-audit.md` for the platform hazards that remain
despite successful compilation.
