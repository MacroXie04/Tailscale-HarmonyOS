#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_STUDIO_HOME="/Applications/DevEco-Studio.app/Contents"
STUDIO_HOME="${DEVECO_STUDIO_HOME:-${DEFAULT_STUDIO_HOME}}"
DEFAULT_HDC="${STUDIO_HOME}/sdk/default/openharmony/toolchains/hdc"
HDC="${HDC:-${DEFAULT_HDC}}"
JAVA="${JAVA:-${STUDIO_HOME}/jbr/Contents/Home/bin/java}"
SIGN_TOOL_JAR="${HAP_SIGN_TOOL_JAR:-${STUDIO_HOME}/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar}"
READELF="${READELF:-${STUDIO_HOME}/sdk/default/openharmony/native/llvm/bin/llvm-readelf}"
HAP="${OHOS_GO_PROBE_HAP:-}"
TARGET_ID="${HDC_TARGET:-}"
LIFECYCLE_CYCLES="${P2_LIFECYCLE_CYCLES:-25}"
WAIT_SECONDS="${P2_WAIT_SECONDS:-420}"
BUNDLE_NAME="com.macroxie04.tailscaleharmonyos"
MODULE_NAME="entry"
ABILITY_NAME="EntryAbility"
HAP_BRIDGE_PATH="libs/arm64-v8a/libtailscale_harmony.so"
HAP_PROBE_PATH="libs/arm64-v8a/libts_go_probe.so"
MODE="${1:---discover}"

usage() {
  printf '%s\n' \
    "usage: $0 --discover" \
    "       OHOS_GO_PROBE_HAP=/absolute/path/signed.hap $0 --preflight" \
    "       OHOS_GO_PROBE_HAP=/absolute/path/signed.hap $0 --run" \
    "       $0 --verify-log /absolute/path/hilog.txt [expected-cycles]"
}

blocked() {
  printf 'BLOCKED: %s\n' "$*" >&2
  exit 2
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

require_host_tools() {
  if [[ ! -x "${HDC}" ]]; then
    blocked "hdc was not found at ${HDC}; set HDC to the SDK tool."
  fi
  command -v awk >/dev/null 2>&1 || fail "awk is required"
  command -v grep >/dev/null 2>&1 || fail "grep is required"
  command -v sed >/dev/null 2>&1 || fail "sed is required"
}

target_command() {
  "${HDC}" -t "${TARGET_ID}" "$@"
}

discover_target() {
  local targets=""
  local candidates=""
  local candidate_count=0

  if ! targets="$("${HDC}" list targets 2>&1)"; then
    blocked "hdc list targets failed: ${targets}"
  fi
  printf '%s\n' "${targets}"
  candidates="$(
    printf '%s\n' "${targets}" |
      awk '
        {
          line=$0
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
          lower=tolower(line)
          if (line != "" &&
              lower !~ /connect server failed/ &&
              lower !~ /(^|[^a-z])empty([^a-z]|$)/ &&
              lower !~ /no targets/) {
            print line
          }
        }'
  )"
  candidate_count="$(
    printf '%s\n' "${candidates}" |
      awk 'NF { count += 1 } END { print count + 0 }'
  )"
  if [[ "${candidate_count}" -eq 0 ]]; then
    blocked "no compatible HarmonyOS/OpenHarmony target is connected."
  fi

  if [[ -n "${TARGET_ID}" ]]; then
    if ! printf '%s\n' "${candidates}" |
       grep -Fx "${TARGET_ID}" >/dev/null; then
      blocked "HDC_TARGET does not name a connected target."
    fi
  elif [[ "${candidate_count}" -eq 1 ]]; then
    TARGET_ID="$(printf '%s\n' "${candidates}" | awk 'NF { print; exit }')"
  else
    blocked "multiple targets are connected; set HDC_TARGET explicitly."
  fi
}

