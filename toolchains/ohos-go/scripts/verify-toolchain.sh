#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

TOOLCHAIN_ROOT="${1:-${WORK_ROOT}/go1.26.5-ohos-p1}"
GO_BINARY="${TOOLCHAIN_ROOT}/bin/go"
EXPECTED_VERSION="$(jq -er '.target.localVersion' "${MANIFEST_FILE}")"
EXPECTED_COMMIT="$(read_lock '.targetGo.commit')"

if [[ ! -x "${GO_BINARY}" ]]; then
  printf 'error: target Go binary not found: %s\n' "${GO_BINARY}" >&2
  exit 1
fi
if ! "${GO_BINARY}" version | grep -Fq "${EXPECTED_VERSION}"; then
  printf 'error: toolchain version does not contain %s: ' "${EXPECTED_VERSION}" >&2
  "${GO_BINARY}" version >&2
  exit 1
fi
dist_list="$("${GO_BINARY}" tool dist list)"
if ! grep -Fx 'openharmony/arm64' <<<"${dist_list}" >/dev/null; then
  printf 'error: toolchain does not advertise openharmony/arm64\n' >&2
  exit 1
fi
if [[ "$(git -C "${TOOLCHAIN_ROOT}" rev-parse HEAD)" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: target source checkout does not retain the locked base commit\n' >&2
  exit 1
fi
verify_patch_checksums

target_env="$(
  GOENV=off \
  GOTOOLCHAIN=local \
  GOOS=openharmony \
  GOARCH=arm64 \
  CGO_ENABLED=1 \
    "${GO_BINARY}" env GOOS GOARCH CGO_ENABLED
)"
if [[ "${target_env}" != $'openharmony\narm64\n1' ]]; then
  printf 'error: toolchain target environment is unexpected:\n%s\n' "${target_env}" >&2
  exit 1
fi
NDK_ROOT="$(resolve_ndk_root)"
TARGET_CC="$(resolve_target_cc "${NDK_ROOT}")"
target_triple="$("${TARGET_CC}" -dumpmachine)"
if [[ ! "${target_triple}" =~ ^aarch64(-unknown)?-linux-ohos$ ]]; then
  printf 'error: OHOS compiler reports unexpected target triple: %s\n' \
    "${target_triple}" >&2
  exit 1
fi

printf 'Toolchain version: %s\n' "$("${GO_BINARY}" version)"
printf 'Target openharmony/arm64: present\n'
printf 'Target compiler triple: %s\n' "${target_triple}"
