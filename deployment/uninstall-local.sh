#!/bin/zsh
# Removes what install-local.sh created: the daemon's folder and its System keychain key. Run with sudo,
# after turning the filter off and removing the daemon and extension from the app (or System Settings).
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run this with sudo." >&2; exit 1; }
# The names come from identities.json (next to this script), the one source generate.py and verify.py use too.
IDENTITIES="${0:A:h}/identities.json"
identity() { plutil -extract "$1" raw -o - "$IDENTITIES"; }
LABEL=$(identity launchd.label)
SERVICE=$(identity keychain.configurationService)
ACCOUNT=$(identity keychain.account)
DIR=$(identity paths.dataDirectory)
launchctl bootout "system/$LABEL" 2>/dev/null || true
security delete-generic-password -s "$SERVICE" -a "$ACCOUNT" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
[[ "$DIR" == /?* ]] || { echo "identities.json has no data directory." >&2; exit 1; }
rm -rf "$DIR"
echo "Removed the OpenConnection daemon data and key."
