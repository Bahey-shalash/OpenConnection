# openconnection: command line client

The command line tool for the OpenConnection policy service. It mirrors the command set of Little Snitch's `littlesnitch` tool, with its option names
where the meaning carries over, so that existing habits and scripts mostly work. Help text, output formats and the model file format are our own. The one
Little Snitch format it handles is the `.lsbackup` JSON backup (see [.lsbackup format](#lsbackup-format)).

The tool talks to the service **only** through `AgentClient` (`../policy-wire`, the code-pinned XPC client). It reads no configuration, key, settings or
traffic file. Types come from `PolicyCore` (`../policy-core`), `PolicyService` (`../policy-service`) and `PolicyWire` (`../policy-wire`). The argument
parser is local (`ArgumentParsing.swift`), so the package builds offline.

## Build, run, test

    cd cli
    swift build --scratch-path <scratch>/cli
    swift test  --scratch-path <scratch>/cli

    openconnection --service <mach name> --team <TEAMID> --bundle-id <id> [-u user] <command> ...
    openconnection --service <mach name> --code-hash <40 hex digits> <command> ...

The same values may come from `OPENCONNECTION_SERVICE`, `OPENCONNECTION_TEAM`, `OPENCONNECTION_BUNDLE_ID` and `OPENCONNECTION_CODE_HASH`. The tool that
is signed with the app ignores these variables and talks to the installed service unless a flag names another, also when it is started through a link or
from a copy. A pin is mandatory: without one the tool refuses to connect. `--timeout <s>` (default 10, at most 60) and `--user-service` (the per-user
instead of the privileged Mach service) are also global options.

Exit status: 0 success, 1 failure, 2 usage error, 3 not supported by this stack.

`-u/--user`: the service takes the user from the kernel, so only the caller's own user (name or ID) is accepted; any other user is an error.

## Command table

| Little Snitch command | Ours | Behaviour |
|---|---|---|
| `export-model [file]` | `export-model [-f] [--format model\|lsbackup] [--openconnection-extensions] [--strict] [file]` | A snapshot of rules, groups, profiles, active profile and settings as one JSON file (`OpenConnection.Model`, schema 1). The file is created with mode 0600 and not overwritten without `-f`. `--format lsbackup` writes Little Snitch's `.lsbackup` JSON instead, see [.lsbackup format](#lsbackup-format). |
| `restore-model [-lmpt] [file]` | `restore-model [-lmtn] [--format auto\|model\|lsbackup] [--expect-revision n] [--no-settings] [--strict] [--backup-current file] [file]` | Reads the file or standard input, validates it locally, then calls `replaceConfiguration` with the revision read just before (a concurrent writer makes it fail and nothing changes), then writes the settings under their own revision. `-l` lists owners, `-m "501 > 502"` remaps users and drops unmapped users' rules, a file without any rule for the calling user is pointed out, `-t` keeps Terminal access if on, `-n` is a dry run. What programs may do never comes from the file: the permissions in force stay, and a switch the file has on is not switched on. `--format auto` (default) recognises the format from the content. `-p` exits 3: our files and `.lsbackup` are plain JSON. Needs the permissions to change rules, change settings and reduce the protection. |
| `read-preference key...` | same (+`-j`) | Reads the service's settings object; dotted paths reach nested keys. Without `-j` a tab, a line break or another control character in a value is printed as `?`, as in every text output; `-j` gives the value as stored. |
| `write-preference [-r] key [value]` | same (+`-s` string) | The value is JSON if it parses, else a string; `settings.dnsProxy` is always text. A setting of the app takes only its own kind of value, any other key that has a value only another of the same kind, or `null`. Checked against the settings revision. |
| `list-preferences [-gu]` | same (+`-j`) | One machine-wide settings object: `-g` and no flag list everything, `-u` lists nothing. |
| `profile [-a name] [-d]` | same (+`-j`) | No option lists profiles (`*` = active). `-a` takes a name or ID, `-d` deactivates all, through `setActiveProfile`. |
| `rulegroup [-e name] [-d name]` | same (+`-j`, `--profile`) | No option lists groups and blocklists, with the profiles each is off in. `-e/-d` are repeatable and go in one `updateConfiguration`. Our own: `--profile <name>` switches a group off or on in that profile only, for example to let a work tool's telemetry through in Work. |
| `update-rule-groups [-a] [-t]` | same (+`-b`, `--force`) | Not equivalent: we have no factory groups for installed apps. Updates the active online lists through `updateSubscription`; `-a` selects ID or group starting with "apple", `-t` the rest, blocklists only with `-b`. Lists named as arguments (ID, or name or ID of their group) select exactly those. `--schedule manual\|weekly\|monthly` sets how often the selected lists are fetched instead of updating them (`setSubscriptionSchedule`). A host without a scheduler answers "unavailable". |
| `restrictions` | same (+`-j`) | Caller UID and session, how the service classifies this client (the command line, or a scripting host), what it is permitted now and until when, and the enforced settings. It never attempts a write; the writer list cannot be queried. |
| `log [-l -s -j ...]` | same | Prints the connection history (`history`): time, verdict, process, target, rule, bytes. Filters `--process --host --outcome --rule`. There is no framework or debug log, so `-a -f -d -p` are not offered. |
| `log-traffic [-b -e -s]` | same | See "log-traffic" below. |
| (none) | `accept-statistics-rollback [-y]` | Keeps restored statistics after the service found them older than it recorded (`acceptStatisticsRollback`). Administrator only. |
| (none) | `list-exception [-a name -l list [-p profile] [-u date] [-s]] [-r ID] [-j]` | Lets one name through the blocklists named with `-l`, in every profile or the ones named, until a date or until removed; `-s` adds the names below it. It takes only those lists' match away and allows nothing itself. Without options it lists the exceptions. It changes the lists, so it needs what `rulegroup` needs. |
| (none) | `explain <name or address> [-a app] [-i address] [-p port] [-u] [-j]` | Which rule or blocklist entry decides about a connection now, at the name lookup and at the connection, what would decide without it, the profile in force, exceptions with their end, and the `list-exception` command that lets the name through. A name blocked for what it points to (an alias) is explained from the last lookup a program made. Read only. |
| (none) | `propose-rule allow\|deny <name or address> [-a app] [-s] [-p port] [-t or -u] [-j]` | Suggests a rule (`proposeRule`). The service stores it switched off for the caller's own user, and the user allows or discards it in the app. It needs no permission. At most 20 suggestions wait; the same one again answers with the one that waits. |
| (none) | `new-activity [-l time] [-a app] [-u] [-v] [-j]` | Programs that talked to servers they had not talked to before (`trafficNewActivity`), each compared with its own past: unusual ones first with their servers, programs for which new servers are usual as numbers only. `-u` with `-a`: since that program's latest update. It reads the recorded history and changes nothing. |
| (none) | `policy-file <file> [-n name [-p profile]] [-d [-j]] [-a code [--allow-unblocking]] [-e [-l list]] [-v]` | A folder of plain blocklists with one JSON file, see "Policy files" below. |
| (none) | `erase-history [-yn] [--include-rule-usage] [-j]` | Deletes the recorded history of every user (connection rows, charts, destinations and the names they used) and cannot be undone: the service writes the empty history to disk before it answers. Nothing is deleted without `-y/--yes` (exit 2 says so); `-n/--dry-run` says what would go. The rule usage stays unless `--include-rule-usage`. The DNS log and the aliases that `explain` remembers go too; which name led to which address stays in memory for up to a day, because the rules for a site need it. Recording goes on. Needs an administrator (a configuration writer) and the permission to change settings. |
| `capture-traffic` | `capture-traffic` | **Not supported** (exit 3): there is no packet capture. Arguments are parsed so that scripts get a clear message. |
| `recrypt-config` | `recrypt-config` | `-p` names a key the service already holds, never a password. See below. |
| `debug-categories` | `debug-categories` | Lists the service's log categories and their levels; `-a`, `-d`, `-s` and `-f` change them in the running service. See below. |
| (none) | `rule [list\|add\|remove\|enable\|disable]` | The rules outside blocklists. `add allow\|deny\|ask <host, address, range or any>` with `--app`, `--subdomains`, `--port`, `--tcp/--udp`, `--for`, `--all-users`; the service checks the permissions. |
| (none) | `mode [ask\|allow\|deny]` | What happens when no rule matches; changes the active profile's mode while one is active. |
| (none) | `pause [time]`, `resume` | Protection off for a while (default 15 minutes, `--until-resumed` for no end) and on again, as the app's switch does it. |
| (none) | `status` | Says whether connections and names are checked right now (`-j` for JSON). |
| (none) | `dns-log` | The DNS proxy's recent queries and the dashboard metrics (`-m`). See below. |

## log-traffic

`-b` and `-e` read `trafficConnections` (`-e` means last seen before the time, applied by the CLI). `-s` polls and prints changed connections, newest
activity first. Without `-b` or `-s` it prints totals (`trafficOverview`). Extras: `--top` (`trafficTop`), `--geo` (`trafficGeoSummary`: connections per
place, or per country with `--group-by country`; the window is `-b` to now, by default the last hour), `--min-bytes`, `--limit`, filters and `-j`.

An option that a mode does not use is refused with exit 2, not ignored: `--top`, `--geo` and `--destinations` take only `--process` and `--outcome` as
filters (`--destinations` also `--host`). `--top` and `--geo` windows can be years long, up to the service's 1,000: it keeps data for good, and a `--geo`
window over the 3 days of connection rows reads the destination table.

`--destinations` (`trafficDestinations`) lists which program talked to which server, kept for good, newest first, one line per pair: last seen, program,
server, connections with allowed and denied, bytes, first seen, the latest rule and address. `-b` limits it to pairs last seen since then, `--limit`
(default 1000) is read in pages of 500, `-j` prints the rows. A pair has an outcome when one of its connections had it, and its counters are shown whole.

## .lsbackup format

`export-model --format lsbackup` and `restore-model` (format recognised automatically, or `--format lsbackup`) use the codec in `../policy-core`
(`LSBackup`; field tables in its README). This is Little Snitch's backup format, as far as it is known (build 8015). Our own model file stays the
lossless default; `.lsbackup` is for interchange.

**Export.** The service snapshot (`configuration` with blocklist rules, plus `settings`) goes through `LSBackup.export`. The settings object's top-level
keys become `globalDefaults`, with a copy of its `settings` under `openconnection-settings` (dates as seconds since 2001), which is where the app looks
for them; and the caller's user ID is listed in `users`. The file is created with mode 0600 (no overwrite without `-f`) or written to
standard output. Everything the format cannot hold is listed on standard error: rules left out, the profile operation mode and priority, the filter switch
and extra address lists, token-bound lifetimes. `--strict` refuses to write when anything would be lost. `--openconnection-extensions` adds
`x-openconnection*` keys that carry that state, so that a restore here is lossless (rule IDs included). The default file has only Little Snitch's keys.

**Restore.** The file is read through `LSBackup.import`, which validates the whole result with `Configuration.validate()` before the service is
contacted, then restored through the same `replaceConfiguration` call and revision check as a model file.

| Little Snitch `restore-model` option | Here |
|---|---|
| `--list` | `-l`: prints `"%6d: name full name (N rules)"` per user, as Little Snitch does, plus a line for rules of every user |
| `backupUID > localUID` map | `-m`: with a map, rules of users not in it are not restored; rules of every user are kept |
| `--preserve-terminal-access` | `-t`: if Terminal access is on now, it stays on |
| encryption key | `-p` exits 3: the JSON backup has no encryption. Little Snitch's encrypted `configuration*.xpl` and legacy files are refused with exit 3 and are not read |
| automatic copy of the current configuration | `--backup-current <file>` saves the current model (our own format, 0600, no overwrite) just before the write |

Also `--strict` (refuse when the file holds anything this stack cannot carry over), `-n` dry run and `--expect-revision`, as for model files. A file
written by a build other than 8015, or without a build number, is read and the difference is printed as a warning. Unknown keys, dropped fields and rules
left out are listed on standard error (the first 25 losses, then a count). The backup's `globalDefaults` are merged key by key over the current settings:
Little Snitch's setting names are not interpreted, and its file must not wipe our settings. `--no-settings` skips them. A file made by the app carries its settings under `openconnection-settings`: they replace `settings`, except the protection switches, the `security` section and the date of the last update check, which stay as they are. A service that has no `settings` yet gets none from a file that brings none. The text the DNS proxy runs with stays this Mac's too. An online list this Mac is subscribed to stays, with its rules, when the file does not have it. A filter switched off in the file's rules (`policy.filterEnabled`) is not carried over, with `--no-settings` too: it would leave every connection through while protection reads as on. The backup's default profile is
reported, not applied.

## Policy files

A policy file is a JSON file beside plain `.txt` blocklists. It can be edited by hand, kept in version control and copied to another Mac. Editing it changes
nothing: only `--apply` with the code that `--diff` printed does.

```json
{
  "schemaVersion": 1,
  "mode": "enforce",
  "profiles": { "home": ["ads"], "travel": ["ads", "social"] },
  "denyLists": [
    { "id": "ads", "path": "ads.txt", "format": "domain-subset-v1" },
    { "id": "social", "path": "lists/social.txt", "format": "hosts-v1" }
  ],
  "exceptions": [
    { "id": "login", "domain": "login.example.com", "lists": ["ads"], "profiles": ["home"], "expiresAt": "2030-01-31T10:00:00Z" }
  ]
}
```

- **Lists** hold what every blocklist here holds: names, hosts-file lines or `||name^`. A name covers everything below it. `format` is recorded; both forms
  are read in either.
- **Profiles** are found by ID, or by name (`My Work` is `my-work`). One that does not exist is created. A profile the file does not name keeps every list.
- **Exceptions** cover the exact name (`"includesSubdomains": true` adds what is below it), in the named profiles or, without `profiles`, in all.
- **Refused as a whole:** an unknown version or key, a duplicate key or ID, a reference to nothing, a date that does not exist, a path outside the folder
  or through a link, and a list that is missing or has no name in it.
- **Applying** is one change that happens as a whole. It needs the code of exactly this difference, so a file or list that changed after `--diff` is not
  applied, and `--allow-unblocking` when something blocked now would get through. The lists it replaces go to `previous/` beside the file, and the command
  that goes back is printed.
- **Allow rules win where they apply.** `--diff` names the listed names that an allow rule of yours covers too, with the rule (`alsoAllowedByRules` in
  `--json`). Such a rule may be limited to a program or a port, so the name is not certain to get through.
- `"mode": "preview"` can be checked and compared but not applied.
- **In the app:** Settings > Advanced > Lists as Files opens the same files with the same comparison, agreement and way back, and saves chosen lists as such
  a folder.

## recrypt-config, debug-categories, dns-log

- **`recrypt-config -p <new key identifier>`** calls the service's `recryptConfiguration` with the revision read just before (or `--expect-revision`). The
  argument is an **identifier of a key the host's key provider already holds**, never a password: the tool sends no key material and reads no configuration
  file. `-c` is accepted and ignored with a note (the service re-encrypts from the key it holds); `-n` checks and prints without calling; `-j` prints the
  `RecryptResult` (previous and new key, revision, stores rewritten). Administrator only; a wrong revision, an unknown key or a missing right come back as
  the service's errors (exit 1). File paths are not accepted (exit 2).
- **`debug-categories`** lists the service's categories with their levels (`logCategories`: policy, prompts, dns, filter, subscriptions, statistics, config,
  ipc; default level notice). `-a names` raises the named categories to `--level` (default debug), `-d names` returns them to notice, `-s names` makes
  exactly those detailed and resets the rest, `-f` resets all. A change prints the whole new state, `-j` prints JSON. Unknown names are refused with the
  known list (exit 2). The levels live in the running service and are not persisted.
- **`dns-log`** (no Little Snitch command does this): the DNS proxy's recent queries from the service's in-memory buffer (`dnsLog`), `-n` count, `-e`
  errors only, filters `--name --process --resolver --outcome --last --all-users`, `-j`; `-s` follows with the cursor (`afterSequence`) every `--interval`
  seconds (`--count` limits polls); `-m` prints the dashboard metrics (`dnsMetrics`: summary and resolver cards). Asking for the log switches recording on
  for about two minutes, so the first call on an idle system may be empty (it says so on standard error).

## Tests

`swift test --package-path cli` runs the tests in `Tests/OpenConnectionCLITests/`, one file per command group. Commands run against fakes (`CLIFakes.swift`
and `SampleConfigurationFakes.swift` implement `ServiceAPI`, which `ClientService` forwards to `AgentClient`), with synthetic flows and no daemon or
extension. `ClientServiceIntegrationTests` and `ServiceConnectorTests` cover the XPC path against a real service and need host IPC access.

## Limits

- `restrictions` cannot say whether a write will be allowed; only the service knows its writer list.
- `log`, `log-traffic` and `dns-log` show what the service recorded for the caller's own user, and for an administrator also for root and the service
  accounts; a line of theirs ends in `user=<id>`, and the JSON of `log` has a `user`. `->` is a connection that went out, to the server's port;
  `<- <address> on port <n>` is one that came in, on that port of this Mac.
- Stream modes poll every `--interval` seconds (default 2). The CLI does not subscribe to pushed changes.
