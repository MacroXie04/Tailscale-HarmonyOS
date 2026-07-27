# Native engine boundary

The `engine` directory separates platform-independent engine integration from
ArkTS and Node-API:

- `abi/tailscale_harmony.h` is the versioned, C-compatible contract.
- `stub/tailscale_harmony_stub.cpp` is the buildable P0 implementation.
- `go/probe` is an isolated toolchain feasibility probe; it is not linked into
  the application and is not a Tailscale engine.

## ABI rules

`ts_engine` is opaque. Callers never receive or retain a Go pointer. Every
binary input carries an explicit length. Every response allocation returned by
the engine must be released through `ts_buffer_free`. Callback structures carry
their own size and ABI version so a future implementation can reject
incompatible layouts.

The platform owns callback inputs only for the duration of each call. An engine
must copy anything it retains. Conversely, an eventual Go implementation must
not expose Go-managed memory with an arbitrary C lifetime.

The lifecycle is:

1. `ts_engine_create`
2. `ts_engine_start`
3. zero or more `ts_engine_set_tun_fd` / `ts_engine_localapi` calls
4. `ts_engine_stop`
5. `ts_engine_destroy`

Stop and destroy are idempotent. The caller remains responsible for invoking
potentially blocking engine operations away from the ArkTS main thread.

## Current mode

The compiled implementation is deliberately `Stub`. It validates arguments,
exercises lifecycle ownership, and returns structured unsupported-operation
errors. It does not authenticate, encrypt, forward packets, run WireGuard,
connect to a Tailscale control plane, or expose LocalAPI.

The Go feasibility result is `Blocked`; see
`docs/go-runtime-feasibility.md`. Do not replace the stub until an
OHOS-compatible Go runtime has been loaded and exercised on a supported target.
