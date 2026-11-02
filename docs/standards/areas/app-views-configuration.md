# App views: configuration, rules and main window

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 38 findings below, 12 are closed,
> 26 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#cfg). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `app/Sources/OpenConnectionKit/Views/` files `SettingsView.swift`, `RulesView.swift`, `GroupViews.swift`,
`RuleEditorView.swift`, `Sections.swift`, `MainWindowView.swift`, `ToolViews.swift`, `WelcomeTourView.swift`,
`SubscriptionViews.swift`, `BackupViews.swift`. 10 files, 3,646 lines (3,646 source, 0 tests, 3,368 code lines).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Weak | Views scan disks, read signatures, fetch lists, decode file formats, build rules and re-derive rule status, and 22 call sites remember a follow-up `simulation.refresh()`. |
| O Open/closed | Mixed | Ten settings panes are hand-written rows, 11 `default:` arms over app enums hide new sidebar and section cases, and the tour is an `Int` page index, but `RuleQuery`, `RuleDraft` and the backup `page` enum are model-owned and extensible. |
| L Liskov substitution | Good | No protocols or subclasses here. Two identities come from `hashValue` or a built string (LSP-CFG-01). |
| I Interface segregation | Weak | 44 views take the whole `AppModel`, and the settings panes reach through it with 105 `store.settings.x.y` chains. `RuleEditorView` takes a `RuleStore` and is the good example. |
| D Dependency inversion | Weak | Views call `NSOpenPanel`, `NSSavePanel`, `FileManager`, `NSWorkspace`, `getuid()`, `model.fetcher`, `Bundle.main` and environment variables, and ship a sample-rules button and service-pin editor. |
| Clean code | Weak | 271 lines pass 160 characters (longest 526), 11 bodies pass 40 lines, 25 `String(describing: error)` messages reach users, and only 1 of 38 sampled strings is a catalogue key. |
| Tests | Weak | None of the 19 app test files names a type from these 10 files, and the logic that should leave them has no characterization test. |

## 1. Summary

- **A Skip or Finish on the welcome tour can switch the firewall to Silent Allow.** `finish()` writes `mode` into
  `model.operationMode` whenever the page index is 2 or more, and `mode` starts as `.silentAllow` whatever the current
  mode is ([`WelcomeTourView.swift:29`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L29),
  [`WelcomeTourView.swift:66-67`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L66)).
  Settings has a "Show Welcome Tour…" button, so a user in Silent Deny who looks at the tour again ends in Silent Allow
  (BUG-CFG-01).
- **Views do service work.** `InstalledAppsSheet` scans `/Applications`, reads code signatures, pre-ticks every signed app
  and builds the allow rules ([`SettingsView.swift:953-983`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L953)).
  `BlocklistInspector.update()` and `NewBlocklistSheet.add()` each choose between the service and a local fetch, download
  through `model.fetcher`, import and write group metadata
  ([`GroupViews.swift:204-221`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L204),
  [`GroupViews.swift:367-384`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L367)).
- **Two whole-configuration restore paths have different guards.** The wizard asks for an administrator and keeps a copy.
  "Import App State (JSON)…" calls `RuleStore.importBackup` straight from the view, and that method has no
  `guardEditing()` ([`SettingsView.swift:860-864`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L860),
  [`RuleStore.swift:408-417`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L408)). It replaces rules and
  settings while "Allow rule editing" is off (BUG-CFG-02).
- **The view re-derives what the store already decides.** `inactiveReasons` lists why a rule is inactive but misses the
  "group switched off in the active profile" case that `RuleStore.isActive` handles, so the editor can print
  "Inactive because ." (BUG-CFG-03). `RuleOwnerKind.of`, `RuleOwnerInfo` and `RuleProcessKind.of` classify rules by
  `getuid()` and path prefixes inside views.
- **Follow-up calls are remembered by hand.** `model.simulation.refresh()` appears 22 times in these files and is missing
  at about ten mutation sites (rule context menu, multi-select inspector, subscription updates). Each call also re-records
  rule use and can re-queue alerts inside `Simulation.refresh()` (SRP-CFG-09).
- **Settings are not tables.** Ten panes hold 16 `CheckRow`, 24 `CheckBlock`, 25 `SettingsRow` and 23 `Picker` written one
  by one, the pane list exists three times, and every pane hard-codes its window height
  ([`SettingsView.swift:11-24`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L11)).
- **`default:` hides new cases.** `RulesView.swift` has 8 over `RuleSidebarItem` (197, 204, 308, 326, 478, 494, 503, 533)
  and `MainWindowView.swift` has 2 over `MainSelection`. The default of `headerAction` would offer "New Rule" on any new
  list kind.
- **Size and style limits are exceeded everywhere.** 271 lines are over 160 characters (`ToolViews.swift:141` has 526),
  `SettingsView.swift` is the largest file in the repo at 921 code lines, `RulesContentView` is 383 code lines with 16
  stored properties, and 11 bodies pass 40 lines.
- **Design tokens and text are partial.** `Theme` has 8 tokens. These files still carry about 89 padding literals, 106
  frame literals, 33 corner radii of 9 distinct values and 16 `.font(.system(size:))`. Strings use both `tr(...)` and
  SwiftUI literal keys, and many built strings never reach the catalogue.
- **Errors are shown as Swift debug text.** `String(describing: error)` fills user messages in 25 places, for example
  `error = String(describing: error)` in [`RulesView.swift:537`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L537).
- **Development hooks ship in the production UI.** A "Load Example Rules" button writes approved sample allow rules
  ([`RulesView.swift:456`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L456)), three `OPENCONNECTION_*`
  variables steer views, and the Policy Service panel edits the code-directory pin as plain text fields.
- **What works.** `RuleEditorView` edits a `RuleDraft` and saves only what PolicyCore accepts, `RuleQuery` owns the list
  queries, the blocklist list is a real `Table`, `BackupWizardView` only renders a `BackupController.page` state, and
  navigation is passed as closures (`open`, `newGroup`, `addList`).

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `SettingsView.swift` | 921 | 32 (`SettingsView`, 10 panes, 4 sections, `ResolverEditor`, `ExceptionSheet`, `InstalledAppsSheet`, 8 building blocks, 4 text tables) | Settings window, row components, pane layouts, DNS resolver editor, app-state import/export, installed-app allow sheet | `AppModel`, `RuleStore`, `AppSettings`, `CodeSignatureInfo`, AppKit panels, `FileManager` | Split by pane group, move the sheet and text tables out |
| `RulesView.swift` | 550 | 11 (`RuleRow`, `RulesContentView`, `RuleLine`, filter and sort enums) | Rules and blocklist list, filter, sort, toolbar, empty states, inspector host, blocklist import | `RuleQuery`, `RuleStore`, `RuleEditorView`, group inspectors, `SampleData` | Split: list pipeline, content view, blocklist table, row |
| `GroupViews.swift` | 428 | 9 (3 inspectors, `ProfileApplicability`, 3 creation sheets, 2 helpers) | Group, blocklist and profile inspectors and creation sheets, rule export and import | `RuleStore`, `model.fetcher`, `BlocklistParser`, `ProfileController` | Split per aggregate |
| `RuleEditorView.swift` | 242 | 7 (`RuleOwnerInfo`, `RuleProcessIcon`, `RuleFactsGrid`, `RuleEditorView`, `EditorNotice`, `IdentityEditor`, style enum) | Rule editor form plus three shared pieces used by other files | `RuleDraft`, `RuleStore`, `RuleSummary`, `NSWorkspace`, `FileManager` | Move shared pieces out, split body sections |
| `Sections.swift` | 325 | 10 (`GlobalControls`, `ProtectionCommands`, `BlockAllBanner`, `RulesSection`, `BlocklistsPage`, `DNSPage`, `ProfilesPage`, `StatusPage`, ...) | Toolbar controls, menu commands, five main-window pages | `AppModel`, `RuleStore`, `BuiltInBlocklists`, `DNSModel` | Split per page, rename |
| `MainWindowView.swift` | 169 | 4 (`MainSelection`, `SidebarRow`, `MainWindowView`, `Sheet`) | Sidebar, detail switch, deep-link routing, environment hooks | `AppModel`, `NavigationRequest`, `RuleSidebarItem` | Move routing to a model |
| `ToolViews.swift` | 184 | 5 (`ToolCard`, `ToolNote`, `ActivationView`, `ServicePanel`, `SimulationView`) | Shared card components and three status tools | `ActivationModel`, `ServiceConnection`, `Simulation` | Split components from screens |
| `WelcomeTourView.swift` | 284 | 9 (`AppTile`, `WelcomeTourView`, `TourPage`, 4 mock drawings, `AboutView`) | First-run tour, decorative drawings, About window | `AppModel`, `Theme`, `GeoAttribution` | Fix BUG-CFG-01, move `AboutView` and `AppTile` |
| `SubscriptionViews.swift` | 148 | 3 (`SubscriptionsView`, `AddSubscriptionSheet`, `SubscriptionStatusLine`) | Online list management | `RuleStore`, `SubscriptionText`, `ToolCard` | One concept, fix text and tokens |
| `BackupViews.swift` | 117 | 3 (`UTType` extension, `BackupWizardView`, `BackupExportMenu`) | Restore wizard rendering, backup export | `BackupController`, AppKit panels | One concept, move file panels |

