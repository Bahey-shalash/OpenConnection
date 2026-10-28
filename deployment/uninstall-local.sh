#!/bin/zsh
# Removes what install-local.sh created: the daemon's folder and its System keychain key. Run with sudo,
# after turning the filter off and removing the daemon and extension from the app (or System Settings).
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run this with sudo." >&2; exit 1; }
launchctl bootout system/local.openconnection.policy 2>/dev/null || true
security delete-generic-password -s local.openconnection.daemon.configuration -a master-v1 /Library/Keychains/System.keychain >/dev/null 2>&1 || true
rm -rf "/Library/Application Support/OpenConnection"
echo "Removed the OpenConnection daemon data and key."
