#!/bin/zsh
# Removes what the daemon created on its first start: its folder (rules, history, lists) and its System keychain keys, for a Mac
# where "Uninstall and Erase Everything" in the app is no longer possible. Run with sudo, after
# turning the filter off and removing the daemon and extension from the app (or System Settings). It asks first; --yes skips the question.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run this with sudo." >&2; exit 1; }
# The names come from identities.json (next to this script), the one source generate.py and verify.py use too.
IDENTITIES="${0:A:h}/identities.json"
identity() { plutil -extract "$1" raw -o - "$IDENTITIES"; }
LABEL=$(identity launchd.label)
SERVICE=$(identity keychain.configurationService)
ACCOUNT=$(identity keychain.account)
DIR=$(identity paths.dataDirectory)
# A real folder with this product's name and nothing else: never "/", never "/Library", never a link to somewhere else.
[[ "$DIR" == /Library/*/OpenConnection && ! -L "$DIR" ]] || { echo "Refusing to delete \"$DIR\"." >&2; exit 1; }
if [[ "${1:-}" != --yes ]]; then
  echo "This deletes every rule, the whole history and the key that opens them:"
  echo "  $DIR"
  echo "and an older version's list of places (destinations.csv) in your Library, if there is one."
  read -r "ANSWER?Type delete to go on: "
  [[ "$ANSWER" == delete ]] || { echo "Nothing was deleted."; exit 1; }
fi
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -rf "$DIR"
security delete-generic-password -s "$SERVICE" -a "$ACCOUNT" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
# The key of the DNS proxy's saved settings, which were in the same folder.
security delete-generic-password -s "$(identity keychain.dnsSavedSettingsService)" /Library/Keychains/System.keychain >/dev/null 2>&1 || true
echo "Removed the OpenConnection daemon data and key."
PLACES="$(eval echo "~${SUDO_USER:-root}")/Library/Application Support/OpenConnection"
if [[ -d "$PLACES" ]]; then
  echo "The app's own files are still in: $PLACES"
  # An older version's list of the places your apps connected to. Nothing writes it any more. Removed as the person who
  # owns the folder, so a link in it cannot make root delete something else.
  sudo -u "${SUDO_USER:-root}" rm -f "$PLACES/destinations.csv" "$PLACES/destinations.state.json"
fi
