#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ARTIFACT="${1:-${REPO_ROOT}/build/go-runtime-probe/openharmony-arm64/libts_go_probe.so}"
LOG_FILE="${2:-${REPO_ROOT}/build/go-runtime-probe/openharmony-arm64/artifact-inspection.log}"

exec "${REPO_ROOT}/toolchains/ohos-go/scripts/inspect-artifact.sh" \
  "${ARTIFACT}" "${LOG_FILE}"
