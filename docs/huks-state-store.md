# HUKS-backed state store

## Evidence status

The encrypted state-store implementation and ArkTS test sources are present
and compile under the API 21 unit-test build. Hypium assertions did not execute
in the recorded run. The current API 21 ARM64 target run proved that the
application and OpenHarmony Go runtime could start, but it did not reach
authentication or exercise HUKS state through a real Tailscale login.

| Claim | Current evidence |
| --- | --- |
| Envelope, atomic-write, and failure behavior | Source-reviewed; ArkTS test sources compile |
| ArkTS-to-Go state-store error mapping | Source-reviewed and compile-verified |
| HUKS key creation and encryption on a target | Not target-verified |
| Identity persistence across process/device restart | Not target-verified |
| Lock-state, upgrade, and uninstall/reinstall behavior | Not target-verified |

Do not use the host results as evidence that a target can persist a Tailscale
identity. That gate remains open until a VPN-capable target can complete login
and restart tests.

## Design

[`SecureStore.ets`](../entry/src/main/ets/security/SecureStore.ets) provides
the storage abstraction used by the platform callbacks. Its production
composition uses:

- one non-exportable HUKS AES-256 key;
- AES-GCM authenticated encryption;
- a fresh 12-byte random nonce for every write;
- a 16-byte authentication tag;
- credential-encrypted HUKS storage;
- private files below the application's `filesDir`; and
- serialized operations so two callers cannot interleave a logical update.

The master-key alias is versioned. If encrypted state exists but the matching
HUKS key is missing, initialization fails closed. It does not generate a new
key and silently replace the node identity.

## On-disk envelope

Version 1 has a fixed 12-byte header followed by the ciphertext and GCM tag.

| Field | Size | Meaning |
| --- | ---: | --- |
| Magic | 4 bytes | `TSHS` |
| Version | 1 byte | Envelope version, currently `1` |
| Algorithm | 1 byte | AES-GCM identifier |
| Nonce length | 1 byte | Must be `12` |
| Tag length | 1 byte | Must be `16` |
| Ciphertext length | 4 bytes | Bounded encoded length |
| Nonce | 12 bytes | Fresh random value |
| Ciphertext | Variable | Encrypted state |
| Tag | 16 bytes | GCM authentication tag |

The authenticated additional data is the envelope header plus the logical
state-key length and bytes. Copying a valid blob to another logical key
therefore fails authentication.

Logical keys are limited to 100 bytes and values to 16 MiB. File names encode
the logical key as hexadecimal under a versioned prefix, which avoids path
separators and traversal. Unknown envelope versions are rejected rather than
interpreted optimistically.

## Atomicity and recovery

A normal write follows this sequence:

1. Generate a new nonce and encrypt the complete value.
2. Write a temporary file in the destination directory.
3. Flush the temporary file with `fsync`.
4. Close it.
5. Rename it over the destination in the same directory.

If any step before the rename fails, the temporary file is removed and the
previous value remains authoritative. A corrupt existing value is preserved
for diagnosis; ordinary read or delete does not erase it.

`atomicReplace` authenticates the current plaintext and performs a
constant-time comparison before replacement. A mismatch returns an explicit
conflict. `resetState` is the separately named destructive recovery operation
for an operator or user who knowingly accepts identity loss.

## Failure contract

The store distinguishes missing state from storage or cryptographic failure.
That distinction is important at the Go boundary:

- a missing item maps to `ipn.ErrStateNotExist`;
- corruption, an unavailable HUKS service, a missing master key, and I/O
  failures are fatal state-store errors; and
- a returned C buffer is owned by the caller and freed exactly once.

The typed error set includes invalid keys, oversized values, missing values,
corrupt or unsupported envelopes, transient and unavailable HUKS states,
missing HUKS keys, transient storage failures, and compare-and-swap conflicts.
Errors intentionally omit the logical key, storage path, plaintext, and raw
platform error message.

An unavailable secure-store implementation also fails closed. It is not a
memory-backed production fallback.

## Secret and logging policy

- State plaintext must never be written to logs or diagnostic bundles.
- HUKS key material must remain non-exportable.
- State files, temporary files, signing keys, auth URLs, and tailnet
  identifiers must not be committed.
- Application diagnostics should report only a stable error category and
  operation phase.
- Plaintext necessarily exists in process memory during encryption,
  decryption, and the Go callback. The current implementation does not
  guarantee explicit zeroization of every ArkTS or Go buffer; that is a
  release-review item, not a property to claim today.

## Verification

[`SecureStore.test.ets`](../entry/src/test/SecureStore.test.ets) defines cases
for round trips, absence of plaintext in the stored blob, nonce uniqueness,
corruption, key binding, preservation of corrupt/old state, compare-and-swap,
serialized writes, defensive copies, safe file names, unsupported versions,
missing-key fail-closed behavior, and explicit reset. The suite type-checks,
but its Hypium assertions were not executed in the recorded environment.

Target acceptance still requires:

1. Complete a real login on a VPN-capable API 21+ ARM64 target.
2. Confirm encrypted state exists without collecting its contents.
3. Kill and relaunch the application and confirm the same node identity.
4. Reboot and repeat.
5. Exercise the documented device-lock and application-upgrade cases.
6. Verify that simulated missing/corrupt key material fails closed and that
   only explicit reset creates a new identity.

Record pass/fail markers and non-sensitive hashes or sizes only. Do not attach
state blobs, auth URLs, access tokens, key aliases containing user data, or
certificate subject details.
