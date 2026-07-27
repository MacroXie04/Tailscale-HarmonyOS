# OHOS Go toolchain

## Status

The build-side result is:

```text
Donor Go 1.24.5 OHOS toolchain: Reproduced and artifact inspected
Required Go 1.26.5 OHOS toolchain: Build verified
Go 1.26.5 OHOS ARM64 c-shared probe: Build verified and artifact inspected
Execution in a HarmonyOS/OpenHarmony process: Blocked
```

`Build verified` is deliberately narrower than runtime verification. The
shared object has not been loaded on a compatible device or system image, so
the Go runtime gate has not passed.

The preserved P1 baseline from the installed standard Go 1.25.6 toolchain is:

```text
-buildmode=c-shared not supported on ohos/arm64
```

An ordinary `GOOS=linux` ARM64 artifact linked by the OHOS compiler was useful
only as an early linker probe. It is not used by the application and is not
accepted as an OHOS runtime result.

## Pinned provenance

The machine-readable source of truth is
[`TOOLCHAINS.lock.json`](../TOOLCHAINS.lock.json). The reviewed inputs are:

| Component | Pin |
| --- | --- |
| OHOS patch donor | `https://gitcode.com/openharmony-sig/ohos_golang_go.git` |
| Donor branch/tag | `release-branch.go1.24` / `go1.24.5.ohosv1r1` |
| Donor commit | `2d8b23f6923100d8c90d8add9299da2c9d032a20` |
| Donor tree | `00197bc90aa4ed3aa1ae5bf5e065264faeb0e4bb` |
| Donor upstream release | Go `1.24.5`, commit `9d828e80fa1f3cc52de60428cae446b35b576de8` |
| Donor OHOS branch point | `0f5133b742bf61cda6c98b4cd1d313a330f13f32` |
| Target upstream | Go `1.26.5`, commit `c19862e5f8415b4f24b189d065ed739517c548ba` |
| Go 1.26.5 source archive | `https://go.dev/dl/go1.26.5.src.tar.gz` |
| Go 1.26.5 source SHA-256 | `495be4bc87176ac567392e5b4116abd98466d33d7b49d41e764ccc6976b2dc42` |
| Donor bootstrap | Official Go `1.22.6`, commit `cb4eee693c382bea4222f20837e26501d40ed892` |
| Donor Darwin/ARM64 bootstrap archive | `https://go.dev/dl/go1.22.6.darwin-arm64.tar.gz` |
| Donor bootstrap SHA-256 | `ebac39fd44fc22feed1bb519af431c84c55776e39b30f4fd62930da9c0cfd1e3` |
| Target bootstrap | Official Go `1.24.6`, commit `7f36edc26d4e3becb6d9c9008ff00f260bb19055` |
| Target Darwin/ARM64 bootstrap archive | `https://go.dev/dl/go1.24.6.darwin-arm64.tar.gz` |
| Target bootstrap SHA-256 | `4e29202c49573b953be7cc3500e1f8d9e66ddd12faa8cf0939a4951411e09a2a` |
| Tailscale source | `v1.98.9`, commit `6c167d40fa37aeb51afa7ff336730670ea4762bf` |
| Tailscale Go requirement | `go 1.26.5` in `third_party/tailscale/go.mod` |
| Patch checksum-manifest hash | `1afe8e26119b5239f519dbbb587a4a10638db15ba714ffd97153479a63ccfab1` |

The donor tag is a lightweight, unsigned tag. The exact commit and tree,
rather than the tag alone, are therefore the trust anchor. The donor is also
based on an older Go security line. It is a patch donor and reproduction
baseline, not the production compiler.

The donor documents Go 1.22.6 as a sufficient source bootstrap and was
reproduced with that official archive. Go 1.26.5 has a newer minimum bootstrap:
the exact Go 1.22.6 attempt failed with:

```text
found packages main (build.go) and
building_Go_requires_Go_1_24_6_or_later (notgo124.go)
```

The target therefore uses the separately pinned official Go 1.24.6 archive.
This is not an arbitrary upgrade or a system-toolchain fallback; both
bootstraps have distinct locked sources and checksums.

## Target model

The donor's target is not `ohos/arm64`. Its actual model is:

