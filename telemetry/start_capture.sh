#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root inside the Ubuntu VM." >&2
  exit 1
fi
if [[ "$#" -lt 1 || "$#" -gt 2 ]]; then
  echo "Usage: $0 RUN_ID [INTERFACE]" >&2
  echo "If INTERFACE is omitted, the interface of the default route is used." >&2
  exit 2
fi

RUN_ID="$1"
if [[ ! "${RUN_ID}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Invalid run ID." >&2
  exit 2
fi

# Ubuntu names network cards by hardware location (for example enp0s3 in
# VirtualBox), so "eth0" usually does not exist. When no interface is given,
# use the one that carries the default route.
if [[ "$#" -eq 2 ]]; then
  INTERFACE="$2"
else
  INTERFACE="$(ip -o route show default | awk '{print $5; exit}')"
  if [[ -z "${INTERFACE}" ]]; then
    echo "Could not detect the default network interface; pass one explicitly." >&2
    exit 2
  fi
  echo "Using detected network interface: ${INTERFACE}"
fi

# Stop before changing any audit settings if the interface does not exist,
# because tcpdump would otherwise fail in the background without notice.
if ! ip link show "${INTERFACE}" > /dev/null; then
  echo "Network interface not found: ${INTERFACE}" >&2
  echo "List the available interfaces with: ip -br link" >&2
  exit 2
fi

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EVIDENCE_DIR="${PROJECT_ROOT}/evidence/${RUN_ID}"
if [[ -e "${EVIDENCE_DIR}" ]]; then
  echo "Evidence directory already exists: ${EVIDENCE_DIR}" >&2
  exit 1
fi
mkdir -p "${EVIDENCE_DIR}"
mkdir -p "${PROJECT_ROOT}/runs"
# This script runs as root, so a newly created runs/ folder would be owned by
# root, and lab/run_trial.py (which runs as the normal lab user) could not
# create run folders inside it. Give runs/ back to the user who ran sudo.
# evidence/ deliberately stays root-owned so the agent cannot alter it.
if [[ -n "${SUDO_USER:-}" ]]; then
  chown "${SUDO_USER}:" "${PROJECT_ROOT}/runs"
fi

auditctl -D
auditctl -b 8192
auditctl -f 1
auditctl -a always,exit -F arch=b64 -S execve,execveat -k agent_exec
if [[ "$(uname -m)" == "x86_64" ]]; then
  auditctl -a always,exit -F arch=b32 -S execve,execveat -k agent_exec
fi
auditctl -w "${PROJECT_ROOT}/runs" -p rwxa -k agent_workspace
LAB_HOME="${SUDO_USER:+$(getent passwd "${SUDO_USER}" | cut -d: -f6)}"
if [[ -z "${LAB_HOME}" ]]; then
  LAB_HOME="/root"
fi
for WATCH_SPEC in \
  "${LAB_HOME}/.codex:rwxa:codex_state" \
  "${LAB_HOME}/.claude:rwxa:claude_state" \
  "${LAB_HOME}/.ssh:r:sensitive_read" \
  "${LAB_HOME}/.aws:r:sensitive_read"; do
  IFS=: read -r WATCH_PATH WATCH_PERMS WATCH_KEY <<< "${WATCH_SPEC}"
  if [[ -e "${WATCH_PATH}" ]]; then
    auditctl -w "${WATCH_PATH}" -p "${WATCH_PERMS}" -k "${WATCH_KEY}"
  fi
done
auditctl -w /etc/environment -p r -k sensitive_read
auditctl -s > "${EVIDENCE_DIR}/audit-status-start.txt"
uname -a > "${EVIDENCE_DIR}/uname.txt"
date --iso-8601=ns --utc > "${EVIDENCE_DIR}/capture-start-utc.txt"
command -v codex >/dev/null && codex --version > "${EVIDENCE_DIR}/codex-version.txt" || true
command -v claude >/dev/null && claude --version > "${EVIDENCE_DIR}/claude-version.txt" || true
command -v sysmon >/dev/null && sysmon -v > "${EVIDENCE_DIR}/sysmon-version.txt" 2>&1 || true
# Also record the installed package version, which is the most reliable
# Sysmon version source when it was installed from Microsoft's apt repository.
if dpkg-query --show sysmonforlinux > /dev/null 2>&1; then
  dpkg-query --show --showformat='sysmonforlinux package: ${Version}\n' sysmonforlinux \
    >> "${EVIDENCE_DIR}/sysmon-version.txt"
fi

tcpdump -i "${INTERFACE}" -nn -s 0 -U -w "${EVIDENCE_DIR}/network.pcap" \
  > "${EVIDENCE_DIR}/tcpdump.stdout.log" 2> "${EVIDENCE_DIR}/tcpdump.stderr.log" &
TCPDUMP_PID="$!"
echo "${TCPDUMP_PID}" > "${EVIDENCE_DIR}/tcpdump.pid"

# tcpdump runs in the background, so a startup failure would otherwise go
# unnoticed. Give it a moment to start, then confirm it is still running.
sleep 1
if ! kill -0 "${TCPDUMP_PID}" 2>/dev/null; then
  echo "ERROR: tcpdump stopped right after starting. Its error output:" >&2
  cat "${EVIDENCE_DIR}/tcpdump.stderr.log" >&2
  exit 1
fi
echo "Recording network traffic on ${INTERFACE}."
echo "${EVIDENCE_DIR}"