read_target_parameter() {
  local name="$1"
  local value=""
  if ! value="$(target_command shell param get "${name}" 2>&1)"; then
    blocked "could not query target parameter ${name}: ${value}"
  fi
  printf '%s\n' "${value}" |
    tr -d '\r' |
    awk '
      NF { line=$0 }
      END {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
        print line
      }'
}

verify_target_identity() {
  local abi=""
  local api=""
  local model=""
  local os_version=""

  abi="$(read_target_parameter const.product.cpu.abilist)"
  if [[ -z "${abi}" ]]; then
    abi="$(read_target_parameter const.product.cpu.abi)"
  fi
  api="$(read_target_parameter const.ohos.apiversion)"
  model="$(read_target_parameter const.product.model)"
  os_version="$(read_target_parameter const.ohos.fullname)"
  if [[ -z "${os_version}" ]]; then
    os_version="$(read_target_parameter const.product.software.version)"
  fi

  if ! printf '%s\n' "${abi}" |
     grep -Eiq '(^|[,[:space:]])(arm64|aarch64)([^,[:space:]]*)?($|[,[:space:]])'; then
    blocked "target ABI is not ARM64: ${abi:-unknown}"
  fi
  if [[ ! "${api}" =~ ^[0-9]+$ ]] || [[ "${api}" -lt 21 ]]; then
    blocked "target API must be at least 21; got ${api:-unknown}."
  fi
  printf '%s\n' \
    "Selected target: ${TARGET_ID}" \
    "Target model: ${model:-unknown}" \
    "Target OS: ${os_version:-unknown}" \
    "Target API: ${api}" \
    "Target ABI: ${abi}"
}

verify_hap_signature() {
  local work_dir="$1"
  local cert_output="${work_dir}/certificate-chain.cer"
  local profile_output="${work_dir}/profile.p7b"
  local verify_log="${work_dir}/signature-verification.log"

  if [[ ! -x "${JAVA}" ]]; then
    fail "Java was not found at ${JAVA}"
  fi
  if [[ ! -f "${SIGN_TOOL_JAR}" ]]; then
    fail "hap-sign-tool.jar was not found at ${SIGN_TOOL_JAR}"
  fi
  if ! "${JAVA}" -jar "${SIGN_TOOL_JAR}" verify-app \
    -inFile "${HAP}" \
    -outCertChain "${cert_output}" \
    -outProfile "${profile_output}" >"${verify_log}" 2>&1; then
    fail "HAP signature verification failed; install a locally signed GoProbe HAP."
  fi
  if [[ ! -s "${cert_output}" || ! -s "${profile_output}" ]]; then
    fail "HAP signature verification did not produce a certificate chain and profile."
  fi
}

