#!/usr/bin/env bash
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROBE_DIR="${REPO_ROOT}/engine/go/probe"
OUT_DIR="${REPO_ROOT}/build/go-probe"
GO_CACHE="${OUT_DIR}/gocache"
DEFAULT_STUDIO_HOME="/Applications/DevEco-Studio.app/Contents"
STUDIO_HOME="${DEVECO_STUDIO_HOME:-${DEFAULT_STUDIO_HOME}}"
SDK_HOME="${DEVECO_SDK_HOME:-${STUDIO_HOME}/sdk}"
NDK_ROOT="${SDK_HOME}/default/openharmony/native"
OHOS_CLANG="${NDK_ROOT}/llvm/bin/clang"
OHOS_READELF="${NDK_ROOT}/llvm/bin/llvm-readelf"
OHOS_NM="${NDK_ROOT}/llvm/bin/llvm-nm"
SYSROOT="${NDK_ROOT}/sysroot"
LOG_FILE="${OUT_DIR}/probe.log"

mkdir -p "${OUT_DIR}" "${GO_CACHE}"
: > "${LOG_FILE}"

record() {
  printf '%s\n' "$*" | tee -a "${LOG_FILE}"
}

record "Tailscale HarmonyOS Go runtime feasibility probe"
record "Timestamp: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
record "Host: $(uname -s) $(uname -m)"

if ! command -v go >/dev/null 2>&1; then
  record "BLOCKED: Go was not found."
  exit 2
fi
if [[ ! -x "${OHOS_CLANG}" ]]; then
  record "BLOCKED: OHOS Clang was not found at ${OHOS_CLANG}."
  exit 2
fi

record "Go: $(go version)"
record "OHOS Clang: $("${OHOS_CLANG}" --version | head -n 1)"
record "Target triple: aarch64-linux-ohos"
record "Sysroot: ${SYSROOT}"

if go tool dist list | grep -qx 'ohos/arm64'; then
  record "Native Go target ohos/arm64: present"
else
  record "Native Go target ohos/arm64: absent"
  record "Native target attempt:"
  (
    cd "${PROBE_DIR}"
    GOCACHE="${GO_CACHE}" GOTOOLCHAIN=local GOOS=ohos GOARCH=arm64 CGO_ENABLED=1 \
      go build -buildmode=c-shared -o "${OUT_DIR}/libts_go_probe_native.so" .
  ) >> "${LOG_FILE}" 2>&1
  NATIVE_STATUS=$?
  record "Native target exit status: ${NATIVE_STATUS}"
fi

record "Controlled experimental cross-link attempt follows."
record "This GOOS=linux attempt is never accepted as OHOS compatibility by itself."
(
  cd "${PROBE_DIR}"
  GOCACHE="${GO_CACHE}" \
  GOTOOLCHAIN=local \
  CGO_ENABLED=1 \
  GOOS=linux \
  GOARCH=arm64 \
  CC="${OHOS_CLANG} --target=aarch64-linux-ohos --sysroot=${SYSROOT}" \
  CXX="${NDK_ROOT}/llvm/bin/clang++ --target=aarch64-linux-ohos --sysroot=${SYSROOT}" \
  CGO_CFLAGS="--target=aarch64-linux-ohos --sysroot=${SYSROOT}" \
  CGO_LDFLAGS="--target=aarch64-linux-ohos --sysroot=${SYSROOT}" \
    go build -buildmode=c-shared -trimpath \
      -o "${OUT_DIR}/libts_go_probe_experimental.so" .
) >> "${LOG_FILE}" 2>&1
EXPERIMENTAL_STATUS=$?
record "Experimental build exit status: ${EXPERIMENTAL_STATUS}"

if [[ ${EXPERIMENTAL_STATUS} -eq 0 ]]; then
  file "${OUT_DIR}/libts_go_probe_experimental.so" | tee -a "${LOG_FILE}"
  if [[ -x "${OHOS_READELF}" ]]; then
    "${OHOS_READELF}" -h -l -d "${OUT_DIR}/libts_go_probe_experimental.so" \
      >> "${LOG_FILE}" 2>&1
  fi
  if [[ -x "${OHOS_NM}" ]]; then
    "${OHOS_NM}" -D --defined-only "${OUT_DIR}/libts_go_probe_experimental.so" \
      >> "${LOG_FILE}" 2>&1
  fi

  "${OHOS_CLANG}" \
    --target=aarch64-linux-ohos \
    --sysroot="${SYSROOT}" \
    -I"${OUT_DIR}" \
    "${PROBE_DIR}/tests/loader.c" \
    -ldl \
    -pthread \
    -o "${OUT_DIR}/ts_go_probe_loader" >> "${LOG_FILE}" 2>&1
  LOADER_STATUS=$?
  record "OHOS loader harness build exit status: ${LOADER_STATUS}"
else
  record "No experimental artifact was produced."
fi

record "Device/system-image load test: NOT RUN (no connected target or installed system image)."
record "Node-API-to-C-ABI invocation: NOT RUN on target."
record "TUN descriptor access from Go: NOT RUN on target."
record "Goroutine repeated-call/shutdown test: NOT RUN on target."
record "RESULT: BLOCKED. The installed Go toolchain has no OHOS target and target execution is unavailable."
exit 2