## 3. Responsibility maps of the major types

### 3.1 `RulesContentView` ([`RulesView.swift:130-538`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L130), 383 code lines, 16 stored properties: 3 inputs and 13 `@State`)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Second query stage: toolbar filter, blocklist entry filter, sort, process clustering | [`RulesView.swift:60-122`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L60), [`RulesView.swift:161-192`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L161) | `filter`, `showFilters`, `sort`, `entryFilter` | `RuleQuery`, `getuid()` |
| Titles, subtitles, explanations, empty-state text | [`RulesView.swift:193-210`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L193), [`RulesView.swift:483-505`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L483) | none | `RuleSidebarItem` |
| Toolbar and filter popover | [`RulesView.swift:266-300`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L266) | `showFilters` | `RuleFilter` |
| Per-list control bars (maintenance, suggestions, temporary, unapproved) | [`RulesView.swift:320-377`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L320) | `changeKind`, `unusedPeriod` | `RuleStore` mutations |
| Mutation with error capture and simulation refresh | [`RulesView.swift:243`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L243), [`RulesView.swift:537`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L537) | `error` | `Simulation` |
| Blocklist file import | [`RulesView.swift:246-255`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L246) | `importing` | security-scoped URL, `Data(contentsOf:)` |
| Rule list and blocklist `Table` | [`RulesView.swift:396-447`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L396) | `selection` | `RuleLine` |
| Inspector host and auto-approve on selection | [`RulesView.swift:257-262`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L257), [`RulesView.swift:508-536`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L508) | `showInspector` | `RuleEditorView`, group inspectors |

**Verdict.** Nine jobs in one type. The query stage and the classification enums are rules, not layout, and belong in the
model next to `RuleQuery`. **Split:** `RuleListQuery` (filter, sort, clustering, pure and tested) in the models, a thin
`RulesContentView` for layout, `BlocklistEntryTable`, `RuleLine` and `RuleRow` in their own files, and the importer moved
behind a store method.

### 3.2 `MainWindowView` ([`MainWindowView.swift:28-185`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L28), 169 code lines for the file)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Map a launch string to a section | [`MainWindowView.swift:39-64`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L39) | `selection`, `ruleScope`, `statusTab` | `OPENCONNECTION_START_SECTION` via `Scenes` |
| Move between sections | [`MainWindowView.swift:68-77`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L68) | same | `MainSelection` (4 legacy cases) |
| Handle navigation requests, link and notification input | [`MainWindowView.swift:98-114`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L98) | `showTour`, `model.navigation` | `NavigationRequest`, `NotificationCenter.default` |
| Install window openers and test hooks | [`MainWindowView.swift:115-120`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L115) | `model.windowOpener` | `ProcessInfo` environment |
| Sidebar and detail switch | [`MainWindowView.swift:123-184`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L123) | `sheet` | page views |

**Verdict.** Layout plus a routing table in a view. **Split:** a `MainNavigation` model owns selection, rules scope,
status tab and the three input vocabularies. The view renders it.

### 3.3 `SettingsView.swift` by pane ([`SettingsView.swift`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift), 921 code lines)

| Pane or block | Lines | Controls | Notes |
|---|---|---|---|
| Row components (`PaneScaffold`, `CheckBlock`, `CardSection`, ...) | [`SettingsView.swift:27-133`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L27) | none | `Note` and `CardSection` repeat `ToolNote` and `ToolCard` |
| General | [`SettingsView.swift:137-175`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L137) | 3 check rows, mode picker, 2 buttons | Opens the tour, which sets the mode |
| Control Center | [`SettingsView.swift:179-216`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L179) | 4 toggles, 1 check row, 4 pickers, hot key | Plain `Picker` of enum cases |
| Alert | [`SettingsView.swift:220-263`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L220) | 5 check rows, 4 pickers, slider | Slider range `5...300` literal |
| Monitor | [`SettingsView.swift:267-364`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L267) | 3 check rows, 3 pickers, stepper, CSV card, range editor | Reads and clears `destinations.csv` through the model |
| Profiles and network status | [`SettingsView.swift:368-445`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L368) | 3 check rows, 2 pickers | Three text tables for outcomes |
| Security | [`SettingsView.swift:449-538`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L449) | 10 check blocks | `locked: false`, so it can never be disabled |
| DNS | [`SettingsView.swift:542-693`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L542) | resolvers, exceptions, per-profile modes, test | Default resolver literals in the view |
| Notifications | [`SettingsView.swift:697-725`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L697) | 9 check blocks, sound picker | Best candidate for a table |
| Update | [`SettingsView.swift:729-794`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L729) | 1 check, 2 pickers, buttons | `Bundle.main` read |
| Advanced | [`SettingsView.swift:798-913`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L798) | 6 check blocks, backup, logging, re-encrypt | File panels and unguarded import |
| `InstalledAppsSheet` | [`SettingsView.swift:919-984`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L919) | list of apps | Not a setting at all |

**Verdict.** One window concept plus unrelated work. The panes share only the row components. **Split:** a
`SettingsComponents` file, one file per pane group, and the installed-apps feature moved next to the rule features.

## 4. Findings

### 4.1 Single responsibility

#### SRP-CFG-01 `SettingsView.swift` holds a window, its row components, text tables and a rules feature
- **Severity:** Medium
- **Rules:** FR-11
- **Where:** [`SettingsView.swift:1-984`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L1), with `InstalledAppsSheet` at [`SettingsView.swift:919`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L919)
- **Evidence:** 32 declarations in 921 code lines: 10 panes, 4 shared sections, 8 private row components, 4 text tables (`NetworkOutcomeText`, `ActiveProfileText`, `FilterVerificationText`, `StatisticsText`) and a sheet that creates rules.
- **Why it matters:** DNS, Update and Advanced change for different reasons, so every settings edit conflicts in one file. The row components cannot be reused or tested on their own.
- **Fix direction:** `SettingsComponents.swift`, one file per pane group, text tables beside the models they describe, and `InstalledAppsSheet` into the rules feature (see SRP-CFG-02).

#### SRP-CFG-02 `InstalledAppsSheet` scans disks, reads signatures, decides who is trusted and writes allow rules
- **Severity:** Medium
- **Rules:** FR-03, FR-04, FR-08, FR-35
- **Where:** [`SettingsView.swift:953-983`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L953), and the same shape in [`Sections.swift:271-274`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L271)
- **Evidence:**
```swift
let found = await Task.detached(priority: .userInitiated) { () -> [(String, String, String)] in
    for dir in ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
...
list.append(Candidate(id: bundle, name: name, executable: exe, signature: sig, chosen: sig?.signer != nil || sig?.platformBinary == true))
```
  `allow()` then builds `Rule(id: UUID().uuidString, action: .allow)` with `IdentityPattern(path:codeIdentifier:teamIdentifier:)` for every ticked app. `BlocklistsPage.allow` builds its own allow rule the same way.
- **Why it matters:** "Which signed apps may reach any server by default" is firewall policy and it lives in a view with no test. The view ignores `settings.alert.preferPathBasedRules`, which `AlertCoordinator` honours at [`AlertCoordinator.swift:348`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L348), and it skips `AlertRuleBuilder`, so these rules carry no owner user. There are now three rule builders.
- **Fix direction:** an `InstalledAppCatalog` service behind a port (scan and signature read) and a pure `InstalledAppAllowPlan` that decides ticked state and builds rules through the same builder as alerts. The sheet binds to the plan.

