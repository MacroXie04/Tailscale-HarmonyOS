#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

ARTIFACT="${1:-}"
LOG_FILE="${2:-${OUTPUT_ROOT}/artifact-inspection.log}"
if [[ -z "${ARTIFACT}" || ! -f "${ARTIFACT}" ]]; then
  printf 'usage: %s /path/to/library.so [log-file]\n' "$0" >&2
  exit 64
fi

NDK_ROOT="$(resolve_ndk_root)"
READELF="${NDK_ROOT}/llvm/bin/llvm-readelf"
READOBJ="${NDK_ROOT}/llvm/bin/llvm-readobj"
NM="${NDK_ROOT}/llvm/bin/llvm-nm"
OBJDUMP="${NDK_ROOT}/llvm/bin/llvm-objdump"
mkdir -p "$(dirname "${LOG_FILE}")"

{
  file "${ARTIFACT}"
  "${READELF}" -h -l -d -s -r "${ARTIFACT}"
  "${READOBJ}" --file-headers --program-headers --dynamic-table --needed-libs \
    --relocations --symbols "${ARTIFACT}"
  "${NM}" -D --defined-only "${ARTIFACT}"
  "${OBJDUMP}" -p "${ARTIFACT}"
} > "${LOG_FILE}" 2>&1

if ! file "${ARTIFACT}" | grep -E 'ELF 64-bit.*shared object' >/dev/null ||
   ! file "${ARTIFACT}" | grep -E 'ARM aarch64' >/dev/null; then
  printf 'error: artifact is not an AArch64 ELF shared object\n' >&2
  exit 1
fi
if ! "${READELF}" -h "${ARTIFACT}" | grep -E 'Type:[[:space:]]+DYN' >/dev/null; then
  printf 'error: artifact is not ELF DYN\n' >&2
  exit 1
fi
if ! "${READELF}" -S "${ARTIFACT}" | grep -F '.note.ohos.ident' >/dev/null; then
  printf 'error: artifact has no OHOS identity note\n' >&2
  exit 1
fi
if "${READELF}" -d "${ARTIFACT}" |
   grep -E 'lib(c|pthread|dl)\.so\.6|ld-linux|libstdc\+\+' >/dev/null; then
  printf 'error: artifact has an ordinary glibc or libstdc++ dependency\n' >&2
  exit 1
fi
if "${READELF}" -l "${ARTIFACT}" | grep -E 'GNU_STACK.*RWE' >/dev/null; then
  printf 'error: artifact requests an executable stack\n' >&2
  exit 1
fi
if "${READELF}" -d "${ARTIFACT}" | grep -F 'TEXTREL' >/dev/null; then
  printf 'error: artifact contains text relocations\n' >&2
  exit 1
fi

printf 'Artifact inspection passed: %s\n' "${ARTIFACT}"
printf 'Inspection log: %s\n' "${LOG_FILE}"
