#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

require_command curl
require_command tar

case "${1:---target}" in
  --donor) bootstrap_role="donor" ;;
  --target) bootstrap_role="target" ;;
  *)
    printf 'usage: %s [--donor|--target]\n' "$0" >&2
    exit 64
    ;;
esac
BOOTSTRAP_VERSION="$(read_lock ".bootstrapGo.${bootstrap_role}.version")"
BOOTSTRAP_URL="$(read_lock ".bootstrapGo.${bootstrap_role}.archive")"
BOOTSTRAP_SHA256="$(read_lock ".bootstrapGo.${bootstrap_role}.archiveSha256")"
LOCKED_HOST_OS="$(read_lock '.host.os')"
LOCKED_HOST_ARCH="$(read_lock '.host.architecture')"
DOWNLOAD_ROOT="${OHOS_GO_DOWNLOAD_ROOT:-${REPO_ROOT}/.cache/toolchains/downloads}"
BOOTSTRAP_PARENT="${OHOS_GO_BOOTSTRAP_PARENT:-${REPO_ROOT}/.cache/toolchains/bootstrap}"
BOOTSTRAP_ROOT="${BOOTSTRAP_PARENT}/${BOOTSTRAP_VERSION}"
ARCHIVE="${DOWNLOAD_ROOT}/${BOOTSTRAP_VERSION}.${LOCKED_HOST_OS}-${LOCKED_HOST_ARCH}.tar.gz"

case "$(uname -s)" in
  Darwin) host_os="darwin" ;;
  Linux) host_os="linux" ;;
  *)
    printf 'error: unsupported bootstrap host OS: %s\n' "$(uname -s)" >&2
    exit 1
    ;;
esac
case "$(uname -m)" in
  arm64 | aarch64) host_arch="arm64" ;;
  x86_64 | amd64) host_arch="amd64" ;;
  *)
    printf 'error: unsupported bootstrap host architecture: %s\n' "$(uname -m)" >&2
    exit 1
    ;;
esac
if [[ "${host_os}" != "${LOCKED_HOST_OS}" || "${host_arch}" != "${LOCKED_HOST_ARCH}" ]]; then
  printf 'error: lock expects %s/%s but this host is %s/%s\n' \
    "${LOCKED_HOST_OS}" "${LOCKED_HOST_ARCH}" "${host_os}" "${host_arch}" >&2
  exit 1
fi

verify_archive() {
  local actual
  actual="$(sha256_file "${ARCHIVE}")"
  if [[ "${actual}" != "${BOOTSTRAP_SHA256}" ]]; then
    printf 'error: bootstrap archive checksum mismatch\n' >&2
    printf 'expected: %s\nactual:   %s\nfile:     %s\n' \
      "${BOOTSTRAP_SHA256}" "${actual}" "${ARCHIVE}" >&2
    exit 1
  fi
}

if [[ -x "${BOOTSTRAP_ROOT}/bin/go" ]]; then
  version="$("${BOOTSTRAP_ROOT}/bin/go" version)"
  if [[ "${version}" != go\ version\ "${BOOTSTRAP_VERSION}"\ * ]]; then
    printf 'error: existing bootstrap has an unexpected version: %s\n' "${version}" >&2
    exit 1
  fi
  printf '%s\n' "${BOOTSTRAP_ROOT}"
  exit 0
fi

mkdir -p "${DOWNLOAD_ROOT}" "${BOOTSTRAP_PARENT}"
if [[ ! -f "${ARCHIVE}" ]]; then
  partial="${ARCHIVE}.partial"
  curl --fail --location --proto '=https' --tlsv1.2 \
    --output "${partial}" "${BOOTSTRAP_URL}"
  if [[ "$(sha256_file "${partial}")" != "${BOOTSTRAP_SHA256}" ]]; then
    printf 'error: downloaded bootstrap archive checksum mismatch: %s\n' "${partial}" >&2
    exit 1
  fi
  mv "${partial}" "${ARCHIVE}"
fi
verify_archive

temporary_root="$(mktemp -d "${BOOTSTRAP_PARENT}/.${BOOTSTRAP_VERSION}.XXXXXX")"
cleanup() {
  rm -rf "${temporary_root}"
}
trap cleanup EXIT
tar -xzf "${ARCHIVE}" -C "${temporary_root}"
if [[ ! -x "${temporary_root}/go/bin/go" ]] ||
   [[ "$("${temporary_root}/go/bin/go" version)" != go\ version\ "${BOOTSTRAP_VERSION}"\ * ]]; then
  printf 'error: verified archive did not contain the expected Go bootstrap\n' >&2
  exit 1
fi
if [[ -e "${BOOTSTRAP_ROOT}" ]]; then
  printf 'error: bootstrap destination exists but is incomplete: %s\n' "${BOOTSTRAP_ROOT}" >&2
  exit 1
fi
mv "${temporary_root}/go" "${BOOTSTRAP_ROOT}"

printf '%s bootstrap source: %s\n' "${bootstrap_role}" "${BOOTSTRAP_URL}" >&2
printf 'bootstrap sha256: %s\n' "${BOOTSTRAP_SHA256}" >&2
printf 'bootstrap version: %s\n' "$("${BOOTSTRAP_ROOT}/bin/go" version)" >&2
printf '%s\n' "${BOOTSTRAP_ROOT}"