#### SRP-CFG-03 Blocklist add and update are orchestrated twice inside views, including the download
- **Severity:** Medium
- **Rules:** FR-03, FR-04, FR-08, FR-35
- **Where:** [`GroupViews.swift:204-221`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L204), [`GroupViews.swift:367-384`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L367)
- **Evidence:**
```swift
let url = try BlocklistParser.validateSubscriptionURL(text)
let data = try await model.fetcher.fetch(url: url)
_ = try store.importBlocklist(data, name: store.groupName(groupID), into: groupID, subscriptionURL: text)
```
  and `store.updateGroupMetadata(groupID) { $0.lastChecked = store.now; $0.lastError = r.outcome == "failed" ? SubscriptionText.outcome(r) : nil }`.
- **Why it matters:** Two copies of "remote path or local path" must agree on error recording. They already differ: one records `SubscriptionText.outcome(r)`, the other `String(describing: error)`. The raw `"failed"` string is compared in the view. `BlocklistInspector.update()` calls `simulation.refresh()` after a local import but not after a service update, and `NewBlocklistSheet.add()` never calls it.
- **Fix direction:** one `BlocklistRefresher` in the models with `refresh(group:)` and `create(name:url:)` that return a typed result. The views call one method and show the result.

#### SRP-CFG-04 Views read and write the rule and backup file formats and run the file panels
- **Severity:** Medium
- **Rules:** FR-08, FR-20, FR-23
- **Where:** [`GroupViews.swift:62-71`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L62), [`GroupViews.swift:81-87`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L81), [`RulesView.swift:246-255`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L246), [`SettingsView.swift:853-864`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L853), [`BackupViews.swift:120-129`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L120)
- **Evidence:**
```swift
let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
let rules = try decoder.decode([Rule].self, from: Data(contentsOf: url))
try store.importRules(rules, intoGroup: groupID, strategy: strategy)
```
  while `RuleStore.exportRules(inGroup:)` encodes in the store ([`RuleStore.swift:365-368`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L365)).
- **Why it matters:** The rules export format has its encoder in the store and its decoder in a view, so the date strategy is agreed only by convention. The same security-scoped read repeats in two views. Four views write files with `data.write(to:)`.
- **Fix direction:** `RulesFile.encode/decode` next to the store, a `FilePickerPort` for the panels, and view code that passes a URL to one model method.

#### SRP-CFG-05 The rules list adds a second query stage and rule classification inside the view
- **Severity:** Medium
- **Rules:** FR-02, FR-04, FR-11
- **Where:** [`RulesView.swift:60-122`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L60), [`RulesView.swift:130-155`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L130), [`RulesView.swift:161-183`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L161)
- **Evidence:** `RuleProcessKind.of` decides "macOS process" from `["/System/", "/usr/", "/sbin/", "/bin/"].contains(where: path.hasPrefix)`. `RuleOwnerKind.of` calls `getuid()`. `RuleFilter.matches` and the `rows` pipeline apply filter, entry filter and sort after `RuleQuery.rules`. `RulesContentView` has 16 stored properties.
- **Why it matters:** `RuleQuery` is the single list owner (and has tests), but the visible list is a different pipeline the tests never see. That is how BUG-CFG-04 arose. FR-02 caps a type at 15 stored properties without a recorded exception.
- **Fix direction:** `RuleListQuery(filter:sort:entryFilter:)` in the models, applied by `RuleQuery`, with `RuleProcessKind` and `RuleOwnerKind` as pure types with a `currentUserID` input. The view keeps only selection and sheet state.

#### SRP-CFG-06 Views re-derive rule status that the store already decides
- **Severity:** Medium
- **Rules:** FR-04
- **Where:** [`RuleEditorView.swift:201-209`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L201), [`RuleEditorView.swift:9-21`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L9), [`RulesView.swift:60-67`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L60), [`RulesView.swift:14-21`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L14)
- **Evidence:**
```swift
if !store.settings.general.filterEnabled { r.append("the network filter is off") }
if rule.enabled == false { r.append("the rule is disabled") }
if let g = rule.groupID, store.groups.first(where: { $0.id == g })?.enabled == false { r.append("its group is disabled") }
```
  next to `RuleStore.isActive` ([`RuleStore.swift:188-197`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L188)). Owner classification exists twice: `RuleOwnerKind.of` and `RuleOwnerInfo.title/symbol`.
- **Why it matters:** Any change to `isActive` must be copied by hand into the view. It has already drifted (BUG-CFG-03).
- **Fix direction:** `RuleStore.inactiveReasons(rule) -> [InactiveReason]` as an enum, defined next to `isActive` so `isActive` is `inactiveReasons(rule).isEmpty`. One owner classification type.

#### SRP-CFG-07 Five files are named for a bucket instead of a concept
- **Severity:** Low
- **Rules:** FR-11
- **Where:** `Sections.swift` (10 types, 7 unrelated pages and controls), `ToolViews.swift` (card components plus three screens), `GroupViews.swift` (3 aggregates, 3 sheets), `RuleEditorView.swift` (editor plus `RuleOwnerInfo`, `RuleProcessIcon`, `RuleFactsGrid` used by 4 other files), `WelcomeTourView.swift` (tour plus `AboutView` and `AppTile`)
- **Evidence:** `BlocklistsPage` is 146 lines inside a file named "Sections". `RuleFactsGrid` is used by `BlocklistInspector` ([`GroupViews.swift:163`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L163)) yet lives in the editor file.
- **Why it matters:** Understanding a page means searching the whole bucket, and unrelated edits collide.
- **Fix direction:** one file per page or aggregate (`BlocklistsPage.swift`, `ProfilesPage.swift`, `GroupInspector.swift`, ...) and a `Components/` folder for the shared pieces. This is a split by responsibility, not by size.

#### SRP-CFG-08 `MainWindowView` owns routing across three vocabularies and splits one fact in two states
- **Severity:** Medium
- **Rules:** FR-05, FR-14
- **Where:** [`MainWindowView.swift:5-9`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L5), [`MainWindowView.swift:39-64`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L39), [`MainWindowView.swift:68-77`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L68), [`MainWindowView.swift:98-112`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L98)
- **Evidence:** A launch string (17 cases), `MainSelection` (13 cases, 4 marked "older deep-link targets") and `NavigationRequest.Target` (9 cases) each map to the same sections. `case .rules(let item): ruleScope = item; selection = .rules(.all)` stores the rules scope outside `selection`, so `MainSelection.rules(item)` carries a payload that is thrown away.
- **Why it matters:** A new section needs edits in the enum, `init`, `go`, the request switch, `detail` and `sidebarSelection`. A mapping slip opens the wrong page.
- **Fix direction:** a `MainNavigation` model with one `Destination` enum, a descriptor table for sidebar rows and a single mapper from each external vocabulary.

#### SRP-CFG-09 22 call sites remember a follow-up `simulation.refresh()` and about ten omit it
- **Severity:** Medium
- **Rules:** FR-06, FR-07
- **Where:** [`RulesView.swift:243`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L243), [`RulesView.swift:381`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L381), [`GroupViews.swift:43`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L43), [`Sections.swift:276`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L276), [`SettingsView.swift:863`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L863). Omitted at [`RulesView.swift:389-391`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L389), [`RulesView.swift:521-524`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L521), [`RulesView.swift:345`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L345), [`GroupViews.swift:205-210`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L205), [`GroupViews.swift:367-384`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L367), `store.updateSubscription` in [`Sections.swift:248`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L248) and [`SubscriptionViews.swift:106`](../../../app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift#L106).
- **Evidence:** `do { try store.delete(ruleIDs: Array(selection)); selection = []; model.simulation.refresh() }` versus `Button("Enable") { apply { try store.setEnabled(true, ruleIDs: Array(ids)) } }` with no refresh. `Simulation.refresh()` also calls `store.recordUse(ruleID:)` per synthetic flow and enqueues an alert with a fresh `UUID` for an unanswered Ask result ([`Simulation.swift:94-111`](../../../app/Sources/OpenConnectionKit/Models/Simulation.swift#L94)).
- **Why it matters:** The Simulation tab is stale after the omitting paths, and a refresh after an unrelated edit bumps rule use counts and can queue a duplicate simulated alert. "Unused rules" and "Recently Used" read those counts.
- **Fix direction:** the store publishes a change signal and `Simulation` observes it. No view calls `refresh()`. `refresh()` stops writing use counts.

### 4.2 Open/closed

#### OCP-CFG-01 Settings panes are hand-written rows, and the pane list exists three times
- **Severity:** Medium
- **Rules:** FR-14, FR-12
- **Where:** [`SettingsView.swift:11-24`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L11), [`SettingsView.swift:35`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L35), `SettingsPane` in `Models/DeepLink.swift:3`
- **Evidence:** `SettingsPane` is `CaseIterable` with 11 cases, but `SettingsView.body` lists 10 tabs by hand and remaps `.hotKeys` to `.controlCenter`. Each pane passes its own `height:` (600, 560, 700, 760, 700, 760, 720, 780, 600, 760). The file holds 16 `CheckRow`, 24 `CheckBlock`, 25 `SettingsRow` and 23 `Picker`, roughly 40 of which are a boolean or enum choice with a title and a detail line.
- **Why it matters:** A new setting edits a model, a pane, and often the height. The FR-14 rule says configurable lists are tables that views iterate.
- **Fix direction:** a `SettingDescriptor` table (title, detail, `WritableKeyPath` into `AppSettings`, control kind) for the boolean and enum rows, a pane descriptor table that drives the tabs, and hand-written views only for DNS, the range editor and the update and backup actions. Panes size to content.

#### OCP-CFG-02 `default:` over app enums hides new sidebar and section cases
- **Severity:** Medium
- **Rules:** FR-13
- **Where:** `RuleSidebarItem`: [`RulesView.swift:197`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L197), 204, [`RulesView.swift:308`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L308), 326, 478, 494, 503, [`RulesView.swift:533`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L533). `MainSelection`: [`MainWindowView.swift:75`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L75), 147. `DestinationKind`: [`RulesView.swift:33`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L33).
- **Evidence:** `default: Button { showingNew = true } label: { Label("New Rule", systemImage: "plus") }...` in `headerAction`, and `default: false` in `hasControls`.
- **Why it matters:** A new `RuleSidebarItem` compiles and silently gets a "New Rule" button, no control bar, the generic empty text and the generic inspector. For a read-only list that is the wrong UI and nobody is told.
- **Fix direction:** exhaustive switches, or a per-item presentation value (`RuleListPresentation`) owned by the sidebar item with a test that every case has one.

#### OCP-CFG-03 The same value lists and kind colours are repeated
- **Severity:** Low
- **Rules:** FR-14, FR-44
- **Where:** `[OperationMode.interactive, .silentAllow, .silentDeny]` at [`SettingsView.swift:157`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L157), [`GroupViews.swift:246`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L246), [`GroupViews.swift:428`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L428), [`Sections.swift:25`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L25), [`Sections.swift:55`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L55). `[Action.allow, .deny, .ask]` at [`RuleEditorView.swift:96`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L96) and [`ToolViews.swift:173`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L173). Group teal, blocklist red and profile indigo at [`RulesView.swift:49-51`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L49), [`GroupViews.swift:36`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L36), 148, 239, 307, 348, 401, [`MainWindowView.swift:172-178`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L172).
- **Evidence:** `OperationMode` and `Action` are not `CaseIterable` ([`Model.swift:5-6`](../../../policy-core/Sources/PolicyCore/Model.swift#L5)), so every picker spells the cases. `SettingsView.verdict(_:)` maps mode to action in a private function.
- **Why it matters:** A new operation mode compiles and shows up in none of five pickers. A colour change touches 14 sites.
- **Fix direction:** `CaseIterable` on both enums, and a `Theme.kind(.group/.blocklist/.profile)` token.

#### OCP-CFG-04 Tour pages and the DNS tab are integer indexes
- **Severity:** Low
- **Rules:** FR-05, FR-14
- **Where:** [`WelcomeTourView.swift:30-43`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L30), [`WelcomeTourView.swift:66-67`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L66), [`Sections.swift:284-290`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L284)
- **Evidence:** `private let pageCount = 7`, `switch page { case 0: welcome ... default: finishPage }`, `if page >= 2 { ... }` and `Picker("View", selection: $tab) { Text("Dashboard").tag(0); Text("Log").tag(1) }`.
- **Why it matters:** Adding or reordering a tour page silently moves the `page >= 2` test (the cause of BUG-CFG-01).
- **Fix direction:** `enum TourPage: CaseIterable` and a model that records "mode chosen" as an explicit event. `enum DNSTab` for the segmented picker.

#### OCP-CFG-05 Service strings are compared in views instead of mapped at the boundary
- **Severity:** Low
- **Rules:** FR-13, FR-15
- **Where:** [`SettingsView.swift:823-824`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L823), [`SettingsView.swift:868`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L868), [`GroupViews.swift:207`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L207)
- **Evidence:** `if t.state == "rollback-detected" { Banner(...) }`, `switch s { case "ok": ...; default: s }` and `r.outcome == "failed"`.
- **Why it matters:** A renamed service state falls through to `default: s` and shows the raw word. The "statistics rollback" banner depends on a literal.
- **Fix direction:** typed `TrafficStoreState` and `SubscriptionOutcome` enums with an `unknown(raw)` case, decoded where `TrafficStoreStatus` and the update result are built.

### 4.3 Liskov substitution

#### LSP-CFG-01 Two identities come from `hashValue` or a built string
- **Severity:** Low
- **Rules:** FR-22
- **Where:** [`RulesView.swift:149`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L149), [`RulesView.swift:517`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L517)
- **Evidence:** `enum ImportKind: Identifiable { case blocklist, rules; var id: Int { hashValue } }` and `.id(rule.id + "\(store.metadata(for: rule.id).modifiedAt.timeIntervalSince1970)")`.
- **Why it matters:** `hashValue` changes between launches, and a float rendered into a string is a fragile view identity that resets the editor whenever metadata changes.
- **Fix direction:** `ImportKind: String` with a raw-value id, and an explicit `editorRevision` integer from the store.

### 4.4 Interface segregation

#### ISP-CFG-01 44 views take the whole `AppModel` and the panes reach through it
- **Severity:** Medium
- **Rules:** FR-25, FR-26
- **Where:** 18 in `SettingsView.swift`, 8 in `Sections.swift`, 7 in `GroupViews.swift`, 3 each in `ToolViews.swift` and `SubscriptionViews.swift`, 2 in `BackupViews.swift`, and 1 each in `RulesView.swift`, `MainWindowView.swift`, `WelcomeTourView.swift`.
- **Evidence:** `@Bindable var model: AppModel` in every pane, then `$store.settings.controlCenter.menuBarStyle` style chains 105 times in `SettingsView.swift`, `model.activation.state(.endpointSecurity)` and `model.store` 25 times. `BackupWizardView` needs only `model.backup`, and `ProfilesPage` needs `store` and `profiles`.
- **Why it matters:** A settings pane cannot be previewed or tested without building an `AppModel`. Any member added to the model is visible to every view.
- **Fix direction:** panes take a `SettingsStore` binding, pages take their own model (`BackupController`, `ProfileController`, `RuleStore`) or an action struct. `RuleEditorView(store:)` shows the shape.

#### ISP-CFG-02 Errors and outcomes travel through shared mutable fields
- **Severity:** Low
- **Rules:** FR-07
- **Where:** `@Binding var error: String?` in [`GroupViews.swift:25`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L25), 95, 126, 227, `@State private var message` in [`SettingsView.swift:800`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L800), `model.notice` and `sim.notice` in [`RulesView.swift:252`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L252) and [`ToolViews.swift:185`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L185)
- **Evidence:** four inspectors write into the parent's `error` through a binding, and `BackupExportMenu` reports through a `report: (String) -> Void` callback.
- **Why it matters:** Two notices written in a row overwrite each other, and a child cannot tell whether the parent already showed the last one.
- **Fix direction:** model methods return a typed result, and one presenter turns it into the alert text.

### 4.5 Dependency inversion

#### DIP-CFG-01 Views call AppKit and OS APIs directly
- **Severity:** Medium
- **Rules:** FR-08, FR-32, FR-09
- **Where:** `NSOpenPanel` and `NSSavePanel` at [`SettingsView.swift:856-861`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L856), [`GroupViews.swift:84`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L84), [`BackupViews.swift:59`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L59), [`BackupViews.swift:123`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L123). `FileManager` and `NSWorkspace` inside a `body` at [`RuleEditorView.swift:28-29`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L28). `getuid()` at [`RulesView.swift:66`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L66), [`RuleEditorView.swift:13`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L13). `Bundle.main` at [`SettingsView.swift:752`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L752), [`WelcomeTourView.swift:285`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L285).
- **Evidence:** `if let path = pattern?.path, FileManager.default.fileExists(atPath: path) { Image(nsImage: NSWorkspace.shared.icon(forFile: path))...` in `RuleProcessIcon.body`.
- **Why it matters:** Each row of the rules list touches the disk on every redraw. The process-type and owner decisions depend on the calling user and cannot be tested.
- **Fix direction:** an `IconProvider` with a cache, a `FilePickerPort`, and a `CurrentUser` value passed into the pure classification.

#### DIP-CFG-02 Test and development hooks ship in the production views
- **Severity:** Medium
- **Rules:** FR-36, FR-40
- **Where:** [`RulesView.swift:456`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L456), [`SettingsView.swift:801`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L801), [`MainWindowView.swift:117-119`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L117), [`ToolViews.swift:117-126`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L117)
- **Evidence:**
```swift
Button("Load Example Rules") { apply { try SampleData.load(into: store); model.simulation.refresh() } }
@State private var restoring = ProcessInfo.processInfo.environment["OPENCONNECTION_SHOW_RESTORE"] == "1"
```
  `SampleData.load` adds approved allow rules (for example `/usr/bin/ssh` on port 22) to the real configuration. `ServicePanel` edits `serviceName`, `developerTeam`, `serviceBundleIdentifier` and `developmentHash` as text fields, outside `PaneScaffold`'s lock.
- **Why it matters:** A firewall UI should not offer rules that were written to explore the interface. The environment variables are undocumented switches, and the service-pin editor lets a user retarget the trust pin that decides which daemon the app believes.
- **Fix direction:** a preview or demo composition built outside the production target for the sample rules and the hooks. Keep the pin editor in a developer-only build.

#### DIP-CFG-03 Views install closures into the model and use the global notification centre
- **Severity:** Low
- **Rules:** FR-25, FR-31
- **Where:** [`MainWindowView.swift:116`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L116), [`MainWindowView.swift:113`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L113)
- **Evidence:** `model.windowOpener = { openWindow(id: $0) }; model.settingsOpener = { openSettings() }` in `.onAppear`, and `.onReceive(NotificationCenter.default.publisher(for: .openConnectionShowRules)) { n in model.ruleSearchRequest = n.object as? String; ... }`.
- **Why it matters:** The model works only after some view has appeared, and the search request travels as an untyped notification object. This feeds BUG-CFG-06.
- **Fix direction:** a `WindowRouter` injected at scene construction and a typed navigation request on the model.

### 4.6 Clean code

#### CC-CFG-01 271 lines exceed the 160-character limit
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** `SettingsView.swift` 111, `RulesView.swift` 26, `GroupViews.swift` 29, `WelcomeTourView.swift` 23, `SubscriptionViews.swift` 23, `ToolViews.swift` 21, `RuleEditorView.swift` 11, `Sections.swift` 10, `BackupViews.swift` 10, `MainWindowView.swift` 7.
- **Evidence:** worst lines: `ToolViews.swift:141` (526), `SettingsView.swift:461` (336), `WelcomeTourView.swift:264` (320), `SettingsView.swift:469` (315), `SettingsView.swift:392` (303), `SettingsView.swift:823` (302), `SettingsView.swift:624` (301), `SettingsView.swift:553` (300), `BackupViews.swift:51` (299), `RulesView.swift:240` (285).
- **Why it matters:** A 300-character SwiftUI line holds four modifiers and a ternary, so review and diffs hide logic such as the nested condition at `RuleEditorView.swift:125`.
- **Fix direction:** format to 160 with a formatter and move long strings into named constants or the catalogue.

#### CC-CFG-02 Eleven bodies pass 40 lines, several with named sections
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** `RuleEditorView.body` 68, `DNSPane.body` 64, `UpdatePane.body` 63, `AdvancedPane.body` 51, `RulesContentView.body` 49, `GroupInspector.body` 45, `ProfileInspector.body` 45, `MainWindowView.body` 42, `BlocklistInspector.body` 41, `NewProfileSheet.body` 41, `AlertPane.body` 41 (see the appendix for the verdict on each).
- **Evidence:** `DNSPane.body` inlines the Primary, Secondary, Exceptions, Profiles, Needs attention and Test sections. `RuleEditorView.body` inlines Process, Action, More options, Notes and Check.
- **Why it matters:** A section with its own name is the FR-41 trigger. `profileRow` and `ResolverEditor` show the intended shape already.
- **Fix direction:** each named section becomes a view. Straight forms such as `GroupInspector.body` stay whole.

#### CC-CFG-03 Layout, colour and font literals bypass `Theme`
- **Severity:** Medium
- **Rules:** FR-44
- **Where:** about 89 `.padding(...)`, 106 `.frame(width:/height:/minWidth:/maxWidth:)`, 33 `cornerRadius:` values (4, 5, 6, 7, 8, 9, 10, 12, 14) and 16 `.font(.system(size:))` across the ten files. `AppTile` builds RGB literals at [`WelcomeTourView.swift:12`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L12).
- **Evidence:** the same "tinted symbol tile" is drawn with seven sizes and radii: [`GroupViews.swift:14`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L14) (34, 8), [`GroupViews.swift:290`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L290) (40, 9), [`ToolViews.swift:83-84`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L83) (36, 9), [`SubscriptionViews.swift:51`](../../../app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift#L51) (28, 7), [`SubscriptionViews.swift:70-71`](../../../app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift#L70) (32, 8), [`BackupViews.swift:20-21`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L20) (40, 9), [`WelcomeTourView.swift:102`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L102) (34, 8). `Theme` itself has 8 tokens and no spacing scale beyond `rowSpacing`.
- **Why it matters:** A visual change touches dozens of files. Verdict colours do use `Theme.allow/deny/ask` (62 token uses), which is the good part.
- **Fix direction:** `Theme.Spacing`, `Theme.Radius`, a shared `SymbolTile(size:)`, and `Theme.kind` colours. A contrast test for each colour token.

#### CC-CFG-04 User text uses two mechanisms and many strings never reach the catalogue
- **Severity:** Medium
- **Rules:** FR-46, FR-10
- **Where:** [`RulesView.swift:14-21`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L14), [`RulesView.swift:208-209`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L208), [`RulesView.swift:242`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L242), [`RulesView.swift:252`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L252), [`RuleEditorView.swift:197`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L197), [`RuleEditorView.swift:203-208`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L203), [`SettingsView.swift:431-445`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L431), [`SettingsView.swift:205`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L205), [`SettingsView.swift:845`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L845), [`ToolViews.swift:70`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L70)
- **Evidence:** `RuleRow.status` builds `"Used \(meta.useCount)×"` from plain strings. `Text("Switch to \($0.title)")` and `"Delete \(selection.count) rule\(selection.count == 1 ? "" : "s")?"` pluralise by hand. `NetworkOutcomeText`, `ActiveProfileText` and `StatisticsText` return bare English. `Text($0.rawValue.capitalized)` shows enum raw values. Of 38 strings from these files that I looked up in `Localizable.xcstrings` (1,088 keys), 37 are not keys. They include `Welcome to`, `No additional ranges.` and every table string above.
- **Why it matters:** The German UI shows English for these, and a plural bug is guaranteed for any language with other plural rules. `Text(verbatim: tr(title))` also translates strings that a caller already translated.
- **Fix direction:** one catalogue mechanism with plural variants, text tables returning `LocalizedStringResource`, and a test that every presentation-table case has a catalogue entry.

#### CC-CFG-05 Users see `String(describing: error)` in 25 places
- **Severity:** Medium
- **Rules:** FR-37
- **Where:** `GroupViews.swift` 16, `SubscriptionViews.swift` 3, `SettingsView.swift` 2, `Sections.swift` 2, `RulesView.swift` 1, `RuleEditorView.swift` 1. For example [`RulesView.swift:537`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L537), [`GroupViews.swift:219`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L219), [`SettingsView.swift:858`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L858).
- **Evidence:** `catch { self.error = String(describing: error) }` and `"Export failed: \(error)"`. `GroupViews.swift:219` stores the same text into the group metadata `lastError`.
- **Why it matters:** Swift enum dumps such as `invalid("...")` reach the user and are saved as a list's last error.
- **Fix direction:** one `ErrorPresenter` that maps `StoreError`, `AgentClientError` and the rest to words, with debug detail in the log.

#### CC-CFG-06 Five `try?` hide failures that matter
- **Severity:** Low
- **Rules:** FR-38
- **Where:** [`SettingsView.swift:398-399`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L398), [`SettingsView.swift:958`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L958), [`GroupViews.swift:326`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L326), [`RuleEditorView.swift:197`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L197)
- **Evidence:** `Button("Activate \(p.name) and remember") { try? model.profiles.answerNetworkQuestion(profileID: p.id, remember: true) }` and `if !active { try? model.store.setGroupEnabled(false, groupID: group.id) }`.
- **Why it matters:** A failed "remember this profile for this network" does nothing and says nothing. A group the user asked to create inactive can stay active.
- **Fix direction:** `do/catch` with a presented error. Keep the `try?` in `RuleEditorView.sentence` with a one-line comment.

#### CC-CFG-07 Shared components are written twice
- **Severity:** Low
- **Rules:** FR-18, FR-04
- **Where:** `Note` ([`SettingsView.swift:27`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L27)) and `ToolNote` ([`ToolViews.swift:23`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L23)), `CardSection` ([`SettingsView.swift:101`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L101)) and `ToolCard` ([`ToolViews.swift:7`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L7)), `EditorNotice`, `BlockAllBanner` and `Banner`, and `NewGroupSheet`, `NewBlocklistSheet` and `NewProfileSheet` which repeat the same title, error and button row.
- **Evidence:** both `Note` and `ToolNote` are `Text(verbatim: tr(text)).font(.caption)...fixedSize(...)`.
- **Why it matters:** A style change needs two edits and the two already differ (`textSelection` only on `ToolNote`).
- **Fix direction:** one `NoteText`, one `CardPanel`, and a `CreationSheet` container.

#### CC-CFG-08 Bodies run queries and touch the disk
- **Severity:** Medium
- **Rules:** FR-09
- **Where:** [`RulesView.swift:213`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L213), [`RulesView.swift:161-183`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L161), [`RuleEditorView.swift:28`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L28), [`RuleEditorView.swift:196-200`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L196), [`Sections.swift:224`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L224)
- **Evidence:** `let list = rows` in `body` runs `RuleQuery.rules`, the filter, one `store.metadata` and `groupName` lookup per rule and the sort on every evaluation. `RuleEditorView.sentence` calls `try? draft.makeRule()` in the body, and `issues` runs `draft.validate()` twice per evaluation. `BlocklistsPage.listRow` calls `store.rules(inGroup:)` per row.
- **Why it matters:** Every keystroke in the search field rebuilds the whole list. Large blocklist groups (thousands of entries) multiply the cost.
- **Fix direction:** an observed `RuleListModel` that recomputes on its inputs, and a cached icon provider.

#### CC-CFG-09 Magic values and wall-clock reads in views
- **Severity:** Low
- **Rules:** FR-33, FR-43
- **Where:** `Date()` at [`RulesView.swift:17`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L17), 563, 588. `5...300` at [`SettingsView.swift:253`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L253), `1...60` at 287, `0...100_000` at [`RuleEditorView.swift:93`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L93), `200 ms` in text at [`SettingsView.swift:568`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L568), "names blocked in 2 minutes" at [`Sections.swift:176`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L176), `3600` at [`SubscriptionViews.swift:84`](../../../app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift#L84), `DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .tls)` at [`SettingsView.swift:564`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L564) and 624.
- **Evidence:** the other views use `store.now`, so the three `Date()` reads are inconsistent. The "200 ms" and "2 minutes" are facts about the resolver and the DNS summary window, written again as text.
- **Why it matters:** When the resolver fallback time changes the settings text keeps lying. The default secondary resolver is policy chosen in a view, twice.
- **Fix direction:** `AlertPolicy`, `MonitorPolicy` and `DNSDefaults` types with the values and their units, and text built from them.

#### CC-CFG-10 25 unowned `Task {` blocks and one detached task
- **Severity:** Low
- **Rules:** FR-39
- **Where:** `SettingsView.swift` (10, plus [`SettingsView.swift:955`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L955) detached), `ToolViews.swift` 4, `SubscriptionViews.swift` 4, `GroupViews.swift` 2, `Sections.swift` 2, `BackupViews.swift` 1.
- **Evidence:** `Button("Re-encrypt") { busy = true; Task { _ = await store.recryptConfiguration(newKeyIdentifier: ...); busy = false } }` ([`SettingsView.swift:909`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L909)). The `Binding` setter at [`SettingsView.swift:813-816`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L813) starts a task from a setter.
- **Why it matters:** Nothing cancels these, and a `busy` flag set by the caller and cleared in the task is the "group of Bool flags" shape from FR-05.
- **Fix direction:** model intent methods that own their tasks and expose `isBusy`.

#### CC-CFG-11 Dead enum cases and several names for one thing
- **Severity:** Low
- **Rules:** FR-47, FR-42
- **Where:** [`MainWindowView.swift:8`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L8), [`SettingsView.swift:12`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L12), [`SubscriptionViews.swift:15`](../../../app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift#L15)
- **Evidence:** `case overview, simulation, service, setup` are "older deep-link targets". Nothing constructs `.simulation`, `.service` or `.setup`, yet five switch arms handle them. `SettingsPane.hotKeys` is remapped to `.controlCenter`. One concept is called Blocklists (sidebar), Online Lists (page and tour), Subscriptions (code and menu), "lists from the web" and "Public Lists".
- **Why it matters:** Dead arms keep compiling and mislead the next reader, and users meet three names.
- **Fix direction:** delete the dead cases, keep `hotKeys` only as a link alias, and record one name in the glossary.

### 4.7 Tests

#### TST-CFG-01 No test touches these ten files, and the logic that should leave them is unpinned
- **Severity:** Medium
- **Rules:** FR-49, FR-04
- **Where:** `app/Tests/OpenConnectionKitTests` (19 files, 3,748 lines)
- **Evidence:** `grep` for `SettingsView`, `RulesContentView`, `RuleEditorView`, the three inspectors, `MainWindowView`, `WelcomeTourView`, `BackupWizardView`, `InstalledAppsSheet`, `RuleRow`, `NetworkOutcomeText`, `StatisticsText` and `RuleOwnerInfo` finds nothing. The model-side pieces they lean on do have tests (`RuleDraftTests`, `RuleQueryTests`, `RuleStoreTests`).
- **Why it matters:** `RuleFilter.matches`, `RuleProcessKind.of`, `approveAndNext`, `inactiveReasons`, the installed-apps plan, the tour's mode write and the blocklist refresh branches carry behaviour that failed in BUG-CFG-01 to BUG-CFG-06 and would be easy to pin once they leave the views.
- **Fix direction:** characterization tests first (tour finish keeps the current mode, inactive reasons match `isActive`, approve-next stays inside the visible list, import respects the lock), then move each piece behind the model and keep the tests.

### 4.8 Defects

#### BUG-CFG-01 Finishing or skipping the welcome tour can switch the operation mode to Silent Allow
- **Severity:** High
- **Verdict:** Confirmed
- **Rules:** FR-05, FR-04
- **Where:** [`WelcomeTourView.swift:29`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L29), [`WelcomeTourView.swift:66-70`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L66), [`SettingsView.swift:169`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L169)
- **Evidence:**
```swift
@State private var mode: OperationMode = .silentAllow
...
private func finish() {
    if page >= 2 { model.operationMode = mode }
```
- **Trace:** The default mode is `.interactive` ([`RuleStore.swift:172`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L172)). The user opens the tour (first run, or General then "Show Welcome Tour…"), taps the last page dot, and presses Finish. `page` is 6, so `model.operationMode = .silentAllow` runs without the user seeing the mode page. "Skip Tour" from page 2 or later does the same, and so does re-running the tour while in Silent Deny or Ask.
- **Why it matters:** A button labelled "Skip" lowers the firewall from asking or denying to allowing every uncovered connection, with no notice.
- **Fix direction:** initialise `mode` from the current `model.operationMode`, write it only when the user picks a row on the mode page, and test it.

#### BUG-CFG-02 "Import App State (JSON)…" ignores the rule-editing lock
- **Severity:** Medium
- **Verdict:** Confirmed
- **Rules:** FR-20, FR-04
- **Where:** [`SettingsView.swift:842`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L842), [`SettingsView.swift:860-864`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L860), [`RuleStore.swift:408-417`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L408)
- **Evidence:** `importBackup` runs `try requireCompleteForReplacement()`, decodes, then assigns `policy`, `profiles`, `settings` and `editingLocked`. It has no `try guardEditing()`, which every other mutation calls ([`RuleStore.swift:200`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L200)). The button has no `.disabled(store.editingLocked)`.
- **Trace:** Set Security "Allow rule editing" off. Open Advanced, press "Import App State (JSON)…", choose a file. All rules, groups and profiles are replaced, and the file's `settings.security` can switch editing back on. The wizard path keeps a copy and asks for an administrator, and this one does neither.
- **Why it matters:** The Security pane promises that with editing off "rules, groups and blocklists cannot be created, changed or deleted in this app". One button breaks that.
- **Fix direction:** `guardEditing()` in `importBackup`, one import entry point, and a safety copy before replacing. Disable the button while locked.

#### BUG-CFG-03 The editor can say "Inactive because ."
- **Severity:** Low
- **Verdict:** Confirmed
- **Rules:** FR-04
- **Where:** [`RuleEditorView.swift:177-178`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L177), [`RuleEditorView.swift:201-209`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L201), [`RuleStore.swift:188-197`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L188)
- **Evidence:** `RuleStore.isActive` returns false when `group.disabledInProfiles?.contains(p) == true` for the active profile. `inactiveReasons` has no entry for that, so the joined list is empty and the result is `"Inactive because " + "" + "."`.
- **Trace:** Put a rule in a group, switch the group off for profile Work in "Applies in profiles", activate Work, select the rule. `stateNotices` shows the Inactive notice with an empty reason.
- **Why it matters:** The explanation is wrong for the exact feature built for per-profile switching. The text is also never translated.
- **Fix direction:** SRP-CFG-06 (reasons produced by the store).

#### BUG-CFG-04 "Approve and Select Next" can select a rule the list does not show
- **Severity:** Low
- **Verdict:** Confirmed
- **Rules:** FR-04
- **Where:** [`RulesView.swift:356-361`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L356), [`RulesView.swift:161-183`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L161)
- **Evidence:** `approveAndNext` selects `RuleQuery.rules(in: store, item: item, search: search, ...).map(\.id).first`, which skips the toolbar `filter` and the chosen `sort` that `rows` applies.
- **Trace:** In Unapproved, turn on the filter "Denying rules", select a denying rule and press Approve and Select Next. The first unapproved rule overall, possibly an allow rule, becomes the selection. The inspector opens it, and with `approveRulesAutomatically` on, the selection handler approves it unseen ([`RulesView.swift:262`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L262)).
- **Why it matters:** A review queue must move only through what the user can see.
- **Fix direction:** compute "next" from the visible list model (SRP-CFG-05).

#### BUG-CFG-05 A failed "Allow N Apps" leaves earlier rules in place and the apps still ticked
- **Severity:** Low
- **Verdict:** Plausible
- **Rules:** FR-20
- **Where:** [`SettingsView.swift:973-983`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L973)
- **Evidence:** the `for app in apps where app.chosen` loop calls `try model.store.add(r, approved: true)` per app and `catch { problem = String(describing: error) }` leaves `apps` unchanged.
- **Trace:** If the third add throws (a commit validation failure or a service refusal), rules 1 and 2 are stored, the sheet stays open and all three apps are still ticked. Pressing Allow again adds fresh rules with new `UUID`s for apps 1 and 2.
- **Why it matters:** Duplicate allow rules appear in "Redundant". Whether an add can fail mid-loop depends on the service, which I cannot settle from the views.
- **Fix direction:** one atomic store call for the plan (SRP-CFG-02).

#### BUG-CFG-06 A navigation request made while the main window is closed is dropped
- **Severity:** Low
- **Verdict:** Plausible
- **Rules:** FR-06, FR-25
- **Where:** [`MainWindowView.swift:98-112`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L98), [`AppModel.swift:83-90`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L83), [`AlertViews.swift:107`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L107)
- **Evidence:** `AppModel.handle` sets `navigation = NavigationRequest(...)` and then calls `windowOpener?("main")`. The window only reacts through `.onChange(of: model.navigation)` and `.onReceive(NotificationCenter...)`, and `.onAppear` never reads `model.navigation`.
- **Trace:** Close the main window, then follow a `rules` link or press "Show Rules" in an alert. A new `MainWindowView` is created with the request already set, `onChange` does not fire for an initial value, and the notification posted before the window existed has no observer. The window opens on Activity.
- **Why it matters:** The action opens the right window but not the right page. It depends on SwiftUI tearing down the closed `Window` content, which I did not run.
- **Fix direction:** the navigation model (SRP-CFG-08) holds the pending request and the window consumes it on appear.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| `RuleEditorView` takes a `RuleStore` and edits a `RuleDraft` | It shows the narrow-dependency shape, and `RuleDraft.validate()` and `makeRule()` keep validation in the model with tests | [`RuleEditorView.swift:58-82`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L58), `RuleDraftTests` |
| `RuleQuery` owns list queries | The views call one function and the tests run without a view | [`RulesView.swift:162`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L162), `RuleQueryTests` |
| The blocklist list is a real `Table` | Sortable columns, selection and context menu come from the framework | [`RulesView.swift:423-447`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L423) |
| `BackupWizardView` renders a state enum | `controller.page` has three cases and the view holds no logic | [`BackupViews.swift:26-30`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L26) |
| Navigation as action values | `RulesSection`, `BlocklistsPage` and `ProfilesPage` receive `open`, `newGroup` and `addList` closures | [`MainWindowView.swift:128-132`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L128) |
| `PaneScaffold` locks all panes in one place | One banner, one `.disabled`, one frame | [`SettingsView.swift:38-54`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L38) |
| Typed settings through bindings | `$store.settings.x.y` binds to one Codable `AppSettings` and persists in one `didSet` | [`SettingsView.swift:187`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L187) |
| Exhaustive text tables (no `default:`) | `NetworkOutcomeText`, `ActiveProfileText`, `FilterVerificationText` fail to compile when a case is added | [`SettingsView.swift:431-506`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L431) |
| `ProfileApplicability` is shared by group and blocklist inspectors | One view for one concept, with the switch semantics described in a doc comment | [`GroupViews.swift:90-121`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L90) |
| Verdict colours come from `Theme` | 62 uses of `Theme.allow/deny/ask/panelBackground/cardCorner` | `Theme.swift:6-12` |
| Accessibility labels, hidden decoration and selected traits | Present throughout the tour, sidebar, tables and icon buttons | [`WelcomeTourView.swift:53-54`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L53) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Open | 44 views take the whole `AppModel` (ISP-CFG-01). |
| FR-02 | Open | `RulesContentView` has 16 stored properties (SRP-CFG-05). |
| FR-03 | Open | `InstalledAppsSheet`, `BlocklistInspector.update`, `NewBlocklistSheet.add` mix decide and do (SRP-CFG-02, SRP-CFG-03). |
| FR-04 | Open | `inactiveReasons`, `RuleOwnerKind`, `RuleProcessKind`, three rule builders (SRP-CFG-02, SRP-CFG-05, SRP-CFG-06). |
| FR-05 | Partial | `BackupController.page` is an enum. The tour page and DNS tab are `Int`, and `MainWindowView` splits scope from selection. |
| FR-06 | Open | 22 `simulation.refresh()` calls, about ten omitted (SRP-CFG-09). |
| FR-07 | Partial | `@Binding var error`, `message`, `notice` carry outcomes (ISP-CFG-02). |
| FR-08 | Open | `FileManager`, panels, `Data(contentsOf:)`, `model.fetcher`, `Task.detached` in view files (SRP-CFG-02, SRP-CFG-04). |
| FR-09 | Partial | `RulesContentView.body` runs the query, `RuleProcessIcon.body` hits the disk (CC-CFG-08). |
| FR-10 | N/A | Presentation tables for models live in `PolicyCore` and the models, covered by other areas. |
| FR-11 | Open | `SettingsView.swift` 921 code lines, `RulesView.swift` 550, five bucket-named files (SRP-CFG-01, SRP-CFG-07). |
| FR-12 | Partial | A new main-window section edits six places (SRP-CFG-08). |
| FR-13 | Open | 8 `default:` over `RuleSidebarItem`, 2 over `MainSelection`, 1 over `DestinationKind` (OCP-CFG-02). |
| FR-14 | Open | Hand-written settings rows, five repeated `OperationMode` lists (OCP-CFG-01, OCP-CFG-03). |
| FR-15 | Open | `"rollback-detected"`, `"failed"` and launch strings compared in views (OCP-CFG-05). |
| FR-16 | N/A | No data source registry in these files. |
| FR-17 | N/A | No cross-cutting cleanup duties here. |
| FR-18 | Partial | `Note` and `ToolNote`, `CardSection` and `ToolCard` are duplicates (CC-CFG-07). |
| FR-19 | N/A | No protocols in these files. |
| FR-20 | Partial | `importBackup` is unguarded with no safety copy (BUG-CFG-02). Replace strategies are named by scope. |
| FR-21 | N/A | No protocol extensions here. |
| FR-22 | Partial | `hashValue` id and string-built `.id` (LSP-CFG-01). |
| FR-23 | Open | The rules export is encoded in the store and decoded in a view (SRP-CFG-04). |
| FR-24 | N/A | No `@unchecked Sendable` or `nonisolated(unsafe)` in these files. |
| FR-25 | Open | 44 `AppModel` views and member chains (ISP-CFG-01). |
| FR-26 | Partial | One typed `AppSettings`, and action closures for navigation, but whole-model panes. |
| FR-27 | Partial | Views assign `store.settings = AppSettings()` and mutate nested settings directly. |
| FR-28 | N/A | No `[String: Any]` in these files. |
| FR-29 | N/A | No provider records here. |
| FR-30 | N/A | Views build no I/O dependency by default argument. |
| FR-31 | Partial | `NotificationCenter.default` carries a search request (DIP-CFG-03). |
| FR-32 | Open | AppKit panels, `NSWorkspace`, `getuid()` in views (DIP-CFG-01). |
| FR-33 | Partial | 3 `Date()` in `RulesView.swift`, others use `store.now` (CC-CFG-09). |
| FR-34 | Partial | `SettingsView`, `Sections` and `SubscriptionViews` import the whole `PolicyService` (see the cross-cutting area). |
| FR-35 | Open | `model.fetcher.fetch` called from two views (SRP-CFG-03). |
| FR-36 | Open | Sample-rules button, `OPENCONNECTION_*` hooks, service-pin editor (DIP-CFG-02). |
| FR-37 | Open | 25 `String(describing: error)` messages (CC-CFG-05). |
| FR-38 | Partial | 5 `try?`, three of them swallow user-visible failures (CC-CFG-06). |
| FR-39 | Partial | No sleeps, but 25 unowned `Task {` and one detached task (CC-CFG-10). |
| FR-40 | Partial | Three `OPENCONNECTION_*` names are declared at their use site (DIP-CFG-02). |
| FR-41 | Open | 271 long lines, 11 bodies over 40 lines (CC-CFG-01, CC-CFG-02). |
| FR-42 | Partial | Blocklists, Online Lists and Subscriptions name one concept (CC-CFG-11). |
| FR-43 | Partial | Literal ranges and duplicated resolver facts (CC-CFG-09). |
| FR-44 | Open | About 89 padding, 106 frame and 33 radius literals (CC-CFG-03). |
| FR-45 | Supported | Comments state current rules. A few name the reference app (`SettingsView.swift:915`), which belongs to the cross-cutting review. |
| FR-46 | Open | Two mechanisms, hand-written plurals, uncatalogued strings (CC-CFG-04). |
| FR-47 | Partial | Three `MainSelection` cases are never constructed (CC-CFG-11). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Open | No test references these files (TST-CFG-01). |

## 7. Proposed fix order for this area

1. **Characterization tests first for the confirmed defects** (closes the test half of TST-CFG-01): tour finish keeps the
   current mode, `inactiveReasons` agrees with `isActive`, import respects `editingLocked`, approve-next stays in the
   visible list. These tests fail today.
2. **Fix BUG-CFG-01.** Initialise the tour's mode from the model, write only on an explicit choice, and replace the
   `Int` page with `TourPage` (OCP-CFG-04).
3. **Fix BUG-CFG-02.** Add `guardEditing()` and a safety copy to `RuleStore.importBackup`, and route the Advanced pane
   through one import entry. Coordinate with the models area.
4. **Move rule status into the store** (SRP-CFG-06, BUG-CFG-03): `inactiveReasons` as an enum next to `isActive`, and one
   owner classification type.
5. **Make the store publish a change signal** and have `Simulation` observe it, then delete the 22 view calls and stop
   `refresh()` writing use counts (SRP-CFG-09).
6. **Extract the list pipeline** (SRP-CFG-05, BUG-CFG-04): `RuleListQuery` in the models, tests, then a thin
   `RulesContentView`. Remove `default:` over `RuleSidebarItem` while there (OCP-CFG-02).
7. **Move file formats and panels behind ports** (SRP-CFG-04, DIP-CFG-01): `RulesFile`, `FilePickerPort`, icon provider.
8. **Move blocklist refresh and installed-apps planning into the models** (SRP-CFG-02, SRP-CFG-03, BUG-CFG-05).
9. **Remove development hooks from the production target** (DIP-CFG-02): sample rules, environment variables, service
   pin editor.
10. **Introduce a navigation model** (SRP-CFG-08, DIP-CFG-03, BUG-CFG-06) and delete the dead cases (CC-CFG-11).
11. **Narrow dependencies and table-drive settings** (ISP-CFG-01, OCP-CFG-01, OCP-CFG-03): a `SettingsStore`, a
    `SettingDescriptor` table, `CaseIterable` on the two enums.
12. **Split the files by responsibility** (SRP-CFG-01, SRP-CFG-07, CC-CFG-02) once their logic has left them.
13. **Tokens, text and errors** (CC-CFG-03, CC-CFG-04, CC-CFG-05, CC-CFG-06, CC-CFG-09, CC-CFG-10): `Theme.Spacing` and
    `SymbolTile`, one catalogue mechanism with plurals, an `ErrorPresenter`, then the 160-character formatter pass
    (CC-CFG-01) last so it does not hide the structural diffs.

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `SettingsView.swift` | file | 921 | split planned | By responsibility: row components, one file per pane group, text tables with their models, `InstalledAppsSheet` to the rules feature (SRP-CFG-01). |
| `RulesView.swift` | file | 550 | split planned | List pipeline to the models, then `RulesContentView`, blocklist table, `RuleLine` and `RuleRow` in their own files (SRP-CFG-05). |
| `GroupViews.swift` | file | 428 | split planned | One file per aggregate with its sheet: group, blocklist, profile (SRP-CFG-07). |
| `RulesContentView` | type | 383 | split planned | Nine responsibilities (section 3.1), 16 stored properties. |
| `RuleEditorView.body` | function | 68 | split planned | Process, Action, More options, Notes and Check are named sections and become views. |
| `DNSPane.body` | function | 64 | split planned | Primary, Secondary, Exceptions, Profiles, Problems and Test are named sections and become views. |
| `UpdatePane.body` | function | 63 | split planned | Configuration notice, available update, skipped versions and previous version are named sections. |
| `AdvancedPane.body` | function | 51 | split planned | Review, Packet filter, Statistics and Backup are named sections, and the backup actions move to a controller. |
| `RulesContentView.body` | function | 49 | split planned | The importer closure and the auto-approve handler leave for the model, which removes most of the modifier chain. |
| `GroupInspector.body` | function | 45 | one concept | A single `Form` of the group's fields. The importer and exporter leave under SRP-CFG-04, not for size. |
| `ProfileInspector.body` | function | 45 | split planned | "Networks that activate this profile" is a named section shared in spirit with `NewProfileSheet`, so it becomes `ProfileNetworksSection`. |
| `MainWindowView.body` | function | 42 | one concept | A `NavigationSplitView` with its modifiers. The routing closure moves to a navigation model (SRP-CFG-08). |
| `BlocklistInspector.body` | function | 41 | one concept | A `Form` of five sections. `facts` is a 13-line table that stays. |
| `NewProfileSheet.body` | function | 41 | split planned | The network list duplicates `ProfileInspector`'s and becomes the shared `ProfileNetworksSection`. |
| `AlertPane.body` | function | 41 | one concept | One pane of 12 rows. The length comes from the 160-character formatting and the table in OCP-CFG-01, not from a second job. |
| `Sections.swift` | file | 325 | split planned | Under 400 lines, but seven unrelated pages share one bucket name (SRP-CFG-07). |
| `RuleEditorView.swift` | file | 242 | split planned | `RuleOwnerInfo`, `RuleProcessIcon` and `RuleFactsGrid` are shared pieces used by four other files. |
| `WelcomeTourView.swift` | file | 284 | split planned | `AboutView` and `AppTile` are not part of the tour. |
| `ToolViews.swift` | file | 184 | split planned | `ToolCard` and `ToolNote` are shared components, the rest are three separate tools. |
| `SubscriptionViews.swift` | file | 148 | one concept | Online list management, its sheet and its status line. |
| `BackupViews.swift` | file | 117 | one concept | The restore wizard and the export menu are one backup feature. |
| `MainWindowView.swift` | file | 169 | one concept | The window shell, once routing leaves. |
