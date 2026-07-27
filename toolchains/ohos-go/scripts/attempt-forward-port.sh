#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

TARGET_SOURCE="${SOURCE_ROOT}/go-target"
TARGET_COMMIT="$(read_lock '.targetGo.commit')"
ATTEMPT_ROOT="${WORK_ROOT}/go1.26.5-forward-port-attempt"
LOG_DIR="${OUTPUT_ROOT}/go1.26.5-forward-port-attempt"
LOG_FILE="${LOG_DIR}/apply.log"
SERIES_FILE="${OHOS_GO_ROOT}/patches/donor-go1.24.5/SERIES"

"${SCRIPT_DIR}/extract-ohos-patches.sh"
verify_checkout "${TARGET_SOURCE}" "${TARGET_COMMIT}" "target Go"
if [[ -e "${ATTEMPT_ROOT}" ]]; then
  printf 'error: prior forward-port attempt exists: %s\n' "${ATTEMPT_ROOT}" >&2
  printf 'Inspect it before removing it and rerunning this script.\n' >&2
  exit 1
fi

mkdir -p "${WORK_ROOT}" "${LOG_DIR}"
git -C "${TARGET_SOURCE}" worktree add --detach "${ATTEMPT_ROOT}" "${TARGET_COMMIT}"

{
  printf 'Semantic forward-port attempt\n'
  printf 'Target: go1.26.5 %s\n' "${TARGET_COMMIT}"
  printf 'Donor: %s\n' "$(read_lock '.ohosGoPatchDonor.commit')"
  printf 'Patch manifest: %s\n' \
    "$(sha256_file "${OHOS_GO_ROOT}/patches/SHA256SUMS")"
  printf 'Started: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} | tee "${LOG_FILE}"

while IFS= read -r patch_name; do
  [[ -z "${patch_name}" ]] && continue
  patch="${OHOS_GO_ROOT}/patches/donor-go1.24.5/${patch_name}"
  printf 'Applying %s\n' "${patch_name}" | tee -a "${LOG_FILE}"
  if ! git -C "${ATTEMPT_ROOT}" apply --3way --index "${patch}" \
      2>&1 | tee -a "${LOG_FILE}"; then
    {
      printf 'FORWARD PORT BLOCKED at %s\n' "${patch_name}"
      printf 'Unmerged paths:\n'
      git -C "${ATTEMPT_ROOT}" diff --name-only --diff-filter=U
      printf 'Working-tree status:\n'
      git -C "${ATTEMPT_ROOT}" status --short
    } | tee -a "${LOG_FILE}"
    exit 2
  fi
done < "${SERIES_FILE}"

printf 'All donor patches applied mechanically; semantic review is still required.\n' | \
  tee -a "${LOG_FILE}"
