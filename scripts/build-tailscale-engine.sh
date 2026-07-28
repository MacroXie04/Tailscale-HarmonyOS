#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MODULE_DIR="${REPO_ROOT}/engine/go/tailscale"
TAILSCALE_DIR="${REPO_ROOT}/third_party/tailscale"
UPSTREAM_LOCK="${REPO_ROOT}/UPSTREAM.lock.json"
TOOLCHAIN_LOCK="${REPO_ROOT}/TOOLCHAINS.lock.json"
PATCH_MANIFEST="${REPO_ROOT}/patches/tailscale/v1.98.9/series.json"
EXPORTS_MAP="${MODULE_DIR}/exports.map"

MODE="openharmony"
GO_BIN="${TAILSCALE_ENGINE_GO:-}"
NDK_ROOT="${OHOS_NDK_HOME:-}"
OUTPUT_DIR=""
TEMP_ROOT=""
PATCH_WORK_ROOT=""
SUBMODULE_HEAD_BEFORE=""
SUBMODULE_STATUS_BEFORE=""

usage() {
  cat <<'EOF'
Usage: scripts/build-tailscale-engine.sh [options]

Build and validate the real Tailscale Go engine without editing the pinned
Tailscale submodule.

Options:
  --mode host           Run unit and hermetic real-backend lifecycle tests.
  --mode openharmony    Build libts_tailscale.so for openharmony/arm64 (default).
  --go PATH             Go binary to use (or set TAILSCALE_ENGINE_GO).
  --ndk-root PATH       OpenHarmony native SDK root (or set OHOS_NDK_HOME).
  --output PATH         Output directory.
  -h, --help            Show this help.

The selected Go binary must report Go 1.26.5. The build is offline:
GOPROXY and GOSUMDB are disabled, and missing modules cause a failure.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      if [[ $# -lt 2 ]]; then
        printf 'error: --mode requires an argument\n' >&2
        exit 64
      fi
      MODE="$2"
      shift 2
      ;;
    --go)
      if [[ $# -lt 2 ]]; then
        printf 'error: --go requires an argument\n' >&2
        exit 64
      fi
      GO_BIN="$2"
      shift 2
      ;;
    --ndk-root)
      if [[ $# -lt 2 ]]; then
        printf 'error: --ndk-root requires an argument\n' >&2
        exit 64
      fi
      NDK_ROOT="$2"
      shift 2
      ;;
    --output)
      if [[ $# -lt 2 ]]; then
        printf 'error: --output requires an argument\n' >&2
        exit 64
      fi
      OUTPUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'error: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 64
      ;;
  esac
done

case "${MODE}" in
  host|openharmony)
    ;;
  *)
    printf 'error: unsupported mode %q (expected host or openharmony)\n' \
      "${MODE}" >&2
    exit 64
    ;;
esac

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf 'error: required command not found: %s\n' "$1" >&2
    exit 2
  fi
}

require_command awk
require_command cmp
require_command cp
require_command file
require_command git
require_command grep
require_command jq
require_command mktemp
require_command rm
require_command sed
require_command shasum
require_command sort
require_command tee
require_command tr
require_command wc

for required_file in \
  "${UPSTREAM_LOCK}" \
  "${TOOLCHAIN_LOCK}" \
  "${PATCH_MANIFEST}" \
  "${EXPORTS_MAP}" \
  "${MODULE_DIR}/go.mod" \
  "${MODULE_DIR}/go.sum"; do
  if [[ ! -f "${required_file}" ]]; then
    printf 'error: required file missing: %s\n' "${required_file}" >&2
    exit 2
  fi
done

EXPECTED_REPOSITORY="$(jq -er '.tailscaleCore.repository' "${UPSTREAM_LOCK}")"
EXPECTED_TAG="$(jq -er '.tailscaleCore.tag' "${UPSTREAM_LOCK}")"
EXPECTED_COMMIT="$(jq -er '.tailscaleCore.commit' "${UPSTREAM_LOCK}")"
EXPECTED_GO="$(jq -er '.tailscale.declaredGoVersion' "${TOOLCHAIN_LOCK}")"
SERIES_TAG="$(jq -er '.upstream.tag' "${PATCH_MANIFEST}")"
SERIES_COMMIT="$(jq -er '.upstream.commit' "${PATCH_MANIFEST}")"
EXPECTED_PATCHED_TREE="$(jq -er '.patchedTree' "${PATCH_MANIFEST}")"
PATCH_COUNT="$(jq -er '.patches | length' "${PATCH_MANIFEST}")"

if [[ "${SERIES_TAG}" != "${EXPECTED_TAG}" ||
      "${SERIES_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: patch series upstream does not match UPSTREAM.lock.json\n' >&2
  exit 2
fi
if [[ "${PATCH_COUNT}" -lt 1 ]]; then
  printf 'error: patch series is empty\n' >&2
  exit 2
fi
if [[ ! "${EXPECTED_COMMIT}" =~ ^[0-9a-f]{40}$ ||
      ! "${EXPECTED_PATCHED_TREE}" =~ ^[0-9a-f]{40}$ ]]; then
  printf 'error: lock or patch manifest contains an invalid Git object ID\n' >&2
  exit 2
fi

if [[ ! -e "${TAILSCALE_DIR}/.git" ]]; then
  printf 'error: pinned Tailscale submodule is not initialized\n' >&2
  exit 2
fi
EXPECTED_URL="https://github.com/${EXPECTED_REPOSITORY}.git"
ACTUAL_URL="$(git -C "${TAILSCALE_DIR}" remote get-url origin)"
if [[ "${ACTUAL_URL}" != "${EXPECTED_URL}" ]]; then
  printf 'error: Tailscale submodule remote is %s; lock requires %s\n' \
    "${ACTUAL_URL}" "${EXPECTED_URL}" >&2
  exit 2
fi
SUBMODULE_HEAD_BEFORE="$(git -C "${TAILSCALE_DIR}" rev-parse HEAD)"
if [[ "${SUBMODULE_HEAD_BEFORE}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: Tailscale submodule is %s; lock requires %s (%s)\n' \
    "${SUBMODULE_HEAD_BEFORE}" "${EXPECTED_COMMIT}" "${EXPECTED_TAG}" >&2
  exit 2
fi
GITLINK_COMMIT="$(git -C "${REPO_ROOT}" rev-parse HEAD:third_party/tailscale)"
if [[ "${GITLINK_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: repository gitlink is %s; lock requires %s\n' \
    "${GITLINK_COMMIT}" "${EXPECTED_COMMIT}" >&2
  exit 2
fi
TAG_COMMIT="$(git -C "${TAILSCALE_DIR}" rev-parse \
  "refs/tags/${EXPECTED_TAG}^{commit}")"
if [[ "${TAG_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: Tailscale tag %s resolves to %s; lock requires %s\n' \
    "${EXPECTED_TAG}" "${TAG_COMMIT}" "${EXPECTED_COMMIT}" >&2
  exit 2
fi
SUBMODULE_STATUS_BEFORE="$(
  git -C "${TAILSCALE_DIR}" status --porcelain=v1 --untracked-files=all
)"
if [[ -n "${SUBMODULE_STATUS_BEFORE}" ]]; then
  printf 'error: pinned Tailscale submodule contains local changes\n%s\n' \
    "${SUBMODULE_STATUS_BEFORE}" >&2
  exit 2
fi

verify_submodule_unchanged() {
  local current_head current_status
  current_head="$(git -C "${TAILSCALE_DIR}" rev-parse HEAD)"
  current_status="$(
    git -C "${TAILSCALE_DIR}" status --porcelain=v1 --untracked-files=all
  )"
  if [[ "${current_head}" != "${SUBMODULE_HEAD_BEFORE}" ||
        "${current_status}" != "${SUBMODULE_STATUS_BEFORE}" ]]; then
    printf 'error: build changed the pinned Tailscale submodule\n' >&2
    printf 'before: %s\n' "${SUBMODULE_HEAD_BEFORE}" >&2
    printf 'after:  %s\n' "${current_head}" >&2
    if [[ -n "${current_status}" ]]; then
      printf '%s\n' "${current_status}" >&2
    fi
    return 1
  fi
}

cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n "${SUBMODULE_HEAD_BEFORE}" ]] &&
     ! verify_submodule_unchanged; then
    status=1
  fi
  if [[ -n "${TEMP_ROOT}" && -d "${TEMP_ROOT}" ]]; then
    rm -rf -- "${TEMP_ROOT}"
  fi
  if [[ -n "${PATCH_WORK_ROOT}" && -d "${PATCH_WORK_ROOT}" ]]; then
    rm -rf -- "${PATCH_WORK_ROOT}"
  fi
  exit "${status}"
}
trap cleanup EXIT

MODULE_GO="$(awk '$1 == "go" { print $2; exit }' \
  "${TAILSCALE_DIR}/go.mod")"
ENGINE_GO="$(awk '$1 == "go" { print $2; exit }' "${MODULE_DIR}/go.mod")"
if [[ "${MODULE_GO}" != "${EXPECTED_GO}" ||
      "${ENGINE_GO}" != "${EXPECTED_GO}" ]]; then
  printf 'error: Go baseline mismatch (lock=%s, tailscale=%s, engine=%s)\n' \
    "${EXPECTED_GO}" "${MODULE_GO}" "${ENGINE_GO}" >&2
  exit 2
fi

if [[ -z "${GO_BIN}" ]]; then
  if [[ -x \
    "${REPO_ROOT}/.cache/toolchains/work/go1.26.5-ohos-p1/bin/go" ]]; then
    GO_BIN="${REPO_ROOT}/.cache/toolchains/work/go1.26.5-ohos-p1/bin/go"
  else
    GO_BIN="$(command -v go || true)"
  fi
fi
if [[ -z "${GO_BIN}" || ! -x "${GO_BIN}" ]]; then
  printf 'error: Go binary not found; pass --go PATH\n' >&2
  exit 2
fi
GO_BIN="$(cd "$(dirname "${GO_BIN}")" && pwd)/$(basename "${GO_BIN}")"
GO_VERSION="$("${GO_BIN}" env GOVERSION 2>/dev/null)" || {
  printf 'error: failed to query Go version from %s\n' "${GO_BIN}" >&2
  exit 2
}
case "${GO_VERSION}" in
  "go${EXPECTED_GO}"|"go${EXPECTED_GO}"-*)
    ;;
  *)
    printf 'error: engine requires Go %s; selected binary reports %s\n' \
      "${EXPECTED_GO}" "${GO_VERSION}" >&2
    exit 2
    ;;
esac

ENGINE_MOD_JSON="$("${GO_BIN}" mod edit -json "${MODULE_DIR}/go.mod")"
ENGINE_TAILSCALE_VERSION="$(
  jq -er '.Require[] | select(.Path == "tailscale.com") | .Version' \
    <<< "${ENGINE_MOD_JSON}"
)"
if [[ "${ENGINE_TAILSCALE_VERSION}" != "${EXPECTED_TAG}" ]]; then
  printf 'error: engine requires tailscale.com %s; expected %s\n' \
    "${ENGINE_TAILSCALE_VERSION}" "${EXPECTED_TAG}" >&2
  exit 2
fi
ENGINE_TAILSCALE_REPLACE="$(
  jq -er '.Replace[] | select(.Old.Path == "tailscale.com") | .New.Path' \
    <<< "${ENGINE_MOD_JSON}"
)"
if [[ "${ENGINE_TAILSCALE_REPLACE}" != "../../../third_party/tailscale" ]]; then
  printf 'error: engine Tailscale replacement is %s; expected pinned submodule\n' \
    "${ENGINE_TAILSCALE_REPLACE}" >&2
  exit 2
fi

if [[ -z "${OUTPUT_DIR}" ]]; then
  if [[ "${MODE}" == "host" ]]; then
    OUTPUT_DIR="${REPO_ROOT}/build/tailscale-engine/host"
  else
    OUTPUT_DIR="${REPO_ROOT}/build/tailscale-engine/openharmony-arm64"
  fi
elif [[ "${OUTPUT_DIR}" != /* ]]; then
  OUTPUT_DIR="${REPO_ROOT}/${OUTPUT_DIR}"
fi
mkdir -p "${OUTPUT_DIR}"

TMP_PARENT="${TMPDIR:-/tmp}"
if [[ ! -d "${TMP_PARENT}" ]]; then
  printf 'error: temporary directory root does not exist: %s\n' \
    "${TMP_PARENT}" >&2
  exit 2
fi
TEMP_ROOT="$(mktemp -d "${TMP_PARENT%/}/tailscale-engine.XXXXXX")"
PATCHED_MODFILE="${TEMP_ROOT}/tailscale-engine.mod"
PATCHED_SUMFILE="${TEMP_ROOT}/tailscale-engine.sum"
PATCH_WORK_CANDIDATE="${REPO_ROOT}/build/tailscale-engine/.patch-work/${EXPECTED_PATCHED_TREE}"
if [[ -e "${PATCH_WORK_CANDIDATE}" || -L "${PATCH_WORK_CANDIDATE}" ]]; then
  printf 'error: deterministic patch work directory already exists: %s\n' \
    "${PATCH_WORK_CANDIDATE}" >&2
  printf 'Remove this ignored build directory after confirming no build is active.\n' \
    >&2
  exit 2
fi
mkdir -p "${PATCH_WORK_CANDIDATE}"
PATCH_WORK_ROOT="${PATCH_WORK_CANDIDATE}"
PATCHED_TAILSCALE="${PATCH_WORK_ROOT}/tailscale"
PATCHED_REPLACE="../../../build/tailscale-engine/.patch-work/${EXPECTED_PATCHED_TREE}/tailscale"

git clone --quiet --no-hardlinks --no-checkout -- \
  "${TAILSCALE_DIR}" "${PATCHED_TAILSCALE}"
git -C "${PATCHED_TAILSCALE}" checkout --quiet --detach "${EXPECTED_COMMIT}"

while IFS=$'\t' read -r patch_file expected_sha; do
  if [[ -z "${patch_file}" || "${patch_file}" == */* ||
        "${patch_file}" == "." || "${patch_file}" == ".." ]]; then
    printf 'error: unsafe patch filename in manifest: %s\n' \
      "${patch_file}" >&2
    exit 2
  fi
  if [[ ! "${expected_sha}" =~ ^[0-9a-f]{64}$ ]]; then
    printf 'error: invalid SHA-256 for patch %s\n' "${patch_file}" >&2
    exit 2
  fi
  patch_path="${REPO_ROOT}/patches/tailscale/v1.98.9/${patch_file}"
  if [[ ! -f "${patch_path}" ]]; then
    printf 'error: patch missing: %s\n' "${patch_path}" >&2
    exit 2
  fi
  actual_sha="$(shasum -a 256 "${patch_path}" | awk '{print $1}')"
  if [[ "${actual_sha}" != "${expected_sha}" ]]; then
    printf 'error: patch hash mismatch for %s\n' "${patch_file}" >&2
    printf 'expected: %s\nactual:   %s\n' \
      "${expected_sha}" "${actual_sha}" >&2
    exit 2
  fi
  git -C "${PATCHED_TAILSCALE}" apply --check "${patch_path}"
  git -C "${PATCHED_TAILSCALE}" apply "${patch_path}"
  printf 'Applied %s (%s)\n' "${patch_file}" "${actual_sha}"
done < <(
  jq -er '.patches[] | [.file, .sha256] | @tsv' "${PATCH_MANIFEST}"
)

git -C "${PATCHED_TAILSCALE}" add -A
ACTUAL_PATCHED_TREE="$(git -C "${PATCHED_TAILSCALE}" write-tree)"
if [[ "${ACTUAL_PATCHED_TREE}" != "${EXPECTED_PATCHED_TREE}" ]]; then
  printf 'error: patched Tailscale tree mismatch\n' >&2
  printf 'expected: %s\nactual:   %s\n' \
    "${EXPECTED_PATCHED_TREE}" "${ACTUAL_PATCHED_TREE}" >&2
  exit 2
fi
printf 'Patched Tailscale tree: %s\n' "${ACTUAL_PATCHED_TREE}"

cp "${MODULE_DIR}/go.mod" "${PATCHED_MODFILE}"
cp "${MODULE_DIR}/go.sum" "${PATCHED_SUMFILE}"
(
  cd "${MODULE_DIR}"
  "${GO_BIN}" mod edit -modfile="${PATCHED_MODFILE}" \
    -dropreplace=tailscale.com
  "${GO_BIN}" mod edit -modfile="${PATCHED_MODFILE}" \
    "-replace=tailscale.com=${PATCHED_REPLACE}"
)

GOMODCACHE_DIR="${TAILSCALE_ENGINE_GOMODCACHE:-${REPO_ROOT}/build/tailscale-engine-gomodcache}"
if [[ ! -d "${GOMODCACHE_DIR}" ]]; then
  printf 'error: offline Go module cache is missing: %s\n' \
    "${GOMODCACHE_DIR}" >&2
  printf 'Populate it through the reviewed dependency bootstrap first.\n' >&2
  exit 2
fi
GOCACHE_DIR="${OUTPUT_DIR}/gocache"
mkdir -p "${GOCACHE_DIR}"

run_go() {
  env \
    GOENV=off \
    GOTOOLCHAIN=local \
    GOWORK=off \
    GOPROXY=off \
    GOSUMDB=off \
    GOMODCACHE="${GOMODCACHE_DIR}" \
    GOCACHE="${GOCACHE_DIR}" \
    "$@"
}

if [[ "${MODE}" == "host" ]]; then
  printf 'Running host unit tests against the unmodified pinned submodule...\n'
  (
    cd "${MODULE_DIR}"
    run_go "${GO_BIN}" test \
      -buildvcs=false \
      -mod=readonly \
      -timeout=90s \
      ./...
  )

  printf 'Running tagged real-backend lifecycle tests against patched source...\n'
  (
    cd "${MODULE_DIR}"
    run_go "${GO_BIN}" test \
      -buildvcs=false \
      -modfile="${PATCHED_MODFILE}" \
      -mod=readonly \
      -tags=tailscale_engine_host_test \
      -v \
      -timeout=90s \
      ./...
  )

  jq -n \
    --arg goVersion "${GO_VERSION}" \
    --arg upstreamTag "${EXPECTED_TAG}" \
    --arg upstreamCommit "${EXPECTED_COMMIT}" \
    --arg patchedTree "${ACTUAL_PATCHED_TREE}" \
    '{
      schemaVersion: 1,
      mode: "host-tests",
      goVersion: $goVersion,
      upstream: {
        tag: $upstreamTag,
        commit: $upstreamCommit,
        patchedTree: $patchedTree
      },
      result: "passed-or-explicit-sandbox-skip"
    }' > "${OUTPUT_DIR}/build-metadata.json"
  printf 'Host Tailscale engine tests passed: %s\n' "${OUTPUT_DIR}"
  exit 0
fi

DIST_LIST="$("${GO_BIN}" tool dist list)"
if ! grep -qx 'openharmony/arm64' <<< "${DIST_LIST}"; then
  printf 'error: selected Go toolchain does not support openharmony/arm64\n' >&2
  exit 2
fi
if [[ -z "${NDK_ROOT}" ]]; then
  STUDIO_HOME="${DEVECO_STUDIO_HOME:-/Applications/DevEco-Studio.app/Contents}"
  SDK_HOME="${DEVECO_SDK_HOME:-${STUDIO_HOME}/sdk}"
  NDK_ROOT="${SDK_HOME}/default/openharmony/native"
fi
TARGET_CC="${NDK_ROOT}/llvm/bin/aarch64-unknown-linux-ohos-clang"
TARGET_CXX="${NDK_ROOT}/llvm/bin/aarch64-unknown-linux-ohos-clang++"
TARGET_NM="${NDK_ROOT}/llvm/bin/llvm-nm"
TARGET_READELF="${NDK_ROOT}/llvm/bin/llvm-readelf"
if [[ ! -d "${NDK_ROOT}/sysroot" ||
      ! -x "${TARGET_CC}" ||
      ! -x "${TARGET_CXX}" ||
      ! -x "${TARGET_NM}" ||
      ! -x "${TARGET_READELF}" ]]; then
  printf 'error: OpenHarmony NDK compiler, tools, or sysroot missing under %s\n' \
    "${NDK_ROOT}" >&2
  exit 2
fi

BUILD_TAGS="$(jq -er '.requiredBuildTags | join(",")' "${PATCH_MANIFEST}")"
if [[ -z "${BUILD_TAGS}" ]]; then
  printf 'error: required OpenHarmony build tags are empty\n' >&2
  exit 2
fi
ARTIFACT="${OUTPUT_DIR}/libts_tailscale.so"
GENERATED_HEADER="${OUTPUT_DIR}/libts_tailscale.h"
BUILD_LOG="${OUTPUT_DIR}/build.log"

{
  printf 'Go: %s\n' "${GO_VERSION}"
  printf 'Target: openharmony/arm64\n'
  printf 'Tailscale: %s %s\n' "${EXPECTED_TAG}" "${EXPECTED_COMMIT}"
  printf 'Patched tree: %s\n' "${ACTUAL_PATCHED_TREE}"
  printf 'Build tags: %s\n' "${BUILD_TAGS}"
  "${TARGET_CC}" --version
} | tee "${BUILD_LOG}"

(
  cd "${MODULE_DIR}"
  run_go \
    GOOS=openharmony \
    GOARCH=arm64 \
    CGO_ENABLED=1 \
    CC="${TARGET_CC}" \
    CXX="${TARGET_CXX}" \
    "${GO_BIN}" build \
      -buildvcs=false \
      -modfile="${PATCHED_MODFILE}" \
      -mod=readonly \
      -buildmode=c-shared \
      -trimpath \
      -tags="${BUILD_TAGS}" \
      -ldflags="-buildid= -extldflags=-Wl,--version-script=${EXPORTS_MAP}" \
      -o "${ARTIFACT}" \
      .
) 2>&1 | tee -a "${BUILD_LOG}"

if [[ ! -f "${ARTIFACT}" || ! -f "${GENERATED_HEADER}" ]]; then
  printf 'error: Go did not produce the shared library and generated header\n' \
    >&2
  exit 2
fi
FILE_DESCRIPTION="$(file "${ARTIFACT}")"
if [[ "${FILE_DESCRIPTION}" != *"ELF 64-bit LSB shared object, ARM aarch64"* ]]; then
  printf 'error: unexpected engine artifact: %s\n' "${FILE_DESCRIPTION}" >&2
  exit 2
fi
ELF_HEADER="$("${TARGET_READELF}" -h "${ARTIFACT}")"
if [[ "${ELF_HEADER}" != *"Machine:"*"AArch64"* ]]; then
  printf 'error: ELF header does not report AArch64\n' >&2
  exit 2
fi

EXPECTED_SYMBOLS="${TEMP_ROOT}/expected-symbols.txt"
ACTUAL_SYMBOLS="${TEMP_ROOT}/actual-symbols.txt"
printf '%s\n' \
  ts_abi_version \
  ts_buffer_free \
  ts_engine_attach_tun \
  ts_engine_build_version \
  ts_engine_create \
  ts_engine_create_v2 \
  ts_engine_destroy \
  ts_engine_detach_tun \
  ts_engine_localapi \
  ts_engine_localapi_v1 \
  ts_engine_mode \
  ts_engine_network_changed \
  ts_engine_network_changed_v2 \
  ts_engine_set_platform_ready \
  ts_engine_set_tun_fd \
  ts_engine_start \
  ts_engine_stop \
  ts_engine_watch_notifications \
  ts_result_string > "${EXPECTED_SYMBOLS}"
sort -o "${EXPECTED_SYMBOLS}" "${EXPECTED_SYMBOLS}"
"${TARGET_NM}" -D --defined-only "${ARTIFACT}" |
  awk '{ print $3 }' |
  sed 's/@.*$//' |
  sed '/^$/d' |
  sort -u > "${ACTUAL_SYMBOLS}"
if ! cmp -s "${EXPECTED_SYMBOLS}" "${ACTUAL_SYMBOLS}"; then
  printf 'error: exported symbol set differs from the ABI allowlist\n' >&2
  printf 'Expected:\n' >&2
  sed 's/^/  /' "${EXPECTED_SYMBOLS}" >&2
  printf 'Actual:\n' >&2
  sed 's/^/  /' "${ACTUAL_SYMBOLS}" >&2
  exit 2
fi
if grep -q '_go' "${ACTUAL_SYMBOLS}"; then
  printf 'error: internal Go ABI helpers escaped the version script\n' >&2
  exit 2
fi

ARTIFACT_SHA256="$(shasum -a 256 "${ARTIFACT}" | awk '{print $1}')"
HEADER_SHA256="$(shasum -a 256 "${GENERATED_HEADER}" | awk '{print $1}')"
{
  printf '%s  libts_tailscale.so\n' "${ARTIFACT_SHA256}"
  printf '%s  libts_tailscale.h\n' "${HEADER_SHA256}"
} > "${OUTPUT_DIR}/SHA256SUMS"
jq -n \
  --arg goVersion "${GO_VERSION}" \
  --arg upstreamTag "${EXPECTED_TAG}" \
  --arg upstreamCommit "${EXPECTED_COMMIT}" \
  --arg patchedTree "${ACTUAL_PATCHED_TREE}" \
  --arg target "openharmony/arm64" \
  --arg tags "${BUILD_TAGS}" \
  --arg artifact "libts_tailscale.so" \
  --arg sha256 "${ARTIFACT_SHA256}" \
  '{
    schemaVersion: 1,
    goVersion: $goVersion,
    target: $target,
    upstream: {
      tag: $upstreamTag,
      commit: $upstreamCommit,
      patchedTree: $patchedTree
    },
    buildTags: ($tags | split(",")),
    artifact: {
      file: $artifact,
      sha256: $sha256,
      format: "ELF64",
      machine: "AArch64"
    }
  }' > "${OUTPUT_DIR}/build-metadata.json"

verify_submodule_unchanged
printf 'OpenHarmony Tailscale engine: %s\n' "${ARTIFACT}"
printf 'SHA-256: %s\n' "${ARTIFACT_SHA256}"
printf 'Exported ABI symbols: %s\n' \
  "$(wc -l < "${ACTUAL_SYMBOLS}" | tr -d ' ')"
