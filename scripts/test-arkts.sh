#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_STUDIO_HOME="/Applications/DevEco-Studio.app/Contents"
STUDIO_HOME="${DEVECO_STUDIO_HOME:-${DEFAULT_STUDIO_HOME}}"
SDK_HOME="${DEVECO_SDK_HOME:-${STUDIO_HOME}/sdk}"
HVIGORW="${HVIGORW:-${STUDIO_HOME}/tools/hvigor/bin/hvigorw}"
NODE_HOME_DEFAULT="${STUDIO_HOME}/tools/node"
MODE="${1:---compile}"

if [[ ! -x "${HVIGORW}" ]]; then
  printf 'error: hvigorw was not found at %s\n' "${HVIGORW}" >&2
  exit 1
fi

export DEVECO_SDK_HOME="${SDK_HOME}"
export NODE_HOME="${NODE_HOME:-${NODE_HOME_DEFAULT}}"

run_hvigor() {
  "${HVIGORW}" \
    --mode module \
    -p product=default \
    -p module=entry@default \
    -p buildMode=debug \
    "$@" \
    --no-daemon
}

cd "${REPO_ROOT}"
case "${MODE}" in
  --compile)
    printf 'Compiling ArkTS unit-test sources (assertions will not execute).\n'
    run_hvigor UnitTestBuild
    ;;
  --run)
    printf '%s\n' \
      'Running requires an interactive desktop/DevEco session with Previewer and WindowServer access.'
    run_hvigor test
    ;;
  *)
    printf 'usage: %s [--compile|--run]\n' "$0" >&2
    exit 64
    ;;
esac
