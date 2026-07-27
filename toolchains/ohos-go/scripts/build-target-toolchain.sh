#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

TARGET_SOURCE="${SOURCE_ROOT}/go-target"
TARGET_COMMIT="$(read_lock '.targetGo.commit')"
PATCH_DIR="${OHOS_GO_ROOT}/patches/target-go1.26.5"
SERIES_FILE="${PATCH_DIR}/SERIES"
TARGET_WORK="${WORK_ROOT}/go1.26.5-ohos-p1"
BUILD_DIR="${OUTPUT_ROOT}/go1.26.5-ohos-p1"
LOG_FILE="${BUILD_DIR}/build.log"

if [[ ! -d "${TARGET_SOURCE}/.git" ]]; then
  "${SCRIPT_DIR}/fetch-sources.sh"
fi
verify_checkout "${TARGET_SOURCE}" "${TARGET_COMMIT}" "target Go"

verify_patch_checksums
if [[ ! -f "${SERIES_FILE}" ]]; then
  printf 'error: target patch series file is missing: %s\n' "${SERIES_FILE}" >&2
  exit 2
fi
patches=()
while IFS= read -r patch_name; do
  [[ -z "${patch_name}" ]] && continue
  patch="${PATCH_DIR}/${patch_name}"
  if [[ ! -f "${patch}" ]]; then
    printf 'error: target patch listed in SERIES is missing: %s\n' "${patch}" >&2
    exit 2
  fi
  patches+=("${patch}")
done < "${SERIES_FILE}"
if [[ ${#patches[@]} -eq 0 ]]; then
  printf 'error: no reviewed Go 1.26.5 forward-port patches exist in %s\n' "${PATCH_DIR}" >&2
  exit 2
fi

mkdir -p "${WORK_ROOT}" "${BUILD_DIR}"
if [[ -e "${TARGET_WORK}" ]]; then
  printf 'error: target worktree already exists; inspect or remove it explicitly: %s\n' \
    "${TARGET_WORK}" >&2
  exit 1
fi
git -C "${TARGET_SOURCE}" worktree add --detach "${TARGET_WORK}" "${TARGET_COMMIT}"

BOOTSTRAP_ROOT="$(resolve_bootstrap_root target)"
BOOTSTRAP_GO="${BOOTSTRAP_ROOT}/bin/go"
{
  printf 'Target source: %s\n' "${TARGET_COMMIT}"
  printf 'Patch manifest: %s\n' "$(sha256_file "${OHOS_GO_ROOT}/patches/SHA256SUMS")"
  printf 'Bootstrap: %s\n' "$("${BOOTSTRAP_GO}" version)"
  printf 'Bootstrap archive SHA-256: %s\n' "$(read_lock '.bootstrapGo.target.archiveSha256')"
  printf 'Started: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} | tee "${LOG_FILE}"

for patch in "${patches[@]}"; do
  printf 'Applying %s\n' "$(basename "${patch}")" | tee -a "${LOG_FILE}"
  if ! git -C "${TARGET_WORK}" apply --check "${patch}" 2>&1 | tee -a "${LOG_FILE}" ||
     ! git -C "${TARGET_WORK}" apply "${patch}" 2>&1 | tee -a "${LOG_FILE}"; then
    printf 'error: semantic forward-port conflict in %s\n' "$(basename "${patch}")" | \
      tee -a "${LOG_FILE}" >&2
    exit 2
  fi
done

NDK_ROOT="$(resolve_ndk_root)"
TARGET_CC="$(resolve_target_cc "${NDK_ROOT}")"
build_started="${SECONDS}"
(
  cd "${TARGET_WORK}/src"
  GOENV=off \
  GOCACHE="${BUILD_DIR}/host-gocache" \
  GOROOT_BOOTSTRAP="${BOOTSTRAP_ROOT}" \
    ./make.bash
) 2>&1 | tee -a "${LOG_FILE}"

"${SCRIPT_DIR}/verify-toolchain.sh" "${TARGET_WORK}"
(
  GOENV=off \
  GOTOOLCHAIN=local \
  GOCACHE="${BUILD_DIR}/target-gocache" \
  GOOS=openharmony \
  GOARCH=arm64 \
  CGO_ENABLED=1 \
  CC="${TARGET_CC}" \
    "${TARGET_WORK}/bin/go" install std
) 2>&1 | tee -a "${LOG_FILE}"
{
  printf 'Target compiler: %s\n' "${TARGET_CC}"
  "${TARGET_CC}" --version
  printf 'Build duration seconds: %s\n' "$((SECONDS - build_started))"
  printf 'Completed: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} | tee -a "${LOG_FILE}"
sha256_file "${TARGET_WORK}/bin/go" | tee "${BUILD_DIR}/go.sha256"
printf 'Required-version toolchain built at %s\n' "${TARGET_WORK}"
