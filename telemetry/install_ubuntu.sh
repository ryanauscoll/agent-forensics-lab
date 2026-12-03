#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run this script as root inside the Ubuntu VM." >&2
  exit 1
fi

if [[ ! -f /etc/os-release ]] || ! grep -q '^ID=ubuntu' /etc/os-release; then
  echo "This installer supports Ubuntu only." >&2
  exit 1
fi

# VirtualBox's unattended install can leave the installer disc ("cdrom") in
# the package sources. Once the disc is removed, apt-get update fails, so stop
# early with instructions instead of a confusing apt error. The -s option only
# skips files that do not exist (Ubuntu 24.04 may have no sources.list), and
# "|| true" covers grep's normal "no match found" exit status.
CDROM_SOURCES="$(grep -lsE '^[^#]*cdrom' /etc/apt/sources.list /etc/apt/sources.list.d/* || true)"
if [[ -n "${CDROM_SOURCES}" ]]; then
  echo "The installer disc (cdrom) is still listed as a package source in:" >&2
  echo "${CDROM_SOURCES}" >&2
  echo "Comment out its line by adding '#' at the start, then run this script again." >&2
  exit 1
fi

apt-get update
# bubblewrap provides the sandbox that Codex uses for model-generated commands.
# Without it, Codex warns and falls back to its bundled copy.
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  auditd audispd-plugins jq python3 python3-venv python3-pip tcpdump rsyslog git bubblewrap

systemctl enable --now auditd rsyslog
echo "Base collectors installed. Install Sysmon for Linux separately from Microsoft's official repository."