verify_hap_contents() {
  local work_dir="$1"
  local entries=""
  local bridge="${work_dir}/libtailscale_harmony.so"
  local header=""
  local dynamic=""

  if [[ -z "${HAP}" || "${HAP}" != /* ]]; then
    fail "OHOS_GO_PROBE_HAP must be an absolute path to a signed GoProbe HAP."
  fi
  if [[ ! -f "${HAP}" ]]; then
    fail "signed HAP was not found: ${HAP}"
  fi
  if [[ "$(basename "${HAP}")" == *-unsigned.hap ]]; then
    fail "an unsigned HAP cannot satisfy the P2 target gate."
  fi
  command -v unzip >/dev/null 2>&1 || fail "unzip is required"
  command -v shasum >/dev/null 2>&1 || fail "shasum is required"
  if [[ ! -x "${READELF}" ]]; then
    fail "llvm-readelf was not found at ${READELF}"
  fi

  entries="$(unzip -Z1 "${HAP}")"
  printf '%s\n' "${entries}" |
    grep -Fx "${HAP_BRIDGE_PATH}" >/dev/null ||
    fail "HAP does not contain ${HAP_BRIDGE_PATH}."
  printf '%s\n' "${entries}" |
    grep -Fx "${HAP_PROBE_PATH}" >/dev/null ||
    fail "HAP does not contain ${HAP_PROBE_PATH}; Stub fallback is forbidden."
  unzip -p "${HAP}" "${HAP_BRIDGE_PATH}" >"${bridge}"
  header="$("${READELF}" -h "${bridge}")"
  printf '%s\n' "${header}" |
    grep -Eq 'Class:[[:space:]]+ELF64' ||
    fail "packaged native bridge is not ELF64."
  printf '%s\n' "${header}" |
    grep -Eq 'Type:[[:space:]]+DYN' ||
    fail "packaged native bridge is not a shared object."
  printf '%s\n' "${header}" |
    grep -Eq 'Machine:[[:space:]]+AArch64' ||
    fail "packaged native bridge is not AArch64."
  dynamic="$("${READELF}" -d "${bridge}")"
  printf '%s\n' "${dynamic}" |
    grep -F 'Shared library: [libts_go_probe.so]' >/dev/null ||
    fail "native bridge does not require libts_go_probe.so."
  if printf '%s\n' "${dynamic}" |
     grep -E '\((RPATH|RUNPATH)\)' >/dev/null; then
    fail "packaged native bridge contains an RPATH or RUNPATH."
  fi
  verify_hap_signature "${work_dir}"
  printf '%s\n' \
    "Signed GoProbe HAP: ${HAP}" \
    "HAP SHA-256: $(shasum -a 256 "${HAP}" | awk '{print $1}')" \
    "Embedded GoProbe SHA-256: $(
      unzip -p "${HAP}" "${HAP_PROBE_PATH}" |
        shasum -a 256 |
        awk '{print $1}'
    )"
}

capture_hilog() {
  local output="$1"
  if ! target_command shell hilog -x >"${output}.tmp" 2>&1; then
    fail "could not capture target hilog."
  fi
  mv "${output}.tmp" "${output}"
}

wait_for_log() {
  local log_file="$1"
  local pattern="$2"
  local description="$3"
  local deadline=$(( $(date +%s) + WAIT_SECONDS ))

  while [[ "$(date +%s)" -lt "${deadline}" ]]; do
    capture_hilog "${log_file}"
    if grep -E "${pattern}" "${log_file}" >/dev/null; then
      return 0
    fi
    sleep 1
  done
  fail "timed out waiting for ${description}; see ${log_file}."
}

target_pid() {
  local output=""
  local count=0
  output="$(target_command shell pidof "${BUNDLE_NAME}" 2>&1)" ||
    fail "could not query the application pid."
  output="$(printf '%s\n' "${output}" | tr -d '\r' | awk 'NF')"
  count="$(printf '%s\n' "${output}" |
    awk '{ for (i=1; i<=NF; i++) count += 1 } END { print count + 0 }')"
  if [[ "${count}" -ne 1 ]]; then
    fail "expected one application process for resource sampling; got ${count}."
  fi
  printf '%s\n' "${output}" | awk '{ print $1 }'
}

numeric_directory_count() {
  local path="$1"
  local listing=""
  local count=0
  listing="$(target_command shell ls -1 "${path}" 2>&1)" ||
    fail "could not list ${path} on the target."
  if printf '%s\n' "${listing}" | grep -Eiv '^[0-9]+$' |
     grep -E '.' >/dev/null; then
    fail "target denied numeric resource inspection for ${path}."
  fi
  count="$(printf '%s\n' "${listing}" | awk '/^[0-9]+$/ { count += 1 } END { print count + 0 }')"
  if [[ "${count}" -le 0 ]]; then
    fail "target returned no inspectable resources for ${path}."
  fi
  printf '%s\n' "${count}"
}

sample_resources() {
  local cycle="$1"
  local csv="$2"
  local pid=""
  local fds=0
  local threads=0
  local status=""
  local rss=0

  pid="$(target_pid)"
  fds="$(numeric_directory_count "/proc/${pid}/fd")"
  threads="$(numeric_directory_count "/proc/${pid}/task")"
  status="$(target_command shell cat "/proc/${pid}/status" 2>&1)" ||
    fail "could not read /proc/${pid}/status."
  rss="$(printf '%s\n' "${status}" |
    awk '/^VmRSS:/ { print $2; found=1 } END { if (!found) print 0 }')"
  if [[ ! "${rss}" =~ ^[0-9]+$ ]] || [[ "${rss}" -le 0 ]]; then
    fail "target did not expose application resident memory."
  fi
  printf '%s,%s,%s,%s,%s\n' \
    "${cycle}" "${pid}" "${fds}" "${threads}" "${rss}" >>"${csv}"
}

verify_resource_samples() {
  local csv="$1"
  local expected="$2"
  local rows=0
  local baseline_fds=0
  local baseline_threads=0
  local final_fds=0
  local final_threads=0

  rows="$(awk 'NR > 1 { count += 1 } END { print count + 0 }' "${csv}")"
  if [[ "${rows}" -ne "${expected}" ]]; then
    fail "resource evidence has ${rows} samples; expected ${expected}."
  fi
  baseline_fds="$(awk -F, 'NR == 2 { print $3 }' "${csv}")"
  baseline_threads="$(awk -F, 'NR == 2 { print $4 }' "${csv}")"
  final_fds="$(awk -F, 'END { print $3 }' "${csv}")"
  final_threads="$(awk -F, 'END { print $4 }' "${csv}")"
  if [[ "${final_fds}" -gt "${baseline_fds}" ]]; then
    fail "file descriptors did not return to the warm stopped baseline."
  fi
  if [[ "${final_threads}" -gt $(( baseline_threads + 2 )) ]]; then
    fail "native threads exceeded the warm stopped baseline by more than two."
  fi
  if awk -F, '
      NR == 2 { previous=$3; increasing=1; next }
      NR > 2 && $3 <= previous { increasing=0 }
      NR > 2 { previous=$3 }
      END { exit increasing ? 0 : 1 }
    ' "${csv}"; then
    fail "file-descriptor samples grew monotonically across lifecycle cycles."
  fi
  if awk -F, '
      NR == 2 { first=$5; previous=$5; nondecreasing=1; next }
      NR > 2 && $5 < previous { nondecreasing=0 }
      NR > 2 { previous=$5; last=$5 }
      END { exit (nondecreasing && last-first > 4096) ? 0 : 1 }
    ' "${csv}"; then
    fail "resident memory grew monotonically by more than 4 MiB."
  fi
}

verify_log_file() {
  local log_file="$1"
  local expected_cycles="$2"
  local stress_count=0
  local stop_count=0

  [[ -f "${log_file}" ]] || fail "hilog evidence does not exist: ${log_file}"
  grep -E 'P2_RUNTIME_IDENTITY_PASS .*target=openharmony/arm64 .*indicator=runtime.IsOpenharmony=true' \
    "${log_file}" >/dev/null ||
    fail "runtime identity pass marker is missing."
  grep -E "P2_LIFECYCLE_PASS cycles=${expected_cycles}([^0-9]|$)" \
    "${log_file}" >/dev/null ||
    fail "lifecycle pass marker is missing."
  grep -E 'P2_TUN_READ_PASS packets=[1-9][0-9]* bytes=[1-9][0-9]* ipv4=[1-9][0-9]*' \
    "${log_file}" >/dev/null ||
    fail "real IPv4 TUN read marker is missing."
  stress_count="$(grep -Ec 'P2_RUNTIME_STRESS_PASS cycle=' "${log_file}" || true)"
  if [[ "${stress_count}" -lt "${expected_cycles}" ]]; then
    fail "only ${stress_count} runtime stress markers were recorded; expected ${expected_cycles}."
  fi
  stop_count="$(grep -Ec 'P2_STOP_STATS calls=' "${log_file}" || true)"
  if [[ "${stop_count}" -lt "${expected_cycles}" ]]; then
    fail "only ${stop_count} deterministic stop markers were recorded; expected ${expected_cycles}."
  fi
  if ! awk '
      /P2_STOP_STATS calls=/ {
        calls=started=stopped=gc=last=-1
        for (i=1; i<=NF; i++) {
          split($i, pair, "=")
          if (pair[1] == "calls") calls=pair[2]+0
          if (pair[1] == "goroutines_started") started=pair[2]+0
          if (pair[1] == "goroutines_stopped") stopped=pair[2]+0
          if (pair[1] == "gc_cycles") gc=pair[2]+0
          if (pair[1] == "last_error") last=pair[2]+0
        }
        seen += 1
        if (calls < 10002 || started < 1002 || started != stopped ||
            gc < 100 || last != 0) {
          bad += 1
        }
      }
      END { exit (seen > 0 && bad == 0) ? 0 : 1 }
    ' "${log_file}"; then
    fail "one or more stopped GoProbe resource snapshots failed the P2 thresholds."
  fi
  if grep -E 'P2_HARNESS_FAIL|P2_HARNESS_CLEANUP_FAIL' \
    "${log_file}" >/dev/null; then
    fail "the target harness recorded a failure."
  fi
  if grep -Ei \
    "(TailnetP0|TailnetGoProbe|${BUNDLE_NAME}).*(SIG(SEGV|ABRT|BUS)|fatal signal|runtime:.*fatal|linker.*error|TLS.*(fault|failure))" \
    "${log_file}" >/dev/null; then
    fail "target logs contain a loader, runtime, TLS, or fatal-signal failure."
  fi
}

start_harness_ability() {
  local cycles="$1"
  target_command shell aa start \
    -a "${ABILITY_NAME}" \
    -b "${BUNDLE_NAME}" \
    -m "${MODULE_NAME}" \
    --pb p2DeviceHarness true \
    --pi p2HarnessCycles "${cycles}"
}

run_background_foreground_cycles() {
  local log_file="$1"
  local cycle=0
  for cycle in 1 2 3 4 5; do
    target_command shell uitest uiInput keyEvent Home
    sleep 1
    target_command shell aa start \
      -a "${ABILITY_NAME}" \
      -b "${BUNDLE_NAME}" \
      -m "${MODULE_NAME}"
    sleep 1
  done
  capture_hilog "${log_file}"
  if [[ "$(grep -Ec 'EntryAbility background' "${log_file}" || true)" -lt 5 ||
        "$(grep -Ec 'EntryAbility foreground' "${log_file}" || true)" -lt 5 ]]; then
    fail "five background/foreground lifecycle callbacks were not recorded."
  fi
}

run_target_harness() {
  local work_dir=""
  local first_log=""
  local restart_log=""
  local resource_csv=""
  local cycle=0

  work_dir="$(
    mkdir -p "${REPO_ROOT}/build/p2-device-evidence"
    mktemp -d "${REPO_ROOT}/build/p2-device-evidence/run.XXXXXX"
  )"
  first_log="${work_dir}/target-first-process.hilog"
  restart_log="${work_dir}/target-restart-process.hilog"
  resource_csv="${work_dir}/resources.csv"
  printf 'cycle,pid,file_descriptors,native_threads,rss_kib\n' >"${resource_csv}"

  verify_hap_contents "${work_dir}"
  target_command install -r "${HAP}"
  target_command shell hilog -r >/dev/null
  printf '%s\n' \
    'Starting the automated P2 harness.' \
    'Accept the system VPN authorization prompt on the target if it appears.'
  start_harness_ability "${LIFECYCLE_CYCLES}"
  wait_for_log "${first_log}" \
    'P2_TUN_TRAFFIC_READY destination=198.18.0.2' \
    'the isolated TUN traffic window'

  target_command shell ping -c 1 -W 2 198.18.0.2 \
    >"${work_dir}/isolated-ping.txt" 2>&1 || true
  wait_for_log "${first_log}" \
    'P2_TUN_READ_PASS packets=[1-9][0-9]*' \
    'a real packet read from the isolated TUN'
  wait_for_log "${first_log}" \
    'P2_BACKGROUND_WINDOW_BEGIN' \
    'the background/foreground window'
  run_background_foreground_cycles "${first_log}"

  cycle=1
  while [[ "${cycle}" -le "${LIFECYCLE_CYCLES}" ]]; do
    wait_for_log "${first_log}" \
      "P2_CYCLE_PASS cycle=${cycle} total=${LIFECYCLE_CYCLES}([^0-9]|$)" \
      "P2 lifecycle cycle ${cycle}"
    sample_resources "${cycle}" "${resource_csv}"
    cycle=$(( cycle + 1 ))
  done
  wait_for_log "${first_log}" \
    "P2_LIFECYCLE_PASS cycles=${LIFECYCLE_CYCLES}([^0-9]|$)" \
    'the complete P2 lifecycle loop'
  verify_log_file "${first_log}" "${LIFECYCLE_CYCLES}"
  verify_resource_samples "${resource_csv}" "${LIFECYCLE_CYCLES}"

  target_command shell aa force-stop "${BUNDLE_NAME}"
  sleep 2
  if target_command shell pidof "${BUNDLE_NAME}" 2>/dev/null |
     grep -E '[0-9]' >/dev/null; then
    fail "application process remained alive after aa force-stop."
  fi
  target_command shell hilog -r >/dev/null
  start_harness_ability 1
  wait_for_log "${restart_log}" \
    'P2_TUN_TRAFFIC_READY destination=198.18.0.2' \
    'the process-restart TUN traffic window'
  target_command shell ping -c 1 -W 2 198.18.0.2 \
    >"${work_dir}/restart-isolated-ping.txt" 2>&1 || true
  wait_for_log "${restart_log}" \
    'P2_TUN_READ_PASS packets=[1-9][0-9]*' \
    'the process-restart TUN packet'
  wait_for_log "${restart_log}" \
    'P2_LIFECYCLE_PASS cycles=1([^0-9]|$)' \
    'the process-restart lifecycle pass'
  verify_log_file "${restart_log}" 1
  printf '%s\n' \
    "P2 target harness passed on ${TARGET_ID}." \
    "Evidence: ${work_dir}" \
    'This result remains target/build-specific and must be recorded in the device validation document.'
}

if [[ "${MODE}" == "--verify-log" ]]; then
  if [[ $# -lt 2 || $# -gt 3 ]]; then
    usage >&2
    exit 64
  fi
  if [[ ! "${3:-25}" =~ ^[0-9]+$ ||
        "${3:-25}" -lt 1 ||
        "${3:-25}" -gt 100 ]]; then
    fail "expected log cycle count must be an integer from 1 through 100."
  fi
  verify_log_file "$2" "${3:-25}"
  printf '%s\n' \
    'P2 hilog structure and thresholds passed.' \
    'A log-only check is not a substitute for target identity, HAP signature, or resource evidence.'
  exit 0
fi

if [[ $# -ne 1 ]]; then
  usage >&2
  exit 64
fi
if [[ ! "${LIFECYCLE_CYCLES}" =~ ^[0-9]+$ ||
      "${LIFECYCLE_CYCLES}" -lt 25 ||
      "${LIFECYCLE_CYCLES}" -gt 100 ]]; then
  fail "P2_LIFECYCLE_CYCLES must be an integer from 25 through 100."
fi
if [[ ! "${WAIT_SECONDS}" =~ ^[0-9]+$ ||
      "${WAIT_SECONDS}" -lt 30 ||
      "${WAIT_SECONDS}" -gt 1800 ]]; then
  fail "P2_WAIT_SECONDS must be an integer from 30 through 1800."
fi

require_host_tools
discover_target
verify_target_identity

case "${MODE}" in
  --discover)
    printf 'Target discovery passed; no runtime claim was made.\n'
    ;;
  --preflight)
    preflight_dir="$(mktemp -d "${TMPDIR:-/tmp}/tailscale-p2-preflight.XXXXXX")"
    trap 'rm -rf -- "${preflight_dir}"' EXIT
    verify_hap_contents "${preflight_dir}"
    printf 'Signed GoProbe HAP and target preflight passed; no runtime claim was made.\n'
    ;;
  --install|--run)
    run_target_harness
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac
