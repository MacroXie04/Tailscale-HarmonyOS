#!/usr/bin/env bash
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROBE_DIR="${REPO_ROOT}/engine/go/tailscale_compile_probe"
TAILSCALE_DIR="${REPO_ROOT}/third_party/tailscale"
UPSTREAM_LOCK="${REPO_ROOT}/UPSTREAM.lock.json"
TOOLCHAIN_LOCK="${REPO_ROOT}/TOOLCHAINS.lock.json"

MODE="openharmony"
GO_BIN="${TAILSCALE_AUDIT_GO:-}"
NDK_ROOT="${OHOS_NDK_HOME:-}"
OUT_DIR=""
CONTINUE_AFTER_FAILURE=0

usage() {
  cat <<'EOF'
Usage: scripts/audit-tailscale-go-portability.sh [options]

Progressively compile the pinned Tailscale dependency closure without editing
the Tailscale submodule.

Options:
  --mode host           Compile for the Go toolchain's host OS and architecture.
  --mode openharmony    Compile for openharmony/arm64 (default; never falls back).
  --go PATH             Go binary to use (or set TAILSCALE_AUDIT_GO).
  --ndk-root PATH       OpenHarmony native SDK root (or set OHOS_NDK_HOME).
  --output PATH         Result directory (default: build/tailscale-portability-audit/MODE).
  --continue            Attempt later layers after a failure.
  -h, --help            Show this help.

The selected Go binary must report Go 1.26.5. A fork suffix such as
go1.26.5-ohos-p1 is accepted, but an older or newer language baseline is not.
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
      OUT_DIR="$2"
      shift 2
      ;;
    --continue)
      CONTINUE_AFTER_FAILURE=1
      shift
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
    printf 'error: unsupported mode %q (expected host or openharmony)\n' "${MODE}" >&2
    exit 64
    ;;
esac

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    printf 'error: required command not found: %s\n' "$1" >&2
    exit 2
  fi
}

require_command git
require_command jq
require_command awk
require_command grep
require_command mktemp

if [[ -z "${GO_BIN}" ]]; then
  if [[ "${MODE}" == "openharmony" &&
        -x "${REPO_ROOT}/.cache/toolchains/work/go1.26.5-ohos-p1/bin/go" ]]; then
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

