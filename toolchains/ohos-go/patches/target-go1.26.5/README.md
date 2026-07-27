# Go 1.26.5 forward-port patches

This series is a reviewed semantic forward port from the pinned OpenHarmony
Go 1.24.5 donor to official Go 1.26.5 commit
`c19862e5f8415b4f24b189d065ed739517c548ba`.

Apply the files in `SERIES` order. The series deliberately excludes the
donor's leaking `getifaddrs`/socket implementation and shared-library linker
changes that are not needed by the P1 `c-shared` probe. It also corrects two
donor assumptions: the port is experimental rather than first class, and
file descriptor 0 is a valid `open(2)` result.

The source-built toolchain identifies itself as `go1.26.5-ohos-p1`.
Successful cross-compilation and ELF inspection do not satisfy the separate
real-device runtime gate.

Patch 0008 is an explicit negative adaptation found by a clean bootstrap:
the donor's `buildmode=shared` GC relocation reader referenced loader fields
that are not needed for this `buildmode=c-shared` milestone. The patch removes
those references instead of importing the unrelated loader extension.
