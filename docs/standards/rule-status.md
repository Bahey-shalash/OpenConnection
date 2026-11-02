# OpenConnection standard adherence

> Part of the [OpenConnection standards audit](README.md). First reviewed 28 October 2026 against commit `1464e3b` on
> `main`; **reviewed again 2 November 2026 against commit `4373dbb`** (branch `wave-7-tests-and-tooling`, after waves 0 to 7).
> The standard is rules FR-01 to FR-49 of Bahey's coding standards (first written for Reference App,
> `~/coding-standards/docs/solid/rewrite-foundations.md` §11), with the owner's requirement to split by
> responsibility and record size reviews. This audit carries the principles over to OpenConnection and changes no
> rule. The translation of Reference App terms is in the [README](README.md#how-the-rules-carry-over).

The first review found the structure right and the inside of the packages wrong: policy decided in several places, platform
APIs and the wall clock called where decisions are made, failed reads turned into empty values, code too dense to review.
The second review re-judged every rule in every area against the code as it stands, not against what
[fix-waves.md](fix-waves.md) says. The waves did most of what they set out to do. Each security decision has one owner,
the clock, files, HTTP and group membership are ports, the packages are on Swift 6 (one on purpose in Swift 5 mode with
strict concurrency), every test is Swift Testing, formats are pinned by golden files, and `check.py` is the review gate.
What is left is mostly the long tail inside the packages (`try?`, default arguments that build adapters, the audit's
remaining refactors) and the views, which wait for the UI rebuild. One rule is fully supported and 44 are partly
supported. Three are still open: FR-08 (views call platform APIs), FR-19 (contract suites) and FR-38 (`try?`). The
remaining work is listed in [open-items.md](open-items.md).

## How to read the register

Every rule was judged in each of the 15 area documents (section 6 of each) at `1464e3b`, and judged again for this review
in the same 15 areas plus `ports/`, a package that did not exist at the audit. `policy-wire/` is judged with SVC. Table 1
shows those verdicts. Table 2 gives one status per rule for the repository:

- **Supported:** every area that the rule applies to supports it, with no known exception.
- **Partial:** the mechanism exists in places, or most areas meet it with named gaps. A rule with a known exception is Partial.
- **Open:** half or more of the areas that the rule applies to have no mechanism for it, or a repository-wide
  requirement is missing.
- **N/A:** the rule has no counterpart in OpenConnection.

FR-38 is Open by the second clause: fewer than half the areas have no mechanism, but the repository-wide requirement (a
reason on every `try?`) is met at 15 of 265 sites and no step checks it.

Table 2 records **1 Supported, 44 Partial, 3 Open and 1 N/A** rules. The first review recorded 0 Supported, 35 Partial, 13
Open and 1 N/A.

`python3 deployment/check.py --checklist` prints every rule with the `check.py` step that enforces it, or "review by a
person" with what to look at, from [deployment/review-checklist.json](../../deployment/review-checklist.json), and the
`checklist` step fails when a rule has no entry or this register contradicts itself. Today 1 rule is checked by a step, 16 are
checked in part and 31 need a person.

**Table 1. Verdict per area** (S Supported, P Partial, O Open, – not applicable). Area codes link to the documents.
The area documents are the audit's record and keep the verdicts of 28 October. The cross-cutting findings are in
[cross-cutting.md](areas/cross-cutting.md). PORTS is the new `ports/` package.

| Rule | [CORE](areas/policy-core.md) | [SVC](areas/service.md) | [PLAT](areas/platform.md) | [DMN](areas/daemon.md) | [IDN](areas/identity.md) | [RES](areas/resolver.md) | [MON](areas/monitor.md) | [GEO](areas/geo.md) | [SUB](areas/subscriptions.md) | [UPD](areas/updater.md) | [MDL](areas/app-models.md) | [ACT](areas/app-views-activity.md) | [CFG](areas/app-views-configuration.md) | [CLI](areas/cli.md) | [DEP](areas/deployment.md) | [PORTS](../../ports/README.md) |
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
| FR-01 | Partial | `AppModel` is deleted and `DaemonRuntime` has 6 stored properties in three stages. Still aggregates: `AppGraph` holds 25 references and wiring logic in its `wire*` closures (`AppGraph.swift:117-208`), `DeploymentController` 22 stored properties, `HostEnvironment` 16 (SRP-MDL-01 remainder, SRP-DEP-03, SRP-DMN-04). Service, `PolicyCore`, identity, resolver and CLI are clean. |
| FR-02 | Partial | Types over 15 stored properties: 24 at this commit, none with a recorded exception. Services among them: `AppGraph` 25, `XPCDecisionBridge` 23, `DeploymentController` 22, `MonitorFeed` 22, `ServiceConnection` 21, `ConfigurationMirror` 21, `HostEnvironment` 16. Value types: `LSBackupRule` 38, `AlertRequest` 27, `Rule` 24, `RuleDraft` 24, six wire types of 16 to 19, `Conn` 20. `RuleStore` (41), `AlertCoordinator`, `ConfigurationService` and `DaemonSettings` are now under the limit. |
| FR-03 | Partial | Pure deciders exist in every package (`ConnectionVerdictPipeline`, `FlowDecisionTable`, `HostFeatures`, `SubscriptionTransitions`, `MonitorListState`, `BundleAdmission` rules). Still mixed: `EncryptedConfigurationStore`, `PolicyCoordinator.evaluate`, `XPCDecisionBridge`, `PersistentTrafficHistory.init` (101 lines), `GeoDatabaseStore.openCurrent`, `DeploymentActivator.activate`, `restore` in the CLI, and the installed-apps and blocklist views. |
| FR-04 | Partial | One owner now exists for the verdict (`ConnectionVerdictPipeline`), caller authority (`ServiceAuthorization`, agent role only), the fail mode, process identity, bundle admission and rule ranking. Copies remain: the DNS matcher keeps a 306-line projection and an exception for address rules (parity is tested, not built in), the app copies DNS resolver validation and the user-ID rule, `destinations.csv` is a second history record, the DNS proxy has its own fail-open paths, and `DNSDomain` differs from `HostnameNormalizer` for U+212A. |
| FR-05 | Partial | Enums exist for the bridge phase, the host phase, the DoH pool and the app's controller states. Bool groups remain: `Rule`'s three roles are optionals and Bools (`Model.swift:151-165`), `ServiceConnection`, `BridgeConnection`, `NetworkDiscovery` and the monitor centre pane (two stored Bools), and the tour and DNS tab are `Int` indexes. Prompt state is still spread over four `FlowLedger` collections. |
| FR-06 | Partial | The service's `settle()` is hidden inside the hub. Call-order rules remain: `simulation.refresh()` at about 30 sites (13 in the configuration views alone), `scheduler.poke()` then `changes.publish` in every `SubscriptionManager` mutation, `commit` after a subscription apply, `validate()` before each transport use, `refreshInstalledState()` in deployment. |
| FR-07 | Partial | Outcomes are return values in the service, identity, monitor, resolver and CLI. `lastChangeFailed`, `flushRemote()` and shared error bindings still carry results in the app models; the resolver's decoded endpoints rely on callers validating them. |
| FR-08 | Open | Ten view files still call platform APIs directly: `NSSavePanel`/`NSOpenPanel` (`AdvancedPane`, `BackupViews`, `GroupViews`), `NSWorkspace`, `FileManager` (`DestinationsView`, `InstalledAppsSheet`, `MonitorView`, `RuleEditorView`), `MKLocalSearch` (`GeoMapView`) and `clock.sleep` (`MenuBarView`). The owner has deferred the views to the UI rebuild. |
| FR-09 | Partial | No getter writes state in most packages. Exceptions: `GeoDatabaseStore.openCurrent` writes while opening, the filter reads `SCDynamicStore` per DNS flow, the service's `decision(for:)` and `query` write while reading, the menu bar label renders an image in its body, `RuleProcessIcon.body` and the icon caches read disk, and `ServiceManagementDaemon.service` builds a new object per read. |
| FR-10 | Partial | The English text left the app's own tables but not `PolicyCore`: `Decision.reason` and `limitations`, `LifetimeOption.title` and about 70 finding messages are English (the app translates limitations through a table keyed on the exact English sentence). Display names are persisted in traffic snapshots (CC-MON-03), and rule origin is stored in notes text (CC-MDL-09). Fingerprints are not computed from display text. |
| FR-11 | Partial | The size report passes against the [size-review](size-review.md) register. Two files still carry the names the rule rejects (`Common.swift`, `SubscriptionManager.swift`), many files hold several concepts and are recorded as split planned, and 35 of 583 test files do not name a production type (scripts, scenarios and protocols). Test files are no longer named after work rounds. |
| FR-12 | Partial | `MainDestination` and `SettingsPane.tabs` are one table each, and navigation no longer travels by notifications. A new settings section or pane still edits several places (a decoder per section, hand-written rows, pane heights as literals). Views wait for the UI rebuild. |
| FR-13 | Partial | 134 `default:` sites in production, most over external values. Some remain over app-owned enums: `PolicyValidator`, `CandidateRanking`, the exporters, `FailMode.swift:62`, `RulesScreenModel` (eight, one per list kind), `Navigator`, `RequestAuthorizer`, `DNSTelemetryWire`. `PolicyCore` and `MDL` improved; no step checks it. |
| FR-14 | Partial | One declaration exists for the CLI commands, `HostFeatureCatalog`, `SettingsPane.tabs`, `AlertShortcut.all` and the wire operation tables. Still repeated: the endpoint vocabulary in four converters, the DNS proxy settings keys three times, protocol behaviour switched per `kind` at about 19 sites, deployment's module and source lists, the settings schema, the four-key list in traffic stats. |
| FR-15 | Partial | Wire vocabularies are enums with `unknown(text)` in nine places and requests carry a `version`. But no production code reads `version`, `DNSLogOutcome` maps an unknown value to `.dropped`, `DNSResolverRole`, `LogLevel` and `ClientOrigin` have no `unknown`, persisted app settings enums throw on an unknown raw value, and the CLI still matches raw strings. |
| FR-16 | Partial | The daemon's optional services are `HostService`s registered by `HostFeatureCatalog`, and start and stop iterate them. `DaemonRuntime` still names seven feature types in public accessors (`DaemonRuntime.swift:30-37`) and `geoStore` in `status()`, and `HostFeatures` lists four features by hand. |
| FR-17 | Supported | `start` and `completeShutdown` iterate `HostServices` in registration order and name no feature (`DaemonRuntime.swift:75,105`). The only package the rule applies to; the same runtime's accessors are the FR-16 gap. |
| FR-18 | Partial | Shared components exist (`PillBadge`, `Banner`, `SectionBar`) and the blocklist format has one parser. Duplicates remain: `Note`/`ToolNote`, `CardSection`/`ToolCard`, three creation sheets, a radio row and accent chip twice; a new list format still touches `ContentFormat`, the sniffer and the `parse` switch. |
| FR-19 | Open | Contract suites exist and run against the live adapter and the fake for the four ports (clock, file system, HTTP transport, group membership), and in part for identity. No other protocol with several implementations has one: `DNSExchangeTransport`, `GeoDownloading`, `GeoStoring`, `GenerationCounterStore`, `PromptSource`, `ConfigurationBackend`, `NetworkPathSource`, `PreferencesStore` and the DNS and decision ports. Fakes are still duplicated between packages. |
| FR-20 | Partial | Fixed and pinned: configuration, destination CSV and service envelope are moved aside, replay trust throws, `PolicyCore`'s store never overwrites. Still read as empty or default and written back: `geo-state.json`, `destinations.state.json`, `subscriptions.json` (blocks every operation, never moved aside), `EncryptedSettingsStore.load` on a failed stat, the updater's `load()`, and the DNS proxy's fallback to cleartext resolvers when its settings cannot be fetched. |
| FR-21 | Partial | Most protocols have no default bodies. Remaining: six throwing defaults on the CLI's `ServiceAPI` (cause of BUG-CLI-01, pinned by a test), about 30 on the app's `ConfigurationBackend` and `PromptSource`, `TrafficSource.geoSummary`, `WallClock.sleep(untilUptime:)`, `FileSystem.replace(writing:)` and `HostFeature.validateStorage`. |
| FR-22 | Partial | Core types follow `id`. Remaining: audit tokens are bare `Data`, `ImportKind.id` is `hashValue`, an editor identity is built from a float string, and sentinel IDs exist in the app (`"sim-session"`, empty id for top level, `"hidden-connections"`). |
| FR-23 | Partial | 156 golden files under `Tests/Golden` pin the configuration, rules and backup formats, rule IDs, every wire payload, traffic snapshots and journal, `.ocgeo`, subscription state, update preferences, the app's state and settings, daemon settings and the destination log; the tests step fails when one changes. Gaps: `GeoMetadata` and `GeoState` have no version field, the filter's DNS settings dictionary has no schema golden, `Rule`, `Policy` and `Destination` decode states the validator rejects, rule IDs still hash the `Codable` layout (now guarded by `RuleIdentityGoldenTests`). |
| FR-24 | Partial | Eight packages keep their `@unchecked Sendable` in one `ReviewedSendables.swift`. Twelve sites sit outside such a file with no written reason: `process-identity` (4), `policy-wire` (4), `ports` (3), `cli` (1); the wave 5 statement that every package does is not true. `deployment` builds in Swift 5 mode without a stated reason, `FilterPlatform` and its tests do so on purpose, and the reviewed files assert whole stateful classes as queue-confined. |
| FR-25 | Partial | No view takes `AppModel` (deleted) and `AppPartsTests` checks every view part is in the environment. Views still reach through chains (`alerts.queue.choice.*`, `monitor.feed.*`, `store.settings.x.y`) and every window gets all 21 parts. |
| FR-26 | Partial | Over 7 requirements with no recorded reason: `AgentRPC` 44 (it grew from 41), `ConfigurationBackend` 26, `ServiceAPI` 23, `ProviderRPC` 12, `FileSystem` 13, `PromptSource` 10, `ConfigurationLink` 10. Core, monitor, geo, resolver and updater interfaces are small. |
| FR-27 | Partial | Service intents persist before applying and the updater's preferences have one atomic update. The app wires `AlertContext` (12 closures), `MonitorFeed` and `ServiceConnection` through public mutable closures set after init, views write `$store.settings...` directly, and several preference intents ignore a failed write. |
| FR-28 | Partial | Wire payloads are `Codable` and the CLI no longer links the app. 60 `[String: Any]` remain (DNS proxy settings 29, `ServiceSettings` 8, the app's Demo data 10), and the app's models and views share one target with 199 public declarations. |
| FR-29 | Partial | Pure code takes domain values in nearly every package. `DNSSettingsConversion` still takes the UI package's types and `PlaceSearchSheet` holds `MKMapItem` values. |
| FR-30 | Partial | The CLI has one root and the daemon, extensions and app build their adapters once. 58 default arguments still construct `SystemClock()`, `LiveFileSystem()`, `URLSessionTransport(` or a live resolver on library initializers (13 in the app, 13 in the filter, 6 each in the service and geo). `ServiceConnection` builds its own `AgentClient` and `AppGraphLive` stubs two ports. |
| FR-31 | Partial | `ServiceLog.shared`, `SecurityCodeSigning.shared`, `ProcessIdentityResolver.live`, `TrustedFlowResolver.live`, the static DoH pool and sessions, `PublicSuffixList.bundled`, a process-wide scroll-wheel monitor and three static view caches remain. The test overrides and `setLookupForTesting` are gone. |
| FR-32 | Partial | `FileManager.default` fell from 83 to 27 production sites and `FileSystem`, `HTTPTransport`, `WallClock` and `GroupMembership` are ports. Still outside a port: `FileManager` in the app, `PolicyCore`'s store and the service's settings store; reads in geo and the updater; Security in the service and wire package; Network, XPC and CoreWLAN inside their consuming packages. `deployment` now reaches NetworkExtension and `SMAppService` through five ports, but `DeploymentActivator` and `DeploymentPlatform` still mix them with logic. |
| FR-33 | Partial | `Date()` appears only in `SystemClock.now()`, no production code sleeps outside `ports/Sources/Clocks`, and `check.py` now enforces both. Not clean: `DispatchTime.now()` in `Unarchive.swift:60,68` and `AgentClient.swift:389`, `?? .now` in `MonitorView.swift:558`, and two `ClockTimer` copies that use `asyncAfter`. |
| FR-34 | Partial | Packages enforce direction and the new `layering` step fixes it: the client packages do not import `PolicyService` in their sources (only the daemon does), the CLI does not depend on the app, and `DNSProxyCore` imports no NetworkExtension. Remaining: the app's models and views are one SwiftPM target, `MenuBarStatus` uses a view-file type, the deployment package depends on the app package, and `filter-platform`, `endpoint-security`, `cli` and `app` still declare `policy-service` as a package dependency for their tests. |
| FR-35 | Partial | Subscriptions, the updater and geo fetch through `HTTPTransport`, and the controller reaches deployment through ports. Remaining: the geo download adapter lives in the daemon with its contract only in a comment, the filter's DNS provider holds the concrete sink, views call the list fetcher, file panels and `MKLocalSearch` directly, and the installed-apps view scans disks. |
| FR-36 | Partial | Fakes left production in the platform, resolver, service and monitor packages (`FakeProcessLifecycleSource`, `TrafficStatsTestSupport`, `PolicyServiceTestSupport`). The app still ships `Simulation`, `SampleData`, `DemoData`, `DemoHistory`, a simulated prompt branch, "Load Example Rules", the service-pin editor and 15 `OPENCONNECTION_*` reads. The owner defers these to the UI rebuild. |
| FR-37 | Partial | Typed errors exist in the wire (four refusal codes), the filter, stores and the updater's admission. Still strings: `PolicyError.invalid(String)` at 73 sites, `ResolverError.transport(String)`, `.io(String)` and `.corrupt(String)`, `GeoUpdateOutcome.failed(String)` persisted as text, and about 99 `String(describing: error)` or `localizedDescription` sites that reach users (40 in the app models, 22 in configuration views, 13 in activity views). No error presenter exists. |
| FR-38 | Open | 265 `try?` in production, 15 with a reason, and no step enforces it (the count is unchanged from the audit, and `PolicyCore`'s rose from 16 to 25). The ones that matter: decision-path counters in the filter, `updateState` drops in geo, write failures in the app, size caps that fail open in the updater. The register keeps this Open because the repository-wide requirement is met at 6 percent of the sites. |
| FR-39 | Partial | Core, monitor, CLI and the sleeps are clean: every sleep goes through the injected clock and the daemon has one `ScheduledLoop`. 127 `Task {}`/`Task.detached` sites remain, many without an owner that cancels them (about 27 in views, 15 in models, `TrafficRecorder`, `ApplicationIdentityGuard`), the updater polls a child process in a loop inside async `stage`, `DNSStoredSettingsFetch` polls another process, and `DeploymentActivator` polls every 0.25 s. |
| FR-40 | Partial | `deployment/identities.json` is the one source of the `local.openconnection` names and `check.py` fails on a stray copy. Not covered: the team ID (retyped in `install-local.sh` and 27 times in the tracked project), Info.plist keys, the team format in five Swift readers, setting keys and file names (no registry with owner, default and version), `destinations.state.json` and the like. |
| FR-41 | Partial | Lines are at most 160 and one statement per line (enforced). 150 functions over 40 code lines have a recorded review. Still over the other limits: 82 functions and initializers have more than 6 parameters (the flat `DaemonSettings.init` has 34, the app's `AlertRequest` inits 26), 17 `PolicyCore` functions are over 40 lines (`LSBackupImporter.map` 213), and nesting is not measured. Python scripts are not line-checked: `build.py` and `design/make_frames.py` exceed 160. |
| FR-42 | Partial | [glossary.md](glossary.md) records every module, the domain terms and the UI words, and a step keeps every package and product in it. Folder, package and product names still differ for five modules, the UI still calls three things Dashboard, Centre and Center, and some READMEs use the old names (`OpenConnectionGeo`, `../app`). |
| FR-43 | Partial | Durations and caps are named in the daemon (`HostPolicy`), the filter's decision limits and the DNS limits, but literals remain in most packages: about 60 in the service (`1_000 * 365 * 86_400`), `86_400`, `65_536`, `1 << 20` in geo, `n % 900`, 0.3/0.4 s waits in the app, `Unarchive` timers, a 64 MiB fetch limit against a 16 MiB parse limit in subscriptions. |
| FR-44 | Partial | `ThemeTokens.swift` holds the spacing, radius and font values in use and `ThemeTests` fails on a literal of four kinds (single-line padding, corner radius, system font size, RGB colour). It does not see `.frame` sizes, `spacing:` values, `.opacity` values or named colours (several hundred in the views), nor a multi-line `.padding`. The contrast test covers 23 theme pairs and records 15 as known failures. Wave 6 called the suite `ThemeTokensTests`. |
| FR-45 | Partial | Per-module `WORKLOG.md` files hold history. Comments still carry audit IDs, dates, vendor references and incident history in every package (51 finding IDs in the service, 74 spec-row citations in `PolicyCore`), and several READMEs contradict the code (`filter-platform`, `cli`, `geo-lookup`, `dns-resolver`). |
| FR-46 | Partial | `Localizable.xcstrings` has 1,855 entries, all translated to German, 76 with plural variants, and tests scan every view and `tr` literal against it. Not through the catalogue: English in persisted rule notes, `TemporaryVerdicts`, every Deployment status string, all CLI output, `PolicyCore` reasons and about 99 raw error texts; counted sentences without plural variants remain; the monitor's status line hides itself by comparing English text, so German users always see it (`MonitorView.swift:158`). |
| FR-47 | Partial | `deployment/dead-code.py` runs in `check.py`, 31 dead declarations were deleted, test doubles left production, and nothing unreported remains. The scan reads names, so `PolicyEngine.apply`, `LifetimeEvent` and `LifetimeLedger.removes` (no production caller), `VendorValueLimits.direction` and unread test hooks are not found or sit in `dead-code-allow.txt` with a reason (128 lines, most of them test observation accessors). Dead parameters are not looked for. |
| FR-48 | N/A | OpenConnection runs no page scripts. |
| FR-49 | Partial | Every package is on Swift Testing (2405 test functions in the app alone, none XCTest), real Security, XPC, kernel and `swiftc` suites carry the `integration` tag, goldens and characterization tests pin the formats and decision path, and every fixed defect has a regression test. Remaining: no CI (`check.py` is the local gate), about 9 real-sleep sites in helpers and integration tests, at least 87 message-text assertions in the app, wall-clock bounds in three integration tests, duplicated fakes, and the NE flow adapters and ES client untested. |

## What moved since the audit

Ten rules changed status. Open to Supported: FR-17. Open to Partial: FR-04, FR-15, FR-16, FR-24, FR-32, FR-41, FR-44,
FR-47, FR-49. No rule got worse. Of the 571 cells of Table 1 that applied in October, 140 improved, 406 are unchanged and 25
went down, and six cells that did not apply now do (FR-10 CFG, FR-14 PLAT, FR-19 SUB, FR-21 ACT, FR-27 ACT, FR-35 ACT).
Across those 571 cells Supported went from 121 to 131, Partial from 283 to 392 and Open from 167 to 48. Most of the 25 that
went down are rules read more strictly than in October: a named gap the first review passed (for example geo's FR-06, FR-07,
FR-10, FR-30 and FR-42, and `dns-resolver`'s FR-06 and FR-07). One is a real regression: `process-identity` FR-24 went from
Partial to Open because wave 3 added three `@unchecked Sendable` sites outside any reviewed file.

## Where a wave's claim did not hold

The review checked each claim in [fix-waves.md](fix-waves.md) that a rule depends on. These did not hold, or held only in
part. The code is right in some of them and the text stale; the text is not edited.

- **Wave 5, "each package's remaining `@unchecked Sendable` is in one `ReviewedSendables.swift`":** true for eight packages.
  False for `process-identity` (4 sites, 3 added by wave 3), `policy-wire` (4), `ports` (3) and `cli` (1): 12 sites with no
  reviewed file and no written reason.
- **Wave 5, "every package in Swift 6 mode except `FilterPlatform`":** `deployment/Package.swift` builds in Swift 5 mode
  (`swiftLanguageModes: [.v5]`) with no stated reason while Xcode builds the same files in Swift 6, and `FilterPlatform`'s test
  target is Swift 5 too.
- **Wave 4, "one `ServiceAuthorization` table decides who may call what":** only the agent role is enforced from the table.
  The provider and lifecycle rows are read by tests only, and each handler still calls `authorize` by hand.
- **Wave 3, "versioned requests":** the `version` field is written on 31 request types and read by no production code, so a
  newer request is handled as if current. "Closed vocabularies as enums with `unknown`" is not true for `DNSLogOutcome`,
  which turns an unknown value into `.dropped`, an error, with a comment saying the opposite.
- **Wave 5, "the six XPC clients share one channel and one `ReplyGate`":** only the six DNS roles do. `XPCDecisionBridge`,
  the Endpoint Security sender and `AgentClient` each keep their own (DIP-PLAT-02 is open, as the wave also says).
- **Wave 5, "`DaemonRuntime` names no feature":** true of `start` and shutdown, false of the type: seven feature types in
  public accessors and `geoStore` in `status()`. Also stale in wave 5: `HistoryCheckpointer` no longer exists, and a damaged
  history archive no longer fails in preflight.
- **Wave 6, "`ThemeTokensTests` fails on a literal outside the tokens":** the suite is `ThemeTests` and lints four patterns only.
  Frame sizes, stack spacing, opacities and named colours pass freely, and a multi-line `.padding` slips through.
- **Wave 6, "all user text goes through the catalogue":** true of view and `tr` literals. English remains in persisted rule
  notes, `TemporaryVerdicts`, every Deployment status string and the CLI, and about 99 raw error texts reach users.
- **Wave 6, "`RuleStore` 985 lines to 191":** it is 115 lines, but the weight moved: `ConfigurationMirror` has 21 stored
  properties and `AppGraph` 25 with wiring logic.
- **The dead-code allowlist says the app never subscribes to the DNS push (`onDNSUpdate`):** it does, in
  `DNSDashboardModel.start()` (`DNS.swift:108-111`). The allowlist reason is stale.
- **Wave 4, "`PolicyEngine` and the DNS decision share the ranking":** true, but the DNS matcher still keeps a 306-line
  projection of its own and an exception for address rules; parity is tested, not built in. The audit's CC-CORE-04 (English
  text left `PolicyCore`) and CC-CORE-05 (rule IDs hash the `Codable` layout) were never done, and the golden files only guard
  them.
- **Wave 3, "geo uses the `FileSystem`, `WallClock` and `HTTPTransport` ports":** geo's reads are direct, and it does not import
  `HTTPTransport` (the adapter is in the daemon).
- **Wave 7, "uninstall's final status overwrites an extension's removal failure":** worse than stated. The failure is counted as
  answered and the daemon is unregistered anyway, and no test catches it. The fixed 3 s wait (BUG-DEP-04) is gone.
- **Wave 5 notes, "`ProviderFlowSession` has 16 stored properties":** it has 14.

## Verification at this commit

- `python3 deployment/check.py --scratch <folder outside the repository>` passes: line length, formatter, identities, size
  report, dead code, XCTest ban, integration tags, wall clock, layering, string catalogue, glossary, checklist and the tests of
  all 16 packages.
- `python3 deployment/check.py --checklist` covers all 49 rules.
- The review read the code and ran searches. It built nothing, installed nothing and ran no VM check. Findings that need a run are
  marked in [open-items.md](open-items.md).

## What the standard work still needs

The remaining work is in [open-items.md](open-items.md), grouped by who must act: decisions only the owner can make, real
defects and gaps, what waits for the UI rebuild, and the remaining refactors. Each status change needs source evidence and a
passing check. Keep the finding IDs stable, and record the reviewed commit with the next update.
