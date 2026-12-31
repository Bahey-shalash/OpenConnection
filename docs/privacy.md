# Privacy

What OpenConnection keeps on your Mac, and every connection it makes itself. Both lists are meant to be complete. If you see something
that is not here, please [report it](../SECURITY.md).

## What leaves your Mac

No telemetry, no analytics, no account and no server of the developers. Nothing about your programs or rules is sent to
them. These are the connections the app, its service and its extensions make, or have your browser make:

| What | To whom | When | What goes along | How to switch it off |
| --- | --- | --- | --- | --- |
| DNS lookups your programs make, passed on by the DNS proxy | The server macOS already uses. With Encrypt lookups on (off at first), the server you chose and, if it is slow or fails, the backup | Whenever a program looks a name up, also for Run Test | The name asked for. Blocked names are answered on the Mac | Encrypt lookups off (Settings > DNS): lookups go where macOS would send them |
| Online lists | The server in each list's address. The suggested lists are on `raw.githubusercontent.com`, `small.oisd.nl`, `gitlab.com`, `phishing.army` and `pgl.yoyo.org` | When you add a list or leave "Block ads too" ticked in the welcome (retried until it works), when you ask, and every week unless you choose otherwise | The list's address, `User-Agent: OpenConnection-SubscriptionUpdater/1`, the last copy's ETag and date | Add none, or switch off or remove the list |
| Location database update | `download.db-ip.com` (DB-IP) | Off. Only with `geoUpdatesEnabled` set to `true` in the service's settings file: then when the installed month is old | The month in the address, `User-Agent: OpenConnection-GeoUpdater/1` | Leave it off. The map then uses the database the app was built with |
| Map pictures (MapKit) | Apple | While a map is on screen, also the small one on the Home page | Sent by macOS: the part of the world shown | No switch; keep the Home and map pages closed |
| Place search (Search for My Location) | Apple | When you press Search there | The text you typed | Do not use it |
| Look Up on VirusTotal | `virustotal.com`, opened in your browser | Only when you click it in a connection question | The program file's SHA-256 fingerprint. The file is not uploaded | Do not click it |
| Other web links (DB-IP, licences, credits, release notes) | That site, in your browser | Only when you click | What your browser sends | Do not click them |
| App updates | The feed and download address built into the app. The builds in this repository have none, so nothing is checked | When you check, and on the interval you set | `User-Agent: OpenConnectionUpdater/1` | Check for updates automatically off |

Every server also sees your IP address. With Encrypt lookups on, some names still go unencrypted to the network's own
server or the one you named: your exceptions, profiles that turn encryption off, names that exist only on your network,
and a Wi-Fi's login check.

## What it stores, and where

| What | Where | Who can read it |
| --- | --- | --- |
| Rules, settings, connection history, lists, saved DNS settings | `/Library/Application Support/OpenConnection` (written by the daemon) | root; the key is in the System keychain |
| Filter fail mode | `/Library/Application Support/OpenConnection/filter-fail-mode` | root |
| App configuration and backups | `~/Library/Application Support/OpenConnection` (`configuration.json`, `Backups/`) | you |
| Destination list | the background service's data (no file for you to read; an older `destinations.csv` is removed by Erase History) | root |
| Downloaded blocklist copies | the service's data folder | root |
