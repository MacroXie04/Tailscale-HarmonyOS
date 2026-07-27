#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOCK_FILE="${REPO_ROOT}/UPSTREAM.lock.json"
SUBMODULE_PATH="${REPO_ROOT}/third_party/tailscale"

if ! command -v jq >/dev/null 2>&1; then
  printf 'error: jq is required to read %s\n' "${LOCK_FILE}" >&2
  exit 1
fi

EXPECTED_REPOSITORY="$(jq -r '.tailscaleCore.repository' "${LOCK_FILE}")"
EXPECTED_TAG="$(jq -r '.tailscaleCore.tag' "${LOCK_FILE}")"
EXPECTED_COMMIT="$(jq -r '.tailscaleCore.commit' "${LOCK_FILE}")"
EXPECTED_URL="https://github.com/${EXPECTED_REPOSITORY}.git"

MODE="${1:-init}"
case "${MODE}" in
  init)
    git -C "${REPO_ROOT}" submodule sync -- third_party/tailscale
    git -C "${REPO_ROOT}" submodule update --init --depth 1 -- third_party/tailscale
    ;;
  --verify)
    if [[ ! -d "${SUBMODULE_PATH}/.git" && ! -f "${SUBMODULE_PATH}/.git" ]]; then
      printf 'error: submodule is not initialized; run %s\n' "$0" >&2
      exit 1
    fi
    ;;
  *)
    printf 'usage: %s [--verify]\n' "$0" >&2
    exit 64
    ;;
esac

ACTUAL_URL="$(git -C "${SUBMODULE_PATH}" remote get-url origin)"
if [[ "${ACTUAL_URL}" != "${EXPECTED_URL}" ]]; then
  printf 'error: unexpected upstream URL: %s\n' "${ACTUAL_URL}" >&2
  exit 1
fi

ACTUAL_COMMIT="$(git -C "${SUBMODULE_PATH}" rev-parse HEAD)"
if [[ "${ACTUAL_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: expected %s (%s), found %s\n' \
    "${EXPECTED_TAG}" "${EXPECTED_COMMIT}" "${ACTUAL_COMMIT}" >&2
  exit 1
fi

if ! git -C "${SUBMODULE_PATH}" diff --quiet ||
   ! git -C "${SUBMODULE_PATH}" diff --cached --quiet; then
  printf 'error: pinned upstream submodule has local modifications\n' >&2
  exit 1
fi

printf 'Pinned tailscale/tailscale %s at %s\n' "${EXPECTED_TAG}" "${ACTUAL_COMMIT}"
