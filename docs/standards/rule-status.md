# Design rules: where the code stands

The code is held to 49 design rules, FR-01 to FR-49 (ownership, interfaces, ports for the clock, files and HTTP, typed outcomes, sizes, tests and so on).
This page records how far each rule is met. The short title of each rule, and how it is checked, are in
[deployment/review-checklist.json](../../deployment/review-checklist.json). The verdicts come from a review by reading the code, so treat them as a
snapshot and check the code before relying on one. Open work is listed in [open-items.md](open-items.md).

## How to read the register

Table 1 gives a verdict for each rule in each area of the code. Table 2 gives one status per rule for the repository:

- **Supported:** every area that the rule applies to supports it, with no known exception.
- **Partial:** the mechanism exists in places, or most areas meet it with named gaps. A rule with a known exception is Partial.
- **Open:** half or more of the areas that the rule applies to have no mechanism for it, or a repository-wide requirement is missing.
- **N/A:** the rule has no counterpart in OpenConnection.

FR-38 is Open by the second clause: fewer than half the areas have no mechanism, but the repository-wide requirement (a reason on every `try?`) is met at
few sites and no step checks it.

Table 2 records **1 Supported, 44 Partial, 3 Open and 1 N/A** rules.

`python3 deployment/check.py --checklist` prints every rule with the `check.py` step that enforces it, or "review by a person" with what to look at, and the
`checklist` step fails when a rule has no entry or this register contradicts itself.

**Table 1. Verdict per area** (S Supported, P Partial, O Open, – not applicable). CORE policy core, SVC service and wire, PLAT system extensions, DMN
daemon, IDN process identity, RES resolver, MON traffic statistics, GEO geolocation, SUB subscriptions, UPD updater, MDL app models, ACT and CFG app
views, CLI command line, DEP deployment, PORTS shared ports.