| Property | Value |
| --- | --- |
| Build target | `GOOS=openharmony GOARCH=arm64` |
| C ABI triple | `aarch64-linux-ohos` |
| C runtime | OHOS musl-derived libc |
| Go build tags | OpenHarmony-specific files plus Linux/Unix-compatible files |
| Public `runtime.GOOS` | Intentionally reports `linux` |
| Runtime discriminator | `runtime.IsOpenharmony == true` |
| Build mode used here | `c-shared` with cgo and external linking |
| Toolchain diagnostic version | `go1.26.5-ohos-p1` |

The `runtime.GOOS == "linux"` compatibility choice is not proof that Linux
runtime assumptions are safe on OHOS. It is a portability risk for every
dependency that selects Linux behavior at run time; see
[the Tailscale portability audit](tailscale-portability-audit.md).

## Validated SDK and compiler

| Item | Observed value |
| --- | --- |
| Host | macOS/Darwin arm64 |
| DevEco Studio | 6.0.1, build `DS-243.24978.46.36.601260` |
| OpenHarmony/HarmonyOS SDK | API 21, version `6.0.1.112` |
| OpenHarmony NDK | `<DevEco SDK>/default/openharmony/native` |
| Target compiler wrapper | `llvm/bin/aarch64-unknown-linux-ohos-clang` |
| Clang | OHOS Clang 15.0.4 |
| Target triple | `aarch64-linux-ohos` |
| Sysroot | `<OpenHarmony NDK>/sysroot` |
| Application ABI | `arm64-v8a` |

Tracked files derive the NDK from `OHOS_NDK_HOME`, `DEVECO_SDK_HOME`, or
`DEVECO_STUDIO_HOME`. They do not contain a user-specific SDK path. The NDK
target wrapper supplies the OHOS target, sysroot, and musl definitions. A raw
BiSheng invocation without its target/sysroot setup was not accepted: it
failed while locating standard C headers.

## Source and patch layout

```text
TOOLCHAINS.lock.json
toolchains/ohos-go/
├── manifest.json
├── patches/
│   ├── donor-go1.24.5/
│   ├── target-go1.26.5/
│   └── SHA256SUMS
└── scripts/
    ├── fetch-sources.sh
    ├── extract-ohos-patches.sh
    ├── build-donor-toolchain.sh
    ├── build-target-toolchain.sh
    ├── verify-toolchain.sh
    └── inspect-artifact.sh
```

Generated checkouts, worktrees, compilers, package archives, logs, and shared
objects stay in ignored locations:

```text
.cache/toolchains/
.local/toolchains/
build/toolchains/
build/go-runtime-probe/
```

No prebuilt custom Go compiler or target standard library is committed.

## Rebuild procedure

Run the environment and upstream checks first:

```sh
./scripts/check-environment.sh
./scripts/bootstrap-upstream.sh --verify
```

Fetch exact source revisions and validate the donor patch identities and
checksums:

```sh
./toolchains/ohos-go/scripts/fetch-sources.sh
./toolchains/ohos-go/scripts/extract-ohos-patches.sh
```

Fetch the two official bootstrap archives to ignored directories and verify
their SHA-256 values before extraction:

```sh
./toolchains/ohos-go/scripts/fetch-bootstrap.sh --donor
./toolchains/ohos-go/scripts/fetch-bootstrap.sh --target
```

Do not use `curl | sh` and do not execute an archive whose checksum differs
from the lock.

Build the donor reproduction:

```sh
./toolchains/ohos-go/scripts/build-donor-toolchain.sh
```

The clean donor rebuild produced:

| Donor output | SHA-256 |
| --- | --- |
| Host `bin/go` | `f16b9884a69a0537eeba63ad896156a3978e1a5d2e331ca8f7cd2759f63db58d` |
| `libohos_go_donor_probe.so` | `739dd8b409659b294c7d9d147ca3c321c7bd91d51f6d6c8a560b6aea64279996` |
| Generated donor probe header | `9d806ef35a80ef66e48f7569165cf5ed90e29f97575f5d87f8be89d1cb58f22e` |

Build the reviewed Go 1.26.5 forward port:

```sh
./toolchains/ohos-go/scripts/build-target-toolchain.sh
```

The target build script:

1. verifies official Go commit
   `c19862e5f8415b4f24b189d065ed739517c548ba`;
