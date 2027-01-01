# OpenConnection app

The SwiftUI app: the main window, the menu bar item, the connection alerts, the settings and the system page.

Layout:

- `Sources/OpenConnectionKit`: models and views. Testable; it has no `@main`.
- `Sources/OpenConnectionApp`: the `@main` entry point. It builds the live graph (`AppGraph.live`) once and passes in the clock, the file system and the system-extension factory.
- The XPC client to the service is the `AgentClient` product of `../policy-wire`, not part of this package.
- `Resources/Localizable.xcstrings`: all user-visible text (English source, German translation). `AppIcon.icon` is the app icon.

## Screens

| Screen | Where | Backed by |
|---|---|---|
| Rules window: All, Active, Recently Used, Recent Changes, Unapproved, Temporary, Denied; Rule Groups; Blocklists; Profiles | main window | `RuleStore`, `RuleQuery` |
| Rule editor: process, via, user, verdict, notify and sound, direction, remote (host, domain, IP, CIDR, local, multicast, Bonjour, list), ports, protocol, lifetime, profile, group, notes | inspector and New Rule sheet | `RuleDraft` (validation, round trip with `PolicyCore.Rule`) |
| Group, blocklist and profile headers: rename, activate, import and export, blocklist file import and refresh, profile modes and network triggers | main window | `RuleStore`, `BlocklistParser`, `RuleImporter`, `ProfileController` |
| Connection alert: who asks, which server, how often, Allow or Block, scope, lifetime, port and protocol details, queue, countdown | own window, Questions page | `AlertCoordinator`, `PromptSource` |
| Map: totals, traffic chart, grouping, range, filters, search, inspector, Hide | own window | `MonitorScreenModel`, `MonitorFeed`, `HistorySource` |
| Home, Apps, Blocking: whether the Mac is protected, what needs an answer, the choice per app, lists and own sites | main window | `HomeModel`, `AppsScreenModel`, `QuickControls` |
| Menu bar item and panel | `MenuBarExtra` and the "OpenConnection Panel" window | `HomeModel`, `QuickControls`, `TemporaryVerdicts` |
| Settings: General, Questions, History, Profiles, DNS, Security, Advanced | Settings scene | `AppSettings` |
| System: what is installed, connection to the service | main window | `SystemExtensionActivating` |
| Policy service (pin configuration), Try Your Rules | main window | `ServiceConnection`, `Simulation` |
| DNS encryption dashboard and log | windows opened from Settings > DNS | `DNSDashboardModel` |

## Where it keeps its files

- Saved state: `~/Library/Application Support/OpenConnection/configuration.json` (mode 0600). Backups made before a restore go to
  `Backups/` in the same folder.
- In a development build, `OPENCONNECTION_STATE_DIR` moves both folders, for tests and smoke runs.
- The rules, history and settings that the service enforces live with the service (see `../daemon-host/README.md`).

## With no window open

Protection is in the service and the extension. The app stays for the menu bar item, questions and notifications, and costs what those need (`BackgroundRest`):

- Three seconds after the last window closed, the pages' rows, charts, icons and views go. What was typed, picked and filtered stays. The list of places programs reached (History, Apps) goes too: it is read from the service again when a window opens.
- Six seconds after the closing (30 seconds after a question or another small window closed), if macOS still charges the app for 12 MB more than a fresh start, a new copy of the app takes its place (`RenewalPolicy`): only when nobody has touched the Mac for a second (for a minute after the menu bar panel or a question, whose item the person may be looking at) and nothing is under way (`AppGraph.hasUnfinishedWork`), once for each closing, and never again when the last change brought less than 8 MB. The new copy (`--take-over-from <process>`) waits until the old one has left before it shows a menu bar item or connects, and has no window. `renewal.json` (mode 0600, beside `configuration.json`) carries the pages' state and what was already notified, and no rules, since any program can write such a file; the new copy deletes it as it reads it. A question that arrives in between waits in the service for its 30 seconds and is fetched by the new copy.

## Service-backed mode

When the pinned service connects, `RuleStore` mirrors it and goes back to the local file when it disconnects. The local
configuration is kept aside and returns unchanged.

- **Reads and writes** go through `configuration`, `settings` and `updateConfiguration(expectedRevision:)` with queued
  operations. A conflict or rejection drops what is queued, reloads the service's state and shows the service's reason.
- **Push, with polling as the fallback.** `subscribeToChanges()` runs at connect; a hint re-reads only the named kinds. A
  gap in the sequence re-reads everything. Without push the app polls `configurationRevisions`.
