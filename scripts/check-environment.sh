#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_STUDIO_HOME="/Applications/DevEco-Studio.app/Contents"
STUDIO_HOME="${DEVECO_STUDIO_HOME:-${DEFAULT_STUDIO_HOME}}"
SDK_HOME="${DEVECO_SDK_HOME:-${STUDIO_HOME}/sdk}"
OPENHARMONY_SDK="${SDK_HOME}/default/openharmony"
HARMONY_SDK="${SDK_HOME}/default/hms"

print_command_version() {
  local label="$1"
  shift
  if command -v "$1" >/dev/null 2>&1; then
    printf '%s: ' "${label}"
    "$@" 2>&1 | head -n 1
  else
    printf '%s: not found\n' "${label}"
  fi
}

printf 'Repository: %s\n' "${REPO_ROOT}"
printf 'Host: %s %s\n' "$(uname -s)" "$(uname -m)"
if command -v sw_vers >/dev/null 2>&1; then
  printf 'Host version: %s\n' "$(sw_vers -productVersion)"
fi

print_command_version "Java" java -version
print_command_version "System Node" node --version
print_command_version "System npm" npm --version
print_command_version "System CMake" cmake --version
print_command_version "Go" go version
print_command_version "Git" git --version

printf 'DevEco Studio home: %s\n' "${STUDIO_HOME}"
if [[ -f "${STUDIO_HOME}/Info.plist" ]]; then
  if command -v plutil >/dev/null 2>&1; then
    printf 'DevEco Studio: %s\n' \
      "$(plutil -extract CFBundleGetInfoString raw "${STUDIO_HOME}/Info.plist" 2>/dev/null || true)"
  elif command -v defaults >/dev/null 2>&1; then
    printf 'DevEco Studio: %s\n' \
      "$(defaults read "${STUDIO_HOME}/Info" CFBundleGetInfoString 2>/dev/null || true)"
  fi
fi

printf 'SDK home: %s\n' "${SDK_HOME}"
if [[ -f "${OPENHARMONY_SDK}/ets/oh-uni-package.json" ]]; then
  if command -v jq >/dev/null 2>&1; then
    printf 'OpenHarmony ETS SDK: '
    jq -r '"API " + .apiVersion + ", version " + .version' \
      "${OPENHARMONY_SDK}/ets/oh-uni-package.json"
  else
    sed -n '1,30p' "${OPENHARMONY_SDK}/ets/oh-uni-package.json"
  fi
else
  printf 'OpenHarmony ETS SDK: not found\n'
fi

if [[ -x "${STUDIO_HOME}/tools/node/bin/node" ]]; then
  printf 'Bundled Node: %s\n' "$("${STUDIO_HOME}/tools/node/bin/node" --version)"
fi
if [[ -x "${STUDIO_HOME}/tools/ohpm/bin/ohpm" ]]; then
  printf 'OHPM: %s\n' "$("${STUDIO_HOME}/tools/ohpm/bin/ohpm" --version)"
fi
if [[ -x "${STUDIO_HOME}/tools/hvigor/bin/hvigorw" ]]; then
  printf 'Hvigor: '
  NODE_HOME="${STUDIO_HOME}/tools/node" \
    "${STUDIO_HOME}/tools/hvigor/bin/hvigorw" --version
fi

OHOS_CLANG="${OPENHARMONY_SDK}/native/llvm/bin/clang"
OHOS_CMAKE="${OPENHARMONY_SDK}/native/build-tools/cmake/bin/cmake"
OHOS_NINJA="${OPENHARMONY_SDK}/native/build-tools/cmake/bin/ninja"
OHOS_TOOLCHAIN="${OPENHARMONY_SDK}/native/build/cmake/ohos.toolchain.cmake"
BISHENG_CLANG="${HARMONY_SDK}/native/BiSheng/bin/clang"

printf 'OpenHarmony NDK: %s\n' "${OPENHARMONY_SDK}/native"
printf 'OpenHarmony CMake toolchain: %s\n' "${OHOS_TOOLCHAIN}"
if [[ -x "${OHOS_CLANG}" ]]; then
  printf 'OpenHarmony Clang: %s\n' "$("${OHOS_CLANG}" --version | head -n 1)"
else
  printf 'OpenHarmony Clang: not found\n'
fi
if [[ -x "${BISHENG_CLANG}" ]]; then
  printf 'HarmonyOS BiSheng: %s\n' "$("${BISHENG_CLANG}" --version | head -n 1)"
else
  printf 'HarmonyOS BiSheng: not found\n'
fi
if [[ -x "${OHOS_CMAKE}" ]]; then
  printf 'Bundled CMake: %s\n' "$("${OHOS_CMAKE}" --version | head -n 1)"
fi
if [[ -x "${OHOS_NINJA}" ]]; then
  printf 'Bundled Ninja: %s\n' "$("${OHOS_NINJA}" --version)"
fi

if command -v go >/dev/null 2>&1; then
  if go tool dist list | grep -Eq '(^|/)ohos($|/)'; then
    printf 'Go OHOS target: present\n'
  else
    printf 'Go OHOS target: absent\n'
  fi
fi

printf 'Git submodules:\n'
git -C "${REPO_ROOT}" submodule status || true

printf 'Connected devices:\n'
HDC="${SDK_HOME}/default/openharmony/toolchains/hdc"
if [[ -x "${HDC}" ]]; then
  "${HDC}" list targets 2>&1 || true
elif command -v hdc >/dev/null 2>&1; then
  hdc list targets 2>&1 || true
else
  printf 'hdc not found\n'
fi
