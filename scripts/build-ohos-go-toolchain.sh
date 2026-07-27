#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOOLCHAIN_SCRIPTS="${REPO_ROOT}/toolchains/ohos-go/scripts"
mode="${1:---target}"

case "${mode}" in
  --donor)
    exec "${TOOLCHAIN_SCRIPTS}/build-donor-toolchain.sh"
    ;;
  --target)
    exec "${TOOLCHAIN_SCRIPTS}/build-target-toolchain.sh"
    ;;
  --both)
    "${TOOLCHAIN_SCRIPTS}/build-donor-toolchain.sh"
    exec "${TOOLCHAIN_SCRIPTS}/build-target-toolchain.sh"
    ;;
  --verify)
    exec "${TOOLCHAIN_SCRIPTS}/verify-toolchain.sh"
    ;;
  *)
    printf 'usage: %s [--donor|--target|--both|--verify]\n' "$0" >&2
    exit 64
    ;;
esac
