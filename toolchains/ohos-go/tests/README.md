# OHOS Go toolchain test categories

These categories separate toolchain/runtime evidence that can be produced on a
host from evidence that requires an OHOS device. The repeatable host gate is:

```sh
toolchains/ohos-go/tests/run-host-probe.sh
```

Set `GO_BINARY=/absolute/path/to/go` to test a source-built donor or forward
port without allowing Go's automatic toolchain download.

| Category | Host coverage | Device gate |
| --- | --- | --- |
| `cshared` | Builds the real probe with `-buildmode=c-shared`, loads every ABI symbol with `dlopen` | Load the OHOS ELF on an API-21 device |
| `cgo-callback` | Exercises Go-to-C log/state callbacks and C-to-Go calls, including a recovered panic | Repeat through the production native loader |
| `goroutine` | Concurrent native threads call Go while Go creates stress goroutines; shutdown counts must balance | Repeat under device scheduler/runtime |
| `fd-lifecycle` | Checks failure-retains/success-transfers ownership, packet reads, poll cancellation, and close-on-stop | Pass a VPN-owned duplicate on device |
| `tls` | ELF inspection must show the expected AArch64 TLS model | Load and execute on device; inspection alone is insufficient |

The shared loader is
[`engine/go/probe/tests/loader.c`](../../../engine/go/probe/tests/loader.c).
It also checks null arguments, ABI/size mismatches, bounded extensible-struct
writes, output allocation/free, repeated lifecycle, and callback suppression
after destroy.
