# OpenConnection standard adherence

> Part of the [OpenConnection standards audit](README.md). Reviewed 28 October 2026 against commit `1464e3b` on
> `main`. The standard is rules FR-01 to FR-49 of Bahey's coding standards (first written for Reference App,
> `~/coding-standards/docs/solid/rewrite-foundations.md` §11), with the owner's requirement to split by
> responsibility and record size reviews. This audit carries the principles over to OpenConnection and changes no
> rule. The translation of Reference App terms is in the [README](README.md#how-the-rules-carry-over).

OpenConnection has the structure Reference App had to build towards: every process and concern is its own Swift package,
the rule engine depends on nothing, and decisions about identity are made from audit tokens. What it lacks is the
discipline inside the packages. Policy is decided in several places, platform APIs and the wall clock are called
where decisions are made, failed reads become empty values, and the code is written too densely to review line by
line. None of the 49 rules is met across the whole repository. Several are met inside individual packages.

## How to read the register

Every rule was judged in each of the 15 area documents (section 6 of each). Table 1 shows those verdicts. Table 2
gives one status per rule for the repository:

- **Supported:** every area that the rule applies to supports it. No rule reaches this today.
- **Partial:** the mechanism exists in places, or most areas meet it with named gaps.
- **Open:** half or more of the areas that the rule applies to have no mechanism for it, or a repository-wide
  requirement (a CI gate, a test framework) is missing.
- **N/A:** the rule has no counterpart in OpenConnection.

Two statuses are set by the repository-wide requirement rather than the area count: FR-47 and FR-49 are Open because
no dead-code scan and no CI run exist, and no test uses Swift Testing.

Table 2 records **0 Supported, 35 Partial, 13 Open and 1 N/A** rules.

**Table 1. Verdict per area** (S Supported, P Partial, O Open, – not applicable). Area codes link to the documents.
The cross-cutting findings are in [cross-cutting.md](areas/cross-cutting.md).

| Rule | [CORE](areas/policy-core.md) | [SVC](areas/service.md) | [PLAT](areas/platform.md) | [DMN](areas/daemon.md) | [IDN](areas/identity.md) | [RES](areas/resolver.md) | [MON](areas/monitor.md) | [GEO](areas/geo.md) | [SUB](areas/subscriptions.md) | [UPD](areas/updater.md) | [MDL](areas/app-models.md) | [ACT](areas/app-views-activity.md) | [CFG](areas/app-views-configuration.md) | [CLI](areas/cli.md) | [DEP](areas/deployment.md) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| FR-01 | S | P | P | O | S | S | – | – | S | P | O | O | O | S | P |
| FR-02 | P | O | P | O | P | S | S | P | S | S | O | P | O | S | O |
| FR-03 | P | P | P | P | P | P | P | P | P | P | P | O | O | P | P |
| FR-04 | O | O | O | P | O | P | P | P | P | P | O | O | O | O | P |
| FR-05 | P | P | P | O | – | P | – | S | S | S | P | O | P | P | P |
| FR-06 | P | P | P | S | S | S | S | S | P | S | O | O | O | S | P |
| FR-07 | P | S | S | S | S | S | S | S | P | S | P | P | P | S | P |
| FR-08 | – | – | – | – | – | – | – | – | – | – | – | O | O | – | – |
| FR-09 | S | P | P | S | S | S | S | O | S | S | P | O | P | S | S |
| FR-10 | O | O | P | – | P | – | O | S | P | P | O | P | – | – | S |
| FR-11 | P | P | P | P | S | P | P | P | P | P | O | O | O | P | O |
| FR-12 | – | – | – | – | – | – | – | – | – | – | – | P | P | – | – |
| FR-13 | O | P | P | S | S | P | P | S | S | P | P | P | O | P | P |
| FR-14 | O | P | – | P | P | P | P | S | P | S | P | P | O | P | O |
| FR-15 | P | O | – | P | – | – | – | – | – | – | O | – | O | P | – |
| FR-16 | – | – | – | O | – | – | – | – | – | – | – | – | – | – | – |
| FR-17 | – | – | – | O | – | – | – | – | – | – | – | – | – | – | – |
| FR-18 | – | – | – | – | – | – | – | – | P | – | – | P | P | – | – |
| FR-19 | – | O | O | O | O | O | O | O | – | O | O | – | – | O | O |
| FR-20 | S | P | S | P | S | – | P | P | P | O | O | P | P | P | P |
| FR-21 | S | P | S | S | S | S | S | S | S | S | O | – | – | O | S |
| FR-22 | S | – | – | – | P | – | S | S | – | – | P | S | P | – | – |
| FR-23 | P | O | P | P | P | P | P | P | P | P | O | – | O | P | O |
| FR-24 | S | O | O | O | P | O | P | P | O | S | O | S | – | O | S |
| FR-25 | – | – | – | – | – | – | – | – | – | P | P | O | O | – | P |
| FR-26 | S | O | P | S | P | S | S | S | P | S | O | O | P | O | S |
| FR-27 | S | S | – | S | – | – | – | – | – | O | P | – | P | – | O |
| FR-28 | P | P | P | P | P | P | P | P | P | P | P | S | – | S | P |
| FR-29 | S | S | S | – | – | – | S | S | S | S | S | P | – | – | O |
| FR-30 | S | O | P | P | P | O | P | S | P | O | O | P | – | S | P |
| FR-31 | S | O | P | P | P | O | O | S | S | S | O | O | P | S | S |
| FR-32 | P | P | P | P | O | P | O | O | O | O | O | O | O | S | O |
| FR-33 | P | P | P | P | P | O | P | P | P | P | O | P | P | S | O |
| FR-34 | S | P | P | S | S | S | S | S | S | S | P | O | P | P | O |
| FR-35 | – | P | P | P | – | – | – | P | O | O | P | – | O | S | O |
| FR-36 | – | P | O | P | S | P | P | S | P | P | O | O | O | S | P |
| FR-37 | P | P | P | P | P | P | P | O | P | P | O | O | O | P | O |
| FR-38 | O | O | O | O | P | P | O | O | P | O | O | P | P | O | P |
| FR-39 | S | P | P | P | – | S | S | P | S | P | O | O | P | S | O |
| FR-40 | P | P | P | P | P | – | P | P | P | P | O | P | P | P | O |
| FR-41 | O | O | O | O | P | P | O | O | O | S | O | O | O | O | O |
| FR-42 | P | P | P | P | P | P | P | S | S | S | P | P | P | P | O |
| FR-43 | P | O | O | O | P | P | P | P | P | P | O | O | P | O | P |
| FR-44 | – | – | – | – | – | – | – | – | – | – | – | O | O | – | – |
| FR-45 | P | P | P | P | P | P | P | P | P | P | O | P | S | P | P |
| FR-46 | O | O | P | P | – | P | P | – | O | P | P | P | O | P | O |
| FR-47 | P | P | P | P | P | P | P | P | P | P | O | P | P | P | O |
| FR-48 | – | – | – | – | – | – | – | – | – | – | – | – | – | – | – |
| FR-49 | P | O | O | P | O | O | P | P | P | P | P | O | O | P | O |

## Register of the 49 rules

**Table 2. Status, evidence and remaining work against FR-01 to FR-49.**

| Rule | Status | Evidence and remaining requirement |
|---|---|---|
| FR-01 | Partial | No application-wide aggregate in `PolicyCore`, identity, resolver or the CLI. `AppModel` owns 17 collaborators and is the app's only wiring site (SRP-MDL-01); `DaemonRuntime` and `DeploymentController` own several features (SRP-DMN-02, SRP-DEP-03); views start the app (SRP-ACT-05). |
| FR-02 | Partial | `RuleStore` has 41 stored properties over six files, `AppModel` 28, `MonitorModel` 28, `AlertCoordinator` 27, `DaemonSettings` 34, `ConfigurationService` 20, with no recorded exception (SRP-MDL-03, SRP-DMN-04, SRP-SVC-03). |
| FR-03 | Partial | `PolicyEngine` takes `now` and returns a decision, but `evaluate` decides and records in one mutating call (SRP-CORE-02). The service assembles the verdict inside its actor (SRP-SVC-02). Views decide filters and build rules (SRP-CFG-02, SRP-ACT-08). Update admission is decided inside `stage` (SRP-UPD-01). |
| FR-04 | Open | The verdict is assembled in 4 places in the service (SRP-SVC-02), caller authority in 4 (SRP-SVC-06), identity facts in 2 resolvers (SRP-IDN-01), the DNS block decision twice (BUG-CORE-02), the fail-open choice in 9 sites (DIP-PLAT-03), and the app re-implements local-network, DNS validation, precedence and rule activity (SRP-MDL-05). |
| FR-05 | Partial | `XPCDecisionBridge.Phase` and `GzipStreamDecoder.State` are enums. Prompt state lives in 4 parallel collections (SRP-SVC-01), the daemon's lifecycle and the monitor centre pane are Boolean groups (SRP-DMN-02, SRP-ACT-09). |
| FR-06 | Partial | 33 `simulation.refresh()` calls are remembered by hand, about ten missing (SRP-CFG-09, CC-MDL-12). The service needs `settle()` before 7 queries. Monitor and geo are clean. |
| FR-07 | Partial | Outcomes are return values in the service, identity and monitor. `lastChangeFailed`, `automaticAnswer` and shared error bindings carry results between callers in the app (CC-MDL-12, ISP-CFG-02). |
| FR-08 | Open | Views call `FileManager`, `NSSavePanel`, `NSWorkspace`, `MKLocalSearch`, the history store and the list fetcher, and run sleep loops (DIP-ACT-02, DIP-CFG-01, SRP-CFG-03, CC-ACT-05). |
| FR-09 | Partial | `MonitorModel.records` is recomputed 5 to 6 times per body and `MenuBarRates.image` renders in a body (CC-ACT-03). `GeoDatabaseStore.openCurrent` writes to disk while opening (SRP-GEO-04). The filter reads `SCDynamicStore` per flow (CC-PLAT-11). |
| FR-10 | Partial | English reasons, limitations and titles in `PolicyCore` reach the alert window (CC-CORE-04). Display strings are persisted in traffic snapshots (CC-MON-03). Rule origin is stored in notes text (CC-MDL-09). |
| FR-11 | Partial | The size report passes with the [size-review](size-review.md) register (83 split planned, 29 one concept). Files hold several concepts across every package (`SettingsView.swift` 32 declarations, `DNSProxyCore.swift` 5 concepts), and test files are named after work rounds (TST-ARCH-01). |
| FR-12 | Partial | One window list in `Scenes.swift`, but navigation travels by notifications with string payloads (ISP-ACT-02) and a new settings section touches 6 places (OCP-CFG-01). |
| FR-13 | Partial | Most `default:` branches are at external boundaries. Over app-owned enums: 14 in `PolicyCore` (OCP-CORE-01), 11 in the configuration views (OCP-CFG-02), and others in service, platform, resolver and monitor. |
| FR-14 | Partial | The CLI command table and widget kinds are tables. The endpoint vocabulary is declared 4 times and switched at 14 sites (OCP-CORE-02), settings panes and mode lists are hand-written (OCP-CFG-01, OCP-CFG-03), deployment keeps six module lists (OCP-DEP-01). |
| FR-15 | Open | Service states, subscription outcomes, error codes and traffic outcomes cross the XPC boundary as strings and are matched by substring (CC-SVC-07, CC-MDL-05, OCP-CLI-01). |
| FR-16 | Open | Every optional daemon service is named by hand in `prepare`, `start` and shutdown (OCP-DMN-01). |
| FR-17 | Open | The same: shutdown and maintenance name each component (OCP-DMN-01). |
| FR-18 | Partial | Shared view components exist but have duplicates (`Note`/`ToolNote`, `CardSection`/`ToolCard`, four icon lookups) (CC-CFG-07, CC-ACT-09). A new list format needs edits in 5 places (OCP-SUB-01). |
| FR-19 | Open | No protocol with several implementations has a contract suite: `DNSExchangeTransport`, `DoHLink`, `GenerationCounterStore`, `GeoDownloading`, `InstallFileOps`, the daemon's ports and 12 app protocols, 53 protocols across the repository ([liskov-substitution.md](principles/liskov-substitution.md)) (LSP-RES-01, TST-MDL-05). Fakes are duplicated between packages. |
| FR-20 | Partial | `PolicyCore`'s store throws on failed reads and never overwrites an unreadable file. The app, service, geo, subscriptions and updater turn failed reads into empty or default values and write them back (CC-MDL-04, CC-SVC-09, CC-GEO-03, CC-SUB-04, BUG-UPD-03). |
| FR-21 | Partial | Most protocols have no default bodies. `ServiceAPI` in the CLI (cause of BUG-CLI-01) and four app ports have defaults with observable effects (LSP-CLI-01, LSP-MDL-01). |
| FR-22 | Partial | Identity follows `id` in core types. A `hashValue` id and a sentinel id `"process"` exist in the app (LSP-CFG-01), audit tokens are bare `Data` (ISP-IDN-01). |
| FR-23 | Partial | `.ocgeo`, the traffic journal and the configuration store carry versions. No persisted format has a golden test: configuration, rules export, traffic snapshot, `.ocgeo`, wire payloads, generated rule IDs (TST-CORE-02, TST-MON-02, TST-GEO-01, CC-SVC-06). Rule IDs hash the `Codable` layout of `Rule` (CC-CORE-05). |
| FR-24 | Open | 75 `@unchecked Sendable` and 2 `nonisolated(unsafe)` in production, none allow-listed or justified in writing, 37 of them in packages that build in Swift 5 mode (CC-ARCH-04, CC-SVC-04, CC-PLAT-01). |
| FR-25 | Partial | 17 activity views and 44 configuration views take the whole `AppModel`, with 105 `store.settings.x.y` chains (ISP-ACT-01, ISP-CFG-01). |
| FR-26 | Partial | `AgentRPC` has 41 requirements, `ConfigurationBackend` 24, `ServiceAPI` 20, `ProviderRPC` 11 (ISP-SVC-02, ISP-MDL-01, ISP-CLI-01, ISP-PLAT-01). Core and monitor interfaces are small. |
| FR-27 | Partial | Service intents persist before applying. Update preferences mix user settings with replay state and have two writers (SRP-UPD-02). App models are wired through public mutable closures (ISP-MDL-02). |
| FR-28 | Partial | Wire payloads are `Codable`. 61 `[String: Any]` remain (27 in the DNS proxy settings), and every client links the whole server module to reach the message types (DIP-ARCH-01). |
| FR-29 | Partial | Pure code mostly takes domain values (`AuditFlowInput`, `AlertRequest`). `DNSSettingsConversion` takes the UI package's types (DIP-DEP-01). |
| FR-30 | Partial | The CLI has one root (`CLIEnvironment.live()`). The app has none (DIP-MDL-01): the `Scene` initializer, default arguments and property initializers build adapters. The service has 8 I/O-building default arguments, the daemon builds adapters in three places (DIP-SVC-01, DIP-DMN-02). |
| FR-31 | Partial | `ServiceLog.shared`, two static DoH pools, `PublicSuffixList.bundled`, `ResponsibleAttribution`'s test override and static view state remain (DIP-SVC-02, DIP-RES-02, DIP-MON-03, DIP-ACT-03). |
| FR-32 | Open | `FileManager.default` at 83 production sites, with no file port in monitor, geo, subscriptions, daemon or app, and only four operations behind `InstallFileOps` in the updater (DIP-UPD-03). Security is called through statics with no port (DIP-IDN-01). The deployment controller calls NetworkExtension and `SMAppService` directly (DIP-DEP-02). |
| FR-33 | Partial | `PolicyCore` takes the time as a parameter and the service has a `ServiceTimer`. 75 `Date()` calls in production, mostly as default arguments, and no shared clock port (DIP-ARCH-03). |
| FR-34 | Partial | Packages enforce direction and `PolicyCore` is at the bottom. The CLI depends on the app package and a deployment target on the UI library (DIP-ARCH-02). Models call a function declared in a view file (DIP-ACT-01). |
| FR-35 | Partial | Remote services have no transport port: subscriptions, updater and geo build `URLSession` themselves, with response policy inline (DIP-SUB-01, DIP-UPD-02). Views call the list fetcher directly (SRP-CFG-03). |
| FR-36 | Partial | `Simulation`, `SampleData`, `DemoData`, `DemoHistory`, 17 distinct `OPENCONNECTION_*` environment switches (one activates system extensions) and a fake lifecycle source ship in release builds (DIP-ACT-05, DIP-MDL-06, DIP-PLAT-04). |
| FR-37 | Partial | Typed errors exist (`XPCBridgeError`, DNS and store errors). 72 `PolicyError.invalid(String)` throws, `ResolverError.transport(String)` for 47 messages, and 32 sites show `String(describing: error)` to users (CC-CORE-08, CC-RES-02, CC-CFG-05, CC-ACT-06). |
| FR-38 | Open | 265 `try?` uses in production, almost none with a reason. The dangerous ones hide decision-path failures in the filter, preference and backup writes in the updater, and store writes in the app (CC-PLAT-04, CC-UPD-01, CC-MDL-02). |
| FR-39 | Partial | Core, monitor and the CLI start no tasks. 134 `Task {}` and 9 `Task.detached` in production, most with no owner that cancels them, two sleep spin loops in the app and a 10 s sleep loop in a view (CC-MDL-03, CC-SVC-05, CC-ACT-05). |
| FR-40 | Partial | Service names, bundle identifiers, setting keys and file names are written in several places across Swift and Python (CC-ARCH-03, CC-DEP-02, OCP-PLAT-02). No registry with owner, default and version. |
| FR-41 | Open | 2,668 lines exceed 160 characters (CC-ARCH-01). Functions over 40 lines in every package (`LSBackupImporter.map` 147, `PolicyEngine.evaluate` 101), initializers with up to 34 parameters (SRP-DMN-04). |
| FR-42 | Partial | No glossary. Folder, package and product names differ (CC-ARCH-02). "Dashboard", "Centre" and "Center" name different things in the UI (CC-ACT-13). |
| FR-43 | Partial | Durations and caps are literals in most packages (`6 * 3600`, `86_400`, `65_536`, 30/8 s decision limits written twice) (CC-PLAT-07, CC-DMN-04, CC-MDL-06). |
| FR-44 | Open | `Theme.swift` has a palette but 199 padding, 64 radius and 16 font-size literals sit in views, and no contrast test exists (CC-ACT-02, CC-CFG-03). |
| FR-45 | Partial | Per-module `WORKLOG.md` files hold history, but comments still carry dates, vendor references and spec row numbers (CC-CORE-10, CC-SVC-11). READMEs contradict the code (the filter's README says it denies on failure, CC-PLAT-10). |
| FR-46 | Partial | `Localizable.xcstrings` has 1,088 keys and a `tr` helper, but most dynamic strings are missing from it (37 of 38 sampled), plurals are concatenated, and user text is built in PolicyCore, the filter and the service (CC-CFG-04, CC-MDL-07). |
| FR-47 | Open | No dead-code scan. Unused members in every package, test doubles and evidence helpers in production (CC-CORE-09, ISP-RES-02, CC-MDL-10), 9 captured test outputs tracked in `policy-service/` (CC-SVC-13). |
| FR-48 | N/A | OpenConnection runs no page scripts. |
| FR-49 | Open | 1,148 test functions in every package, including real-XPC tests, but all XCTest, 51 sleeping sites, real Security and kernel calls in unit suites, no CI, and the filter and DNS providers untested (TST-ARCH-01 to 03, TST-PLAT-01, TST-SVC-02). |

## Verification of the snapshot

- `python3 deployment/size-report.py` on an export of `1464e3b`: passes with this audit's
  [size-review](size-review.md) register (19 files, 18 types and 75 functions over the thresholds, 0 without a
  review).
- The test suites were not run for this audit. The figures from the session that commissioned it are 250 + 14 tests
  passing in `app/` and 143 in `policy-service/`.
- No build, install or live run formed part of this audit. Plausible defects need the Parallels VM.

## Priority of the standard work

The order is in [fix-waves.md](fix-waves.md). In short:

1. Fix the defects under [Fix first](defects.md#fix-first), each with a regression test.
2. Format the code to 160 characters and rename test files by type, with no behaviour change.
3. Freeze persisted formats and the decision path with golden and characterization tests.
4. Give the wire contract, the clock, files, Security and HTTP their own ports.
5. Make each security decision once: the verdict, caller authority, the fail mode, identity, update admission.
6. Then restructure the service, daemon, filter and app, package by package.

Each status change needs source evidence and a passing check. Keep the finding IDs stable, and record the reviewed
commit with the next update.
