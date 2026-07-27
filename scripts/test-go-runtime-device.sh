#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
HDC="${HDC:-${DEFAULT_HDC}}"
HAP="${OHOS_GO_PROBE_HAP:-}"

if [[ ! -x "${HDC}" ]]; then
  printf 'BLOCKED: hdc was not found at %s; set HDC to the SDK tool.\n' "${HDC}" >&2
  exit 2
fi

targets="$("${HDC}" list targets 2>&1)" || {
  printf 'BLOCKED: hdc list targets failed: %s\n' "${targets}" >&2
  exit 2
}
printf '%s\n' "${targets}"
connected_targets="$(printf '%s\n' "${targets}" |
  awk 'NF && $0 !~ /Empty|no targets|Connect server failed/ {count++} END {print count+0}')"
if [[ "${connected_targets}" -eq 0 ]]; then
  printf 'BLOCKED: no compatible HarmonyOS/OpenHarmony target is connected.\n' >&2
  exit 2
fi
if [[ "${1:-}" == "--discover" || -z "${HAP}" ]]; then
  printf 'Target discovery succeeded. Set OHOS_GO_PROBE_HAP to a signed GoProbe HAP '\
'and rerun with --install for the device harness.\n'
  exit 0
fi
if [[ "${1:-}" != "--install" || $# -ne 1 ]]; then
  printf 'usage: OHOS_GO_PROBE_HAP=/absolute/path/app.hap %s --install\n' "$0" >&2
  exit 64
fi
if [[ ! -f "${HAP}" ]]; then
  printf 'error: signed HAP not found: %s\n' "${HAP}" >&2
  exit 2
fi

"${HDC}" install -r "${HAP}"
"${HDC}" shell aa start \
  -a EntryAbility \
  -b com.macroxie04.tailscaleharmonyos
printf '%s\n' \
  'HAP installed and launched. Complete VPN authorization and the bounded UI stress cycles.' \
  'This script does not mark the runtime verified; record the in-app counters, lifecycle,' \
  'descriptor/thread deltas, and crash logs in docs/go-runtime-device-validation.md.'
