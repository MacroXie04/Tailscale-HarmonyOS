#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

PATCH_ROOT="${OHOS_GO_ROOT}/patches"
CHECKSUM_FILE="${PATCH_ROOT}/SHA256SUMS"
DONOR_SOURCE="${SOURCE_ROOT}/ohos-go-donor"

verify_checkout \
  "${DONOR_SOURCE}" \
  "$(read_lock '.ohosGoPatchDonor.commit')" \
  "OHOS Go donor"

if [[ ! -f "${CHECKSUM_FILE}" ]]; then
  printf 'error: committed patch checksum manifest is missing: %s\n' "${CHECKSUM_FILE}" >&2
  exit 1
fi

verify_patch_checksums

while IFS= read -r patch; do
  commit="$(sed -n 's/^From \([0-9a-f]\{40\}\) .*/\1/p' "${patch}" | head -n 1)"
  if [[ -z "${commit}" ]]; then
    printf 'error: patch has no full donor commit identifier: %s\n' "${patch}" >&2
    exit 1
  fi
  git -C "${DONOR_SOURCE}" cat-file -e "${commit}^{commit}"
done < <(find "${PATCH_ROOT}/donor-go1.24.5" -type f -name '*.patch' | sort)

printf 'Patch checksums and donor commit identities verified.\n'
