#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ARTIFACT="${OHOS_GO_PROBE_LIBRARY:-${REPO_ROOT}/build/go-runtime-probe/openharmony-arm64/libts_go_probe.so}"

if [[ "${1:-}" == "--build" ]]; then
  "${SCRIPT_DIR}/build-go-runtime-probe.sh"
elif [[ $# -ne 0 ]]; then
  printf 'usage: %s [--build]\n' "$0" >&2
  exit 64
fi
if [[ ! -f "${ARTIFACT}" ]]; then
  printf 'error: GoProbe artifact is missing: %s\n' "${ARTIFACT}" >&2
  printf 'Run %s/build-go-runtime-probe.sh first.\n' "${SCRIPT_DIR}" >&2
  exit 2
fi

"${SCRIPT_DIR}/inspect-go-shared-library.sh" "${ARTIFACT}"
ARTIFACT_SHA256="$(shasum -a 256 "${ARTIFACT}" | awk '{print $1}')"
printf 'Packaging GoProbe artifact SHA-256: %s\n' "${ARTIFACT_SHA256}"

TS_HARMONY_ENGINE_MODE=GoProbe \
TS_HARMONY_GO_PROBE_LIBRARY="${ARTIFACT}" \
TS_HARMONY_GO_PROBE_LIBRARY_SHA256="${ARTIFACT_SHA256}" \
  "${SCRIPT_DIR}/build-harmony.sh"
printf 'GoProbe HAP packaging and validation passed.\n'
