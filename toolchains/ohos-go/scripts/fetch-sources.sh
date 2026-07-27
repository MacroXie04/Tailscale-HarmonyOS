#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

mkdir -p "${SOURCE_ROOT}"

fetch_exact() {
  local name="$1"
  local url="$2"
  local ref="$3"
  local expected_commit="$4"
  local destination="${SOURCE_ROOT}/${name}"

  if [[ ! -d "${destination}/.git" ]]; then
    git clone --filter=blob:none --no-checkout "${url}" "${destination}"
  fi
  if [[ "$(git -C "${destination}" remote get-url origin)" != "${url}" ]]; then
    printf 'error: %s origin does not match the lock file\n' "${destination}" >&2
    exit 1
  fi
  git -C "${destination}" fetch --force --tags origin "${ref}"
  git -C "${destination}" checkout --detach "${expected_commit}"
  verify_checkout "${destination}" "${expected_commit}" "${name}"
  printf '%s: %s\n' "${name}" "${expected_commit}"
}

fetch_exact \
  "ohos-go-donor" \
  "$(read_lock '.ohosGoPatchDonor.cloneUrl')" \
  "$(read_lock '.ohosGoPatchDonor.branch')" \
  "$(read_lock '.ohosGoPatchDonor.commit')"

fetch_exact \
  "go-target" \
  "$(read_lock '.targetGo.cloneUrl')" \
  "$(read_lock '.targetGo.tag')" \
  "$(read_lock '.targetGo.commit')"

donor_tag_commit="$(
  git -C "${SOURCE_ROOT}/ohos-go-donor" rev-list -n 1 \
    "$(read_lock '.ohosGoPatchDonor.tag')"
)"
if [[ "${donor_tag_commit}" != "$(read_lock '.ohosGoPatchDonor.commit')" ]]; then
  printf 'error: donor tag does not resolve to the locked commit\n' >&2
  exit 1
fi
donor_tree="$(
  git -C "${SOURCE_ROOT}/ohos-go-donor" rev-parse \
    "$(read_lock '.ohosGoPatchDonor.tag')^{tree}"
)"
if [[ "${donor_tree}" != "$(read_lock '.ohosGoPatchDonor.tree')" ]]; then
  printf 'error: donor tree does not match the lock file\n' >&2
  exit 1
fi
target_tag_commit="$(
  git -C "${SOURCE_ROOT}/go-target" rev-list -n 1 "$(read_lock '.targetGo.tag')"
)"
if [[ "${target_tag_commit}" != "$(read_lock '.targetGo.commit')" ]]; then
  printf 'error: target Go tag does not resolve to the locked commit\n' >&2
  exit 1
fi

printf 'Exact toolchain sources are available under %s\n' "${SOURCE_ROOT}"