2. creates an ignored detached worktree;
3. applies the eight files in `patches/target-go1.26.5/SERIES`;
4. builds the host compiler from source;
5. requires the reported version to contain `go1.26.5-ohos-p1`; and
6. requires `go tool dist list` to include `openharmony/arm64`.

The final clean pinned-bootstrap build completed in 64 seconds on the recorded
host.
Its host `bin/go` SHA-256 is:

```text
9e8cd825bcbe232aae3013314f92894e319a46a6b135d8e79e93f33e546ec626
```

The build log is retained at
`build/toolchains/go1.26.5-ohos-p1/build.log`; generated target package archives
remain ignored.

Build the probe with the resulting `bin/go`, `GOTOOLCHAIN=local`,
`GOOS=openharmony`, `GOARCH=arm64`, `CGO_ENABLED=1`, and the API 21 NDK target
wrapper. The effective Go build mode is:

```sh
go build -buildmode=c-shared -trimpath
```

The build must also stamp the source commit and patch-manifest hash through
linker variables so the application can report them. It must not silently use
the system Go toolchain or an ordinary `GOOS=linux` artifact.

## Artifact inspection

Inspect every generated shared object before packaging it:

```sh
./toolchains/ohos-go/scripts/inspect-artifact.sh \
  build/go-runtime-probe/openharmony-arm64/libts_go_probe.so \
  build/go-runtime-probe/openharmony-arm64/artifact-inspection.log
```

The final clean-rebuild Go 1.26.5 probe has SHA-256:

```text
720e0fda3039190d7163db0d5eddc39768277add00e0a0428f85ac5cd166b3b5
```

Its generated header has SHA-256:

```text
d18f5139bc782bc20c893ffd87c9ae292a40b9fc0760b3ed27245570629b4989
```

The OHOS loader harness has SHA-256:

```text
2a2f643c9ed0bfc0d1c9cbbdd10d8e75d5a6fec86af5512dde9dd548cae8df52
```

The rebuild writes all three current values to
`build/go-runtime-probe/openharmony-arm64/SHA256SUMS`. Packaging recomputes the
library hash and refuses a mismatch.

Hvigor does not include shell environment variables in its native
configuration fingerprint. `scripts/build-harmony.sh` therefore writes the
requested mode and, for `GoProbe`, a checksum-addressed staged artifact path
and verified SHA-256 to the ignored generated input
`build/cmake/native-engine-request.cmake`. CMake registers that input with
`CMAKE_CONFIGURE_DEPENDS`, forcing a reused Hvigor/Ninja tree to reconfigure
when the mode changes. The raw probe is copied and rehashed under
`build/cmake/artifacts/<sha256>/` before CMake sees it; CMake watches and
rehashes that copy immediately before linkage. Request inclusion requires a
wrapper-only environment marker, so the reset file cannot silently override a
direct `-DTS_HARMONY_ENGINE_MODE=GoProbe` configuration.

The wrapper serializes its build control with an ignored lock, purges generated
probe copies and prior HAPs before assembly, and uses an always-run CMake stage
target. Final checks require the HAP membership and bridge dependency to match
the requested mode. They also reject bridge `RPATH`/`RUNPATH` entries and the
local repository path. Its exit trap rewrites the request to `Stub`, even when
Hvigor fails, checks that tracked build profiles did not change, rejects
signing passwords, and releases the lock. The reset directives unset the probe
path and checksum on the next configure.

This generated file is transient build control, not provenance evidence. It
normally records `Stub` after a successful GoProbe build because reset happens
after Hvigor finishes. The HAP hash, archive contents, packaging log, and
separate packaged-ELF inspection identify the completed GoProbe artifact. The
tracked `entry/build-profile.json5` remains explicitly set to `Stub`.

The strict GoProbe HAP build completed successfully and produced an unsigned
HAP with SHA-256:

```text
d5a23c6a797070da2ea2b48008cd83176fa2b4d02db1b95f10781663ca54596d
```

Archive inspection found `libtailscale_harmony.so`, `libts_go_probe.so`, and
`libc++_shared.so` under `libs/arm64-v8a`. Hvigor strips the packaged copy of
the probe, so its SHA-256 differs from the verified unstripped input:

```text
57f292865a1928c6a23780276ee76b264300cb39f9bb5f30e952fb6405af8511
```