- **Active profile** is chosen through `setActiveProfile`; a refusal puts the service's profile back and shows why.
- **Focus**: macOS runs `FocusFilter` (an App Intent in the app target, because Xcode reads its metadata there) when a Focus
  changes, and starts the app for it. `FocusFollower` hands the choice to the service and brings the held questions back as
  late ones. While the app is closed the service keeps the last Focus it was told about.
- **Alerts** answer through `respondWithRule`. Cancel appears when the service reports that the process ended
  (`processEnded`), and goes through `cancelPrompt`.
- **Monitor** reads `trafficConnections`, `trafficSeries`, `trafficOverview`, `hideConnections` and `ruleUsage`. Other
  users' connections are shown only to an administrator who has chosen "all users".
- **Allow and Block** differ in how they name a program (F42). Block names it by path and by its developer's signature, in two rules that lists
  show as one (`RulePair`). Allow names it by the signature alone, and by path where it has none or the service says that the filter could not
  check it. The service is asked that (`seenPrograms`) after a full poll of the monitor, when the overview brings a new revision.
- **Change protection** shows a changed code signature with the service's old and new identity and answers it through
  `resolveIdentityChange`. Remembered signatures can be removed (`removeCodeRequirement`).
- **Backups** (Settings > Advanced > Backup) export and restore the configuration. A restore asks for administrator
  authority, keeps a copy of the current configuration first and goes through the same revision-checked write as any edit.
- **Lists as files** (Settings > Advanced) opens a folder of blocklists with the format of `openconnection policy-file`,
  shows what would change, and applies exactly the change that was shown.

## Installing and removing the system parts

`ActivationModel` takes a factory that builds the real controller (`DeploymentController`, through `DeploymentActivator`)
on the user's first install, activate or remove request, never at launch. The factory is passed in only where
`DNSResolver` can be imported, which is the Xcode product built from `../deployment`. The SwiftPM build of the app has no
system extensions and shows `StubSystemExtensionActivator`.

## Updates

`PackageUpdater` wraps `UpdateController` from `../app-updater`. `UpdateEndpoint.builtIn` in `Sources/OpenConnectionKit/Models/Updates.swift` holds
the feed address, the public key and the allowed hosts. All three are empty in this repository, so Settings > Update says
"No update feed is configured for this build." and no update check runs.

## DNS settings

`DNSSettings` holds the resolver choice, the exceptions and the per-profile settings. An exception has a domain and an
optional profile (nil is all profiles), and a plain server address (blank is the system resolver). `problems(knownProfileIDs:)`
applies the same rules as the proxy before the settings are saved. Settings written by older builds still load.

## Demo and verification switches

Only development builds have them (`OPENCONNECTION_DEVELOPMENT`, see `../deployment/README.md`): SwiftPM builds, Debug builds and development-signed
builds. A distribution build reads no variable and has no demonstration content. The app reads them in one place, `DevelopmentSwitches`.

| Variable | Effect |
|---|---|
| `OPENCONNECTION_DEMO=1` | Loads synthetic rules, profiles, history and a DNS stream (`Sources/OpenConnectionKit/Models/DemoData.swift`). Made-up places only. |
| `OPENCONNECTION_OPEN_WINDOWS=monitor,controlcenter,settings,alert,dns-dashboard,dns-log` | Opens the named windows at launch. |
| `OPENCONNECTION_RENEW_AFTER=<seconds>` | A closed app considers a fresh start after this long instead of 300 seconds. |
| `OPENCONNECTION_START_SECTION`, `OPENCONNECTION_SETTINGS_PANE` | Opens a section or a settings pane at launch. |
| `OPENCONNECTION_SHOW_MAP=1`, `OPENCONNECTION_MAP_STYLE=plot` | Map on at launch; the plot style draws the same markers on plain axes. |
| `OPENCONNECTION_NO_TOUR=1`, `OPENCONNECTION_NO_NOTIFICATIONS=1` | Skip the welcome tour; no notifications. |

## Build and test

```bash
cd app
./build.sh                                  # builds build/OpenConnection.app (unsigned)
swift test                                  # OpenConnectionKitTests
```

`build.sh` puts the build products in `TMPDIR` unless `OPENCONNECTION_BUILD_DIR` names another folder. The signed
development build is made by `../deployment/build.py`.

## Not built yet

Clustering of nearby places on the map and the per-profile view of the DNS dashboard. Other open
items are listed in `../docs/standards/open-items.md`.
