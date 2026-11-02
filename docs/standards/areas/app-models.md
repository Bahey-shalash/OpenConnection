# App models, AgentClient and app entry

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 53 findings below, 22 are closed,
> 31 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#mdl). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `app/Sources/OpenConnectionKit/Models/` (31 files), `app/Sources/AgentClient/`, `app/Sources/OpenConnectionApp/`,
`app/Package.swift`, `app/Tests/OpenConnectionKitTests` (19 files) and `app/Tests/AgentClientTests` (1 file). 54 files,
9,973 lines (6,225 source, 3,748 tests). 264 test functions. Views are audited in the ACT and CFG areas. Where a view file
matters for a model finding it is named and the finding is routed in the last section of the report.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Weak | `AppModel` (28 stored properties), `MonitorModel` (28), `RuleStore` (41 over six files) and `AlertCoordinator` (27) each own several features, and rule policy that belongs to PolicyCore or the service is re-implemented in the app. |
| O Open/closed | Mixed | Settings are a hand-written decoder per section (four places per new setting) and intervals are declared twice, but `MaintenanceKind`, `WidgetKind` and `DeepLinkAction` are closed enums with presentation tables. |
| L Liskov substitution | Mixed | Four protocols carry default bodies with observable effects, the seven protocols with several implementations have no contract suite, and failed reads become empty values. |
| I Interface segregation | Weak | `ConfigurationBackend` has 24 requirements and `PromptSource` 10. Models are configured after `init` through more than 30 public mutable closures and properties. |
| D Dependency inversion | Weak | There is no composition root. `AppModel` default arguments, property initialisers and a Scene initialiser build the adapters, models make their own `AgentClient`, `URLSession`, `FileManager` and `NWPathMonitor`, and demo and test doubles ship in the production target. |
| Clean code | Weak | 222 lines over 160 characters, 63 `try?` (21 in one file), two sleep spin loops, 19 unowned tasks, status text as `String` fields, and one `XCTestCase` lookup in production code. |
| Tests | Mixed | 264 tests with good breadth over the models and a real-service integration suite, but they are filed under round names, use sleeps, mix real XPC into unit suites, and pin at least one known defect as expected behaviour. |

## 1. Summary

- **`AppModel` is the application-wide aggregate.** It holds 17 collaborators, 9 navigation and feedback fields and a
  ticker (28 stored properties, [`AppModel.swift:9-41`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L9)).
  Its `wire()` method (56 lines, [`AppModel.swift:97-152`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L97))
  is the only place the alert, monitor, rule store, DNS and service models learn about each other (SRP-MDL-01).
- **`MonitorModel` is the largest single-class offender.** It does preference forwarding, two data sources, a poll
  schedule, five projections, daily totals, block counting, hiding and status text
  ([`MonitorModel.swift:244-430`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L244)). Three of its
  defects are confirmed below (BUG-MDL-02, 05, 06) (SRP-MDL-02).
- **`RuleStore` is one type spread over six files** with 41 stored properties and three jobs: a local repository, a
  mirror of the policy service, and the holder of all settings
  ([`RuleStore.swift:89-162`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L89)) (SRP-MDL-03).
- **Policy lives in the app in at least five places** that PolicyCore, the service or the resolver already own: a four-prefix
  local network test, DNS validation, rule authoring precedence, rule activity and profile switching (SRP-MDL-05).
- **A failed read becomes an empty result.** `RuleStore.init` uses `try? persistence.load()` and the next `persist()`
  overwrites the file ([`RuleStore.swift:154`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L154)).
  `DestinationLog.load` and `RuleStore.attach` do the same (CC-MDL-04, BUG-MDL-01, 08, 14).
- **No composition root.** The real root is a SwiftUI `Scene` initialiser
  ([`Scenes.swift:10-16`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L10)). `AppModel.init` builds
  `SystemNotifier`, `CarbonHotKeys`, `SystemAdminAuthorizer` and a backup vault from default arguments, and the shipped
  composition never passes a DNS tester or a list fetcher, so "Run Test" cannot work (DIP-MDL-01, BUG-MDL-09).
- **Production source contains `XCTestCase`.** `SystemNotifier.available` asks `NSClassFromString("XCTestCase")`
  ([`Notifier.swift:29`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L29)). It exists because `AppModel()`
  builds a real notifier in tests (DIP-MDL-06).
- **Demo and test code ships.** `Simulation`, `SampleData`, `DemoData` (with two `try!` and 9 `[String: Any]` lines),
  `RoutingPromptSource`, `RecordingNotifier`, `FixedAuthorizer` and `StoreHistorySource` are production types
  (DIP-MDL-06).
- **Call-order protocols everywhere.** `simulation.refresh()` is called from 33 sites, 26 of them in views, after every rule
  change. Twelve `AlertCoordinator` members must be assigned after `init` or the model silently misbehaves (CC-MDL-12,
  ISP-MDL-02).
- **Errors are text.** The service's machine codes are matched with `why.contains("process-running")` and similar, status is a
  `String` property on seven models, and 34 user messages interpolate `\(error)` (CC-MDL-05).
- **Tests are filed by round, not by type.** `ThirdPassTests.swift` holds nine suites, `FourthPassTests.swift` five and
  `FifthPassTests.swift` two. Seven sleeps, real XPC listeners in unit suites and fakes inside test files remain
  (TST-MDL-01 to 06).
- **What is sound:** the pinned XPC client with reply validation, the pure aggregation and form types, the revision-checked
  remote operation queue, and the ports for hot keys, notifications, authorisation, updates and system extensions
  (section 5).

## 2. File inventory

