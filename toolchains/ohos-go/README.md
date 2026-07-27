# OHOS Go toolchain

This directory contains source provenance, reviewable patches, and build
automation for the experimental OpenHarmony ARM64 Go runtime. It does not
contain a prebuilt compiler, standard library, or shared library.

The donor is pinned to
`OpenHarmony-SIG/ohos_golang_go@2d8b23f6923100d8c90d8add9299da2c9d032a20`
(`go1.24.5.ohosv1r1`). The required production baseline is official
`golang/go@c19862e5f8415b4f24b189d065ed739517c548ba` (`go1.26.5`), matching
the pinned Tailscale `go.mod`.

The port's build target is `GOOS=openharmony GOARCH=arm64`. Target binaries
intentionally report `runtime.GOOS == "linux"` for ecosystem compatibility
and expose the donor-specific `runtime.IsOpenharmony` indicator. Build tags
select both Linux-compatible and OpenHarmony-specific files.

Generated sources and toolchains live under `.cache/toolchains`,
`.local/toolchains`, or `build/toolchains`; all are ignored. Start with:

```bash
./toolchains/ohos-go/scripts/fetch-sources.sh
./toolchains/ohos-go/scripts/build-donor-toolchain.sh
./toolchains/ohos-go/scripts/build-target-toolchain.sh
```

Every script validates exact commits from `TOOLCHAINS.lock.json`. No script
downloads or executes an opaque binary toolchain.