| Rule | CORE | SVC | PLAT | DMN | IDN | RES | MON | GEO | SUB | UPD | MDL | ACT | CFG | CLI | DEP | PORTS |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| FR-01 | S | P | S | P | S | S | – | – | S | S | P | P | S | S | P | S |
| FR-02 | P | P | P | P | P | S | P | S | S | S | P | P | P | S | P | S |
| FR-03 | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P | S |
| FR-04 | P | P | P | P | P | P | P | P | P | S | P | P | P | P | P | S |
| FR-05 | P | P | P | P | – | P | – | S | S | S | P | P | P | P | P | – |
| FR-06 | P | P | P | P | S | P | S | P | P | S | P | P | O | S | P | S |
| FR-07 | P | S | S | S | S | P | S | P | S | S | P | P | P | S | P | S |
| FR-08 | – | – | – | – | – | – | – | – | – | – | – | O | O | – | – | – |
| FR-09 | S | P | P | S | S | S | S | P | S | S | P | P | P | S | P | S |
| FR-10 | O | O | P | – | P | – | O | P | P | P | P | P | P | – | P | – |
| FR-11 | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P |
| FR-12 | – | – | – | – | – | – | – | – | – | – | – | P | P | – | – | – |
| FR-13 | P | P | P | P | S | P | P | S | S | P | P | P | P | P | P | S |
| FR-14 | O | P | P | P | P | P | P | S | P | P | P | P | P | P | P | – |
| FR-15 | P | P | – | P | – | – | – | – | – | – | P | – | P | P | – | – |
| FR-16 | – | – | – | P | – | – | – | – | – | – | – | – | – | – | – | – |
| FR-17 | – | – | – | S | – | – | – | – | – | – | – | – | – | – | – | – |
| FR-18 | – | – | – | – | – | – | – | – | P | – | – | P | P | – | – | – |
| FR-19 | – | O | O | O | P | O | O | O | O | O | O | – | – | O | O | S |
| FR-20 | S | P | P | P | S | – | P | P | P | P | P | P | P | P | P | P |
| FR-21 | S | P | S | P | S | S | S | S | S | S | O | P | – | O | S | P |
| FR-22 | S | – | – | – | P | – | S | S | – | – | P | P | P | – | – | – |
| FR-23 | P | P | P | P | P | P | P | P | P | P | P | – | P | P | P | – |
| FR-24 | S | P | P | S | O | S | S | P | S | S | S | P | – | P | S | O |
| FR-25 | – | – | – | – | – | – | – | – | – | S | P | P | P | – | P | – |
| FR-26 | S | P | P | S | P | S | S | S | P | S | P | P | P | O | S | P |
| FR-27 | S | S | – | S | – | – | – | – | – | P | P | P | P | – | P | – |
| FR-28 | P | P | P | P | P | P | P | P | P | P | P | P | – | P | P | S |
| FR-29 | S | S | S | – | – | – | S | S | S | S | S | P | – | – | P | – |
| FR-30 | S | O | P | P | P | P | P | P | P | P | P | P | – | S | P | S |
| FR-31 | S | P | P | P | P | P | P | S | S | S | P | P | S | S | S | S |
| FR-32 | P | P | P | P | P | P | S | P | S | P | P | O | O | S | P | S |
| FR-33 | S | P | S | S | S | S | S | S | S | P | S | P | S | S | S | S |
| FR-34 | S | S | P | S | S | S | S | S | S | S | P | P | P | S | O | S |
| FR-35 | – | P | P | P | – | – | – | P | S | S | P | P | O | S | P | S |
| FR-36 | – | P | S | P | S | P | P | S | S | P | O | O | O | S | P | S |
| FR-37 | P | P | P | P | P | P | P | P | P | P | P | O | O | P | O | P |
| FR-38 | O | O | O | P | P | P | P | O | P | O | O | P | P | O | P | P |
| FR-39 | S | P | P | P | – | S | S | P | S | P | P | P | P | S | P | S |
| FR-40 | P | P | P | P | P | – | P | P | P | P | P | P | P | P | P | – |
| FR-41 | O | P | P | P | P | P | P | P | P | P | P | P | O | O | P | P |
| FR-42 | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P |
| FR-43 | P | O | O | P | P | P | P | P | P | P | P | P | P | O | P | P |
| FR-44 | – | – | – | – | – | – | – | – | – | – | – | P | P | – | – | – |
| FR-45 | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P | S |
| FR-46 | P | O | P | P | – | P | P | – | O | P | P | P | P | P | O | – |
| FR-47 | P | P | P | P | P | P | P | P | P | P | P | P | P | S | P | S |
| FR-48 | – | – | – | – | – | – | – | – | – | – | – | – | – | – | – | – |
| FR-49 | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P | P |

## Register of the 49 rules

**Table 2. Status, evidence and remaining work against FR-01 to FR-49.**