Code lines exclude comments and blank lines. Verdicts: Keep, Split (by responsibility), Move (to another module), Remove
(not production).

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Models/AppModel.swift` | 205 | `AppModel` | Aggregate of 17 models, wiring, deep links, quick controls, ticker, default paths | all models, AppKit | Split (dissolve) |
| `Models/MonitorModel.swift` | 375 | `MonitorModel`, `MonitorConnection`, `MonitorRow`, `MonitorAggregator`, `PrivateRelay`, `ByteFormat`, 6 small types | Connection view values, pure aggregation, polling model | PolicyService, ConnectionHistory | Split |
| `Models/AlertCoordinator.swift` | 435 | `AlertCoordinator`, `AlertRuleBuilder`, `AlertChoice`, `AlertToken`, `GeneralAlert`, `IPAddressText` | Alert queue, countdown, answering, identity panel, cancel, rule authoring | PolicyCore, AgentClient | Split |
| `Models/AppSettings.swift` | 471 | `AppSettings` and 11 sections, 14 vocabulary enums, `DNSResolverChoice`, `DNSSettings`, `DNSPresets` | Persisted settings schema, DNS configuration and its validation | PolicyCore, Darwin | Split |
| `Models/RuleStore.swift` | 377 | `RuleStore`, `PersistedState`, `JSONFilePersistence`, `RuleMetadata`, `GroupMetadata`, `StoreError` | Local repository, persistence, settings holder, activity and expiry | PolicyCore, PolicyService | Split |
| `Models/RuleStoreRemote.swift` | 262 | `RuleStore` extension, `SettingsEnvelope` | Service mirror, operation queue, push, poll, settings sync | AgentClient | Split |
| `Models/Services.swift` | 321 | 7 protocols, `AlertRequest`, `SignatureIssue`, `ActivationState`, stubs, `AgentClient` conformances | Ports and their defaults, prompt value type, text tables | AgentClient, PolicyService | Split |
| `Models/ServiceConnection.swift` | 105 | `ServiceConnection` | Connection settings, pin building, supervised polling | AgentClient | Split |
| `Models/ProfileController.swift` | 142 | `ProfileController`, `ActivationModel`, `NotYetRequestedActivator` | Profile edits and switching, extension activation | PolicyCore | Split |
| `Models/Simulation.swift` | 142 | `Simulation`, `RoutingPromptSource`, `SampleData` | Synthetic flows, prompt routing, sample rules | PolicyCore | Remove from production |
| `Models/DemoData.swift` | 111 | `DemoData`, `DemoTrafficSource`, `DemoDNSSource` | Fake geo and DNS data | PolicyService | Remove from production |
| `Models/Backup.swift` | 183 | `BackupController`, `SystemAdminAuthorizer`, `DirectoryBackupVault`, `BackupError` | Restore wizard, admin authorisation, copy vault | Security, PolicyCore | Split |
| `Models/Updates.swift` | 175 | `UpdateModel`, `PackageUpdater`, `UnconfiguredUpdater`, `UpdateEndpoint` | Update state, port, adapter, endpoint | OpenConnectionUpdater | Split |
| `Models/DNS.swift` | 183 | `DNSDashboardModel`, `DNSSource`, card and sample types | DNS dashboard model and log | PolicyService | Keep (one screen's model) |
| `Models/DestinationLog.swift` | 159 | `DestinationLog`, `DestinationRecord` | Destination rows, CSV format, file I/O | Foundation | Split |
| `Models/DestinationActions.swift` | 140 | `DestinationStatus`, `RuleStore` extension, `DestinationLog` extension | Rule status by engine, block and allow actions, Finder and Numbers | AppKit, PolicyCore | Split |
| `Models/RuleDraft.swift` | 214 | `RuleDraft`, `IdentityDraft`, `ValidationIssue` | Rule editor form value and validation | PolicyCore | Keep |
| `Models/RuleQuery.swift` | 151 | `RuleQuery`, `RuleSidebarItem`, `MaintenanceKind` | Sidebar queries and tables | PolicyCore | Keep |
| `Models/RuleSummary.swift` | 59 | `RuleSummary` | One-line rule text | PolicyCore | Keep |
| `Models/TemporaryVerdicts.swift` | 84 | `TemporaryVerdicts` | Timed allow and deny rules | PolicyCore | Keep |
| `Models/Subscriptions.swift` | 104 | `SubscriptionText`, `ServiceText`, `RuleStore` extension | Subscription calls, service error text | AgentClient | Split |
| `Models/BuiltInBlocklists.swift` | 79 | `BuiltInBlocklists`, `RuleStore` extension | Shipped lists and their install | PolicyCore | Keep |
| `Models/Geo.swift` | 98 | `GeoMapModel`, `GeoMarker`, `GeoAttribution` | Map model | PolicyService | Keep |
| `Models/MyLocationProvider.swift` | 87 | `MyLocationProvider` | Own location by public address or time zone | Network, GeoLookup | Split (adapter out) |
| `Models/HotKeys.swift` | 99 | `HotKeyCombo`, `CarbonHotKeys`, `HotKeyCoordinator`, `HotKeyValidation` | Combo value, port, Carbon adapter, coordinator | Carbon, AppKit | Split (adapter out) |
| `Models/Notifier.swift` | 46 | `UserNotifying`, `SystemNotifier`, `RecordingNotifier`, `RuleActionDispatcher` | Port, adapter, double, rule actions | UserNotifications, AppKit | Split |
| `Models/CodeSignature.swift` | 58 | `CodeSignatureInfo` | Signature reading, SHA-256, VirusTotal link | Security, AppKit | Move to an adapter |
| `Models/Dashboard.swift` | 76 | `WidgetKind`, `DashboardLayout`, `DailySummary` | Widget table and paging | Foundation | Keep |
| `Models/DeepLink.swift` | 80 | `DeepLink`, `SettingsPane`, `NavigationRequest` | Link parsing | Foundation | Keep |
| `Models/RegistrableDomain.swift` | 22 | `RegistrableDomain` | Public suffix lookup with global list | TrafficStats | Move (global state) |
| `Models/Localization.swift` | 2 | `tr` | String lookup | Foundation | Keep (see CC-MDL-07) |
| `AgentClient/AgentClient.swift` | 305 | `AgentClient`, `ReplyGate`, `ChangeReceiver`, `AgentClientError` | Pinned XPC client and 41 typed calls | NSXPC, PolicyService, identity | Keep (one concept) |
| `OpenConnectionApp/main.swift` | 19 | `OpenConnectionApp` | `@main`, activator factory | OpenConnectionKit, DNSResolver | Keep, move logic out |
| `Package.swift` | 13 | none | Targets and products | six local packages | Keep (see DIP-MDL-05) |

Tests:

| File | Lines | Suites | Verdict |
|---|---|---|---|
| `OpenConnectionKitTests/ThirdPassTests.swift` | 478 | 9: `DeepLinkTests`, `HotKeyTests`, `DashboardLayoutTests`, `MaintenanceTests`, `DNSModelTests`, `RegistrableDomainTests`, `LocalizationTests`, `ServiceFeatureTests`, `CancelAndScopeTests` | Split by type, rename |
| `OpenConnectionKitTests/FourthPassTests.swift` | 381 | 5: `LifetimeMenuTests`, `AlertToRuleTests`, `UpdaterTests`, `BackupWizardTests`, `ChangeProtectionTests` | Split by type, rename |
| `OpenConnectionKitTests/FifthPassTests.swift` | 272 | `GeoMapTests`, `DNSDashboardTests`, `FakeDNS` | Split by type, rename |
| `OpenConnectionKitTests/ServiceBackedTests.swift` | 472 | `RemoteStoreTests`, `ServiceAlertTests`, `ServiceMonitorTests`, `ActivationFactoryTests`, `FakeBackend`, `FakeTraffic` | Split, move fakes |
| `OpenConnectionKitTests/ModelTests.swift` | 238 | 6 suites (`ProfileControllerTests`, `SettingsTests`, `ActivationTests`, `ServiceConnectionTests`, `SimulationTests`, `ActivationRefreshTests`) | Split by type |
| `OpenConnectionKitTests/SpecAlertTests.swift` | 304 | 5 suites, `Spec` prefix | Rename after types |
| `OpenConnectionKitTests/RealServiceTests.swift` | 166 | `RealServiceTests` (3 tests, real service over anonymous XPC) | Tag as integration |
| `OpenConnectionKitTests/` other 9 files | 1,141 | one or two suites each, named after a type or feature | Keep |
| `OpenConnectionKitTests/TestSupport.swift` | 34 | `ManualClock`, `makeStore`, `FakeSource` | Keep, grow into a support module |
| `AgentClientTests/AgentClientTests.swift` | 388 | `AgentClientTests` (14 tests, real XPC listener in process) | Keep, tag as integration |

## 3. Responsibility maps of the major types

### 3.1 `AppModel` ([`AppModel.swift:8-232`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L8), 28 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Owns 17 feature models and services | [9-26, 41](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L9) | `store`, `router`, `alerts`, `monitor`, `profiles`, `activation`, `simulation`, `service`, `verdicts`, `notifier`, `ruleActions`, `dnsTester`, `updates`, `backup`, `dns`, `destinations`, `fetcher`, `hotKeys` | everything |
| Builds adapters from default arguments | [43-58](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L43) | none | `SystemNotifier`, `CarbonHotKeys`, `SystemAdminAuthorizer`, `DirectoryBackupVault`, `StubSystemExtensionActivator` |
| Wires models to each other with closures | [97-152](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L97) | none | 8 models, `NSApplication.shared` |
| Deep links and navigation requests | [30-40, 70-95](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L70) | `navigation`, `settingsPane`, `linkMessage`, `ruleSearchRequest`, `pendingSubscriptionURL` | `DeepLink`, `monitor`, `store` |
| Window opening callbacks | [35-37](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L35) | `windowOpener`, `settingsOpener` | views |
| One-second ticker (alerts, updates, expiry, destination save) | [158-190](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L158) | `ticker` | `alerts`, `updates`, `store`, `destinations` |
| Service connection start | [163-167](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L163) | none | `ServiceConnection` |
| Built-in blocklist install once | [170-175](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L170) | `notice` | `store`, `FileManager` |
| Quick controls (filter, block all, mode, profile) | [192-210](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L192) | none, writes into `store.settings` | `store`, `simulation`, `profiles` |
| DNS test | [212-216](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L212) | `dnsTestResult` | `dnsTester` |
| Global shortcuts | [59-68](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L59) | none | `hotKeys` |
| Default file locations and environment override | [219-231](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L219) | none | `FileManager`, `ProcessInfo` |

### 3.2 `MonitorModel` ([`MonitorModel.swift:244-430`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L244), 28 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Preference facade over `AppSettings.Monitor` | [258-268](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L258) | `readPreferences`, `writePreferences` | `AppModel.wire` closures |
| Two data sources with different semantics | [246-248, 336-338, 351-405](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L351) | `source`, `trafficSource`, `locate` | `TrafficSource`, `HistorySource` |
| Poll schedule (light and full, watcher count) | [333-349, 354-358](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L333) | `watchers`, `idleFullRefresh`, `lastFull`, `busy` | views call `watch()` and `unwatch()` |
| Filtered projections recomputed on each read | [286-331](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L286) | none (computed) | `MonitorAggregator`, `geo` |
| Daily totals and blocked count for Control Center | [305-323, 370-374](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L305) | `recent`, `daily`, `blocklistRuleIDs` | `AppModel.wire` closure |
| Hide with confirmation | [277, 411-429](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L411) | `pendingHide` | `TrafficSource.hide` |
| Rule actions on every fetch | [373, 397](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L373) | `onConnections`, `onRuleUse` | `RuleActionDispatcher`, `DestinationLog` |
| Owns the map model and the own-location provider | [273-275](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L273) | `geo`, `here` | `GeoMapModel`, `MyLocationProvider` (network) |
| Status and error text | [256, 379-381, 390, 394, 418-425](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L256) | `status`, `statisticsProblem` | `ServiceText` |

### 3.3 `RuleStore` (six files, 41 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Local repository: add, update, delete, groups, profiles, import | [`RuleStore.swift:199-393`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L199) | `policy`, `profiles`, `ruleMetadata`, `groupMetadata` | `Configuration.validate()` |
| Persistence | [`RuleStore.swift:55-80, 421-424`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L421) | `persistence`, `lastError` | `JSONFilePersistence` |
| Holder of all settings and the edit lock | [`RuleStore.swift:104-107`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L104) | `settings`, `editingLocked` | every model through closures |
| Activity and expiry rules | [`RuleStore.swift:188-197, 273-281`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L188) | `expiredTemporary` | clock |
| Mirror of the service: attach, detach, reload | [`RuleStoreRemote.swift:62-138`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L62) | `backend`, `isRemote`, `knownRevision`, `localBackup`, `partialBlocklists` | `ConfigurationBackend` |
| Operation queue and flush | [`RuleStoreRemote.swift:20-56`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L20) | `pendingOps`, `flushing`, `lastChangeFailed`, `syncMessage` | `ConfigurationBackend` |
| Settings and metadata push | [`RuleStoreRemote.swift:263-303`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L263) | `settingsPushTask`, `settingsPushInFlight`, `knownSettingsRevision` | `SettingsEnvelope` |
| Pushed hints and polling | [`RuleStoreRemote.swift:205-251`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L205) | `pushActive`, `lastPushSequence`, `pollCounter` | `ChangeNotification` |
| Active profile sync | [`RuleStoreRemote.swift:142-171`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L142) | `profileRequestID`, `profileTask`, `activeProfileState` | `setActiveProfile` |
| Seven service status mirrors | [`RuleStoreRemote.swift:163-203`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L163) | `networkStatus`, `filterVerification`, `trafficStatus`, `subscriptions`, `codeRequirements`, `logCategories`, `lastRecrypt` | service |
| Destination block and allow actions | [`DestinationActions.swift:47-146`](../../../app/Sources/OpenConnectionKit/Models/DestinationActions.swift#L47) | none | rule authoring precedence |
| Built-in lists, subscriptions, backup restore | [`BuiltInBlocklists.swift:53-92`](../../../app/Sources/OpenConnectionKit/Models/BuiltInBlocklists.swift#L53), [`Subscriptions.swift:45-94`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L45), [`Backup.swift:196-211`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L196) | none | each file's feature |

### 3.4 `AlertCoordinator` ([`AlertCoordinator.swift:234-533`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L234), 27 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Queue of connection and general alerts | [279-304](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L279) | `pending`, `generalAlerts`, `lastCurrent` | `PromptSource` |
| Defaults for the current alert | [306-325](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L306) | `choice`, `shownAt` | `AlertRuleBuilder`, `settings` closure |
| Answering with a rule | [340-391](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L340) | `busy`, `status`, `automaticAnswer` | `PromptSource`, `RuleAuthoring` |
| Countdown and automatic answer | [505-532](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L505) | `remainingSeconds`, `totalSeconds`, `autoDecisions` | `notifier` |
| Identity-change panel | [458-503](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L458) | `identityCheckDisabled` | `PromptSource` |
| Cancel and ended processes | [400-456](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L400) | `terminated` | `PromptSource` |
| Minimise | [327-330](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L327) | `isMinimized`, `keepMinimized` | views |
| Notifications | [299-302](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L299) | `notifier`, `notificationsEnabled`, `appIsActive` | `UserNotifying` |
| Rule authoring, scopes and lifetimes (`AlertRuleBuilder`, a separate pure type in the same file) | [31-218](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L31) | none | PolicyCore |

### 3.5 `AgentClient` ([`AgentClient.swift:77-350`](../../../app/Sources/AgentClient/AgentClient.swift#L77))

One concept: a code-pinned `NSXPCConnection` with reply validation and 41 typed calls. Transport (`request`, `ReplyGate`,
`register`, `failConnection`, lines 304-349) is separate from the typed wrappers (lines 115-302). The wrappers are repetitive
but cohesive. Five protocols in `Models/` are conformed to by extension, which is the right direction (consumers own the port).

## 4. Findings

### 4.1 Single responsibility

#### SRP-MDL-01 `AppModel` is the application-wide aggregate and the only wiring site
- **Severity:** High
- **Rules:** FR-01, FR-02, FR-06
- **Where:** [`AppModel.swift:9-41`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L9), [`AppModel.swift:97-152`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L97)
- **Evidence:** 28 stored properties. The first six are
  ```swift
  public let store: RuleStore
  public let router = RoutingPromptSource()
  public let alerts = AlertCoordinator()
  public let monitor = MonitorModel()
  public let profiles: ProfileController
  public let activation: ActivationModel
  ```
  and `wire()` makes 24 closure and property assignments across eight of them. Every view takes `AppModel` and reaches into it
  (`model.store.settings.dns`, [`main.swift:14`](../../../app/Sources/OpenConnectionApp/main.swift#L14)).
- **Why it matters:** the path "alert answered, rule saved, service notified, simulation refreshed" exists only inside
  `wire()`. It cannot be tested without building the whole graph, and the existing tests do that with `AppModel()` and its
  real defaults. A change to any feature edits this file.
- **Fix direction:** dissolve into feature models owned by the composition root. Each wiring block in `wire()` moves to the
  model it feeds (alert wiring to the alert feature, monitor wiring to the monitor feature). Navigation and deep links become
  one `Navigator`. Views read the model they use.
- **Status:** wave 6 part A. The wiring is in `AppGraph` and startup in `AppLifecycle`, links in `Navigator`, the quick controls in `QuickControls`. `AppModel` is a holder of 72 code lines that forwards for views; it goes in part B.

#### SRP-MDL-02 `MonitorModel` carries seven jobs and two data sources
- **Severity:** High
- **Rules:** FR-02, FR-03, FR-09, FR-36
- **Where:** [`MonitorModel.swift:244-430`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L244)
- **Evidence:** see the map in 3.2. `refresh(traffic:light:)` fetches five calls, converts rows, fills `recent`, `daily`,
  `chart`, `connections`, hidden counts and status text, and calls `onConnections` in one 34-line method
  ([`MonitorModel.swift:351-384`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L351)). A second
  `refresh(history:)` and `apply(_:)` serve only demo and test data. `records`, `rows`, `totals` and `privateRelayCount`
  re-filter up to 1,000 connections on every read.
- **Why it matters:** three confirmed defects live here (BUG-MDL-02, 05, 06) because totals, filters and fetching are
  entangled with one range preference. The demo path keeps `locate` and `HistorySource` in a security tool's model.
- **Fix direction:** `MonitorFeed` (poll schedule, fetch, map rows), `MonitorProjection` (filters, rows, totals as pure
  functions of connections and preferences, observed not recomputed by hand), `DailySummary` provider for Control Center,
  and `HideConnections` as its own intent. The local-history source leaves production.
- **Status:** wave 6 part A. `MonitorFeed` holds the schedule, the fetch, the block count and hiding; `MonitorScreenModel` the preferences, filters and lists. The local-history source stays until demo code leaves production (item 8).

#### SRP-MDL-03 `RuleStore` is a repository, a service mirror and the settings holder in one type
- **Severity:** High
- **Rules:** FR-02, FR-05, FR-11
- **Where:** [`RuleStore.swift:89-162`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L89), [`RuleStoreRemote.swift:17-303`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L17)
- **Evidence:** 41 stored properties, fourteen of them `@ObservationIgnored` flags and tasks. The mode is five Booleans and
  optionals: `isRemote`, `applyingRemote`, `flushing`, `settingsPushInFlight`, `pushActive`. The type is split over
  `RuleStore.swift`, `RuleStoreRemote.swift`, `DestinationActions.swift`, `BuiltInBlocklists.swift`, `Subscriptions.swift`
  and `Backup.swift` as extensions, so the file split follows features while the state is shared.
- **Why it matters:** every setting change goes through `RuleStore.settings.didSet`, which persists or schedules a push.
  Remote and local mode share mutation code with `if isRemote` branches. A reader cannot see which flag combinations are
  possible.
- **Fix direction:** a `ConfigurationMirror` (state enum: local, attaching, remote, with the queue and push owned inside), a
  `RuleRepository` for local rules, and a typed `SettingsStore`. The six extension files become the features' own
  services calling the repository.
- **Status:** wave 6 part A. `RuleRepository`, `ConfigurationMirror` (a state enum of local, remote and away, with the queue, `ServiceSettingsSync` and `ServiceStatus`) and `SettingsStore`. `RuleStore` builds the three and forwards. There is no attaching state: `attach` stays local until the snapshot is in hand, as before. The extension files are extensions of the repository and the mirror, not services of their own yet.

#### SRP-MDL-04 `AlertCoordinator` joins queue, countdown, answering, identity and cancel
- **Severity:** Medium
- **Rules:** FR-02, FR-05, FR-07
- **Where:** [`AlertCoordinator.swift:234-533`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L234)
- **Evidence:** 27 stored properties, 12 of them public closures or collaborators that `AppModel.wire` must assign
  ([`AlertCoordinator.swift:242-258`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L242)).
  `automaticAnswer` is a stored flag that carries "this answer came from the timer" into `submit`
  ([`AlertCoordinator.swift:343, 349, 522`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L343)).
- **Why it matters:** a timer-driven deny and a user click share one code path through a mutable field, and the countdown
  loses its state on a failed answer (BUG-MDL-03).
- **Fix direction:** `AlertQueue` (pending, current, defaults), `AlertCountdown` (a deadline, not a tick count), and an
  `AlertAnswer` value passed into `submit` that says who answered. Identity and cancel become their own small model.
- **Status:** wave 6 part A. `AlertQueue`, `AlertCountdown`, `AlertAnswering` with an `AlertAnswer` value, `AlertIdentityReview` and `AlertCancellation`, run by `AlertCoordinator`. The countdown still counts ticks: a deadline changes what the user sees when the ticker is throttled (DIP-MDL-03).

#### SRP-MDL-05 Rules that PolicyCore, the service or the resolver own are re-implemented in the app
- **Severity:** High
- **Rules:** FR-04, FR-10
- **Where:** see the list below.
- **Evidence:**
  1. Local network test: `["127.", "::1", "10.", "192.168."].contains(where: { c.remoteAddress.hasPrefix($0) })`
     ([`MonitorModel.swift:137`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L137)). PolicyCore
     already classifies RFC 1918, link-local and unique-local ranges ([`IPAddress.swift:33`](../../../policy-core/Sources/PolicyCore/IPAddress.swift#L33)),
     and the service rows carry a `.localNetwork` location kind (BUG-MDL-06).
  2. DNS configuration rules: `DNSSettings.normalizedDomain` says "Same rules as the DNS proxy"
     ([`AppSettings.swift:437-451`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L437)) and
     `DNSResolverChoice.validate` repeats the resolver package's pin and port checks
     ([`AppSettings.swift:336-366`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L336), compare
     [`Model.swift:20`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L20)).
  3. Rule precedence knowledge: `destinationAllowPriority = 1` with the comment "spec row 7: only rules above Regular ... beat a
     blocklist hit"
     ([`DestinationActions.swift:53`](../../../app/Sources/OpenConnectionKit/Models/DestinationActions.swift#L53)), priority 1 for timed
     verdicts ([`TemporaryVerdicts.swift:52`](../../../app/Sources/OpenConnectionKit/Models/TemporaryVerdicts.swift#L52)), and the
     "which rules oppose this one" closure `pair` written twice
     ([`DestinationActions.swift:110, 131`](../../../app/Sources/OpenConnectionKit/Models/DestinationActions.swift#L110)).
  4. Rule activity and expiry: `RuleStore.isActive` decides whether a rule applies by filter flag, group, profile and
     deadline ([`RuleStore.swift:188-197`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L188)), and the
     ticker deletes expired rules every 30 ticks ([`AppModel.swift:186`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L186)).
  5. Profile switching: `ProfileController.activate` and `networkChanged` apply `allowProfileSwitching` and the
     unknown-network choice ([`ProfileController.swift:58-83`](../../../app/Sources/OpenConnectionKit/Models/ProfileController.swift#L58)),
     which the service also decides ([`ConfigurationService.swift:288-334`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L288)).
  6. Authorisation thresholds: `request.userID >= 500 || request.userID == 201`
     ([`AlertCoordinator.swift:130`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L130)).
- **Why it matters:** the displayed "Active", "Blocked" and "local" can disagree with what the service decides, and the
  Monitor "Include local network" switch already does (BUG-MDL-06). Each copy changes separately.
- **Fix direction:** expose `isLocalNetwork` and rule activity from PolicyCore, DNS validation from the resolver package, and
  a `RuleAuthoring` policy type (named priorities, opposing-rule matching) in PolicyCore. The app calls them and shows the
  result. The service stays the final authority for profile switching, and the app gate becomes a UI hint only.

#### SRP-MDL-06 `ServiceConnection` mixes configuration, pin building and a supervised polling loop
- **Severity:** Medium
- **Rules:** FR-05, FR-39
- **Where:** [`ServiceConnection.swift:9-120`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L9)
- **Evidence:** 19 stored properties. State is `authenticated`, `busy`, `configured` (computed by `try? configuration()`),
  `reconnectAutomatically` and `status`. `connect()` is 44 lines: it builds the client, then runs a loop that fetches
  prompts only to test the link (`_ = try await next.fetchPrompts()`, line 79), reconnects by calling `connect()` from
  inside its own task (line 102) and keeps a dead variable (`first`, lines 75, 105, 108). The development hash pin
  (`useExactDevelopmentHash`, `developmentHash`, lines 13-14, 53-63) is part of the production type.
- **Why it matters:** the connection states are implied by flags. The prompts are fetched twice per poll (here and in
  `alerts.refresh()`). Every transient XPC error runs the full detach and attach path (BUG-MDL-04).
- **Fix direction:** an enum `ServiceLinkState` (notConfigured, connecting, connected(principal), reconnecting(after)) driven
  by a supervisor with an injected clock, a health call that is not `fetchPrompts`, and the development pin supplied only by
  a development composition.

#### SRP-MDL-07 Several files hold unrelated concepts
- **Severity:** Low
- **Rules:** FR-11
- **Where:** `Services.swift` (ports for prompts, history, configuration, traffic, DNS test, subscription fetch, system
  extension activation, plus `AlertRequest` and four text tables), `ProfileController.swift` (also `ActivationModel`),
  `Notifier.swift` (port, adapter, recording double, dispatcher), `Simulation.swift` (simulation, prompt router, sample rules),
  `Updates.swift` (endpoint, port, adapter, model), `AppSettings.swift` (vocabularies and the DNS settings, see the appendix).
- **Evidence:** `Services.swift:210-228` declares `PromptSource`, `:273` `HistorySource`, `:291` `DNSLookupTesting`, `:298`
  `SubscriptionFetching`, `:307` `ConfigurationBackend`, `:366` `TrafficSource` in one file.
- **Why it matters:** a reader looking for the alert port opens a 380-line file of eight concepts. Files that cannot be named
  without "Services" or "Models" break FR-11.
- **Fix direction:** one file per port, with the `AgentClient` conformance beside it. `ActivationModel` to its own file.

### 4.2 Open/closed

#### OCP-MDL-01 Every new setting edits four places and several tables are declared twice
- **Severity:** Medium
- **Rules:** FR-14, FR-23
- **Where:** [`AppSettings.swift:50-212`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L50), [`Updates.swift:41-45`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L41), [`Subscriptions.swift:6-10`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L6)
- **Evidence:** `General`, `ControlCenter`, `Alert`, `Monitor` and `Update` each have a stored property, a `decodeIfPresent`
  line, a `Keys` case, and (for `Alert`) an `encode` line. `UpdateInterval` and `SubscriptionInterval` are the same
  three-case table (hourly, daily, weekly) with raw values 3600, 86400, 604800. `LifetimeOption.legacy` lists the same
  durations as numbers ([`AppSettings.swift:30-31`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L30)).
- **Why it matters:** the sections `Profiles`, `Security`, `Notifications`, `Advanced` and `HotKeys` use synthesised
  `Decodable`, so adding a field to one of them breaks decoding of every saved configuration (see BUG-MDL-01).
- **Fix direction:** one `SettingKey<T>` registry with owner, default and version, as FR-40 asks, and a shared interval type.

#### OCP-MDL-02 `default:` and stringly outcomes over app vocabularies
- **Severity:** Low
- **Rules:** FR-13
- **Where:** [`AlertCoordinator.swift:91`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L91) (`AlertScopeKind`),
  [`RuleQuery.swift:121`](../../../app/Sources/OpenConnectionKit/Models/RuleQuery.swift#L121) (`RuleSidebarItem`),
  [`Subscriptions.swift:36-41`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L36) (`r.outcome` as `"updated"`, `"notModified"`, `"skipped"`),
  [`MonitorModel.swift:54, 63`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L54) (`MonitorOutcome(rawValue:)` with an `.unknown` fallback).
- **Evidence:** 15 `default:` in scope. Seven are over external enums (`LifetimeOption`, `SignatureKind`, `ServiceReplyError`)
  and four are `DeepLink` boundary mappings to a closed enum with `.unsupported`, which FR-13 allows. Two are real app-enum
  cases.
- **Why it matters:** a new `RuleSidebarItem` silently gets the name sort.
- **Fix direction:** list the cases. Map the service's outcome strings once to an enum with `unknown(raw)`.

### 4.3 Liskov substitution

#### LSP-MDL-01 Protocol extensions give observable defaults to requirements
- **Severity:** Medium
- **Rules:** FR-21
- **Where:** [`Services.swift:229-240`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L229) (`PromptSource`),
  [`Services.swift:335-355`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L335) (`ConfigurationBackend`),
  [`Geo.swift:119-121`](../../../app/Sources/OpenConnectionKit/Models/Geo.swift#L119) (`TrafficSource`),
  [`Services.swift:60-62`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L60) (`SystemExtensionActivating`).
- **Evidence:**
  ```swift
  public func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] { [request.id] }
  public func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
      try await respond(to: request, action: action); return PromptOutcome()
  }
  ```
  A conformer that does not implement the rule variant accepts an answer with a rule and drops the rule. A default
  `cancel` reports the request as cancelled. `ConfigurationBackend` has 18 default bodies that throw "does not offer this".
- **Why it matters:** a source that forgets `respond(...rule:)` compiles and loses the user's rule silently, with
  `PromptOutcome()` saying nothing was stored and nothing wrong.
- **Fix direction:** split optional capabilities into their own protocols (`PromptRuleStoring`, `PromptCancelling`,
  `SubscriptionManaging`, `DiagnosticsLogging`) and test for them by conformance.

#### LSP-MDL-02 Substituting `InMemoryPersistence` hides load failures
- **Severity:** Low
- **Rules:** FR-19, FR-20
- **Where:** [`RuleStore.swift:56-80`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L56)
- **Evidence:** `ConfigurationPersisting.load()` throws for a bad file, but the only consumer is `try? persistence.load()`.
  No test exercises the throw (section 4.7).
- **Why it matters:** the contract says "throws on failure", the caller treats it as "empty", and only the in-memory double
  is ever tested.
- **Fix direction:** make the caller handle the throw (CC-MDL-04) and add a contract suite for both implementations.

### 4.4 Interface segregation

#### ISP-MDL-01 Two fat ports
- **Severity:** Medium
- **Rules:** FR-26
- **Where:** [`Services.swift:307-334`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L307) (`ConfigurationBackend`, 24 requirements),
  [`Services.swift:210-228`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L210) (`PromptSource`, 10).
  `SoftwareUpdating` has 8, `SystemExtensionActivating` 6, `DNSSource` and `TrafficSource` 5 each.
- **Evidence:** `RuleStore` holds a `ConfigurationBackend` and uses 24 methods across six features. The test fake
  `FakeBackend` must implement or inherit them all.
- **Why it matters:** a subscriptions change edits the same protocol as rule operations. Faking one feature means faking
  all.
- **Fix direction:** `ConfigurationOperations` (revisions, snapshot, apply, settings), `ProfileService`, `SubscriptionService`,
  `DiagnosticsService`, `ChangeStream`, each at most 7 requirements, all implemented by `AgentClient`.

#### ISP-MDL-02 Models are wired after `init` through public mutable closures
- **Severity:** Medium
- **Rules:** FR-06, FR-27, FR-30
- **Where:** [`AlertCoordinator.swift:242-258`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L242) (12),
  [`MonitorModel.swift:246-282, 309, 341`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L246) (9),
  `ServiceConnection` (`onClient`, `onPoll`, `retryDelay`, `reconnectAutomatically`, `serviceName`, `developerTeam`, ...),
  `Simulation`, `TemporaryVerdicts.loginSessionID`, `DNSDashboardModel.includeOtherUsers`, `UpdateModel`.
- **Evidence:**
  ```swift
  public var settings: () -> AppSettings.Alert = { AppSettings.Alert() }
  public var activeProfileID: () -> String? = { nil }
  public var markNewRulesUnapproved: () -> Bool = { false }
  public var appIsActive: () -> Bool = { false }
  ```
  Each default is a plausible value. If `wire()` forgets one, nothing fails.
- **Why it matters:** an unwired `authoring` means an answered alert saves no rule and still says "Allowed". The default
  `markNewRulesUnapproved = { false }` approves rules that the setting says to hold back.
- **Fix direction:** constructor injection of small capability values. A model that cannot be built without its inputs.

#### ISP-MDL-03 The composition reaches through `AppModel`
- **Severity:** Low
- **Rules:** FR-25
- **Where:** [`main.swift:14-17`](../../../app/Sources/OpenConnectionApp/main.swift#L14), [`Scenes.swift:23-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23)
- **Evidence:** `DeploymentActivator(controller: DeploymentController(), dnsSettings: { model.store.settings.dns }, ...)` and a
  closure that writes `model.store.settings.dnsProxy` and calls `pushSettingsNow()`. `DemoData.installGeoAndDNS(in: AppModel)`
  names the root as well.
