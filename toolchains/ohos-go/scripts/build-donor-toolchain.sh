#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

DONOR_SOURCE="${SOURCE_ROOT}/ohos-go-donor"
DONOR_COMMIT="$(read_lock '.ohosGoPatchDonor.commit')"
NDK_ROOT="$(resolve_ndk_root)"
TARGET_CC="$(resolve_target_cc "${NDK_ROOT}")"
BUILD_DIR="${OUTPUT_ROOT}/donor-go1.24.5"
LOG_FILE="${BUILD_DIR}/build.log"
PROBE_DIR="${REPO_ROOT}/engine/go/probe"

if [[ ! -d "${DONOR_SOURCE}/.git" ]]; then
  "${SCRIPT_DIR}/fetch-sources.sh"
fi
verify_checkout "${DONOR_SOURCE}" "${DONOR_COMMIT}" "OHOS Go donor"

BOOTSTRAP_ROOT="$(resolve_bootstrap_root donor)"
BOOTSTRAP_GO="${BOOTSTRAP_ROOT}/bin/go"
mkdir -p "${BUILD_DIR}" "${BUILD_DIR}/gocache"

{
  printf 'Donor commit: %s\n' "${DONOR_COMMIT}"
  printf 'Donor tree: %s\n' "$(read_lock '.ohosGoPatchDonor.tree')"
  printf 'Bootstrap: %s\n' "$("${BOOTSTRAP_GO}" version)"
  printf 'Bootstrap archive SHA-256: %s\n' "$(read_lock '.bootstrapGo.donor.archiveSha256')"
  printf 'Target compiler: %s\n' "${TARGET_CC}"
  "${TARGET_CC}" --version
  printf 'Target: openharmony/arm64\n'
  printf 'Started: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} | tee "${LOG_FILE}"

(
  cd "${DONOR_SOURCE}/src"
  GOENV=off \
  GOCACHE="${BUILD_DIR}/host-gocache" \
  GOROOT_BOOTSTRAP="${BOOTSTRAP_ROOT}" \
    ./make.bash
) 2>&1 | tee -a "${LOG_FILE}"

DONOR_GO="${DONOR_SOURCE}/bin/go"
donor_dist_list="$("${DONOR_GO}" tool dist list)"
if ! grep -Fx 'openharmony/arm64' <<<"${donor_dist_list}" >/dev/null; then
  printf 'error: built donor toolchain does not advertise openharmony/arm64\n' | tee -a "${LOG_FILE}" >&2
  exit 1
fi

(
  cd "${PROBE_DIR}"
  GOCACHE="${BUILD_DIR}/gocache" \
  GOTOOLCHAIN=local \
  GOOS=openharmony \
  GOARCH=arm64 \
  CGO_ENABLED=1 \
  CC="${TARGET_CC}" \
    "${DONOR_GO}" build \
      -buildmode=c-shared \
      -trimpath \
      -ldflags="-X main.targetOS=openharmony -X main.targetArchitecture=arm64 -X main.runtimeIndicator=runtime.IsOpenharmony=true -X main.buildCommit=${DONOR_COMMIT} -X main.patchManifestHash=donor-unported" \
      -o "${BUILD_DIR}/libohos_go_donor_probe.so" .
) 2>&1 | tee -a "${LOG_FILE}"

"${SCRIPT_DIR}/inspect-artifact.sh" \
  "${BUILD_DIR}/libohos_go_donor_probe.so" \
  "${BUILD_DIR}/artifact-inspection.log"

sha256_file "${DONOR_SOURCE}/bin/go" | tee "${BUILD_DIR}/go.sha256"
sha256_file "${BUILD_DIR}/libohos_go_donor_probe.so" | tee "${BUILD_DIR}/probe.sha256"
sha256_file "${BUILD_DIR}/libohos_go_donor_probe.h" | tee "${BUILD_DIR}/probe-header.sha256"
printf 'Donor toolchain and probe built under %s\n' "${BUILD_DIR}"