| Rule | Status | Evidence and remaining requirement |
|---|---|---|
| FR-01 | Partial | `AppModel` is deleted and `DaemonRuntime` has 6 stored properties in three stages. Still aggregates: `AppGraph` holds 25 references and wiring logic in its `wire*` closures (`AppGraph.swift`), `DeploymentController` 22 stored properties, `HostEnvironment` 16. Service, `PolicyCore`, identity, resolver and CLI are clean. |
| FR-02 | Partial | Types over 15 stored properties: 24, none with a recorded exception. Services among them: `AppGraph` 25, `XPCDecisionBridge` 23, `DeploymentController` 22, `MonitorFeed` 22, `ServiceConnection` 21, `ConfigurationMirror` 21, `HostEnvironment` 16. Value types: `LSBackupRule` 38, `AlertRequest` 27, `Rule` 24, `RuleDraft` 24, six wire types of 16 to 19, `Conn` 20. `RuleStore` (41), `AlertCoordinator`, `ConfigurationService` and `DaemonSettings` are now under the limit. |
| FR-03 | Partial | Pure deciders exist in every package (`ConnectionVerdictPipeline`, `FlowDecisionTable`, `HostFeatures`, `SubscriptionTransitions`, `MonitorListState`, `BundleAdmission` rules). Still mixed: `EncryptedConfigurationStore`, `PolicyCoordinator.evaluate`, `XPCDecisionBridge`, `PersistentTrafficHistory.init` (101 lines), `GeoDatabaseStore.openCurrent`, `DeploymentActivator.activate`, `restore` in the CLI, and the installed-apps and blocklist views. |
| FR-04 | Partial | One owner now exists for the verdict (`ConnectionVerdictPipeline`), caller authority (`ServiceAuthorization`, agent role only), the fail mode, process identity, bundle admission and rule ranking. Copies remain: the DNS matcher keeps a 306-line projection and an exception for address rules (parity is tested, not built in), the app copies DNS resolver validation and the user-ID rule, the app has its own registrable-domain policy, the DNS proxy has its own fail-open paths, and `DNSDomain` differs from `HostnameNormalizer` for U+212A. |
| FR-05 | Partial | Enums exist for the bridge phase, the host phase, the DoH pool and the app's controller states. Bool groups remain: `Rule`'s three roles are optionals and Bools (`Model.swift`), `ServiceConnection`, `BridgeConnection`, `NetworkDiscovery` and the monitor centre pane (two stored Bools), and the tour and DNS tab are `Int` indexes. Prompt state is still spread over four `FlowLedger` collections. |
| FR-06 | Partial | The service's `settle()` is hidden inside the hub. Call-order rules remain: `scheduler.poke()` then `changes.publish` in every `SubscriptionManager` mutation, `commit` after a subscription apply, `validate()` before each transport use, `refreshInstalledState()` in deployment. |
| FR-07 | Partial | Outcomes are return values in the service, identity, monitor, resolver and CLI. `lastChangeFailed`, `flushRemote()` and shared error bindings still carry results in the app models; the resolver's decoded endpoints rely on callers validating them. |
| FR-08 | Open | Ten view files still call platform APIs directly: `NSSavePanel`/`NSOpenPanel` (`AdvancedPane`, `BackupViews`, `GroupViews`), `NSWorkspace`, `FileManager` (`DestinationsView`, `InstalledAppsSheet`, `MonitorView`, `RuleEditorView`), `MKLocalSearch` (`GeoMapView`) and `clock.sleep` (`MenuBarView`). |
| FR-09 | Partial | No getter writes state in most packages. Exceptions: `GeoDatabaseStore.openCurrent` writes while opening, the filter reads `SCDynamicStore` per DNS flow, the service's `decision(for:)` and `query` write while reading, the menu bar label renders an image in its body, `RuleProcessIcon.body` and the icon caches read disk, and `ServiceManagementDaemon.service` builds a new object per read. |
| FR-10 | Partial | The English text left the app's own tables but not `PolicyCore`: `Decision.reason` and `limitations`, `LifetimeOption.title` and about 70 finding messages are English (the app translates limitations through a table keyed on the exact English sentence). Display names are persisted in traffic snapshots, and rule origin is stored in notes text. Fingerprints are not computed from display text. |
| FR-11 | Partial | The size report passes against the [size-review](size-review.md) register. Two files still carry the names the rule rejects (`Common.swift`, `SubscriptionManager.swift`), many files hold several concepts and are recorded as split planned, and 35 of 583 test files do not name a production type (scripts, scenarios and protocols). Test files are no longer named after work rounds. |
| FR-12 | Partial | `MainDestination` and `SettingsPane.tabs` are one table each, and navigation no longer travels by notifications. A new settings section or pane still edits several places (a decoder per section, hand-written rows, pane heights as literals). |
| FR-13 | Partial | 134 `default:` sites in production, most over external values. Some remain over app-owned enums: `PolicyValidator`, `CandidateRanking`, the exporters, `FailMode.swift`, `RulesScreenModel` (eight, one per list kind), `Navigator`, `RequestAuthorizer`, `DNSTelemetryWire`. `PolicyCore` and `MDL` improved; no step checks it. |
| FR-14 | Partial | One declaration exists for the CLI commands, `HostFeatureCatalog`, `SettingsPane.tabs`, `AlertShortcut.all` and the wire operation tables. Still repeated: the endpoint vocabulary in four converters, the DNS proxy settings keys three times, protocol behaviour switched per `kind` at about 19 sites, deployment's module and source lists, the settings schema, the four-key list in traffic stats. |
| FR-15 | Partial | Wire vocabularies are enums with `unknown(text)` in nine places and requests carry a `version`. But no production code reads `version`, `DNSLogOutcome` maps an unknown value to `.dropped`, `DNSResolverRole`, `LogLevel` and `ClientOrigin` have no `unknown`, persisted app settings enums throw on an unknown raw value, and the CLI still matches raw strings. |
| FR-16 | Partial | The daemon's optional services are `HostService`s registered by `HostFeatureCatalog`, and start and stop iterate them. `DaemonRuntime` still names seven feature types in public accessors (`DaemonRuntime.swift`) and `geoStore` in `status()`, and `HostFeatures` lists four features by hand. |
| FR-17 | Supported | `start` and `completeShutdown` iterate `HostServices` in registration order and name no feature (`DaemonRuntime.swift`). The only package the rule applies to; the same runtime's accessors are the FR-16 gap. |
| FR-18 | Partial | Shared components exist (`PillBadge`, `Banner`, `SectionBar`) and the blocklist format has one parser. Duplicates remain: `Note`/`ToolNote`, `CardSection`/`ToolCard`, three creation sheets, a radio row and accent chip twice; a new list format still touches `ContentFormat`, the sniffer and the `parse` switch. |
| FR-19 | Open | Contract suites exist and run against the live adapter and the fake for the four ports (clock, file system, HTTP transport, group membership), and in part for identity. No other protocol with several implementations has one: `DNSExchangeTransport`, `GeoDownloading`, `GeoStoring`, `GenerationCounterStore`, `PromptSource`, `ConfigurationBackend`, `NetworkPathSource`, `PreferencesStore` and the DNS and decision ports. Fakes are still duplicated between packages. |
| FR-20 | Partial | Fixed and pinned: configuration, destination CSV and service envelope are moved aside, replay trust throws, `PolicyCore`'s store never overwrites. Still read as empty or default and written back: `geo-state.json`, `destinations.state.json`, `EncryptedSettingsStore.load` on a failed stat, the updater's `load()`. The DNS proxy's fallback to cleartext resolvers now applies only to a first start with the service down, and ends as soon as the service answers. |
| FR-21 | Partial | Most protocols have no default bodies. Remaining: six throwing defaults on the CLI's `ServiceAPI` (pinned by a test), about 30 on the app's `ConfigurationBackend` and `PromptSource`, `TrafficSource.geoSummary`, `WallClock.sleep(untilUptime:)`, `FileSystem.replace(writing:)` and `HostFeature.validateStorage`. |
| FR-22 | Partial | Core types follow `id`. Remaining: audit tokens are bare `Data`, `ImportKind.id` is `hashValue`, an editor identity is built from a float string, and sentinel IDs exist in the app (`"sim-session"`, empty id for top level, `"hidden-connections"`). |
| FR-23 | Partial | 156 golden files under `Tests/Golden` pin the configuration, rules and backup formats, rule IDs, every wire payload, traffic snapshots and journal, `.ocgeo`, subscription state, update preferences, the app's state and settings, daemon settings and the destination log; the tests step fails when one changes. Gaps: `GeoMetadata` and `GeoState` have no version field, the filter's DNS settings dictionary has no schema golden, `Rule`, `Policy` and `Destination` decode states the validator rejects, rule IDs still hash the `Codable` layout (now guarded by `RuleIdentityGoldenTests`). |
| FR-24 | Partial | Eight packages keep their `@unchecked Sendable` in one `ReviewedSendables.swift`. Twelve sites sit outside such a file with no written reason: `process-identity` (4), `policy-wire` (4), `ports` (3), `cli` (1). `deployment` builds in Swift 5 mode without a stated reason, `FilterPlatform` and its tests do so on purpose, and the reviewed files assert whole stateful classes as queue-confined. |
| FR-25 | Partial | No view takes `AppModel` (deleted) and `AppPartsTests` checks every view part is in the environment. Views still reach through chains (`alerts.queue.choice.*`, `monitor.feed.*`, `store.settings.x.y`) and every window gets all 21 parts. |
| FR-26 | Partial | Over 7 requirements with no recorded reason: `AgentRPC` 44 (it grew from 41), `ConfigurationBackend` 26, `ServiceAPI` 23, `ProviderRPC` 12, `FileSystem` 13, `PromptSource` 10, `ConfigurationLink` 10. Core, monitor, geo, resolver and updater interfaces are small. |
| FR-27 | Partial | Service intents persist before applying and the updater's preferences have one atomic update. The app wires `AlertContext` (12 closures), `MonitorFeed` and `ServiceConnection` through public mutable closures set after init, views write `$store.settings...` directly, and several preference intents ignore a failed write. |
| FR-28 | Partial | Wire payloads are `Codable` and the CLI no longer links the app. 60 `[String: Any]` remain (DNS proxy settings 29, `ServiceSettings` 8, the app's Demo data 10), and the app's models and views share one target with 199 public declarations. |
| FR-29 | Partial | Pure code takes domain values in nearly every package. `DNSSettingsConversion` still takes the UI package's types and `PlaceSearchSheet` holds `MKMapItem` values. |
| FR-30 | Partial | The CLI has one root and the daemon, extensions and app build their adapters once. 58 default arguments still construct `SystemClock()`, `LiveFileSystem()`, `URLSessionTransport(` or a live resolver on library initializers (13 in the app, 13 in the filter, 6 each in the service and geo). `ServiceConnection` builds its own `AgentClient` and `AppGraphLive` stubs two ports. |
| FR-31 | Partial | `ServiceLog.shared`, `SecurityCodeSigning.shared`, `ProcessIdentityResolver.live`, `TrustedFlowResolver.live`, the static DoH pool and sessions, `PublicSuffixList.bundled`, a process-wide scroll-wheel monitor and three static view caches remain. The test overrides and `setLookupForTesting` are gone. |
| FR-32 | Partial | `FileManager.default` fell from 83 to 27 production sites and `FileSystem`, `HTTPTransport`, `WallClock` and `GroupMembership` are ports. Still outside a port: `FileManager` in the app, `PolicyCore`'s store and the service's settings store; reads in geo and the updater; Security in the service and wire package; Network, XPC and CoreWLAN inside their consuming packages. `deployment` now reaches NetworkExtension and `SMAppService` through five ports, but `DeploymentActivator` and `DeploymentPlatform` still mix them with logic. |
| FR-33 | Partial | `Date()` appears only in `SystemClock.now()`, no production code sleeps outside `ports/Sources/Clocks`, and `check.py` now enforces both. Not clean: `?? .now` in `MonitorView.swift`, and two `ClockTimer` copies that use `asyncAfter`. |
| FR-34 | Partial | Packages enforce direction and the new `layering` step fixes it: the client packages do not import `PolicyService` in their sources (only the daemon does), the CLI does not depend on the app, and `DNSProxyCore` imports no NetworkExtension. Remaining: the app's models and views are one SwiftPM target, `MenuBarStatus` uses a view-file type, the deployment package depends on the app package, and `filter-platform`, `endpoint-security`, `cli` and `app` still declare `policy-service` as a package dependency for their tests. |
| FR-35 | Partial | Subscriptions, the updater and geo fetch through `HTTPTransport`, and the controller reaches deployment through ports. Remaining: the geo download adapter lives in the daemon with its contract only in a comment, the filter's DNS provider holds the concrete sink, views call the list fetcher, file panels and `MKLocalSearch` directly, and the installed-apps view scans disks. |
| FR-36 | Partial | Fakes left production in the platform, resolver, service and monitor packages (`FakeProcessLifecycleSource`, `TrafficStatsTestSupport`, `PolicyServiceTestSupport`). The app still ships `Simulation`, its simulated prompt branch and the service-pin editor. `SampleData`, `DemoData`, `DemoHistory` and the `OPENCONNECTION_*` switches are compiled only under `OPENCONNECTION_DEVELOPMENT`, which no distribution build sets; "Load Example Rules" is gone. |
| FR-37 | Partial | Typed errors exist in the wire (four refusal codes), the filter, stores and the updater's admission. Still strings: `PolicyError.invalid(String)` at 73 sites, `ResolverError.transport(String)`, `.io(String)` and `.corrupt(String)`, `GeoUpdateOutcome.failed(String)` persisted as text. What people read goes through one presenter, `errorText` (ErrorText.swift), since 29 December 2026. |
| FR-38 | Open | 265 `try?` in production, 15 with a reason, and no step enforces it. The ones that matter: decision-path counters in the filter, `updateState` drops in geo, write failures in the app, size caps that fail open in the updater. The register keeps this Open because the repository-wide requirement is met at 6 percent of the sites. |
| FR-39 | Partial | Core, monitor, CLI and the sleeps are clean: every sleep goes through the injected clock and the daemon has one `ScheduledLoop`. 127 `Task {}`/`Task.detached` sites remain, many without an owner that cancels them (about 27 in views, 15 in models, `TrafficRecorder`, `ApplicationIdentityGuard`), the updater polls a child process in a loop inside async `stage`, `DNSStoredSettingsFetch` polls another process, and `DeploymentActivator` polls every 0.25 s. |
| FR-40 | Partial | `deployment/identities.json` is the one source of the `local.openconnection` names and `check.py` fails on a stray copy. Not covered: the signing team in the tracked project, Info.plist keys, the team format in five Swift readers, setting keys and file names (no registry with owner, default and version), `destinations.state.json` and the like. |
| FR-41 | Partial | Lines are at most 160 and one statement per line (enforced). 150 functions over 40 code lines have a recorded review. Still over the other limits: 82 functions and initializers have more than 6 parameters (the flat `DaemonSettings.init` has 34, the app's `AlertRequest` inits 26), 17 `PolicyCore` functions are over 40 lines (`LSBackupImporter.map` 213), and nesting is not measured. Python scripts are not line-checked: `build.py` and `design/make_frames.py` exceed 160. |
| FR-42 | Partial | [glossary.md](glossary.md) records every module, the domain terms and the UI words, and a step keeps every package and product in it. Folder, package and product names still differ for five modules, the UI still calls three things Dashboard, Centre and Center, and some READMEs use the old names (`OpenConnectionGeo`, `../app`). |
| FR-43 | Partial | Durations and caps are named in the daemon (`HostPolicy`), the filter's decision limits and the DNS limits, but literals remain in most packages: about 60 in the service (`1_000 * 365 * 86_400`), `86_400`, `65_536`, `1 << 20` in geo, `n % 900`, 0.3/0.4 s waits in the app, `Unarchive` timers, a 64 MiB fetch limit against a 16 MiB parse limit in subscriptions. |
| FR-44 | Partial | `ThemeTokens.swift` holds the spacing, radius and font values in use and `ThemeTests` fails on a literal of four kinds (single-line padding, corner radius, system font size, RGB colour). It does not see `.frame` sizes, `spacing:` values, `.opacity` values or named colours (several hundred in the views), nor a multi-line `.padding`. The contrast test covers 23 theme pairs and records 15 as known failures. |
| FR-45 | Partial | Some comments still tell the history of a change rather than what the code does now, and some READMEs may lag behind the code. |
| FR-46 | Partial | `Localizable.xcstrings` has 1,937 entries, all translated to German, 48 with plural variants, and tests scan every view and `tr` literal against it. Not through the catalogue: English in persisted rule notes, `TemporaryVerdicts`, every Deployment status string, all CLI output, `PolicyCore` reasons and about 99 raw error texts; counted sentences without plural variants remain; the monitor's status line hides itself by comparing English text, so German users always see it (`MonitorView.swift`). |
| FR-47 | Partial | `deployment/dead-code.py` runs in `check.py`, 31 dead declarations were deleted, test doubles left production, and nothing unreported remains. The scan reads names, so unread test hooks are not found or sit in `dead-code-allow.txt` with a reason (128 lines, most of them test observation accessors). Dead parameters are not looked for. |
| FR-48 | N/A | OpenConnection runs no page scripts. |
| FR-49 | Partial | Every package is on Swift Testing (2405 test functions in the app alone, none XCTest), real Security, XPC, kernel and `swiftc` suites carry the `integration` tag, goldens and characterization tests pin the formats and decision path, and every fixed defect has a regression test. Remaining: no CI (`check.py` is the local gate), about 9 real-sleep sites in helpers and integration tests, at least 87 message-text assertions in the app, wall-clock bounds in three integration tests, duplicated fakes, and the NE flow adapters and ES client untested. |
