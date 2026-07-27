#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_ROOT="${REPO_ROOT}/build/verify"

required_files=(
  "AppScope/app.json5"
  "entry/src/main/module.json5"
  "entry/src/main/ets/vpn/TailVpnExtensionAbility.ets"
  "entry/src/main/ets/vpn/VpnController.ets"
  "entry/src/main/ets/vpn/VpnState.ets"
  "entry/src/main/cpp/napi_init.cpp"
  "entry/src/main/cpp/tun_worker.cpp"
  "engine/abi/tailscale_harmony.h"
  "engine/stub/tailscale_harmony_stub.cpp"
  "UPSTREAM.lock.json"
  "docs/porting-status.md"
)

for path in "${required_files[@]}"; do
  if [[ ! -f "${REPO_ROOT}/${path}" ]]; then
    printf 'error: required file is missing: %s\n' "${path}" >&2
    exit 1
  fi
done

for script in "${REPO_ROOT}"/scripts/*.sh; do
  bash -n "${script}"
done

EXPECTED_COMMIT="$(jq -r '.tailscaleCore.commit' "${REPO_ROOT}/UPSTREAM.lock.json")"
ACTUAL_COMMIT="$(git -C "${REPO_ROOT}/third_party/tailscale" rev-parse HEAD)"
if [[ "${ACTUAL_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: Tailscale submodule is %s; lock requires %s\n' \
    "${ACTUAL_COMMIT}" "${EXPECTED_COMMIT}" >&2
  exit 1
fi
GITLINK_MODE="$(git -C "${REPO_ROOT}" ls-files --stage third_party/tailscale | awk '{print $1}')"
GITLINK_COMMIT="$(git -C "${REPO_ROOT}" ls-files --stage third_party/tailscale | awk '{print $2}')"
if [[ "${GITLINK_MODE}" != "160000" || "${GITLINK_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: staged submodule gitlink is %s %s; lock requires 160000 %s\n' \
    "${GITLINK_MODE:-missing}" "${GITLINK_COMMIT:-missing}" "${EXPECTED_COMMIT}" >&2
  exit 1
fi
if ! git -C "${REPO_ROOT}/third_party/tailscale" diff --quiet ||
   ! git -C "${REPO_ROOT}/third_party/tailscale" diff --cached --quiet; then
  printf 'error: Tailscale submodule contains local modifications\n' >&2
  exit 1
fi

if rg -n \
  --glob '!third_party/**' \
  --glob '!docs/**' \
  --glob '!scripts/verify-repository.sh' \
  '(authkey-[A-Za-z0-9_-]{8,}|BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|sk_live_[A-Za-z0-9])' \
  "${REPO_ROOT}"; then
  printf 'error: possible committed secret detected\n' >&2
  exit 1
fi

cmake -S "${REPO_ROOT}/tests/native" -B "${BUILD_ROOT}/native" \
  -DCMAKE_BUILD_TYPE=Debug
cmake --build "${BUILD_ROOT}/native" --parallel
ctest --test-dir "${BUILD_ROOT}/native" --output-on-failure

git -C "${REPO_ROOT}" diff --check
git -C "${REPO_ROOT}" diff --cached --check

printf 'Repository verification passed.\n'