- **Why it matters:** the entry point holds logic (a compare and a write), so it is not the empty root FR-01 wants.
- **Fix direction:** pass a `DNSProxySettingsPublisher` capability built in the root.

### 4.5 Dependency inversion

#### DIP-MDL-01 There is no composition root
- **Severity:** High
- **Rules:** FR-30, FR-36
- **Where:** [`Scenes.swift:10-16`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L10), [`AppModel.swift:43`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L43), [`AppModel.swift:9-23`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L9)
- **Evidence:**
  ```swift
  public init(persistence: any ConfigurationPersisting = InMemoryPersistence(), activator: (any SystemExtensionActivating)? = nil, ...
              notifier: (any UserNotifying)? = nil, hotKeyRegistrar: (any HotKeyRegistering)? = nil,
              adminAuthorizer: any AdminAuthorizing = SystemAdminAuthorizer(), ...
  ```
  The init signature is 623 characters on one line. Inside it: `notifier ?? SystemNotifier()`,
  `hotKeyRegistrar ?? CarbonHotKeys()`, `DirectoryBackupVault(directory: Self.defaultBackupDirectory())`. Property initialisers
  build `RoutingPromptSource()`, `AlertCoordinator()`, `MonitorModel()`, `ServiceConnection()`, `DNSDashboardModel()`. The Scene
  initialiser calls `AppModel.defaultPersistence()` and `PackageUpdater.make()`.
