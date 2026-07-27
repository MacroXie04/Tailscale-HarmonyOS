#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
PROBE_DIR="${REPO_ROOT}/engine/go/probe"
GO_BINARY="${GO_BINARY:-go}"
HOST_CC="${HOST_CC:-cc}"
TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/ts-ohos-go-host-probe.XXXXXX")"

cleanup()
{
  rm -rf -- "${TEST_TMP}"
}
trap cleanup EXIT

if ! command -v "${GO_BINARY}" >/dev/null 2>&1; then
  printf 'Go binary not found: %s\n' "${GO_BINARY}" >&2
  exit 2
fi
if ! command -v "${HOST_CC}" >/dev/null 2>&1; then
  printf 'Host C compiler not found: %s\n' "${HOST_CC}" >&2
  exit 2
fi

printf 'Go: %s\n' "$("${GO_BINARY}" version)"
printf 'C compiler: %s\n' "$("${HOST_CC}" --version | head -n 1)"

(
  cd "${PROBE_DIR}"
  GOENV=off \
  GOTOOLCHAIN=local \
  GOCACHE="${TEST_TMP}/gocache" \
  CGO_ENABLED=1 \
    "${GO_BINARY}" test ./...
  GOENV=off \
  GOTOOLCHAIN=local \
  GOCACHE="${TEST_TMP}/gocache" \
  CGO_ENABLED=1 \
    "${GO_BINARY}" build \
      -buildmode=c-shared \
      -trimpath \
      -o "${TEST_TMP}/libts_go_probe.so" \
      .
)

if [[ "$("${GO_BINARY}" env GOHOSTOS)" == "linux" ]]; then
  "${HOST_CC}" \
    -std=c11 \
    -Wall \
    -Wextra \
    -Werror \
    -pthread \
    "${PROBE_DIR}/tests/loader.c" \
    -ldl \
    -o "${TEST_TMP}/ts_go_probe_loader"
else
  "${HOST_CC}" \
    -std=c11 \
    -Wall \
    -Wextra \
    -Werror \
    -pthread \
    "${PROBE_DIR}/tests/loader.c" \
    -o "${TEST_TMP}/ts_go_probe_loader"
fi

"${TEST_TMP}/ts_go_probe_loader" "${TEST_TMP}/libts_go_probe.so"
