#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
HARNESS="${REPO_ROOT}/scripts/test-go-runtime-device.sh"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/p2-harness-test.XXXXXX")"
FAKE_HDC="${TEST_ROOT}/hdc"
GOOD_LOG="${TEST_ROOT}/good.hilog"
BAD_LOG="${TEST_ROOT}/bad.hilog"
UNSIGNED_HAP="${TEST_ROOT}/probe-unsigned.hap"

cleanup() {
  rm -rf -- "${TEST_ROOT}"
}
trap cleanup EXIT

fail() {
  printf 'test failure: %s\n' "$*" >&2
  exit 1
}

expect_status() {
  local expected="$1"
  local description="$2"
  shift 2
  local output=""
  local status=0
  set +e
  output="$("$@" 2>&1)"
  status=$?
  set -e
  if [[ "${status}" -ne "${expected}" ]]; then
    printf '%s\n' "${output}" >&2
    fail "${description}: got status ${status}; expected ${expected}"
  fi
  printf '%s\n' "${output}"
}

printf '%s\n' \
  '#!/usr/bin/env bash' \
  'set -euo pipefail' \
  'if [[ "$1 $2" == "list targets" ]]; then' \
  '  printf "%s\n" "${FAKE_TARGETS:-Connect server failed}"' \
  '  exit 0' \
  'fi' \
  'if [[ "$1" == "-t" && "$3 $4 $5" == "shell param get" ]]; then' \
  '  case "$6" in' \
  '    const.product.cpu.abilist) printf "  arm64-v8a  \r\n" ;;' \
  '    const.product.cpu.abi) printf "  arm64-v8a  \r\n" ;;' \
  '    const.ohos.apiversion) printf "  21  \r\n" ;;' \
  '    const.product.model) printf "  P2 Fake Target  \r\n" ;;' \
  '    const.ohos.fullname) printf "  HarmonyOS 6.0.0.112(SP3)  \r\n" ;;' \
  '    const.product.software.version) printf "  HarmonyOS 6.0.0.112(SP3)  \r\n" ;;' \
  '    *) exit 1 ;;' \
  '  esac' \
  '  exit 0' \
  'fi' \
  'exit 1' >"${FAKE_HDC}"
chmod +x "${FAKE_HDC}"

output="$(expect_status 2 "no-target discovery" \
  env HDC="${FAKE_HDC}" FAKE_TARGETS="Connect server failed" \
  "${HARNESS}" --discover)"
printf '%s\n' "${output}" |
  grep -F 'BLOCKED: no compatible HarmonyOS/OpenHarmony target is connected.' \
  >/dev/null || fail "no-target discovery did not fail closed"

output="$(expect_status 0 "single-target discovery" \
  env HDC="${FAKE_HDC}" FAKE_TARGETS="p2-target" \
  "${HARNESS}" --discover)"
printf '%s\n' "${output}" |
  grep -F 'Target ABI: arm64-v8a' >/dev/null ||
  fail "single-target discovery did not verify ARM64"

output="$(expect_status 2 "ambiguous-target discovery" \
  env HDC="${FAKE_HDC}" FAKE_TARGETS=$'first-target\nsecond-target' \
  "${HARNESS}" --discover)"
printf '%s\n' "${output}" |
  grep -F 'BLOCKED: multiple targets are connected' >/dev/null ||
  fail "ambiguous target selection did not fail closed"

output="$(expect_status 0 "explicit-target discovery" \
  env HDC="${FAKE_HDC}" HDC_TARGET="second-target" \
  FAKE_TARGETS=$'first-target\nsecond-target' \
  "${HARNESS}" --discover)"
printf '%s\n' "${output}" |
  grep -F 'Selected target: second-target' >/dev/null ||
  fail "HDC_TARGET did not select the exact connected target"

printf 'not a package\n' >"${UNSIGNED_HAP}"
output="$(expect_status 1 "unsigned-HAP preflight" \
  env HDC="${FAKE_HDC}" FAKE_TARGETS="p2-target" \
  OHOS_GO_PROBE_HAP="${UNSIGNED_HAP}" \
  "${HARNESS}" --preflight)"
printf '%s\n' "${output}" |
  grep -F 'an unsigned HAP cannot satisfy the P2 target gate' >/dev/null ||
  fail "unsigned HAP preflight did not fail closed"

{
  printf '%s\n' \
    'P2_RUNTIME_IDENTITY_PASS version=go1.26.5-ohos-p1 target=openharmony/arm64 indicator=runtime.IsOpenharmony=true' \
    'P2_TUN_READ_PASS packets=1 bytes=84 ipv4=1'
  cycle=1
  while [[ "${cycle}" -le 3 ]]; do
    printf 'P2_RUNTIME_STRESS_PASS cycle=%s calls=10002 goroutines_started=1002 goroutines_stopped=1000 gc_cycles=100\n' \
      "${cycle}"
    printf 'P2_STOP_STATS calls=10002 goroutines_started=1002 goroutines_stopped=1002 gc_cycles=100 packets=1 bytes=84 last_error=0\n'
    cycle=$(( cycle + 1 ))
  done
  printf '%s\n' 'P2_LIFECYCLE_PASS cycles=3'
} >"${GOOD_LOG}"

expect_status 0 "valid target log" \
  "${HARNESS}" --verify-log "${GOOD_LOG}" 3 >/dev/null

sed 's/calls=10002/calls=9999/g' "${GOOD_LOG}" >"${BAD_LOG}"
output="$(expect_status 1 "under-threshold target log" \
  "${HARNESS}" --verify-log "${BAD_LOG}" 3)"
printf '%s\n' "${output}" |
  grep -F 'stopped GoProbe resource snapshots failed' >/dev/null ||
  fail "under-threshold target log was not rejected"

printf 'P2 device harness host tests passed.\n'
