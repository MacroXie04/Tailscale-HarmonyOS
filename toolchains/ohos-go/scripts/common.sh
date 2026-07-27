#!/usr/bin/env bash
set -euo pipefail

OHOS_GO_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OHOS_GO_ROOT="$(cd "${OHOS_GO_SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${OHOS_GO_ROOT}/../.." && pwd)"
LOCK_FILE="${REPO_ROOT}/TOOLCHAINS.lock.json"
MANIFEST_FILE="${OHOS_GO_ROOT}/manifest.json"
SOURCE_ROOT="${OHOS_GO_SOURCE_ROOT:-${REPO_ROOT}/.cache/toolchains/sources}"
WORK_ROOT="${OHOS_GO_WORK_ROOT:-${REPO_ROOT}/.cache/toolchains/work}"
OUTPUT_ROOT="${OHOS_GO_OUTPUT_ROOT:-${REPO_ROOT}/build/toolchains}"

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf 'error: required command not found: %s\n' "$1" >&2
    exit 1
  fi
}

read_lock() {
  jq -er "$1" "${LOCK_FILE}"
}

sha256_file() {
  shasum -a 256 "$1" | awk '{print $1}'
}

resolve_bootstrap_root() {
  local role="${1:-target}"
  local bootstrap_root=""
  local expected_version
  case "${role}" in
    donor)
      bootstrap_root="${OHOS_GO_DONOR_BOOTSTRAP_ROOT:-${GOROOT_BOOTSTRAP:-}}"
      ;;
    target)
      bootstrap_root="${OHOS_GO_TARGET_BOOTSTRAP_ROOT:-${GOROOT_BOOTSTRAP:-}}"
      ;;
    *)
      printf 'error: bootstrap role must be donor or target\n' >&2
      exit 64
      ;;
  esac
  expected_version="$(read_lock ".bootstrapGo.${role}.version")"
  if [[ -z "${bootstrap_root}" ]]; then
    bootstrap_root="$("${OHOS_GO_SCRIPT_DIR}/fetch-bootstrap.sh" "--${role}")"
  fi
  if [[ ! -x "${bootstrap_root}/bin/go" ]]; then
    printf 'error: bootstrap Go binary not found under %s\n' "${bootstrap_root}" >&2
    exit 1
  fi
  if ! "${bootstrap_root}/bin/go" version | grep -Fq "go version ${expected_version} "; then
    printf 'error: bootstrap must be the locked %s toolchain: ' "${expected_version}" >&2
    "${bootstrap_root}/bin/go" version >&2
    exit 1
  fi
  printf '%s\n' "${bootstrap_root}"
}

verify_patch_checksums() {
  local expected_manifest_hash actual_manifest_hash
  expected_manifest_hash="$(read_lock '.patchSeries.sha256ManifestHash')"
  actual_manifest_hash="$(sha256_file "${OHOS_GO_ROOT}/patches/SHA256SUMS")"
  if [[ "${actual_manifest_hash}" != "${expected_manifest_hash}" ]]; then
    printf 'error: patch checksum manifest hash mismatch\n' >&2
    printf 'expected: %s\nactual:   %s\n' \
      "${expected_manifest_hash}" "${actual_manifest_hash}" >&2
    exit 1
  fi
  (
    cd "${OHOS_GO_ROOT}/patches"
    shasum -a 256 -c SHA256SUMS
  )
}

resolve_ndk_root() {
  local studio_home="${DEVECO_STUDIO_HOME:-/Applications/DevEco-Studio.app/Contents}"
  local sdk_home="${DEVECO_SDK_HOME:-${studio_home}/sdk}"
  local candidate="${OHOS_NDK_HOME:-${sdk_home}/default/openharmony/native}"
  if [[ ! -d "${candidate}/sysroot" ]]; then
    printf 'error: OHOS NDK sysroot not found under %s\n' "${candidate}" >&2
    exit 1
  fi
  printf '%s\n' "${candidate}"
}

resolve_target_cc() {
  local ndk_root="$1"
  local wrapper="${ndk_root}/llvm/bin/aarch64-unknown-linux-ohos-clang"
  if [[ ! -x "${wrapper}" ]]; then
    printf 'error: OHOS target compiler wrapper not found: %s\n' "${wrapper}" >&2
    exit 1
  fi
  printf '%s\n' "${wrapper}"
}

verify_checkout() {
  local directory="$1"
  local expected_commit="$2"
  local label="$3"
  local actual_commit
  actual_commit="$(git -C "${directory}" rev-parse HEAD)"
  if [[ "${actual_commit}" != "${expected_commit}" ]]; then
    printf 'error: %s checkout is %s; lock requires %s\n' \
      "${label}" "${actual_commit}" "${expected_commit}" >&2
    exit 1
  fi
  if ! git -C "${directory}" diff --quiet ||
     ! git -C "${directory}" diff --cached --quiet; then
    printf 'error: %s checkout contains local modifications\n' "${label}" >&2
    exit 1
  fi
}

require_command git
require_command jq
require_command shasum
