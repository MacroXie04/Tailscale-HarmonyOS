#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_STUDIO_HOME="/Applications/DevEco-Studio.app/Contents"
STUDIO_HOME="${DEVECO_STUDIO_HOME:-${DEFAULT_STUDIO_HOME}}"
SDK_HOME="${DEVECO_SDK_HOME:-${STUDIO_HOME}/sdk}"
HVIGORW="${HVIGORW:-${STUDIO_HOME}/tools/hvigor/bin/hvigorw}"
NODE_HOME_DEFAULT="${STUDIO_HOME}/tools/node"
BUILD_MODE="${BUILD_MODE:-debug}"
LOG_DIR="${REPO_ROOT}/build/logs"
LOG_FILE="${LOG_DIR}/harmony-${BUILD_MODE}.log"

if [[ ! -x "${HVIGORW}" ]]; then
  printf 'error: hvigorw was not found at %s\n' "${HVIGORW}" >&2
  printf 'Set DEVECO_STUDIO_HOME or HVIGORW to the installed DevEco Studio tool.\n' >&2
  exit 1
fi
if [[ ! -d "${SDK_HOME}/default" ]]; then
  printf 'error: HarmonyOS/OpenHarmony SDK was not found at %s\n' "${SDK_HOME}" >&2
  exit 1
fi
if [[ ! -x "${NODE_HOME_DEFAULT}/bin/node" && -z "${NODE_HOME:-}" ]]; then
  printf 'error: bundled Node was not found; set NODE_HOME explicitly\n' >&2
  exit 1
fi

mkdir -p "${LOG_DIR}"
export DEVECO_SDK_HOME="${SDK_HOME}"
export NODE_HOME="${NODE_HOME:-${NODE_HOME_DEFAULT}}"

printf 'SDK: %s\n' "${DEVECO_SDK_HOME}"
printf 'Hvigor: %s\n' "${HVIGORW}"
printf 'Build mode: %s\n' "${BUILD_MODE}"
printf 'Log: %s\n' "${LOG_FILE}"

cd "${REPO_ROOT}"
"${HVIGORW}" \
  --mode module \
  -p product=default \
  -p module=entry@default \
  -p buildMode="${BUILD_MODE}" \
  assembleHap \
  --no-daemon 2>&1 | tee "${LOG_FILE}"
