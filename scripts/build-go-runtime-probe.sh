#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../toolchains/ohos-go/scripts/common.sh
source "${REPO_ROOT}/toolchains/ohos-go/scripts/common.sh"

TOOLCHAIN_ROOT="${OHOS_GO_TOOLCHAIN_ROOT:-${WORK_ROOT}/go1.26.5-ohos-p1}"
GO_BINARY="${TOOLCHAIN_ROOT}/bin/go"
PROBE_DIR="${REPO_ROOT}/engine/go/probe"
OUTPUT_DIR="${OHOS_GO_PROBE_OUTPUT_DIR:-${REPO_ROOT}/build/go-runtime-probe/openharmony-arm64}"
ARTIFACT="${OUTPUT_DIR}/libts_go_probe.so"
HEADER="${OUTPUT_DIR}/libts_go_probe.h"
LOADER="${OUTPUT_DIR}/ts_go_probe_loader"
LOG_FILE="${OUTPUT_DIR}/build.log"
PATCH_MANIFEST="${OHOS_GO_ROOT}/patches/SHA256SUMS"

"${OHOS_GO_SCRIPT_DIR}/verify-toolchain.sh" "${TOOLCHAIN_ROOT}"
verify_patch_checksums
NDK_ROOT="$(resolve_ndk_root)"
TARGET_CC="$(resolve_target_cc "${NDK_ROOT}")"
PATCH_MANIFEST_HASH="$(sha256_file "${PATCH_MANIFEST}")"
TARGET_COMMIT="$(read_lock '.targetGo.commit')"

mkdir -p "${OUTPUT_DIR}" "${OUTPUT_DIR}/gocache"
{
  printf 'Toolchain: %s\n' "$("${GO_BINARY}" version)"
  printf 'Toolchain binary SHA-256: %s\n' "$(sha256_file "${GO_BINARY}")"
  printf 'Target: openharmony/arm64\n'
  printf 'Target triple: %s\n' "$(read_lock '.ohosSdk.targetTriple')"
  printf 'Target compiler: %s\n' "${TARGET_CC}"
  "${TARGET_CC}" --version
  printf 'Target Go commit: %s\n' "${TARGET_COMMIT}"
  printf 'Patch manifest SHA-256: %s\n' "${PATCH_MANIFEST_HASH}"
  printf 'Started: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} | tee "${LOG_FILE}"

(
  cd "${PROBE_DIR}"
  GOENV=off \
  GOCACHE="${OUTPUT_DIR}/gocache" \
  GOTOOLCHAIN=local \
  GOOS=openharmony \
  GOARCH=arm64 \
  CGO_ENABLED=1 \
  CC="${TARGET_CC}" \
    "${GO_BINARY}" build \
      -buildmode=c-shared \
      -trimpath \
      -ldflags="-X main.targetOS=openharmony -X main.targetArchitecture=arm64 -X main.runtimeIndicator=runtime.IsOpenharmony=true -X main.buildCommit=${TARGET_COMMIT} -X main.patchManifestHash=${PATCH_MANIFEST_HASH}" \
      -o "${ARTIFACT}" .
) 2>&1 | tee -a "${LOG_FILE}"

if [[ ! -f "${HEADER}" ]]; then
  printf 'error: Go did not generate the expected C header: %s\n' "${HEADER}" >&2
  exit 1
fi
"${OHOS_GO_SCRIPT_DIR}/inspect-artifact.sh" \
  "${ARTIFACT}" "${OUTPUT_DIR}/artifact-inspection.log"

"${TARGET_CC}" \
  -std=c11 \
  -Wall -Wextra -Wpedantic -Werror \
  -I"${PROBE_DIR}" \
  "${PROBE_DIR}/tests/loader.c" \
  -ldl -pthread \
  -o "${LOADER}" 2>&1 | tee -a "${LOG_FILE}"

{
  printf '%s  %s\n' "$(sha256_file "${ARTIFACT}")" "$(basename "${ARTIFACT}")"
  printf '%s  %s\n' "$(sha256_file "${HEADER}")" "$(basename "${HEADER}")"
  printf '%s  %s\n' "$(sha256_file "${LOADER}")" "$(basename "${LOADER}")"
} | tee "${OUTPUT_DIR}/SHA256SUMS" | tee -a "${LOG_FILE}"
printf 'Completed: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" | tee -a "${LOG_FILE}"
printf 'OHOS Go runtime probe: %s\n' "${ARTIFACT}"
