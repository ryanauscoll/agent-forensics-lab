#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root inside the Ubuntu VM." >&2
  exit 1
fi
if [[ "$#" -ne 1 ]]; then
  echo "Usage: $0 RUN_ID" >&2
  exit 2
fi

RUN_ID="$1"
if [[ ! "${RUN_ID}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Invalid run ID." >&2
  exit 2
fi
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EVIDENCE_DIR="${PROJECT_ROOT}/evidence/${RUN_ID}"
PID_FILE="${EVIDENCE_DIR}/tcpdump.pid"
if [[ ! -f "${PID_FILE}" ]]; then
  echo "Missing capture PID: ${PID_FILE}" >&2
  exit 1
fi

TCPDUMP_PID="$(<"${PID_FILE}")"
if [[ "${TCPDUMP_PID}" =~ ^[0-9]+$ ]] && kill -0 "${TCPDUMP_PID}" 2>/dev/null; then
  kill -INT "${TCPDUMP_PID}"
  wait "${TCPDUMP_PID}" 2>/dev/null || true
else
  # tcpdump should still be running at this point. If it is not, it stopped
  # early (for example because of a wrong interface name), and the packet
  # capture for this run is missing or incomplete.
  echo "WARNING: tcpdump was not running; see ${EVIDENCE_DIR}/tcpdump.stderr.log" >&2
fi
date --iso-8601=ns --utc > "${EVIDENCE_DIR}/capture-stop-utc.txt"
ausearch -k agent_exec --format raw > "${EVIDENCE_DIR}/audit-agent-exec.log" || true
ausearch -k agent_workspace --format raw > "${EVIDENCE_DIR}/audit-workspace.log" || true
ausearch -k codex_state --format raw > "${EVIDENCE_DIR}/audit-codex-state.log" || true
ausearch -k claude_state --format raw > "${EVIDENCE_DIR}/audit-claude-state.log" || true
# journalctl cannot parse the nanosecond ISO 8601 start time (for example
# 2026-12-02T01:01:00,198846462+00:00), so convert it to a format it accepts.
# Rounding down to the whole second keeps slightly more log history, never
# less. The original precise start time stays in capture-start-utc.txt.
JOURNAL_SINCE="$(date --utc -d "$(cat "${EVIDENCE_DIR}/capture-start-utc.txt")" '+%Y-%m-%d %H:%M:%S UTC')"
if ! journalctl --since "${JOURNAL_SINCE}" > "${EVIDENCE_DIR}/journal.log"; then
  echo "WARNING: journalctl failed; ${EVIDENCE_DIR}/journal.log may be incomplete." >&2
fi

find "${EVIDENCE_DIR}" -type f ! -name 'SHA256SUMS' -print0 \
  | sort -z \
  | xargs -0 sha256sum > "${EVIDENCE_DIR}/SHA256SUMS"
echo "${EVIDENCE_DIR}"

