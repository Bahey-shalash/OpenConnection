#!/bin/zsh
# One-time admin setup for the OpenConnection policy daemon on this Mac. Run with sudo.
#
# 1. Checks that the installed daemon is signed by team XXXXXXXXXX.
# 2. Creates the data folder paths.dataDirectory of identities.json (root, 0700) and settings.json (root, 0600) from the app's template.
# 3. Creates the 32-byte configuration key in the System keychain (service keychain.configurationService and account
#    keychain.account of identities.json), readable only by the daemon binary. The key is never printed or written to a file.
# 4. Writes the first encrypted configuration: no rules, Silent Allow, so a fresh filter never makes connections wait.
# Re-running is safe: existing settings, key and configuration are kept.
set -euo pipefail
APP=/Applications/OpenConnection.app
DAEMON=$APP/Contents/Library/LaunchServices/openconnection-daemon
# The names come from identities.json (next to this script), the one source generate.py and verify.py use too.
IDENTITIES="${0:A:h}/identities.json"
identity() { plutil -extract "$1" raw -o - "$IDENTITIES"; }
DIR=$(identity paths.dataDirectory)
SERVICE=$(identity keychain.configurationService)
ACCOUNT=$(identity keychain.account)
TEAM=XXXXXXXXXX

[[ $EUID -eq 0 ]] || { echo "Run this with sudo." >&2; exit 1; }
codesign --verify --strict "$DAEMON"
codesign -dv "$DAEMON" 2>&1 | grep -q "TeamIdentifier=$TEAM" || { echo "Daemon is not signed by $TEAM." >&2; exit 1; }

install -d -o root -g wheel -m 0700 "$DIR"
if [[ ! -e "$DIR/settings.json" ]]; then
  install -o root -g wheel -m 0600 "$APP/Contents/Resources/DaemonSettings.template.json" "$DIR/settings.json"
  echo "Created $DIR/settings.json"
fi
"$DAEMON" --validate-settings "$DIR/settings.json"

if security find-generic-password -s "$SERVICE" -a "$ACCOUNT" /Library/Keychains/System.keychain >/dev/null 2>&1; then
  echo "Configuration key already present in the System keychain."
else
  # Fed to `security -i` on stdin so the key never appears in a process argument list.
  KEY=$(openssl rand -hex 32)
  print -r -- "add-generic-password -s $SERVICE -a $ACCOUNT -X $KEY -T $DAEMON /Library/Keychains/System.keychain" | security -i
  unset KEY
  echo "Created the configuration key in the System keychain."
fi

if [[ -e "$DIR/configuration.enc" ]]; then
  echo "Configuration already exists; kept."
else
  "$DAEMON" --initialize-configuration "$DIR/settings.json"
fi
echo "Done. Next: open OpenConnection and install the policy daemon and the network filter from its Install screen."
