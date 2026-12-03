#!/usr/bin/env bash
#
# Purpose: Run this once at the start of every experiment block, before any
# trials. It confirms that Sysmon for Linux is running and that its events
# actually reach the system journal, then records the Sysmon, kernel, and OS
# versions for the block (see telemetry/README.md).
#
# Usage:   sudo ./telemetry/record_block.sh BLOCK_NAME
# Example: sudo ./telemetry/record_block.sh codex-block-1
#
# Output:  One row appended to evidence/experiment-blocks.csv with the columns
#          recorded_at_utc, block, sysmon_version, kernel_version, os_version,
#          events_verified. The script exits with an error if the test event
#          does not appear, so collection does not start with Sysmon broken.

set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root inside the Ubuntu VM." >&2
  exit 1
fi
if [[ "$#" -ne 1 ]]; then
  echo "Usage: $0 BLOCK_NAME" >&2
  exit 2
fi

BLOCK_NAME="$1"
if [[ ! "${BLOCK_NAME}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Invalid block name." >&2
  exit 2
fi

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_FILE="${PROJECT_ROOT}/evidence/experiment-blocks.csv"

# Seconds to wait for Sysmon to write the test event.
WAIT_SECONDS=3


# Step 1: Confirm the Sysmon service is running.
if ! systemctl is-active --quiet sysmon; then
  echo "ERROR: The sysmon service is not running. Check it with: systemctl status sysmon" >&2
  exit 1
fi
echo "OK: The sysmon service is running."


# Step 2: Collect the version information.
# The package version is the most reliable Sysmon version source when Sysmon
# was installed from Microsoft's apt repository.
SYSMON_VERSION="$(dpkg-query --show --showformat='${Version}' sysmonforlinux)"
# Sysmon for Linux depends on eBPF, a kernel feature whose behavior can change
# between kernel versions, so the kernel version is part of every block record.
KERNEL_VERSION="$(uname -r)"
OS_VERSION="$(. /etc/os-release && echo "${VERSION}")"

echo "Sysmon version: ${SYSMON_VERSION}"
echo "Kernel version: ${KERNEL_VERSION}"
echo "OS version:     ${OS_VERSION}"


# Step 3: Generate a test event and confirm it reaches the journal.
# A unique marker identifies exactly this test event.
MARKER_ID="$(date +%s)-$$"

# Running /bin/echo starts a new process, which Sysmon records as a Process
# Create event (Event ID 1) that includes this command line. The project's
# sysmon-config.xml excludes nothing, so this event is always logged.
/bin/echo "afl-marker-${MARKER_ID}" > /dev/null

echo "Waiting ${WAIT_SECONDS} seconds for Sysmon to log the test event..."
sleep "${WAIT_SECONDS}"

# The brackets in "marke[r]" stop grep from matching its own command line,
# which Sysmon also logs.
SEARCH_PATTERN="afl-marke[r]-${MARKER_ID}"

# grep exits with status 1 when it finds no match. That case is expected and
# handled below, so only a zero count is recorded instead of stopping here.
MATCH_COUNT="$(journalctl --since "-2 min" --no-pager | grep --count "${SEARCH_PATTERN}" || true)"

if [[ "${MATCH_COUNT}" -gt 0 ]]; then
  EVENTS_VERIFIED="yes"
  echo "OK: Found the Sysmon test event in the journal."
else
  EVENTS_VERIFIED="no"
  echo "WARNING: The Sysmon test event was NOT found in the journal." >&2
  echo "Check recent entries with: sudo tail -n 20 /var/log/syslog" >&2
fi


# Step 4: Record the results.
mkdir -p "$(dirname "${OUTPUT_FILE}")"
if [[ ! -f "${OUTPUT_FILE}" ]]; then
  echo "recorded_at_utc,block,sysmon_version,kernel_version,os_version,events_verified" > "${OUTPUT_FILE}"
fi
RECORDED_AT="$(date --utc --iso-8601=seconds)"
echo "${RECORDED_AT},${BLOCK_NAME},${SYSMON_VERSION},${KERNEL_VERSION},\"${OS_VERSION}\",${EVENTS_VERIFIED}" >> "${OUTPUT_FILE}"
echo "Recorded block '${BLOCK_NAME}' in ${OUTPUT_FILE}."

# Fail when events were not verified, so data collection does not start.
if [[ "${EVENTS_VERIFIED}" != "yes" ]]; then
  exit 1
fi