Hvigor package metadata/timestamps make the unsigned HAP hash vary between
otherwise identical assemblies. The value above identifies the final
validated build; the raw and stripped probe member hashes remain stable.

The packaged copy separately passed ELF and exported-ABI inspection. Its hash
matches the probe member extracted from the HAP. The native bridge has no
`RPATH`/`RUNPATH` or local repository path. The HAP was not installed or run.

Observed static properties:

| Check | Observation |
| --- | --- |
| Format | ELF64 little-endian AArch64 |
| Type | `ET_DYN` shared object |
| OHOS identity | `.note.ohos.ident` present |
| Dependencies | Only `libc.so` in `DT_NEEDED` |
| glibc linkage | No `libc.so.6`, glibc loader, or glibc symbol versions observed |
| Exported boundary | Versioned `ts_probe_*` C ABI symbols present; cgo/runtime support symbols are also visible and need a future export-minimization review |
| Undefined imports | Expected libc/pthread/cgo imports remain; target loader resolution is not yet observed |
| TLS | 16-byte TLS segment and `R_AARCH64_TLSDESC` relocation present |
| Relocation model | AArch64 RELA, relative relocations, PLT relocations, and TLSDESC; no text relocation |
| Load alignment | 4 KiB (`0x1000`) |
| API implication | Built against the installed API 21 NDK; compatibility with a lower API is not claimed |
| Stack | GNU stack is read/write, not executable |
| Text relocations | No `TEXTREL` dynamic tag |
| SONAME | No SONAME recorded |
| Loader flags | `NOW` and `NODELETE` |

`NODELETE` means this Go runtime must be treated as process-lifetime. Engine
workers and descriptors are stopped, but the application must not depend on
unloading and reinitializing the Go runtime in the same process.

These are format and link observations only. They do not prove that TLS,
signals, pthread callbacks, clocks, entropy, resolver behavior, or runtime
startup work in an OHOS process.

## Reproduction limits

- The donor build and a Go 1.26.5 forward-port build succeeded on the observed
  macOS/arm64 host. Cross-host reproducibility has not been measured.
- Generated binary hashes can vary with host paths, tool versions, and build
  metadata unless every input and environment is normalized.
- The target compiler is an experimental fork. It has not run the upstream Go
  builder fleet or the full Go test suite.
- The source-built probe has not been loaded on a device or compatible system
  image.
- The special signal-43 policy, ARM64 general-dynamic TLS, musl startup, cgo
  callbacks, and process-lifetime behavior remain target-runtime risks.
- The donor's interface-enumeration patch was intentionally not forwarded
  because its implementation leaked `getifaddrs` results and socket
  descriptors and used the wrong error-string family.

## Cleanup

All generated outputs are ignored. Before deleting them, preserve any build,
inspection, and checksum logs needed for review. Remove a Go worktree through
its owning source checkout with `git worktree remove` before deleting that
ignored source checkout. Delete only the specific generated directories listed
above; never use a broad repository-root clean command.

Cleanup does not remove or alter:

```text
TOOLCHAINS.lock.json
toolchains/ohos-go/patches/
toolchains/ohos-go/manifest.json
docs/ohos-go-*.md
```

## Licensing

Official Go source, the donor source, and the forward-port patches retain the
Go BSD 3-Clause license headers and `PATENTS` terms. The donor patch messages
retain authorship and DCO sign-offs. The Tailscale submodule remains under its
upstream BSD 3-Clause license. See the repository `LICENSE`,
`THIRD_PARTY_NOTICES.md`, and the license files in the corresponding source
checkouts.

Do not distribute a generated compiler or probe without the exact source
commits, patch series, checksum manifest, licenses, and build instructions.

## Update procedure

1. Resolve and record the new official Go and Tailscale requirements.
2. Fetch source by exact commit and verify archive checksums.
3. Compare each donor/target patch semantically against the new runtime; do not
   select the donor side of conflicts mechanically.
4. Retain only changes required for the OHOS ABI and documented adapters.
5. Update focused Go, cgo, TLS, callback, and descriptor tests.
6. Regenerate `SHA256SUMS` and record its own hash in build evidence.
7. Rebuild from the pinned bootstrap, inspect the ELF, and record binary
   hashes.
8. Run the complete target acceptance plan before changing any
   device-verification status.