- **Why it matters:** the production graph and the test graph differ by which defaults are overridden, so tests build a real
  notifier and a Carbon registrar. The production graph silently lacks the DNS tester and the fetcher (BUG-MDL-09).
- **Fix direction:** one `OpenConnectionGraph.live()` in `OpenConnectionApp`, plus `.test(...)` from fakes. `AppModel` and its
  successors take every collaborator without defaults.
- **Status:** wave 6 part A. `AppGraph.live` in the kit builds the real adapters and `AppGraph(ports:)` takes every collaborator without defaults; tests build theirs in `AppPartsTestAccess.swift`.

#### DIP-MDL-02 Models construct their own platform collaborators
- **Severity:** High
- **Rules:** FR-30, FR-31, FR-32
- **Where:** [`ServiceConnection.swift:71`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L71) (`AgentClient(configuration:)`),
  [`MonitorModel.swift:275`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L275) (`MyLocationProvider()`),
  [`MyLocationProvider.swift:22-24, 55, 78-84`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L22) (`URLSession`, `NWPathMonitor`, bundle path),
  [`Updates.swift:87-97`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L87) (`FileManager`, Application Support),
  [`DestinationLog.swift:50-53, 108-116`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L50),
  [`CodeSignature.swift:23-70`](../../../app/Sources/OpenConnectionKit/Models/CodeSignature.swift#L23),
  [`AppModel.swift:113`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L113) (`NSApplication.shared`).
  `FileManager.default` appears 18 times in scope. Models import AppKit, Carbon, Security, Network and UserNotifications.
- **Evidence:** `MyLocationProvider.cloudflareTrace` opens `https://1.1.1.1/cdn-cgi/trace` as the default of a public closure
  property (`fetchPublicAddress`). The closure can be replaced, but the default is created inside `MonitorModel.init`.
- **Why it matters:** the app contacts a third party from a model with no switch, and no port says so. File access is spread
  over six models with different error handling.
- **Fix direction:** ports owned by the consumer (`PublicAddressLookup`, `FileStore`, `SignatureReader`, `ApplicationActivity`),
  adapters in one platform module, built in the root.

#### DIP-MDL-03 Wall time is read in 15 places and the countdown counts ticks
- **Severity:** Medium
- **Rules:** FR-33, FR-43
- **Where:** `Date()` sites: [`Services.swift:174, 283`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L174), [`RuleSummary.swift:45`](../../../app/Sources/OpenConnectionKit/Models/RuleSummary.swift#L45),
  [`RuleDraft.swift:94, 182`](../../../app/Sources/OpenConnectionKit/Models/RuleDraft.swift#L94), [`DNS.swift:72`](../../../app/Sources/OpenConnectionKit/Models/DNS.swift#L72),
  [`AlertCoordinator.swift:250`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L250), [`RuleStore.swift:152`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L152),
  [`DestinationLog.swift:56`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L56), [`Geo.swift:43`](../../../app/Sources/OpenConnectionKit/Models/Geo.swift#L43), [`MonitorModel.swift:278`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L278),
  `Backup.swift:117`, `DemoData.swift:35, 61, 72`.
- **Evidence:** five models take `public var clock: () -> Date = { Date() }`, so the clock is replaced after construction.
  `RuleDraft.swift:94` computes a default deadline with `Date().addingTimeInterval(3600)` in a stored property initialiser.
  `AlertCoordinator.tick()` decrements `remainingSeconds` once per call, so a throttled ticker stretches the timeout.
- **Why it matters:** an alert timeout is a security decision. Counting ticks instead of comparing with a deadline makes the
  time an alert waits depend on how often a menu-bar app is scheduled (see also BUG-MDL-03).
- **Fix direction:** one injected `Clock` and one calendar, constructor-supplied. The countdown stores `shownAt + timeout` and
  compares.

#### DIP-MDL-04 Process-wide mutable state and environment switches
- **Severity:** Medium
- **Rules:** FR-24, FR-31, FR-40
- **Where:** [`RegistrableDomain.swift:8-14`](../../../app/Sources/OpenConnectionKit/Models/RegistrableDomain.swift#L8) (`nonisolated(unsafe) private static var list`),
  [`CodeSignature.swift:42`](../../../app/Sources/OpenConnectionKit/Models/CodeSignature.swift#L42) (`@MainActor private static var cache`),
  [`MyLocationProvider.swift:93`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L93) (static database),
  `@unchecked Sendable` in 6 files (7 declarations): `AgentClient`, `ReplyGate`, `ChangeReceiver`, `PackageUpdater`,
  `RoutingPromptSource`, `LockedDatabase`, `DemoDNSSource`.
- **Evidence:** `RegistrableDomain.use(_:)` replaces a global list. Tests call `RegistrableDomain.use(nil)`
  ([`ThirdPassTests.swift:251`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L251)). Eight `OPENCONNECTION_*`
  environment names are read in the app: `STATE_DIR` (redirects the configuration file and the backup folder),
  `BLOCKLISTS_DIR`, `NO_NOTIFICATIONS`, `DEMO`, `ACTIVATE`, `SETTINGS_PANE`, `START_SECTION`, `NO_TOUR`.
- **Why it matters:** `OPENCONNECTION_STATE_DIR` and `OPENCONNECTION_BLOCKLISTS_DIR` change where the rules and the shipped
  lists come from in a release build. `OPENCONNECTION_ACTIVATE` can trigger extension activation at launch. They are test
  switches in production code.
- **Fix direction:** one allow-listed primitives file for the locks. The suffix list as an injected value. Environment
  overrides only in a development graph.

#### DIP-MDL-05 The app links the whole service module and models share a target with views
- **Severity:** Medium
- **Rules:** FR-34, FR-28
- **Where:** [`Package.swift:8-10`](../../../app/Package.swift#L8)
- **Evidence:** `AgentClient` and `OpenConnectionKit` depend on the product `PolicyService`. 12 of 32 model files
  `import PolicyService` for wire types (`ConfigurationWire`, `Prompt`, `TrafficConnectionRow`). That module also holds the
  server side (`PolicyCoordinator`, `ConfigurationService`, `EncryptedSettingsStore`). `OpenConnectionKit` is one target for models
  and views, with `@testable import` in tests.
- **Why it matters:** the app can call server code, and nothing prevents a view from importing it. A wire change recompiles
  the whole app.
- **Fix direction:** a `ServiceWire` module (types and coders only) that the service and the app both import. Views and
  models in separate targets so models cannot import SwiftUI or AppKit.

#### DIP-MDL-06 Demo and test code ships in production, including an `XCTestCase` lookup
- **Severity:** Medium
- **Rules:** FR-36, FR-47
- **Where:** [`Notifier.swift:29`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L29),
  [`Simulation.swift:7-151`](../../../app/Sources/OpenConnectionKit/Models/Simulation.swift#L7),
  [`DemoData.swift:1-119`](../../../app/Sources/OpenConnectionKit/Models/DemoData.swift#L1),
  [`AppModel.swift:119`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L119),
  [`Notifier.swift:17`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L17), [`Backup.swift:38`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L38),
  [`Services.swift:64, 281`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L64).
- **Evidence:**
  ```swift
  private var available: Bool { ProcessInfo.processInfo.environment["OPENCONNECTION_NO_NOTIFICATIONS"] == nil && Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" && NSClassFromString("XCTestCase") == nil }
  ```
  `verdicts.loginSessionID` returns `"sim-session"` when the service is not authenticated. `DemoData.swift` contains two
  `try!` and 9 lines with `[String: Any]`. `RoutingPromptSource` answers prompts from a simulated queue in the live path.
- **Why it matters:** the simulation is part of the real alert path (`router`, `simulation.recordAnswer`), the test double
  `RecordingNotifier` and `FixedAuthorizer` can be selected in production, and a release build knows it may run under XCTest.
- **Fix direction:** a `preview` and `test` graph built from fakes in a support module. Remove `Simulation`, `SampleData`,
  `DemoData`, `RoutingPromptSource`'s simulated branch and the XCTest check. Keep `StubSystemExtensionActivator` only if the
  production composition needs a not-installed activator, under that name.

### 4.6 Clean code

#### CC-MDL-01 Lines over 160 characters and very long signatures
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** 222 lines over 160 characters in scope (219 in `Models/`, 3 in `AgentClient`). Per file: `AppSettings` 24, `AlertCoordinator` 21,
  `Services` 18, `MonitorModel` 16, `Backup` 12, `RuleDraft` 12, `RuleStore` 11, `Simulation` 11, `DemoData` 11.
- **Evidence:** worst lines: [`Services.swift:174`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L174) 756 characters (the `AlertRequest` initialiser, 25 parameters),
  [`AppModel.swift:43`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L43) 623, [`Simulation.swift:112`](../../../app/Sources/OpenConnectionKit/Models/Simulation.swift#L112) 406,
  [`Services.swift:179`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L179) 353, [`Simulation.swift:87`](../../../app/Sources/OpenConnectionKit/Models/Simulation.swift#L87) 323,
  [`MonitorModel.swift:68`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L68) 315 (13 parameters),
  [`ProfileController.swift:90`](../../../app/Sources/OpenConnectionKit/Models/ProfileController.swift#L90) 280. Parameter counts above 6:
  `AlertRequest.init` 25, `MonitorConnection.init` 13, `AppModel.init` 11, `AlertRuleBuilder.rule` 10.
  Functions over 40 code lines: `AppModel.wire` 56, `DeepLink.parse` 45, `ServiceConnection.connect` 44, `RuleDraft.validate` 43.
- **Why it matters:** several statements per line hide the control flow in exactly the code that decides alerts and rules.
- **Fix direction:** introduce a formatter at 160 columns and let it break the lines. Replace the long initialisers with value
  types (`AlertRequest` built from `Prompt` fields grouped into `ProcessInfo`, `Endpoint`, `Tokens`).

#### CC-MDL-02 63 `try?` sites with no stated reason
- **Severity:** Medium
- **Rules:** FR-38
- **Where:** `RuleStoreRemote.swift` 21, `Backup.swift` 5, `Subscriptions.swift` 4, `Simulation.swift` 4, `DemoData.swift` 4,
  `MyLocationProvider.swift` 3, `DestinationLog.swift` 3, and 19 more across 12 files.
- **Evidence:** configuration load ([`RuleStore.swift:154`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L154)), file permissions
  ([`RuleStore.swift:78`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L78), [`DestinationLog.swift:113`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L113)), expiry
  deletion (`_ = try? self.store.removeExpiredRules()`, [`AppModel.swift:186`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L186)),
  settings decode ([`RuleStoreRemote.swift:120`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L120)),
  six status calls in `refreshStatus` (lines 165-170), backup settings export ([`Backup.swift:125`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L125)).
- **Why it matters:** a refused expiry deletion (editing locked) and a failed service status read leave no trace.
- **Fix direction:** `do/catch` with a log line for each file, store and service call. Keep `try?` only for cancellable sleeps.

#### CC-MDL-03 Sleep spin loops and 19 unowned tasks
- **Severity:** Medium
- **Rules:** FR-39
- **Where:** [`RuleStoreRemote.swift:37`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L37) and [`:282`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L282),
  [`AppModel.swift:178-189`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L178), [`ServiceConnection.swift:74`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L74),
  [`MyLocationProvider.swift:58-67`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L58).
- **Evidence:**
  ```swift
  while flushing { try? await Task.sleep(nanoseconds: 5_000_000) }
  ...
  while settingsPushInFlight { try? await Task.sleep(nanoseconds: 5_000_000) }
  ```
  9 `Task.sleep`, 19 `Task {` and 4 `Task.detached` in scope. The ticker has no `stop`. Nested `Task { Task { ... } }` in
  `MyLocationProvider`. `scheduleRevisionCheck` sleeps 300 ms to wait for the service to finish saving.
- **Why it matters:** the spin loops poll a flag that another task clears. An error path that forgets to clear it hangs
  every later flush. Timing delays stand in for the service's ordering.
- **Fix direction:** await the task already running (a single-flight queue). An owner with `start()` and `stop()` for the
  ticker and the supervisor. A deterministic revision check after the hint instead of a delay.

#### CC-MDL-04 Reads that fail become empty and are then written back
- **Severity:** High
- **Rules:** FR-20, FR-23, FR-38
- **Where:** [`RuleStore.swift:154-160`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L154), [`DestinationLog.swift:180-189`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L180),
  [`RuleStoreRemote.swift:80, 120`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L80), [`Backup.swift:208`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L208).
- **Evidence:**
  ```swift
  if let state = try? persistence.load() { ... } else {
      policy = Policy(rules: []); profiles = []; ruleMetadata = [:]; groupMetadata = [:]; activeProfileID = nil; settings = AppSettings()
  }
  ```
  `DestinationLog.parse` returns `[]` when the header differs. `attach` pushes local settings when the service's envelope
  does not decode. `restoreBackup` falls back to current settings when the backup's settings do not decode.
- **Why it matters:** an undecodable file is treated as a fresh start and then replaced by the next save. See BUG-MDL-01, 08 and 14.
- **Fix direction:** `load()` returns a `LoadState` with `.missing`, `.loaded`, `.unreadable(reason)`. An unreadable file is
  moved aside, the app shows an error, and nothing is overwritten.

#### CC-MDL-05 Errors are text and codes are substrings
- **Severity:** Medium
- **Rules:** FR-37, FR-40
- **Where:** [`AlertCoordinator.swift:450, 483`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L450), [`MonitorModel.swift:382`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L382),
  [`Subscriptions.swift:102-105`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L102), [`RuleStore.swift:32-41`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L32).
- **Evidence:**
  ```swift
  case .invalid(let why) where why.contains("process-running"): return "The service says this process is still running, so its attempt cannot be cancelled."
  ```
  and `why.contains("statistics-")`, `"identity-change-pending"`, `"statistics-rollback-detected"`, `"statistics-unavailable"`.
  `StoreError.invalid(String)` carries the message. 34 user messages interpolate `\(error)` or `String(describing: error)`.
  `status` is a `String` on `AlertCoordinator`, `MonitorModel`, `ServiceConnection`, `DNSDashboardModel`, `GeoMapModel`, and
  `syncMessage` on `RuleStore`.
- **Why it matters:** the service renames a code and the app silently shows the generic message. Debug text reaches the user.
- **Fix direction:** typed service failures (with SVC: an enum, not a string) and one presenter that maps them to words.
  Each model exposes a state enum, and views render it.

#### CC-MDL-06 Literal durations, caps and thresholds
- **Severity:** Low
- **Rules:** FR-43
- **Where:** `86_400` ([`MonitorModel.swift:239, 322`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L239)), `300` ([`MonitorModel.swift:312, 329`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L312)),
  `50_000` ([`Notifier.swift:52`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L52), [`DestinationLog.swift:42`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L42)),
  `5_000` operations ([`RuleStoreRemote.swift:41`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L41)), 400 ms and 300 ms and 5 ms sleeps, `n % 900`, `n == 5` ([`AppModel.swift:185`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L185)),
  `8 * 1024 * 1024` and `256` prompts ([`AgentClient.swift:82, 118`](../../../app/Sources/AgentClient/AgentClient.swift#L82)), keyboard guard `>= 1` second
  ([`AlertCoordinator.swift:336`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L336)), `limit: 1000` queries.
- **Why it matters:** the alert keyboard guard and the 5-second XPC timeout are security timings with no name.
- **Fix direction:** named policy constants with units on `MonitorPolicy`, `SyncPolicy`, `AlertPolicy`, `WirePolicy`.

#### CC-MDL-07 User text: two lookup mechanisms and a lot of untranslated English
- **Severity:** Medium
- **Rules:** FR-46
- **Where:** `tr(...)` 137 calls, `String(localized:)` 21 calls (`HotKeys.swift`, `Dashboard.swift`), and English literals
  assigned to status and message fields in 41 places.
- **Evidence:** `ServiceText`, `SubscriptionText`, `ProfileError`, `StoreError`, `RuleSummary.describe`,
  `AlertRuleBuilder.summary` and all `AlertCoordinator` status strings are English only. Sentences are assembled from
  fragments: `tr("Version") + " \(o.version) " + tr("is available") + ...`
  ([`Updates.swift:161`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L161)). No plural variants.
  `tr` reads `Bundle.main` each call ([`Localization.swift:6`](../../../app/Sources/OpenConnectionKit/Models/Localization.swift#L6)).
  The German catalogue test (`LocalizationTests`) checks `tr("...")` keys but cannot see strings that skip `tr`.
- **Why it matters:** the German user sees English alert results and service errors, and fragment concatenation cannot be
  translated correctly.
- **Fix direction:** one catalogue API, keys with plural variants, whole-sentence keys, and typed states so the presenter is the
  only place that produces words.

#### CC-MDL-08 Comments carry incident history, dates and stacked docs
- **Severity:** Low
- **Rules:** FR-45
- **Where:** [`AppModel.swift:160-162`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L160) ("seen in the VM as a busy app"),
  [`MonitorModel.swift:39-40`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L39), [`RuleStoreRemote.swift:278-279`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L278),
  [`MyLocationProvider.swift:62`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L62), [`AgentClient.swift:145, 201, 245, 278`](../../../app/Sources/AgentClient/AgentClient.swift#L145) (section headers with dates),
  [`MonitorModel.swift:182-183, 190-191`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L182) (stacked docs),
  [`AppModel.swift:158-162`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L158) (a doc comment for `startBackgroundTasks` sits on `connectToInstalledService`).
- **Evidence:** "(it kept the main thread busy with a day of history)" and "cancelling it made the service call fail with
  CancellationError" describe past incidents.
- **Why it matters:** the doc comment on the wrong declaration misleads, and incident text goes stale.
- **Fix direction:** state the rule in the present tense, move the story to a regression test name or the commit.

#### CC-MDL-09 Persisted markers and results are built from display text
- **Severity:** Medium
- **Rules:** FR-10, FR-40
- **Where:** [`RuleStore.swift:165`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L165) and [`AlertCoordinator.swift:209`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L209),
  [`RuleQuery.swift:110`](../../../app/Sources/OpenConnectionKit/Models/RuleQuery.swift#L110), [`Updates.swift:171`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L171),
  [`TemporaryVerdicts.swift:22, 34`](../../../app/Sources/OpenConnectionKit/Models/TemporaryVerdicts.swift#L22).
- **Evidence:** `alertTimeoutMarker = "Created automatically after the alert timed out."` is appended to `rule.notes`, and the
  "Alert Timeout" suggestion is `ordinary.filter { $0.notes?.contains(RuleStore.alertTimeoutMarker) == true }`. A user who
  edits the note loses the origin. `record(statusText)` stores a localised sentence in `settings.update.lastResult`, which is
  shown later in another language. A timed verdict is recognised by `r.id.hasPrefix("controlcenter:")`.
- **Why it matters:** ownership of a rule by origin should survive editing and translation.
- **Fix direction:** a structured `origin` field on rule metadata (alert, alert timeout, control center, destination list) and
  a stored enum for the update result.

#### CC-MDL-10 Dead and unused code
- **Severity:** Low
- **Rules:** FR-47
- **Where:** `ProfileController.networkChanged`, `answerNetworkQuestion`, `decideLater` and the `networkQuestion` state have no
  caller outside tests ([`ProfileController.swift:67-94`](../../../app/Sources/OpenConnectionKit/Models/ProfileController.swift#L67)), so
  `alerts.newNetworkPending` is always false in production ([`AppModel.swift:114`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L114)).
  `UpdateEndpoint.builtIn` is all empty strings ([`Updates.swift:18`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L18)). The `first` variable in
  `ServiceConnection.connect`. `DemoData`, `Simulation`, `RecordingNotifier`, `FixedAuthorizer`, `StoreHistorySource`
  (DIP-MDL-06).
- **Evidence:** a search of `app/Sources` for `networkChanged(` outside `ProfileController.swift` returns nothing.
- **Why it matters:** the service performs automatic profile switching, so this app-side copy is also the stale second
  implementation of SRP-MDL-05 item 5.
- **Fix direction:** delete the unused path. Keep the service as the owner.

#### CC-MDL-11 `AlertRuleBuilder.rule` and friends use static helpers with long parameter lists
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`AlertCoordinator.swift:181`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L181)
- **Evidence:** `rule(for:action:choice:activeProfileID:now:priority:pathOnly:automatic:ownerUserID:)` has 9 parameters
  and builds a `DateFormatter` inside ([line 207](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L207)), so the rule notes
  depend on the machine's locale and time zone.
- **Why it matters:** a rule note carrying a locale-formatted date cannot be compared in a golden test.
- **Fix direction:** a `RuleAuthoringContext` value (profile, owner, now, path-only, origin) and a fixed date format for stored text.

#### CC-MDL-12 Derived state needs callers to remember a follow-up call
- **Severity:** Medium
- **Rules:** FR-06, FR-07
- **Where:** `simulation.refresh()` has 33 call sites, 26 in views ([`GroupViews.swift`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift) 10,
  [`RulesView.swift`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift) 9, `SettingsView.swift` 2, `MonitorView.swift` 2, and 3 more). Also
  `applyHotKeys()` after a shortcut edit, `monitor.watch()` and `unwatch()` pairs, `dns.acquire()` and `release()`, and
  `flushRemote()` before `lastChangeFailed` is read ([`Backup.swift:186-187`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L186)).
- **Evidence:**
  ```swift
  try store.restoreBackup(preview)
  await store.flushRemote()
  if store.lastChangeFailed { throw BackupError.refused(store.syncMessage ?? tr("The service did not accept the configuration.")) }
  ```
  The outcome of the flush travels through two shared fields.
- **Why it matters:** a view that changes a rule and forgets `simulation.refresh()` shows a stale decision. A restore that
  reads `lastChangeFailed` after another flush finished reports someone else's outcome.
- **Fix direction:** projections that observe their inputs. `flushRemote()` returns a result value.

### 4.7 Tests

#### TST-MDL-01 Files are named after rounds and hold unrelated suites
- **Severity:** Medium
- **Rules:** FR-11, FR-49
- **Where:** [`ThirdPassTests.swift`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift) (9 suites, 38 tests), [`FourthPassTests.swift`](../../../app/Tests/OpenConnectionKitTests/FourthPassTests.swift) (5 suites, 28 tests),
  [`FifthPassTests.swift`](../../../app/Tests/OpenConnectionKitTests/FifthPassTests.swift) (2 suites, 20 tests), [`SpecAlertTests.swift`](../../../app/Tests/OpenConnectionKitTests/SpecAlertTests.swift) (5 suites), [`ModelTests.swift`](../../../app/Tests/OpenConnectionKitTests/ModelTests.swift) (6 suites).
- **Evidence:** the suite classes are mostly named after the production type (`DeepLinkTests`, `HotKeyTests`, `BackupWizardTests`),
  but the files are named after the round that produced them, so `DeepLink` tests sit next to localisation tests.
- **Why it matters:** the rule is that a test is found under the type it pins. A reviewer changing `DeepLink` has to know the
  third round exists.
- **Fix direction:** one file per production type, named after it, with behaviour-sentence test names.

#### TST-MDL-02 XCTest only, no sentence names
- **Severity:** Low
- **Rules:** FR-49
- **Where:** all 20 test files import `XCTest` and use `func testX`.
- **Evidence:** 264 test functions, none with `@Test`. Names such as `testActiveProfileGoesThroughSetActiveProfileAndRefusalsRevert`
  are sentences already.
- **Why it matters:** `@Test(arguments:)` would replace the repeated asserts in `DeepLinkTests` and `DashboardLayoutTests`.
- **Fix direction:** migrate suite by suite when each is split by type (no big-bang rewrite).

#### TST-MDL-03 Seven sleeps and polls
- **Severity:** Medium
- **Rules:** FR-49, FR-39
- **Where:** [`FifthPassTests.swift:206`](../../../app/Tests/OpenConnectionKitTests/FifthPassTests.swift#L206), [`ModelTests.swift:163, 165, 177`](../../../app/Tests/OpenConnectionKitTests/ModelTests.swift#L163),
  [`RealServiceTests.swift:90, 148`](../../../app/Tests/OpenConnectionKitTests/RealServiceTests.swift#L90), [`ServiceBackedTests.swift:240`](../../../app/Tests/OpenConnectionKitTests/ServiceBackedTests.swift#L240).
- **Evidence:** `for _ in 0..<100 where !s.status.contains("retrying") { try await Task.sleep(for: .milliseconds(20)) }` and a
  900 ms wait for a 400 ms push.
- **Why it matters:** each wait matches a production sleep (CC-MDL-03). The 900 ms test is slow and fragile on a loaded
  machine.
- **Fix direction:** inject the clock into the push and supervisor, then advance it.

#### TST-MDL-04 Real XPC, real filesystem and real defaults in unit suites
- **Severity:** Medium
- **Rules:** FR-49, FR-30
- **Where:** [`RealServiceTests.swift:16-50`](../../../app/Tests/OpenConnectionKitTests/RealServiceTests.swift#L16) (real `PolicyCoordinator` over `NSXPCListener.anonymous()`),
  [`AgentClientTests.swift:102-170`](../../../app/Tests/AgentClientTests/AgentClientTests.swift#L102), [`ModelTests.swift:135`](../../../app/Tests/OpenConnectionKitTests/ModelTests.swift#L135) (`ServiceConnection` against a real mach name),
  [`ThirdPassTests.swift:268-300`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L268) (reads the source tree through `#filePath`), `AppModel()` in `SimulationTests`.
- **Evidence:** the harness comment says "Needs host IPC access like the AgentClient transport tests", and the suite is not
  tagged. Temporary directories are made under the system temp folder (acceptable, cleaned in `defer`).
- **Why it matters:** these suites fail in a sandbox without IPC, and `AppModel()` in tests builds a real `SystemNotifier` and
  `CarbonHotKeys`.
- **Fix direction:** tag them `.integration`, run them in their own CI step, and build unit graphs from fakes.

#### TST-MDL-05 Fakes live in test files and there are no contract suites
- **Severity:** Medium
- **Rules:** FR-19
- **Where:** `FakeBackend` ([`ServiceBackedTests.swift:11`](../../../app/Tests/OpenConnectionKitTests/ServiceBackedTests.swift#L11)), `FakeTraffic` (`:374`), `FakeDNS`
  ([`FifthPassTests.swift:115`](../../../app/Tests/OpenConnectionKitTests/FifthPassTests.swift#L115)), `FakeUpdater` (private), `FakeRegistrar` (nested), a nested `Fake` activator, `FakeSource`
  ([`TestSupport.swift:23`](../../../app/Tests/OpenConnectionKitTests/TestSupport.swift#L23)).
- **Evidence:** `PromptSource` has four implementations (`AgentClient`, `RoutingPromptSource`, `SimulatedPromptSource`,
  `FakeSource`), `TrafficSource` three (`AgentClient`, `DemoTrafficSource`, `FakeTraffic`), and `ConfigurationBackend`,
  `DNSSource`, `HotKeyRegistering` and `SystemExtensionActivating` each at least two. None runs a shared suite. Three
  production doubles (`RecordingNotifier`, `StubSystemExtensionActivator`, `SimulatedPromptSource`) duplicate test fakes.
- **Why it matters:** a fake that answers differently from `AgentClient` passes tests the real client would fail.
- **Fix direction:** a test-support target with one fake per port and one parameterised contract suite per port, run against
  the fake and, in the integration step, against `AgentClient`.

#### TST-MDL-06 Tests pin a defect or miss the risky paths
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** [`ThirdPassTests.swift:252`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L252) pins `"co.uk"` as the domain of `www.bbc.co.uk` without the list.
  [`ThirdPassTests.swift:137`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L137) sets `prefs.range = .all` before testing the blocked count, which hides BUG-MDL-02.
  [`MonitorModelTests.swift:48`](../../../app/Tests/OpenConnectionKitTests/MonitorModelTests.swift#L48) tests the incoming filter on history rows only (BUG-MDL-05).
- **Evidence:** no test names a corrupt configuration file, an undecodable settings envelope, a changed CSV header, a failed
  automatic alert answer, the 50,000-connection cap, or a service drop with pending edits. 59 assertions compare message text
  with `contains("...")`.
- **Why it matters:** the confirmed defects above survive a green suite.
- **Fix direction:** characterization tests first (step 1 in section 7). Assert on typed states, not on message text.

### 4.8 Defects

#### BUG-MDL-01 A configuration file that fails to decode starts an empty store and is then overwritten
- **Verdict:** Plausible. **Severity:** High
- **Rules:** FR-20, FR-23
- **Where:** [`RuleStore.swift:154-160, 421-424`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L154), [`AppSettings.swift:222-248`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L222)
- **Evidence:** trace: `JSONFilePersistence.load` throws on a bad decode, `try?` makes it nil, the `else` branch builds an empty
  policy, and the first `settings` change (`settings.didSet` calls `persist()`) writes the empty snapshot atomically over the
  file. Triggers that decode failure: a downgrade after a newer build wrote an unknown enum value, a hand edit, or a
  new field added to `Profiles`, `Security`, `Notifications`, `Advanced` or `HotKeys` (synthesised `Decodable`, no default per key).
- **Why it matters:** the user's local deny rules vanish without a message in local mode. In service mode the file is not
  used, but `attach` falls back to it.
- **Fix direction:** CC-MDL-04.

#### BUG-MDL-02 "Blocked / 24h" depends on the Monitor range and the 1,000-row limit
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-04, FR-43
- **Where:** [`MonitorModel.swift:360-362, 374, 320-323`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L360)
- **Evidence:**
  ```swift
  var query = TrafficConnectionsQuery(sort: .lastSeenDescending, limit: 1000)
  if let seconds = range.seconds { query.seenSince = Int64(now.timeIntervalSince1970 - seconds) }
  ...
  daily.blocked = blockedCount(now: now)
  ```
  `blockedCount` filters the fetched `connections` to the last 24 hours. With the default range `.hour`
  ([`AppSettings.swift:177`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L177)) only the last hour was fetched, so the Control Center "Blocked / 24h"
  tile shows the last hour. With more than 1,000 connections in the range it undercounts. `denied` uses the series and is not
  affected. The test sets `.all` ([`ThirdPassTests.swift:137`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L137)).
- **Why it matters:** the privacy dashboard under-reports blocked connections by default.
- **Fix direction:** ask the service for the 24-hour blocked count (series or overview), not derive it from a range-limited list.

#### BUG-MDL-03 A failed automatic answer leaves the alert with no countdown
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-05, FR-33
- **Where:** [`AlertCoordinator.swift:508-531, 344-362`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L508)
- **Evidence:**
  ```swift
  if remaining > 1 { remainingSeconds = remaining - 1; return }
  remainingSeconds = nil
  ...
  automaticAnswer = true; await submit(verdict); automaticAnswer = false
  ```
  `submit` returns early when `busy` is true, when the rule cannot be built, when the service rejects the rule or when the XPC
  call fails. None of those paths calls `syncCurrent()`, which is the only place that sets `remainingSeconds`. The alert stays
  pending with no timer.
- **Why it matters:** line 320 promises that an identity problem "is always answered by the timer with a denial". After one
  transient error that promise is gone and the connection waits for the service's own expiry.
- **Fix direction:** keep the deadline in state, retry or fall back to a deny without a rule, and report the failure.

#### BUG-MDL-04 A service drop switches the store to local mode and discards edits made meanwhile
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-05, FR-20
- **Where:** [`ServiceConnection.swift:90-98`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L90), [`AppModel.swift:139-144`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L139), [`RuleStoreRemote.swift:85-98, 100-113`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L85)
- **Evidence:** any failed poll calls `onClient?(nil)`, which runs `self.store.detach()` and restores `localBackup`. While
  reconnecting (3 seconds, [`ServiceConnection.swift:33`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L33)) the window shows the old local
  configuration and `add`/`update`/`delete` write to the local file. The next `attach` replaces the policy with the service's
  snapshot in `applyConfiguration`, and the local edits are dropped.
- **Why it matters:** a user who adds a deny rule during a service restart (every update) sees it saved, and the service
  never receives it.
- **Fix direction:** a link state that keeps the remote snapshot read-only while reconnecting, and refuses edits.

#### BUG-MDL-05 The Incoming and Outgoing monitor filters do nothing for service rows
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-04
- **Where:** [`MonitorModel.swift:60-67, 134-135`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L60)
- **Evidence:** `MonitorConnection.init(traffic:)` sets `direction = nil` (line 63), and
  `case .incoming: if let d = c.direction, d != .incoming { return false }` lets every `nil` through.
  `TrafficConnectionRow` has no direction field ([`ConfigurationWire.swift:234-256`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L234)). The only test uses history rows.
- **Why it matters:** the filter shows all connections and says it filtered.
- **Fix direction:** hide the filters when the source has no direction, or add the field to the wire (SVC).

#### BUG-MDL-06 "Include local network" off hides only four address prefixes
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-04
- **Where:** [`MonitorModel.swift:137`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L137)
- **Evidence:** `["127.", "::1", "10.", "192.168."]`. `172.16.0.0/12`, `169.254.0.0/16`, `fe80::/10`, `fc00::/7`, multicast and the
  user's `additionalLocalRanges` are not matched, although every service row carries a `.localNetwork` location kind.
- **Why it matters:** local traffic stays visible when the switch is off.
- **Fix direction:** filter on the service's location kind or PolicyCore's classifier.

#### BUG-MDL-07 Rule notifications and sounds stop after 50,000 connections
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-43
- **Where:** [`Notifier.swift:44-58`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L44)
- **Evidence:** `guard let ruleID, let rule = store.rule(ruleID), seen.insert(id).inserted, seen.count < 50_000 else { return }`.
  `seen` is never trimmed, so after 50,000 distinct connection IDs every later connection is skipped until relaunch.
- **Why it matters:** a rule with "Show Notification" stops notifying on a machine that stays up for days.
- **Fix direction:** a bounded set that evicts the oldest half, as `DestinationLog.track` does.

#### BUG-MDL-08 `DestinationLog` overwrites a CSV it cannot read
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-20, FR-23
- **Where:** [`DestinationLog.swift:146-159, 180-189, 107-116`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L146)
- **Evidence:** `parse` returns `[]` when `first == header` is false, and `load()` uses `try?`. The next `merge` sets `dirty`
  and `saveIfNeeded` writes the CSV atomically. The header is unversioned. A user who opens the file in a spreadsheet and
  saves it (quoting or line endings change) or a release that adds a column loses the history.
- **Why it matters:** the destination history is the user's record of what connected where.
- **Fix direction:** a versioned header, move an unreadable file aside, and show the error.

#### BUG-MDL-09 "Run Test" and local list download cannot work in the shipped app
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-30, FR-47
- **Where:** [`AppModel.swift:43`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L43), [`Scenes.swift:14`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L14), [`Services.swift:291-302`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L291)
- **Evidence:** the only `AppModel(...)` outside tests passes `persistence`, `updater` and `destinationLogURL`. `dnsTester`
  and `fetcher` take their defaults, `UnavailableDNSLookupTester` and `UnavailableSubscriptionFetcher`. No other type conforms
  to `DNSLookupTesting` or to the app's `SubscriptionFetching`. The Settings "Run Test" button answers "No resolver is
  connected to this app" and a local blocklist refresh throws "needs the networking helper".
- **Why it matters:** two visible features are permanently stubbed.
- **Fix direction:** wire real adapters in the root (the resolver package for the test, `HTTPSFetcher` from `subscriptions`)
  or remove the controls.

#### BUG-MDL-10 Three Monitor settings are saved and never read
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-47
- **Where:** [`AppSettings.swift:177, 181`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L177), [`SettingsView.swift:287-294`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L287)
- **Evidence:** `refreshSeconds`, `includeExtensionTraffic` and `floatOnTop` have controls in Settings and no other reader in
  `app/Sources` (the poll interval is the fixed two seconds in `ServiceConnection`).
- **Why it matters:** the user changes them and nothing happens.
- **Fix direction:** read them or remove the controls.

#### BUG-MDL-11 Connection alerts open a window only from the menu bar label
- **Verdict:** Plausible. **Severity:** Medium
- **Rules:** FR-08, FR-06
- **Where:** [`MenuBarView.swift:33-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L33), [`Scenes.swift:37-44`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L37)
- **Evidence:** the `onChange(of: model.alerts.nextKind)` that calls `openWindow(id: "alert")` and the `.task` that sets
  `model.windowOpener` both live on `MenuBarLabel`, the label of a `MenuBarExtra(isInserted: showMenuBarExtra)`. With
  "Show status in menu bar" off, SwiftUI does not build the label.
- **Why it matters:** with that setting off, pending alerts have no window and the hot keys and deep links cannot open windows
  until the main window sets `windowOpener` itself ([`MainWindowView.swift:116`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L116)).
- **Fix direction:** an alert presenter in the model layer that does not depend on a view (routed to ACT).

#### BUG-MDL-12 Without the public suffix list a domain rule is built for `co.uk`
- **Verdict:** Latent. **Severity:** Medium
- **Rules:** FR-04, FR-31
- **Where:** [`RegistrableDomain.swift:25-29`](../../../app/Sources/OpenConnectionKit/Models/RegistrableDomain.swift#L25), [`AlertCoordinator.swift:73, 192`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L73)
- **Evidence:** `return labels.suffix(2).joined(separator: ".")` is used when the list is not loaded. The test records the
  result: `"co.uk"` for `www.bbc.co.uk` ([`ThirdPassTests.swift:252`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L252)).
  The alert then offers "Only domain co.uk" and builds `Destination(.domain, "co.uk")`.
- **Why it matters:** an allow rule for every `.co.uk` site. The Xcode product bundles the list, but a package run, a failed
  resource lookup or a test run does not.
- **Fix direction:** offer no domain scope when the list is missing. Never guess a suffix.

#### BUG-MDL-13 A restore applies the backup's settings, including security switches, without showing them
- **Verdict:** Plausible. **Severity:** Medium
- **Rules:** FR-20, FR-04
- **Where:** [`Backup.swift:208`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L208), [`Backup.swift:164-165`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L164)
- **Evidence:** `if let object = result.globalDefaults["openconnection-settings"], let decoded = try? JSONDecoder().decode(AppSettings.self, ...) { settings = decoded }`.
  The review page shows `loss` and `notes` from the rules report, not the settings. A backup file can carry
  `general.filterEnabled = false`, `general.blockAllTraffic`, or `security.*`. An administrator prompt precedes the restore.
- **Why it matters:** a file shared as "my rules" can switch the filter off.
- **Fix direction:** show the settings that will change on the review page, and never import `security` and `filterEnabled`
  from a file without a separate confirmation.

#### BUG-MDL-14 An undecodable service settings envelope is overwritten by the local settings
- **Verdict:** Plausible. **Severity:** Medium
- **Rules:** FR-20, FR-23
- **Where:** [`RuleStoreRemote.swift:80`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L80)
- **Evidence:** `if settings.data == Data("{}".utf8) || (try? Self.decodeEnvelope(settings.data)) == nil { scheduleSettingsPush() }`
  pushes the local settings whenever the service's copy does not decode. `applySettings` returns silently on the same failure
  ([line 120](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L120)).
- **Why it matters:** an older app attached to a service that holds a newer envelope replaces the service's settings,
  including `security` and `dns`, with its own.
- **Fix direction:** push only when the data is exactly empty, and otherwise report the version mismatch.

#### BUG-MDL-15 `updateProfile` and `addProfile` ignore the edit lock
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-04
- **Where:** [`RuleStore.swift:371-381`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L371)
- **Evidence:** every rule and group mutation starts with `try guardEditing()`. `updateProfile` has none, and `addProfile` allows
  the change when profile switching is on, even if rule editing is off. `ProfileController.setMode` can then change a
  profile to Silent Allow.
- **Why it matters:** "Allow rule editing" off does not stop an operation mode change through a profile edit. The service
  may refuse it (not traced).
- **Fix direction:** one named permission per mutation kind.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Pinned XPC client with reply validation | The code requirement is set before `resume()`, prompts must match the principal, session and flow, and counts and sizes are capped. | [`AgentClient.swift:104, 118-119, 134`](../../../app/Sources/AgentClient/AgentClient.swift#L104) |
| Single-resume reply gate | Cancellation, timeout and reply all go through one lock and resume once. | [`AgentClient.swift:30-55`](../../../app/Sources/AgentClient/AgentClient.swift#L30) |
| Ports for platform effects with a fake each | `HotKeyRegistering`, `UserNotifying`, `AdminAuthorizing`, `BackupVaulting`, `SoftwareUpdating`, `SystemExtensionActivating`. | [`HotKeys.swift:60`](../../../app/Sources/OpenConnectionKit/Models/HotKeys.swift#L60), [`Notifier.swift:12`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L12), [`Backup.swift:8`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L8), [`Updates.swift:48`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L48) |
| Lazy deployment controller | The controller is created on the first install request, never at launch. | [`ProfileController.swift:106-136`](../../../app/Sources/OpenConnectionKit/Models/ProfileController.swift#L106) |
| Pure aggregation and layout | `MonitorAggregator`, `DashboardLayout`, `HotKeyValidation.check`, `RuleDraft` are values and static functions with tests. | [`MonitorModel.swift:119-242`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L119), [`Dashboard.swift:48-74`](../../../app/Sources/OpenConnectionKit/Models/Dashboard.swift#L48) |
| One path from a form to a rule | `RuleDraft.makeRule()` validates then builds, and there is no second path. | [`RuleDraft.swift:193-224`](../../../app/Sources/OpenConnectionKit/Models/RuleDraft.swift#L193) |
| Decision through the engine | `DestinationStatus.evaluate` runs `PolicyEngine` on a made-up flow, so the answer follows live precedence. | [`DestinationActions.swift:21-44`](../../../app/Sources/OpenConnectionKit/Models/DestinationActions.swift#L21) |
| Deep links refuse the unknown | Unknown commands become `.unsupported`, subscribe links must be plain HTTPS, and a link only navigates. | [`DeepLink.swift:40-84`](../../../app/Sources/OpenConnectionKit/Models/DeepLink.swift#L40) |
| Validated commits | `RuleStore.commit` runs `Configuration.validate()` before accepting. | [`RuleStore.swift:201-207`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L201) |
| Revision-checked operation queue | Conflict or rejection drops the queue, reloads and reports. | [`RuleStoreRemote.swift:30-56`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L30) |
| Push hints with gap detection | A gap in the sequence re-reads everything, and polling stays as a fallback. | [`RuleStoreRemote.swift:213-226`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L213) |
| Copy before restore | A vault copy is written first, and a failed copy stops the restore. | [`Backup.swift:176-183`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L176) |
| Page enum for the wizard | `BackupController.Page` is a closed enum changed through intents. | [`Backup.swift:101-102`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L101) |
| CSV formula guard | A leading `=`, `+`, `-` or `@` is neutralised on write and undone on read. | [`DestinationLog.swift:138-144, 176-177`](../../../app/Sources/OpenConnectionKit/Models/DestinationLog.swift#L138) |
| Refcounted DNS subscription | `acquire` and `release` keep one subscription while any window is open, with bounded buffers. | [`DNS.swift:88-95`](../../../app/Sources/OpenConnectionKit/Models/DNS.swift#L88) |
| Localisation tests | Every catalogue entry has a German text with matching placeholders, and every `tr` key is in the catalogue. | [`ThirdPassTests.swift:281-304`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L281) |
| Old-settings decode tests | Files from before a field existed still decode. | [`ThirdPassTests.swift:238`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L238), [`FourthPassTests.swift:48`](../../../app/Tests/OpenConnectionKitTests/FourthPassTests.swift#L48) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Open | `AppModel` holds 17 collaborators and wires them (SRP-MDL-01). |
| FR-02 | Open | `RuleStore` 41, `AppModel` 28, `MonitorModel` 28, `AlertCoordinator` 27, `ServiceConnection` 19, `DNSDashboardModel` 19, no recorded exception. |
| FR-03 | Partial | `MonitorAggregator`, `AlertRuleBuilder`, `DestinationStatus.evaluate` are pure, but `refresh(traffic:)` and `submit` decide and do together. |
| FR-04 | Open | Local network prefixes, DNS validation, rule precedence, activity, profile switching (SRP-MDL-05). |
| FR-05 | Partial | Wizard and update states are enums. Service link, alert, store mode and monitor poll are Boolean combinations. |
| FR-06 | Open | 33 `simulation.refresh()` sites, 12 post-init closures on `AlertCoordinator` (CC-MDL-12, ISP-MDL-02). |
| FR-07 | Partial | `automaticAnswer`, `lastChangeFailed`, `syncMessage` carry outcomes between calls. |
| FR-08 | N/A | No `View` in `Models/`. View findings are in ACT and CFG. |
| FR-09 | Partial | `MonitorModel.records` and `rows` recompute on each read. `RuleStore.settings` and `activeProfileID` setters persist and push. |
| FR-10 | Open | Rule origin in `notes` text, localised update result persisted, origin in rule ID prefix (CC-MDL-09). |
| FR-11 | Open | Three round-named test files. `Services.swift`, `ProfileController.swift`, `Notifier.swift` hold unrelated types. |
| FR-12 | N/A | No screen registry in this area. |
| FR-13 | Partial | 15 `default:`, 2 over app enums. `DeepLink` maps strings to a closed enum correctly. |
| FR-14 | Partial | `WidgetKind`, `MaintenanceKind` are single declarations. Intervals and lifetime durations are declared twice. |
| FR-15 | Open | Outcome strings, `unknownNetwork` and error codes shared with the service are raw strings. |
| FR-16 | N/A | No refreshable-source registry. |
| FR-17 | N/A | No opt-in duties. |
| FR-18 | N/A | No reusable components here. |
| FR-19 | Open | Seven multi-implementation ports with no contract suite, fakes inside test files. |
| FR-20 | Open | `try? load()`, `DestinationLog.load`, envelope overwrite (CC-MDL-04). `persist()` logs but does not throw. |
| FR-21 | Open | Default bodies on four protocols (LSP-MDL-01). |
| FR-22 | Partial | No `hashValue` keys. Sentinel `MonitorConnection(id: "process")` ([`TemporaryVerdicts.swift:86`](../../../app/Sources/OpenConnectionKit/Models/TemporaryVerdicts.swift#L86)). |
| FR-23 | Open | `PersistedState`, `SettingsEnvelope`, `destinations.csv` unversioned or lightly versioned, five synthesised `Decodable` sections, partial golden tests. |
| FR-24 | Open | 7 `@unchecked Sendable` and 1 `nonisolated(unsafe)` in 6 files, none in a primitives file. |
| FR-25 | Partial | `DemoData` and `main.swift` name `AppModel`, member chains `model.store.settings.dns`. |
| FR-26 | Open | `ConfigurationBackend` 24, `PromptSource` 10, `SoftwareUpdating` 8. No settings key registry. |
| FR-27 | Partial | `private(set)` is common. `public var` closures and `RuleStore.settings` are mutated directly. |
| FR-28 | Partial | 10 `[String: Any]` lines, 9 in `DemoData` and 1 in `CodeSignature`. `public` everywhere with `@testable` in tests. |
| FR-29 | Supported | `AlertRequest` and `MonitorConnection` are domain values built from wire types at the edge. |
| FR-30 | Open | No root. Default arguments and property initialisers build adapters (DIP-MDL-01). |
| FR-31 | Open | `RegistrableDomain` global, `CodeSignatureInfo.cache`, `NSApplication.shared`, 18 `FileManager.default`. |
| FR-32 | Open | AppKit, Carbon, Security, Network and UserNotifications used inside models. |
| FR-33 | Open | 15 `Date()`, clock set after init, countdown by tick count (DIP-MDL-03). |
| FR-34 | Partial | Models and views share a target. The app links the server module for wire types. |
| FR-35 | Partial | `AgentClient` is the port implementation. `MyLocationProvider` uses `URLSession` directly. |
| FR-36 | Open | `Simulation`, `SampleData`, `DemoData`, `"sim-session"`, `OPENCONNECTION_DEMO` (DIP-MDL-06). |
| FR-37 | Open | `StoreError.invalid(String)`, substring codes, 34 `\(error)` messages. `BackupError`, `ProfileError`, `AgentClientError` are typed. |
| FR-38 | Open | 63 `try?`, 21 in `RuleStoreRemote.swift`. |
| FR-39 | Open | Two spin loops, 19 unowned tasks, a ticker with no stop. |
| FR-40 | Open | File names, mach names, `OPENCONNECTION_*` names and `"openconnection-settings"` are literals with no registry. |
| FR-41 | Open | 222 lines over 160, `wire` 56 lines, `AlertRequest.init` 25 parameters. |
| FR-42 | Partial | `SubscriptionFetching` exists twice (app and `subscriptions`), `Dashboard` and `Control Center` both name one screen. |
| FR-43 | Open | `86_400`, `50_000`, `5_000`, 400 ms, `n % 900`, 8 MB (CC-MDL-06). |
| FR-44 | N/A | Tokens are in Views (ACT, CFG). Models only carry SF Symbol names. |
| FR-45 | Open | Incident history, dates, stacked docs, a doc on the wrong declaration (CC-MDL-08). |
| FR-46 | Partial | `tr` 137 against `String(localized:)` 21 and 41 English status literals. Catalogue test exists. |
| FR-47 | Open | `networkChanged` path, three unused settings, `UpdateEndpoint.builtIn`, demo and test doubles. |
| FR-48 | N/A | No page scripts. |
| FR-49 | Partial | 264 XCTest tests, round-named files, 7 sleeps, real XPC in unit suites, 59 message-text asserts, no contract suites. |

## 7. Proposed fix order for this area

1. **Characterization tests first** (TST-MDL-06). Pin today's behaviour for a corrupt configuration file, an undecodable
   envelope, a changed CSV header, a failed automatic alert answer, the 50,000 cap, the blocked count at each range, a service
   drop with pending edits, and the monitor filters on service rows. Mark known defects with `withKnownIssue` naming the BUG ID.
2. **Stop silent data loss** (CC-MDL-04, BUG-MDL-01, 08, 14). A `LoadState` for the store, the log and the envelope, move an
   unreadable file aside, version the CSV header, and push settings only when the service copy is exactly empty.
3. **Fix the small confirmed defects** with a regression test each (BUG-MDL-02, 03, 05, 06, 07, 10, 15). The blocked count comes
   from the service series. The countdown stores a deadline. The 50,000 set evicts. Unused settings are read or removed.
4. **Settle the security-relevant behaviour** (BUG-MDL-04, 11, 12, 13). A read-only reconnecting state, an alert presenter
   independent of the menu bar label (with ACT), no domain scope without the suffix list, and a review of the settings a
   restore applies.
5. **Rename and split the tests** (TST-MDL-01, 02, 05). One file per production type, fakes into a support target, one
   contract suite per port. Tag the real XPC suites `.integration` (TST-MDL-04).
6. **Typed service failures and one presenter** (CC-MDL-05, CC-MDL-07), together with SVC for the error enum. Then one catalogue
   API with plural variants.
7. **Inject the clock and own the tasks** (DIP-MDL-03, CC-MDL-03, TST-MDL-03). Replace the spin loops with awaiting the running
   task, give the ticker and the supervisor `start` and `stop`, and delete the sleeps in tests.
8. **Build the composition root** (DIP-MDL-01, 02, ISP-MDL-02, BUG-MDL-09). `OpenConnectionGraph.live()` and `.test()` in
   `OpenConnectionApp`, constructor injection, no defaults, real adapters for the DNS test and the list fetch.
9. **Take demo and test code out of production** (DIP-MDL-06, CC-MDL-10). Move `Simulation`, `SampleData`, `DemoData`, the doubles and
   the XCTest check into a preview and test graph. Delete the dead network-change path.
10. **Move the policy rules to their owners** (SRP-MDL-05) with CORE, RES and SVC: local-network classification, DNS validation,
    rule authoring precedence, rule activity.
11. **Split `RuleStore`** (SRP-MDL-03), then **`MonitorModel`** (SRP-MDL-02), then **`AlertCoordinator`** (SRP-MDL-04) and
    **`ServiceConnection`** (SRP-MDL-06), each behind its existing tests.
12. **Dissolve `AppModel`** (SRP-MDL-01, CC-MDL-12). Feature models, projections that observe their inputs, one `Navigator`.
13. **Narrow the ports and separate the modules** (ISP-MDL-01, LSP-MDL-01, DIP-MDL-05, DIP-MDL-04, OCP-MDL-01, OCP-MDL-02, CC-MDL-09).
    A `ServiceWire` module, optional capabilities as protocols, a settings registry, a structured rule origin.
14. **Mechanical clean-up last** (CC-MDL-01, 02, 06, 08, 11, SRP-MDL-07). A 160-column formatter, `do/catch` with logs, named
    constants, present-tense comments, one file per port.

## Appendix: size review

Sizes are code lines (no comments or blanks), from the size report. Items marked "not flagged" were reviewed because the
file or type is a hotspot, not because it crossed a threshold.

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `Models/AppSettings.swift` | file | 471 | split planned | The `AppSettings` sections and vocabularies are one concept (the persisted settings schema, about 235 lines). `DNSResolverChoice`, `DNSPresets` and `DNSSettings` (lines 315-516, about 200 lines) are a second concept with their own rules, so they move to `DNSSettings.swift` and their validation to the resolver owner (SRP-MDL-05). |
| `Models/AlertCoordinator.swift` | file | 435 | split planned | `AlertRuleBuilder` (lines 31-218, pure rule and scope authoring) leaves with the policy move. `IPAddressText` goes to a shared address helper. `AlertCoordinator` keeps queue and answering, and the countdown becomes `AlertCountdown`. |
| `Models/AppModel.swift` | `AppModel.wire` (line 97) | 56 | split planned | It wires eight models. Each block moves to the model it feeds when `AppModel` is dissolved (SRP-MDL-01). |
| `Models/DeepLink.swift` | `DeepLink.parse` (line 40) | 45 | one concept | A single command table: scheme check, split, then two flat switches over target and command. Extracting the query split would not add a concept. |
| `Models/ServiceConnection.swift` | `ServiceConnection.connect` (line 68) | 44 | split planned | It builds the client and also runs the supervision loop. The loop becomes a supervisor with an injected clock (SRP-MDL-06). |
| `Models/RuleDraft.swift` | `RuleDraft.validate` (line 148) | 43 | one concept | A straight sequence of field checks for one form. It stays whole. |
| `Models/MonitorModel.swift` | file (not flagged) | 375 | split planned | Value types, `MonitorAggregator` and `MonitorModel` change for different reasons. The aggregator and row types go to their own files and the model splits as in SRP-MDL-02. |
| `Models/RuleStore.swift` and five extension files (not flagged) | type `RuleStore` | 377 plus 262 plus 140 plus 104 plus 79 plus part of 183 | split planned | One type, 41 stored properties, three jobs (SRP-MDL-03). The split follows responsibility (repository, service mirror, settings), not the current file names. |
| `Models/Services.swift` (not flagged) | file | 321 | split planned | Seven ports and four text tables in one file (SRP-MDL-07). One file per port. |
| `Models/Backup.swift` (not flagged) | file | 183 | split planned | `BackupController`, the admin authoriser and the vault are three concepts. The authoriser and vault move beside their ports. |
| `AgentClient/AgentClient.swift` (not flagged) | file | 305 | one concept | A pinned XPC client: transport plus typed wrappers over one `AgentRPC` interface. The 41 wrappers are repetitive but split only by call family, which adds files without a new reason to change. |
| `Models/DNS.swift` (not flagged) | file | 183 | one concept | One screen's model with its source port and value types. |
| `Tests/OpenConnectionKitTests/ServiceBackedTests.swift` | file | 453 | split planned | Four suites for four production types plus two fakes. Suites move beside the type they pin (`RuleStore` remote, `AlertCoordinator`, `MonitorModel`, `ActivationModel`) and the fakes move to the support target. |
| `Tests/OpenConnectionKitTests/ThirdPassTests.swift` | file | 447 | split planned | Nine unrelated suites filed under a round name (TST-MDL-01). One file per type. |
| `Tests/OpenConnectionKitTests/RealServiceTests.swift` | `testStoreAlertAndMonitorAgainstTheRealService` (line 52) | 54 | split planned | One scenario in three numbered steps (store, alert, monitor). Three tests over the same harness, tagged integration. |