EXPECTED_COMMIT="$(jq -er '.tailscaleCore.commit' "${UPSTREAM_LOCK}")" || exit 2
EXPECTED_TAG="$(jq -er '.tailscaleCore.tag' "${UPSTREAM_LOCK}")" || exit 2
EXPECTED_REPOSITORY="$(jq -er '.tailscaleCore.repository' "${UPSTREAM_LOCK}")" || exit 2
EXPECTED_GO="$(jq -er '.tailscale.declaredGoVersion' "${TOOLCHAIN_LOCK}")" || exit 2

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
ACTUAL_COMMIT="$(git -C "${TAILSCALE_DIR}" rev-parse HEAD)"
if [[ "${ACTUAL_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: Tailscale submodule is %s; lock requires %s (%s)\n' \
    "${ACTUAL_COMMIT}" "${EXPECTED_COMMIT}" "${EXPECTED_TAG}" >&2
  exit 2
fi
GITLINK_COMMIT="$(git -C "${REPO_ROOT}" rev-parse HEAD:third_party/tailscale)"
if [[ "${GITLINK_COMMIT}" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: repository gitlink is %s; lock requires %s\n' \
    "${GITLINK_COMMIT}" "${EXPECTED_COMMIT}" >&2
  exit 2
fi
SUBMODULE_STATUS_BEFORE="$(git -C "${TAILSCALE_DIR}" status --porcelain --untracked-files=all)"
if [[ -n "${SUBMODULE_STATUS_BEFORE}" ]]; then
  printf 'error: pinned Tailscale submodule contains local changes\n%s\n' \
    "${SUBMODULE_STATUS_BEFORE}" >&2
  exit 2
fi

MODULE_GO="$(awk '$1 == "go" { print $2; exit }' "${TAILSCALE_DIR}/go.mod")"
if [[ "${MODULE_GO}" != "${EXPECTED_GO}" ]]; then
  printf 'error: pinned Tailscale go.mod declares Go %s; lock requires %s\n' \
    "${MODULE_GO}" "${EXPECTED_GO}" >&2
  exit 2
fi
PROBE_GO="$(awk '$1 == "go" { print $2; exit }' "${PROBE_DIR}/go.mod")"
if [[ "${PROBE_GO}" != "${EXPECTED_GO}" ]]; then
  printf 'error: compile probe go.mod declares Go %s; expected %s\n' \
    "${PROBE_GO}" "${EXPECTED_GO}" >&2
  exit 2
fi
if ! grep -Eq '^require[[:space:]]+tailscale\.com[[:space:]]+v1\.98\.9$' \
    "${PROBE_DIR}/go.mod"; then
  printf 'error: compile probe must require tailscale.com v1.98.9\n' >&2
  exit 2
fi
if ! grep -Eq '^replace[[:space:]]+tailscale\.com[[:space:]]+=>[[:space:]]+\.\./\.\./\.\./third_party/tailscale$' \
    "${PROBE_DIR}/go.mod"; then
  printf 'error: compile probe must use the reviewed local Tailscale replacement\n' >&2
  exit 2
fi

GO_VERSION="$("${GO_BIN}" env GOVERSION 2>/dev/null)" || {
  printf 'error: failed to query Go version from %s\n' "${GO_BIN}" >&2
  exit 2
}
case "${GO_VERSION}" in
  "go${EXPECTED_GO}"|"go${EXPECTED_GO}"-*)
    ;;
  *)
    printf 'error: audit requires Go %s; selected binary reports %s\n' \
      "${EXPECTED_GO}" "${GO_VERSION}" >&2
    exit 2
    ;;
esac

if [[ "${MODE}" == "openharmony" ]]; then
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
  CC_BIN="${NDK_ROOT}/llvm/bin/aarch64-unknown-linux-ohos-clang"
  CXX_BIN="${NDK_ROOT}/llvm/bin/aarch64-unknown-linux-ohos-clang++"
  if [[ ! -x "${CC_BIN}" || ! -x "${CXX_BIN}" || ! -d "${NDK_ROOT}/sysroot" ]]; then
    printf 'error: OpenHarmony NDK compiler or sysroot missing under %s\n' \
      "${NDK_ROOT}" >&2
    exit 2
  fi
fi

if [[ -z "${OUT_DIR}" ]]; then
  OUT_DIR="${REPO_ROOT}/build/tailscale-portability-audit/${MODE}"
elif [[ "${OUT_DIR}" != /* ]]; then
  OUT_DIR="${REPO_ROOT}/${OUT_DIR}"
fi
mkdir -p "${OUT_DIR}" "${OUT_DIR}/logs" "${OUT_DIR}/bin" "${OUT_DIR}/gocache"
RESULTS_FILE="${OUT_DIR}/results.tsv"
SUMMARY_FILE="${OUT_DIR}/summary.log"
: > "${RESULTS_FILE}"
: > "${SUMMARY_FILE}"
printf 'layer\tdirect_package\tstatus\tfailure_category\tlog\n' > "${RESULTS_FILE}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tailscale-compile-probe.XXXXXX")"
cleanup() {
  case "${WORK_DIR}" in
    "${TMPDIR:-/tmp}"/tailscale-compile-probe.*)
      rm -rf "${WORK_DIR}"
      ;;
  esac
}
trap cleanup EXIT

cp "${TAILSCALE_DIR}/go.mod" "${WORK_DIR}/go.mod"
cp "${PROBE_DIR}"/*.go "${WORK_DIR}/"
cp "${TAILSCALE_DIR}/go.sum" "${WORK_DIR}/go.sum"
(
  cd "${WORK_DIR}"
  GOENV=off GOTOOLCHAIN=local "${GO_BIN}" mod edit \
    "-module=github.com/MacroXie04/Tailscale-HarmonyOS/engine/go/tailscale_compile_probe" \
    "-require=tailscale.com@v1.98.9" \
    "-replace=tailscale.com=${TAILSCALE_DIR}"
) || {
  printf 'error: failed to prepare isolated audit module\n' >&2
  exit 2
}

GOMODCACHE_PATH="${TAILSCALE_AUDIT_GOMODCACHE:-${OUT_DIR}/gomodcache}"
if [[ -z "${GOMODCACHE_PATH}" ]]; then
  printf 'error: module cache path is empty\n' >&2
  exit 2
fi
mkdir -p "${GOMODCACHE_PATH}"

LAYER_IDS=(
  "01-types-logging"
  "02-ipn"
  "03-netmon"
  "04-tstun"
  "05-wgengine"
  "06-magicsock"
  "07-ipnlocal"
)
LAYER_TAGS=(
  "tailscale_probe_layer01"
  "tailscale_probe_layer02"
  "tailscale_probe_layer03"
  "tailscale_probe_layer04"
  "tailscale_probe_layer05"
  "tailscale_probe_layer06"
  "tailscale_probe_layer07"
)
LAYER_PACKAGES=(
  "tailscale.com/{tailcfg,types/key,types/logger,types/netmap}"
  "tailscale.com/ipn"
  "tailscale.com/net/netmon"
  "tailscale.com/net/tstun"
  "tailscale.com/wgengine"
  "tailscale.com/wgengine/magicsock"
  "tailscale.com/ipn/ipnlocal"
)

classify_failure() {
  local log_file="$1"
  if grep -Eqi 'unsupported GOOS/GOARCH|unknown goos|does not support openharmony' "${log_file}"; then
    printf 'Toolchain defect'
  elif grep -Eqi 'operation not permitted|permission denied|no space left on device|read-only file system' "${log_file}"; then
    printf 'Filesystem incompatibility'
  elif grep -Eqi 'build constraints exclude all Go files|excluded by build constraints' "${log_file}"; then
    printf 'Unsupported GOOS constraint'
  elif grep -Eqi 'android-only|requires android|only supported on android' "${log_file}"; then
    printf 'Android-only implementation'
  elif grep -Eqi 'net/netmon|rtnetlink|netlink|network monitor' "${log_file}"; then
    printf 'Network monitor incompatibility'
  elif grep -Eqi 'wgengine/router|osrouter|route\\.go|routing' "${log_file}"; then
    printf 'Route configuration incompatibility'
  elif grep -Eqi 'dns manager|dns configuration|manager_linux\\.go' "${log_file}"; then
    printf 'DNS configuration incompatibility'
  elif grep -Eqi 'net/dns|resolver|resolv\\.conf|getaddrinfo' "${log_file}"; then
    printf 'Resolver incompatibility'
  elif grep -Eqi '(^|[^[:alnum:]_])cgo:|C compiler.*not found|clang: error|ld: error|linker command failed' "${log_file}"; then
    printf 'cgo incompatibility'
  elif grep -Eqi 'SO_MARK|SO_BINDTODEVICE|BINDTODEVICE|netns|syscall|unix\\.' "${log_file}"; then
    printf 'Linux-only syscall use'
  elif grep -Eqi 'no such file or directory|permission denied|/proc/|sysctl|inotify' "${log_file}"; then
    printf 'Filesystem incompatibility'
  elif grep -Eqi 'os/signal|signal:|SIG[A-Z]+|fork/exec|process' "${log_file}"; then
    printf 'Process or signal incompatibility'
  elif grep -Eqi 'undefined:|missing implementation|not implemented' "${log_file}"; then
    printf 'Missing OHOS implementation'
  elif grep -Eqi '# (github\\.com|golang\\.org|gvisor\\.dev|go4\\.org)/' "${log_file}"; then
    printf 'Third-party dependency defect'
  else
    printf 'Unknown'
  fi
}

{
  printf 'Tailscale Go portability compile audit\n'
  printf 'Timestamp: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  printf 'Mode: %s\n' "${MODE}"
  printf 'Go: %s\n' "$("${GO_BIN}" version)"
  printf 'Pinned source: %s %s at %s\n' \
    "${EXPECTED_REPOSITORY}" "${EXPECTED_TAG}" "${EXPECTED_COMMIT}"
  printf 'Pinned go.mod baseline: %s\n' "${MODULE_GO}"
  printf 'Local replacement: %s\n' "${TAILSCALE_DIR}"
  if [[ "${MODE}" == "openharmony" ]]; then
    printf 'Target: GOOS=openharmony GOARCH=arm64 CGO_ENABLED=1\n'
    printf 'C compiler: %s\n' "${CC_BIN}"
    "${CC_BIN}" --version | head -n 1
    printf 'Fallback: disabled\n'
  else
    printf 'Target: GOOS=%s GOARCH=%s CGO_ENABLED=0\n' \
      "$("${GO_BIN}" env GOHOSTOS)" "$("${GO_BIN}" env GOHOSTARCH)"
    printf 'Scope: host wiring check only; this is not OHOS evidence\n'
  fi
} | tee -a "${SUMMARY_FILE}"

FAILED=0
PRIOR_FAILED=0
for index in 0 1 2 3 4 5 6; do
  layer="${LAYER_IDS[${index}]}"
  tag="${LAYER_TAGS[${index}]}"
  direct_package="${LAYER_PACKAGES[${index}]}"
  log_file="${OUT_DIR}/logs/${layer}.log"
  binary="${OUT_DIR}/bin/${layer}"

  if [[ ${PRIOR_FAILED} -ne 0 && ${CONTINUE_AFTER_FAILURE} -eq 0 ]]; then
    rm -f "${binary}"
    printf 'Skipped because an earlier progressive layer failed.\n' > "${log_file}"
    printf '%s\t%s\tSKIPPED\t\t%s\n' \
      "${layer}" "${direct_package}" "${log_file}" >> "${RESULTS_FILE}"
    printf '%-20s SKIPPED (an earlier progressive layer failed)\n' "${layer}" | \
      tee -a "${SUMMARY_FILE}"
    continue
  fi
  rm -f "${binary}"

  build_env=(
    "GOENV=off"
    "GOTOOLCHAIN=local"
    "GOWORK=off"
    "GOFLAGS="
    "GOCACHE=${OUT_DIR}/gocache"
    "GOMODCACHE=${GOMODCACHE_PATH}"
  )
  if [[ "${MODE}" == "openharmony" ]]; then
    build_env+=(
      "GOOS=openharmony"
      "GOARCH=arm64"
      "CGO_ENABLED=1"
      "CC=${CC_BIN}"
      "CXX=${CXX_BIN}"
    )
  else
    build_env+=(
      "GOOS=$("${GO_BIN}" env GOHOSTOS)"
      "GOARCH=$("${GO_BIN}" env GOHOSTARCH)"
      "CGO_ENABLED=0"
    )
  fi

  {
    printf 'Layer: %s\n' "${layer}"
    printf 'Direct package boundary: %s\n' "${direct_package}"
    printf 'Cumulative build tag: %s\n' "${tag}"
    printf 'Command:'
    printf ' %q' env "${build_env[@]}" "${GO_BIN}" build \
      -mod=readonly -trimpath -tags "${tag}" -o "${binary}" .
    printf '\n'
  } > "${log_file}"

  if (
    cd "${WORK_DIR}"
    env "${build_env[@]}" "${GO_BIN}" build \
      -mod=readonly \
      -trimpath \
      -tags "${tag}" \
      -o "${binary}" \
      .
  ) >> "${log_file}" 2>&1; then
    printf '%s\t%s\tPASS\t\t%s\n' \
      "${layer}" "${direct_package}" "${log_file}" >> "${RESULTS_FILE}"
    printf '%-20s PASS\n' "${layer}" | tee -a "${SUMMARY_FILE}"
  else
    category="$(classify_failure "${log_file}")"
    printf '%s\t%s\tFAIL\t%s\t%s\n' \
      "${layer}" "${direct_package}" "${category}" "${log_file}" >> "${RESULTS_FILE}"
    printf '%-20s FAIL (%s; exact error in %s)\n' \
      "${layer}" "${category}" "${log_file}" | tee -a "${SUMMARY_FILE}"
    FAILED=1
    PRIOR_FAILED=1
  fi
done

SUBMODULE_STATUS_AFTER="$(git -C "${TAILSCALE_DIR}" status --porcelain --untracked-files=all)"
if [[ "${SUBMODULE_STATUS_AFTER}" != "${SUBMODULE_STATUS_BEFORE}" ||
      "$(git -C "${TAILSCALE_DIR}" rev-parse HEAD)" != "${EXPECTED_COMMIT}" ]]; then
  printf 'error: audit changed the pinned Tailscale submodule\n' | tee -a "${SUMMARY_FILE}" >&2
  exit 2
fi

if [[ ${FAILED} -ne 0 ]]; then
  printf 'RESULT: progressive compile audit found at least one blocker.\n' | \
    tee -a "${SUMMARY_FILE}"
  exit 1
fi

printf 'RESULT: all seven progressive layers compiled for %s.\n' "${MODE}" | \
  tee -a "${SUMMARY_FILE}"
if [[ "${MODE}" == "openharmony" ]]; then
  printf 'This is compile/link evidence only; it is not device runtime verification.\n' | \
    tee -a "${SUMMARY_FILE}"
fi
