# Size reviews

> Part of the [OpenConnection standards audit](README.md). The register of design reviews that sizes trigger (rules
> FR-11 and FR-41 of [rule-status.md](rule-status.md)). Measured at commit `1464e3b` (branch `main`) on 28 October 2026.

**The rule.** Split by responsibility, not by size. A size never forces a split: it asks whether the code still does
one thing, and the answer is written down here.

| Thing | Aim for | Review when over | Strong reason from |
|---|---:|---:|---:|
| Function, initializer, SwiftUI `body` | 20–30 | 40 | 80 |
| Type (class, struct, enum, actor, extension) | about 200 | 300 | 600 |
| File | about 300 | 400 | 500 (1,000 is a structural smell) |
| Folder or package | no number | when it holds unrelated concepts | |

Counts are code lines. Blank lines and comment-only lines are left out, so a comment that says why never pushes code
over a threshold.

**Reasons to split**, whatever the size:
- The file needs a name like `Manager`, `Helper`, `Utils` or `Misc`.
- Its parts change for different reasons.
- A section could be reused or tested on its own.
- It holds unrelated types.
- Understanding it means jumping around it.
- Unrelated work conflicts in it.
- One subsystem's private details clutter another's API.

**Inside a function**, the code works at one level of abstraction. A function that orchestrates names its stages and
holds none of their details. A long, straightforward sequence may stay whole. Splitting into `step1()`, `step2()` or
`Part1`, `Part2` improves nothing and is not a fix.

## How to review

1. Run `python3 deployment/size-report.py` from the repository root. It walks every package (build folders skipped) and
   lists every file, type and function over a threshold that has no row below, or that grew by more than a fifth since
   its row was written. It fails while any are left.
2. For each item, find its responsibilities. Where they differ, split along them.
3. Where it is one concept, add a row: the file, the declaration (`(file)` for the whole file, `Type` or
   `Type.function` otherwise), its code lines now, `one concept`, and why in one sentence.
4. A split that is agreed but not done yet gets `split planned` and names where the parts go. The report keeps
   listing it once it grows.

## State at `1464e3b`

**39 files, 34 types and 181 functions** cross the review thresholds. Each has a row below: the register holds 256 rows
(40 files, 34 types and 182 functions; **147 split planned** and **109 one concept**), a row staying when its item shrinks
under a threshold. With this register the report passes on the snapshot.

What the numbers do not show:

- **Line counts understated size before the formatter pass.** 2,668 Swift lines exceeded 160 characters, and the house
  style put several statements on one line ([CC-ARCH-01](areas/cross-cutting.md#cc-arch-01-2668-lines-exceed-the-160-character-limit)).
  The wave 1 formatting has since run (one statement per line, 160 characters). The rows that carry a "was N before the
  wave 1 formatting" note show its effect, and the 144 items it pushed over a threshold were reviewed afterwards
  (64 split planned, 80 one concept). Rerun the report after any formatter change and expect new rows.
- **Several items under the thresholds are still split planned** for responsibility, not size. The area documents
  name them (for example `RuleStore` across six files in [app-models.md](areas/app-models.md), `Lists.swift` in
  [subscriptions.md](areas/subscriptions.md), `GeoDatabaseBuilder` in [geo.md](areas/geo.md),
  `PersistentTrafficHistory.init` in [monitor.md](areas/monitor.md), which the report misses because it is an
  initializer the parser does not see whole). They have no row because the report does not list them.
- **The working tree moves on.** Another session was editing `GeoMapView.swift` during the audit. A new function
  that crosses a threshold there needs its own row.

The verdicts follow the area documents. Kept whole (`one concept`): straight readers and writers of one format
(`LSBackupReader`, `LSBackupRule.encode`, `LSRulesParser`), single tables (`DeepLink.parse`, `AlertPane.body`), one
state machine (`HTTP1DoHSession.step`), one algorithm (`Punycode.encode`) and end-to-end test scenarios. Split
planned: anything that holds several responsibilities. The largest of these are `PolicyEngine`, `MonitorWindowView`,
`ConfigurationService`, `AgentEndpoint`, `SettingsView.swift` and the test files named after work rounds.

## Register

| File | Declaration | Lines | Verdict | Reason |
|---|---|---:|---|---|
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `(file)` | 1339 | split planned | Window, shared row components, text tables and a rules feature: the components get a file, each pane group a file, the text tables go to models and `InstalledAppsSheet` to the rules feature (SRP-CFG-01). (was 921 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `(file)` | 1021 | split planned | Row views and the chart get files of their own, signature facts and the icon source are shared, and `DemoHistory` leaves production (SRP-ACT-02). (was 761 before the wave 1 formatting, same code) |
| `resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift` | `(file)` | 944 | split planned | Five suites and four doubles: one file per subject (`HTTP2DoHConnection`, `HTTP1DoHSession`, `DoHConnectionPool`, `DoHSessionCache`, loopback integration), doubles to test support (TST-RES-04). (was 642 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/TrafficControlsTests.swift` | `(file)` | 582 | split planned | Three subjects (Apple-signed programs, block-all with its exemptions, process ancestry) and three doubles: one suite each, doubles to test support (TST-SVC-01, TST-SVC-05). |
| `wire/Tests/AgentClientTests/AgentClientTests.swift` | `(file)` | 510 | one concept | One suite pinning `AgentClient` against an in-process XPC endpoint; its length is 12 tests and the `HoldingEndpoint` double they share. (was 567 in `app/Tests` before wave 3 moved it and the two real-service tests left) |
| `app/Sources/OpenConnectionKit/Models/RuleStore.swift` | `(file)` | 559 | split planned | The store core, the persisted-state types and the persistence port with its two adapters change for different reasons: the store splits as SRP-MDL-03; new: the port, its adapters and the state types get files of their own. |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `(file)` | 554 | split planned | Three classes (`GeoSupportTests`, `GeoSettingsTests`, `GeoAndDNSHostTests`) and several doubles under one name: one file per subject (TST-DMN-01). |
| `daemon/Sources/DaemonHost/DaemonRuntime.swift` | `(file)` | 407 | split planned | `HostEnvironment`, the runtime and its wiring: the environment and the explicit port wiring of wave 3 go with `prepare`'s split into preflight, feature decisions and wiring (SRP-DMN-01, SRP-DMN-02). (was under 400 before the wave 3 ports, which `prepare` and `start` now pass by name) |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `(file)` | 797 | split planned | The list pipeline moves to the models, then the content view, the blocklist table and the rule rows get files of their own (SRP-CFG-05). (was 550 before the wave 1 formatting, same code) |
| `platform/DNSProxyProvider.swift` | `(file)` | 545 | split planned | System resolver discovery, NE flow adapters, the provider and the service channel: one file each (SRP-PLAT-05); the channel splits as SRP-PLAT-02. |
| `app/Sources/OpenConnectionKit/Models/MonitorModel.swift` | `(file)` | 543 | split planned | Value types, `MonitorAggregator` and the model change for different reasons; the model splits into a feed and a projection (SRP-MDL-02). |
| `service/Sources/PolicyService/ProviderIPC.swift` | `(file)` | 500 | split planned | The wire contract is in the wire package since wave 3 (DIP-ARCH-01); `ProviderSession` splits into flow and DNS handlers (SRP-SVC-05); the endpoint and the listener stay. (was 543 before wave 3) |
| `platform/Tests/FilterPlatformTests/DNSTelemetryTests.swift` | `(file)` | 530 | split planned | Four suites (handler, collector, reporter, XPC chain) and eight doubles: one file per production type (TST-PLAT-03). |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `(file)` | 690 | split planned | `MyLocation` to Models, `GeoArc` and framing to `MapFraming`, the search sheet and the places list to files of their own (SRP-ACT-03). (was 526 before the wave 1 formatting, same code) |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `(file)` | 523 | split planned | Follows the split of the type: one suite per pinned type. |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `(file)` | 515 | split planned | Follows the split of the type (SRP-ACT-06). |
| `resolver/Tests/DNSResolverTests/BootstrapDoHTests.swift` | `(file)` | 514 | split planned | A 230-line loopback DoH server and test PKI sit beside two suites: the double goes to test support and each suite gets a file (TST-RES-04). |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `(file)` | 648 | split planned | Follows the split of the type. (was 505 before the wave 1 formatting, same code) |
| `clone/Tests/PolicyCoreTests/ParityTests.swift` | `(file)` | 639 | split planned | Pins six production types under a round name: each test moves to the suite of the type it pins (TST-CORE-03). (was 505 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView` | 678 | split planned | List state, chart window, three inspectors, the log and the window shell change for different reasons; state moves to a screen model (SRP-ACT-01). (was 492 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine` | 628 | split planned | Seven reasons to change: `PolicyValidator`, `RuleMatcher`, `CandidateRanking`, `PresentationMatcher`, `LifetimeLedger` and a thin engine that composes them (SRP-CORE-01). (was 489 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `(file)` | 488 | one concept | One document-to-configuration mapper; its stages split inside the type, not across files (SRP-CORE-05). |
| `clone/Tests/PolicyCoreTests/ParityTests.swift` | `ParityTests` | 636 | split planned | The same: one suite per pinned type. (was 484 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/DNSTelemetry.swift` | `(file)` | 484 | split planned | About 20 wire types, the process resolver, the log ring and the push hub: one wire file and one file per hub concept (SRP-SVC-08). |
| `service/Sources/PolicyService/AgentIPC.swift` | `(file)` | 557 | split planned | The peer pin and the RPC contract are in the wire package since wave 3 (DIP-ARCH-01); the gate, the endpoint and the listener change for different reasons (SRP-SVC-04). (was 626 before wave 3, 483 before the wave 1 formatting) |
| `subscriptions/Tests/SubscriptionUpdaterTests/SubscriptionUpdaterTests.swift` | `(file)` | 481 | split planned | One class pins five production types (fetcher, updater, store, sniffer, backoff) with a shared stub: one suite each (TST-SUB-04). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `(file)` | 619 | split planned | The projection, `BootIdentity` and the configuration actor leave; the service splits as SRP-SVC-03 describes. (was 474 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `(file)` | 474 | one concept | One tolerant reader of one format; its length is the key tables. |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `(file)` | 657 | split planned | The DNS settings types (about 200 lines) are a second concept and move to a module the app and the filter share (DIP-ARCH-02). (was 471 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `(file)` | 469 | split planned | The strict `.lsrules` reader (`LSRulesParser`) and the document-to-rule mapper (`LSRulesImporter`) are two concepts; new: the parser gets its own file. |
| `platform/DNSProxyCore.swift` | `(file)` | 463 | split planned | Upstream port, reply builder, query handler, frame buffer and block gate: one file per concept (SRP-PLAT-03). |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `(file)` | 455 | split planned | Discovery, subscriptions, liveness, statistics rollback and settings in one class named for a round: one suite per production type (TST-DMN-01). |
| `app/Tests/OpenConnectionKitTests/ServiceBackedTests.swift` | `(file)` | 676 | split planned | Four suites for four types plus fakes: one file per type, fakes to test support. (was 453 before the wave 1 formatting, same code) |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `(file)` | 572 | split planned | By protocol: `DoHWire` (target, response policy), `HTTP2Wire` (frames, buffer, connection), `HTTP1Wire` (session); the test-only sessions leave (SRP-RES-01). (was 451 before the wave 1 formatting, same code) |
| `app/Tests/OpenConnectionKitTests/ThirdPassTests.swift` | `(file)` | 447 | split planned | Nine unrelated suites: each moves to a file named after its type (TST-ARCH-01). |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `(file)` | 553 | split planned | One suite per production type plus shared test support (TST-MON-04). (was 445 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService` | 578 | split planned | Ten jobs behind one lock: the facade and the lock stay, the jobs move to collaborators (SRP-SVC-03). (was 443 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/PolicyCoordinator.swift` | `(file)` | 438 | split planned | Follows the split of the type (SRP-SVC-01, SRP-SVC-02). |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `(file)` | 556 | split planned | `AlertRuleBuilder` leaves with the policy move to PolicyCore, and the countdown becomes `AlertCountdown` (SRP-MDL-04). (was 435 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `(file)` | 560 | split planned | `MenuBarRates` out, the label's lifecycle work to an `AppLifecycle`, the panel sections to views of their own (SRP-ACT-04, SRP-ACT-05). (was 433 before the wave 1 formatting, same code) |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `TrafficStatsTests` | 536 | split planned | The same. (was 433 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `(file)` | 607 | split planned | The card with its identity panels apart from the general, new-network and queue views and `ProcessIcon`. (was 428 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `(file)` | 588 | split planned | One file per aggregate (group, blocklist, profile) with its sheet. (was 428 before the wave 1 formatting, same code) |
| `updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift` | `(file)` | 423 | split planned | Follows the split of the type: eight production types, one suite each (TST-UPD-01). |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `(file)` | 746 | split planned | By production type: routing, model, settings, log, rule group, profile (TST-CLI-01). (was 421 before the wave 1 formatting, same code) (was 603 before the defect fixes) |
| `subscriptions/Tests/SubscriptionUpdaterTests/SubscriptionUpdaterTests.swift` | `SubscriptionUpdaterTests` | 418 | split planned | The same: one suite per pinned type (TST-SUB-04). |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `CommandTests` | 734 | split planned | The same. (was 410 before the wave 1 formatting, same code) (was 591 before the defect fixes) |
| `app/Sources/OpenConnectionKit/Models/Services.swift` | `(file)` | 407 | split planned | Ports for prompts, history, configuration, traffic, DNS test, subscription fetch and system-extension activation, plus `AlertRequest` and four text tables: one file per port (SRP-MDL-07). |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `DaemonFeatureTests` | 404 | split planned | The same (TST-DMN-01). |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView` | 385 | split planned | Header and tabs, reply panel, keyboard table and the two identity panels become views of their own; the automatic-answer derivation moves to the coordinator (SRP-ACT-07). |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView` | 582 | split planned | Nine responsibilities over 16 stored properties; query, classification and auto-approve move to a screen model (SRP-CFG-05). (was 383 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests` | 372 | split planned | Two production types, the statistics hub and the ticker: one suite each (TST-SVC-01). |
| `service/Tests/PolicyServiceTests/TrafficControlsTests.swift` | `TrafficControlsTests` | 534 | split planned | Three production types, one suite each. (was 368 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift` | `RuleStore` | 362 | split planned | The service mirror: five mode flags, the queue and the push state move into a `ConfigurationMirror` (SRP-MDL-03). |
| `platform/XPCDecisionBridge.swift` | `XPCDecisionBridge` | 355 | one concept | One role, the filter's decisions: the decision, report and connection machines share one queue and one phase enum; only the generic pinned channel leaves (DIP-PLAT-02). |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests` | 520 | split planned | Pins four production types: one suite each. (was 353 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/TrafficStatsHub.swift` | `TrafficStatsHub` | 350 | split planned | The world-map summary leaves as a `GeoSummaryBuilder`; recording, integrity and per-user scoping stay (SRP-SVC-09). |
| `daemon/Sources/DaemonHost/DaemonRuntime.swift` | `DaemonRuntime` | 316 | split planned | The host's lifecycle and its wiring: `prepare` splits into preflight, feature decisions and wiring, and the optional services are registered rather than named (SRP-DMN-01, SRP-DMN-02, OCP-DMN-01). (was under 300 before the wave 3 ports) |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader` | 473 | one concept | One tolerant reader of one format; its length is the 59 keys of that format. (was 348 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/RecryptLogLifecycleTests.swift` | `RecryptLogLifecycleTests` | 344 | split planned | Re-encryption, the logger and the ES lifecycle: three suites (TST-SVC-01). |
| `service/Tests/PolicyServiceTests/DNSTelemetryTests.swift` | `DNSTelemetryTests` | 333 | one concept | One suite for `DNSTelemetryHub` and its push; nine tests share one fixture. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView` | 457 | one concept | After the extractions it is the map screen alone, and `fit()` calls `MapFraming`. (was 331 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/AgentIPC.swift` | `AgentEndpoint` | 415 | split planned | The binding shell stays; the RPC bodies group into capability handlers (SRP-SVC-04). (was 331 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertCoordinator` | 330 | split planned | Queue, countdown, answering, identity and cancel: `AlertRuleBuilder` and the countdown leave (SRP-MDL-04). |
| `service/Tests/PolicyServiceTests/SettingsEnforcementTests.swift` | `SettingsEnforcementTests` | 330 | one concept | One suite for the settings the service enforces; eleven tests share one fixture. |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView` | 490 | split planned | Filtering, status scheduling, export and action text move to a screen model (SRP-ACT-06). (was 329 before the wave 1 formatting, same code) |
| `deployment/Sources/DeploymentController.swift` | `DeploymentController` | 329 | split planned | A pending-request registry and one small controller per component (SRP-DEP-03). |
| `geo/Sources/GeoLookup/GeoDatabaseBuilder.swift` | `GeoDatabaseBuilder` | 320 | split planned | A DB-IP CSV parser, the place tables and the `.ocgeo` writer (SRP-GEO-01). |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent` | 434 | split planned | Six independent panel sections. (was 317 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter` | 315 | one concept | One configuration-to-document mapper; the stages it shares with the other exporters are CC-CORE-06. |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter` | 476 | one concept | One document-to-configuration mapper. (was 313 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/ConfigurationRPCTests.swift` | `ConfigurationRPCTests` | 309 | one concept | One suite for configuration read, write, revisions and authorization. |
| `updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift` | `UpdateControllerTests` | 420 | split planned | Pins eight production types: split by type (TST-UPD-01). (was 305 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator` | 379 | split planned | Flows, prompts and leases stay as one aggregate; the decision pipeline and the liveness bookkeeping move out (SRP-SVC-01, SRP-SVC-02). (was 302 before the wave 1 formatting, same code) |
| `monitor/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory` | 368 | split planned | `KeyTable` and `TierBuckets` leave as value types; ingestion, hide and the ledger stay together (SRP-MON-01). (was 301 before the defect fixes) |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands` | 301 | split planned | The backup file format, format detection and the restore decisions leave the two commands (SRP-CLI-01, SRP-CLI-02). |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.map` | 213 | split planned | One function per commented stage, shared with the `.lsrules` stages (SRP-CORE-05, CC-CORE-06). (was 147 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.convert` | 148 | split planned | Shares its stages with `LSRulesExporter.convert` (CC-CORE-06). (was 107 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine.evaluate` | 133 | split planned | Named stages: combine candidates, requirement overlay, make the decision (SRP-CORE-02). (was 101 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.run` | 147 | split planned | Groups, profiles and triggers, rules, blocklist downgrade and disabled entries are stages. (was 95 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.rule` | 148 | one concept | Straight one-key reads; a cursor value would shorten it, a split would not help. (was 94 before the wave 1 formatting, same code) |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP2DoHConnection.handle` | 131 | split planned | A dispatcher with one method per frame type and one big-endian reader (SRP-RES-02). (was 94 before the wave 1 formatting, same code) |
| `monitor/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.decodeSnapshot` | 119 | split planned | One format written in two halves: per-section encode and decode pairs keep each section in one place (SRP-MON-04). (was 91 before the wave 1 formatting, same code) |
| `daemon/Sources/DaemonHost/DaemonRuntime.swift` | `DaemonRuntime.prepare` | 119 | split planned | Preflight, feature decisions and wiring are three stages; it stays the one entry point (SRP-DMN-01). (was 88 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine.init` | 109 | split planned | Validation and indexing move to `PolicyValidator`, which returns a compiled policy (SRP-CORE-03). (was 79 before the defect fixes) |
| `platform/DNSProxySettings.swift` | `DNSProxySettings.init` | 79 | split planned | Four independent sections (source, limits, exceptions, profiles), or none once the settings are a `Codable` document. |
| `clone/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.convert` | 118 | split planned | The same shared stages as `LSBackupExporter.convert`. (was 77 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/ApplicationChangeTests.swift` | `ApplicationChangeTests.testRuleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt` | 77 | split planned | Several behaviours in one body: one test each. |
| `clone/Tests/PolicyCoreTests/LSRulesEngineIntegrationTests.swift` | `LSRulesEngineIntegrationTests.testModelValidationOfTheNewShapes` | 76 | one concept | One table of invalid rule shapes, each rejected by the engine; the formatter spreads every closure. |
| `clone/Sources/PolicyCore/DNSHostnameCache.swift` | `DNSHostnameCache.observeResponse` | 96 | split planned | A pure `DNSAnswerInterpreter`; the cache keeps match, store and evict (SRP-CORE-08). (was 75 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.run` | 123 | split planned | Groups, profiles, policy level and rules are stages. (was 74 before the wave 1 formatting, same code) |
| `daemon/Sources/DaemonHost/DaemonSettings.swift` | `DaemonSettings.validate` | 72 | split planned | Pins, Mach labels, paths, the lifecycle trio and key identifiers are separate checks of the settings schema (SRP-DMN-04). |
| `monitor/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.encodeSnapshot` | 71 | split planned | One format written in two halves: per-section encode and decode pairs (SRP-MON-04). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService.recrypt` | 69 | split planned | Authorize, validate the key, rewrite four stores and roll back: key rotation moves to `StoreRekeyer` (SRP-SVC-03). |
| `app/Sources/OpenConnectionKit/Views/RuleEditorView.swift` | `RuleEditorView.body` | 92 | split planned | Named sections become views. (was 68 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/ProviderIPCTests.swift` | `ProviderIPCTests.testRealProviderIdentityAgentResponseAndConnectionOwnership` | 97 | split planned | Several behaviours in one body: one test each. (was 67 before the wave 1 formatting, same code) |
| `geo/Sources/GeoLookup/GeoDatabaseBuilder.swift` | `GeoDatabaseBuilder.layout` | 67 | split planned | The `.ocgeo` writer (sections, offsets, header) leaves the builder and shares a header with the reader (SRP-GEO-01, SRP-GEO-02). |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.toolbarContent` | 67 | one concept | The window's toolbar: four pickers and five toggles; the formatter spreads their arguments. |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.document` | 95 | one concept | The top-level key table. (was 66 before the wave 1 formatting, same code) |
| `platform/DNSProxyCore.swift` | `DNSQueryHandler.process` | 117 | split planned | Validate, block, forward and deliver are already separate stages and become functions. (was 65 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.inspector` | 65 | split planned | new: one view per selection state (expired suggestion, one rule, several rules). |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `DNSPane.body` | 111 | split planned | Named sections become views. (was 64 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/CancelAndPushTests.swift` | `CancelAndPushTests.testChangesArePushedToTheSubscribedConnectionAndCoalesced` | 64 | split planned | Several behaviours in one body: one test each. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `UpdatePane.body` | 80 | split planned | Named sections become views. (was 63 before the wave 1 formatting, same code) |
| `wire/Tests/AgentClientTests/AgentClientTests.swift` | `testDNSAndGeoCallsEncodePayloadsDecodeRepliesAndReceivePushes` | 63 | split planned | new: DNS calls, geo calls and push delivery are three behaviours: one test each. |
| `monitor/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory.applyEvent` | 75 | split planned | `validate`, a pure `admitOpen` decision, then one function per event kind (SRP-MON-03). (was 62 before the defect fixes) |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `ActivationView.body` | 62 | one concept | One screen: a status header, a row per component, the actions and a log; two dialogs ride on it. |
| `platform/DNSProxyTelemetry.swift` | `DNSTelemetryCollector.report` | 81 | split planned | A pure `DNSMetricsAggregator`; the card becomes a method of it (SRP-PLAT-06). (was 61 before the wave 1 formatting, same code) |
| `resolver/Sources/DNSResolver/FailoverResolver.swift` | `FailoverResolver.resolveWithinBudget` | 61 | one concept | One hedged request: primary first, secondary after the delay or on failure, first valid answer wins; the task-group state is the algorithm. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `EncryptionAndLoggingSection.body` | 61 | split planned | Re-encryption and logging are two named sections: each becomes a view (CC-CFG-02). |
| `app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift` | `SubscriptionsView.row` | 61 | one concept | One list's card: identity, a facts grid and the actions. |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `ServicePanel.body` | 61 | split planned | The connection settings and the "what connecting changes" card are named sections: each becomes a view (CC-CFG-02). |
| `cli/Tests/OpenConnectionCLITests/RealServiceTests.swift` | `RealServiceTests.testCommandsAgainstTheRealService` | 61 | split planned | new: settings, rule groups, profiles and backup are four command families: one test each. |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine.evaluateFilter` | 60 | split planned | Winner and gateway, failed-trust alternates and unresolved classification are three steps. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView.mapContent` | 60 | one concept | One `Map` content builder with its layers in drawing order (grid, arcs, pins, pills); geometry already leaves under SRP-ACT-03. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `ProfilesPane.body` | 60 | split planned | Unknown network, network and profiles are named sections: each becomes a view (CC-CFG-02). |
| `service/Tests/PolicyServiceTests/DNSTelemetryTests.swift` | `DNSTelemetryTests.testProviderToAgentOverRealXPCWithPushAndQueries` | 93 | split planned | Several behaviours in one body: one test each. (was 59 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests.testProviderReportsAndDecisionsReachStatisticsOverRealXPC` | 78 | one concept | One end-to-end flow over real XPC. (was 59 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView.servicePanel` | 59 | one concept | One table: stored against current identity for each subject, one row per fact. |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands.restore` | 58 | split planned | The settings merge becomes a pure `RestorePlan`; the rest is a short sequence (SRP-CLI-02). |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertCoordinator.submit` | 58 | split planned | Building the rule, answering through the source and composing the status text are the stages of answering, which leaves the coordinator (SRP-MDL-04). |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.rowInspector` | 75 | split planned | One named view per inspector section. (was 57 before the wave 1 formatting, same code) |
| `wire/Tests/PolicyWireTests/WireContractTests.swift` | `WireContractTests.testEveryRequestCarriesItsFamilyVersionAndDecodesWithoutIt` | 57 | one concept | new: one table, one row per request type of the three families, each row the same two decodes; the formatter spreads the long initializers. |
| `clone/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.export` | 57 | split planned | Convert, fold into the short form and report are stages shared with the other exporters (SRP-CORE-05, CC-CORE-06). |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `SecurityPane.body` | 57 | split planned | Editing, automation, privacy and verification, and remembered signatures are named sections: each becomes a view (CC-CFG-02). |
| `app/Sources/OpenConnectionKit/Models/AppModel.swift` | `AppModel.wire` | 79 | split planned | Each block moves to the model it feeds as `AppModel` dissolves into a composition root (SRP-MDL-01). (was 56 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands.logTraffic` | 79 | split planned | Ranking, totals and list-and-stream are three commands (SRP-CLI-03). (was 56 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent.chart` | 56 | one concept | One chart with its empty states; the formatter spreads the marks. |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.ruleGroup` | 88 | split planned | List renderer, plan and apply; the group toggle moves to PolicyCore (SRP-CLI-04). (was 55 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.remote` | 81 | one concept | One strict read of one value. (was 55 before the wave 1 formatting, same code) |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP1DoHSession.parseHead` | 55 | one concept | One strict parse of one response head: the status line, then a switch over four header names. |
| `app/Tests/OpenConnectionKitTests/RealServiceTests.swift` | `RealServiceTests.testStoreAlertAndMonitorAgainstTheRealService` | 89 | split planned | Three numbered scenarios become three tests. (was 54 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/ArgumentParsing.swift` | `ArgumentParser.parse` | 87 | split planned | The tokenizer stays whole; the positional arity check (lines 135-142) is extracted. (was 54 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/TrafficGeoTests.swift` | `TrafficGeoTests.testSummaryPerPlaceAndPerCountry` | 54 | one concept | One set of connections summarised two ways; the fixture is most of the lines. |
| `clone/Sources/PolicyCore/LSBackupDocument.swift` | `LSBackupRule.encode` | 53 | one concept | Mirrors the reader key by key. |
| `clone/Sources/PolicyCore/LSRulesCLI.swift` | `LSRulesCLI.execute` | 78 | split planned | A handler per command; the whole type moves to the `PolicyCLI` executable (SRP-CORE-06). (was 53 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.map` | 53 | one concept | One pipeline over one document. |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.updateRuleGroups` | 53 | split planned | new: choosing the lists (a pure filter), the schedule change and the update-and-report loop are three stages. |
| `daemon/Sources/DaemonHost/DaemonRuntime.swift` | `DaemonRuntime.start` | 53 | split planned | Listeners, the checkpoint loop and the service starts become `listeners.activate()`, `checkpointer.start()` and `services.start()` (CC-DMN-02, SRP-DMN-02). |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.empty` | 53 | one concept | One switch over the sidebar items choosing an empty-state message and its action. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `GeneralPane.body` | 53 | one concept | One card of settings rows separated by dividers; its length is modifier arguments. |
| `app/Sources/OpenConnectionKit/Models/DestinationLog.swift` | `DestinationLog.splitRows` | 52 | one concept | One CSV state machine over quote, field and row. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `MonitorPane.body` | 52 | one concept | One card of rows; the destinations card is already a property of its own. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `NotificationsPane.body` | 52 | split planned | Rule actions and other notifications are two named sections: each becomes a view (CC-CFG-02). |
| `app/Tests/OpenConnectionKitTests/RealServiceTests.swift` | `RealServiceTests.testProfilePushStatusAndCancelAgainstTheRealService` | 52 | split planned | new: push and status endpoints, profile choice and cancel are three scenarios: one test each. |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoAndDNSHostTests.testDNSTelemetryFlowsFromTheProviderRoleToAgentsThroughTheHost` | 52 | one concept | One end-to-end flow from the provider role through the host to an agent. |
| `resolver/Tests/DNSResolverTests/HTTPWireTests.swift` | `HTTPSessionTests.testHTTP2ProtocolViolationsFail` | 52 | one concept | One table of protocol violations, each of which must fail the stream. |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSLogView.body` | 100 | split planned | Header, columns and footer become subviews. (was 51 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `AdvancedPane.body` | 88 | split planned | Named sections become views; the backup actions move to their controller. (was 51 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/DestinationLog.swift` | `DestinationLog.merge` | 51 | one concept | Folds one connection into its destination record; each block updates one field group of that record. |
| `monitor/Sources/TrafficStats/PublicSuffixList.swift` | `PublicSuffixList.init` | 51 | split planned | A byte-level ASCII path and a `String` fallback parse the same list; one path remains (CC-MON-09). |
| `service/Sources/PolicyService/TrafficStatsHub.swift` | `TrafficStatsHub.geoSummary` | 51 | split planned | Paging stays in the hub; the grouping moves to a pure `GeoSummaryBuilder` (SRP-SVC-09). |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `ControlCenterPane.body` | 51 | one concept | One card of pickers and toggles. |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.ordinaryRule` | 50 | one concept | One rule mapped from the document: a switch over the remote kinds, then process, direction and ports. |
| `monitor/Sources/TrafficStats/Snapshot.swift` | `HistoryOperation.encode` | 50 | one concept | One switch over the journal operation kinds with its legacy tag table; `decode` mirrors it. |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP2DoHConnection.completeHeaders` | 50 | one concept | One strict check of one header block: decode, trailers, pseudo-headers, then the regular fields. |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `CommandTests.testPreferencesListReadWriteRemove` | 50 | one concept | One `preferences` command driven through its verbs against one store. |
| `service/Tests/PolicyServiceTests/AgentIPCTests.swift` | `AgentIPCTests.testAnonymousXPCPinnedToActualCodeResolvesOwnedPrompt` | 50 | one concept | One end-to-end scenario: an anonymous pinned connection resolves an owned prompt. |
| `service/Tests/PolicyServiceTests/DNSAttributionTests.swift` | `DNSAttributionTests.testRealProviderIPCRecordsDNSAndLaterFlowCarriesVerifiedName` | 50 | one concept | One end-to-end flow: DNS is recorded, then the flow carries the verified name. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.body` | 86 | split planned | The importer and auto-approve leave for the model; the rest is layout. (was 49 before the wave 1 formatting, same code) |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP1DoHSession.step` | 67 | one concept | A state-machine switch with one short case per framing phase. (was 49 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/StrictJSON.swift` | `Reader.string` | 49 | one concept | One JSON string unescaper: a loop over bytes with a switch over the escapes. |
| `subscriptions/Sources/SubscriptionUpdater/Updater.swift` | `SubscriptionUpdater.update` | 49 | split planned | Decides the state transitions and also performs the I/O sequence (SRP-SUB-01). |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.connectionLog` | 49 | one concept | One log table with its section header and row actions. |
| `app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift` | `SubscriptionsView.body` | 49 | one concept | One screen: header, intro, banners, the lists and the add sheet. |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView.replyPanel` | 70 | split planned | Pickers, token list and answer buttons become separate views. (was 48 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/CLI.swift` | `CLI.execute` | 72 | split planned | Connection resolution moves to `ConnectionOptions.resolve` (SRP-CLI-06). (was 48 before the wave 1 formatting, same code) |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `DaemonFeatureTests.testSubscriptionManagementThroughTheHostWithRealScheduler` | 88 | one concept | One end-to-end scenario. (was 48 before the wave 1 formatting, same code) |
| `identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift` | `AuditProcessIdentity.resolveTrustedAuditToken` | 48 | split planned | An inspector shared with `CodeSignatureChecker` plus a short assembly (SRP-IDN-01, SRP-IDN-02). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService.respond` | 63 | split planned | The pure lifetime-token binding (lines 388-402) is extracted. (was 48 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/ProfileAndSubscriptionTests.swift` | `ProfileAndSubscriptionTests.testNetworkChangesSwitchTheProfileAndAreSavedAndAnnounced` | 48 | split planned | Several behaviours in one body: one test each. |
| `geo/Sources/GeoLookup/GeoDatabaseBuilder.swift` | `GeoDatabaseBuilder.placeReference` | 48 | split planned | Country, region and place interning are three table lookups that go with the place tables (SRP-GEO-01). |
| `monitor/Sources/ConnectionHistory/ConnectionHistoryStore.swift` | `ConnectionHistoryStore.validateState` | 48 | one concept | One validation of one decoded state; it leaves the actor's file (SRP-MON-05). |
| `platform/DNSProxyFlows.swift` | `DNSProxyEngine.runStream` | 48 | split planned | The per-frame task body leaves the read loop (CC-PLAT-02). |
| `platform/DNSProxyProvider.swift` | `XPCDNSProxyProvider.start` | 48 | split planned | Builds the whole graph; `DNSProxyComposition.make` takes the wiring (SRP-PLAT-04). |
| `service/Sources/PolicyService/ProviderIPC.swift` | `ProviderSession.report` | 48 | split planned | Report accounting moves with admission into `ProviderFlowSession` (SRP-SVC-05). |
| `subscriptions/Sources/SubscriptionUpdater/Updater.swift` | `SubscriptionUpdater.parse` | 48 | split planned | A named result instead of the three-tuple, one function per list format and the kind guard written once (CC-SUB-07). |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `NewNetworkAlertCard.body` | 48 | one concept | One card: heading, a row per profile choice and a field to create a profile. |
| `app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift` | `WelcomeTourView.body` | 48 | one concept | One page switch with a short case per step, plus the navigation row. |
| `wire/Tests/AgentClientTests/AgentClientTests.swift` | `testChangeProtectionCallsEncodePayloadsAndDecodeReplies` | 48 | one concept | One RPC group: each call's payload and reply asserted in turn. |
| `service/Tests/PolicyServiceTests/SettingsEnforcementTests.swift` | `SettingsEnforcementTests.testOtherUsersConnectionsAreHiddenUnlessAnAdministratorMayAndTheSettingIsOff` | 48 | one concept | One visibility scenario over administrator, standard user and the setting. |
| `daemon/Sources/DaemonHost/DaemonSettings.swift` | `DaemonSettings.init` | 47 | split planned | A 34-parameter initializer: its length is the parameter list, which goes with the settings schema (SRP-DMN-04). |
| `platform/DNSProxyFlows.swift` | `DNSProxyEngine.runDatagram` | 47 | split planned | The per-datagram task body leaves the flow loop (CC-PLAT-02). |
| `service/Sources/PolicyService/ProviderIPC.swift` | `ProviderSession.evaluate` | 61 | split planned | Admission is one stage of a verdict assembled in four places (SRP-SVC-02, SRP-SVC-05). (was 47 before the defect fixes) |
| `app/Sources/OpenConnectionKit/Views/MainWindowView.swift` | `MainWindowView.init` | 47 | one concept | One routing table: a switch over the navigation targets; routing leaves under SRP-CFG-08. |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `TrafficStatsTests.testCorruptedTailIsDiscardedAndEarlierDataSurvives` | 47 | one concept | One corruption scenario: the damaged tail is dropped and earlier data survives. |
| `geo/Sources/GeoLookup/GeoDatabase.swift` | `GeoDatabase.init` | 64 | split planned | A shared `GeoHeader` for reader and writer; the straight validation moves with it (SRP-GEO-02). (was 46 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator.evaluate` | 60 | split planned | The decision becomes one pipeline call (SRP-SVC-02). (was 46 before the wave 1 formatting, same code) |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService.resolveIdentityChange` | 46 | split planned | new: one function per reply action (accept or disable the identity check, deny any connection). |
| `app/Sources/OpenConnectionKit/Views/DashboardView.swift` | `DashboardView.tile` | 46 | one concept | One widget tile with its edit-mode remove button and value. |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent.body` | 46 | one concept | The panel shell: one switch over the pages, each case a short picker table; the pages themselves are MenuBarContent's own split. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `MonitorPane.destinationsSection` | 46 | one concept | One card named Destinations. |
| `service/Tests/PolicyServiceTests/RecryptLogLifecycleTests.swift` | `RecryptLogLifecycleTests.testExitEventEndsAPromptThroughTheCoordinatorEvenWhenSecCodeSaysAlive` | 46 | one concept | One scenario: an exit event ends a prompt although `SecCode` says the program is alive. |
| `app/Sources/OpenConnectionKit/Models/DeepLink.swift` | `DeepLink.parse` | 45 | one concept | A single command table. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `GroupInspector.body` | 63 | one concept | A single form; the file I/O leaves under SRP-CFG-04. (was 45 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `ProfileInspector.body` | 75 | split planned | The networks section becomes a view shared with `NewProfileSheet`. (was 45 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.run` | 64 | split planned | Filter and limit parsing move out; the poll loop stays. (was 45 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/ServiceTestSupport.swift` | `ServiceHarness.make` | 59 | one concept | One assembler; its 20 parameters become an options value. (was 45 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/SettingsEnforcementTests.swift` | `SettingsEnforcementTests.testFilterVerificationFlagsMismatchesBetweenReportsAndDecisions` | 45 | one concept | One table of cases; becomes a parameterised test. |
| `app/Sources/OpenConnectionKit/Models/AppModel.swift` | `AppModel.handle` | 45 | one concept | One switch over the deep-link actions; the monitor presets are its largest case, and it moves with the composition root (SRP-MDL-01). |
| `geo/Sources/GeoLookup/GeoDatabaseBuilder.swift` | `GeoDatabaseBuilder.parseCoordinate` | 45 | one concept | One fixed-point decimal parser: sign, whole part, fraction with rounding. |
| `monitor/Sources/TrafficStats/Queries.swift` | `UserTrafficHistory.timeSeries` | 45 | one concept | One query: resolve the counter key, then fold each tier's buckets into step slots; the duplicated query surface is SRP-MON-08. |
| `monitor/Sources/TrafficStats/Snapshot.swift` | `HistoryOperation.decode` | 45 | one concept | The mirror of `encode`: one switch over the tags. |
| `app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift` | `AddSubscriptionSheet.body` | 45 | one concept | One form: address, kind, schedule and review option. |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `SimulationView.body` | 45 | one concept | One screen: the synthetic connection, the run controls and the result list. |
| `platform/Tests/FilterPlatformTests/DNSBlockingTests.swift` | `DNSBlockingTests.testGateAsksTheRealServiceOverTheCodePinnedChannel` | 45 | one concept | One scenario over a real code-pinned channel. |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.connect` | 44 | split planned | The supervision loop separates from building the client (SRP-MDL-06). |
| `geo/Sources/GeoLookup/GzipStream.swift` | `GzipStreamDecoder.process` | 62 | split planned | The body inflate loop and the trailer check are extracted; the state switch stays (SRP-GEO-03). (was 44 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertRuleBuilder.rule` | 44 | one concept | One rule from one request and choice: process pattern, direction, a switch over the scopes, ports; it moves to PolicyCore as it is (SRP-MDL-04, CC-MDL-11). |
| `app/Sources/OpenConnectionKit/Models/MonitorModel.swift` | `MonitorModel.refresh` | 44 | split planned | Fetches five calls, converts rows and fills seven projections: the fetch goes to `MonitorFeed`, the projections to `MonitorProjection` (SRP-MDL-02). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService.init` | 44 | split planned | Loads three stores and calls the coordinator three times; each load moves with the store it belongs to (SRP-SVC-03). |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSDashboardView.body` | 44 | one concept | One screen: header, cards and the log link; the allow-rule building leaves under SRP-ACT-08. |
| `app/Tests/OpenConnectionKitTests/AgentClientServiceTests.swift` | `AgentClientServiceTests.testRealPinnedAgentFetchRespondAndHistoricalSnapshot` | 44 | one concept | One real pinned channel exercised through fetch, respond and snapshot; the channel setup is the cost. |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `CommandTests.testLogTrafficTotalsRangeFiltersAndPaging` | 44 | split planned | Totals, range filters and paging are three behaviours: one test each (TST-CLI-01). |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.testRoundTripWithCloneExtensionsIsLossless` | 44 | one concept | One lossless round trip over one configuration. |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoAndDNSHostTests.testSeedDatabaseFeedsLocationsAndTheMapSummaryAndAnUpdateReplacesIt` | 44 | one concept | One timeline: seed, locate, summarise, then replace by an update. |
| `app/Sources/OpenConnectionKit/Models/RuleDraft.swift` | `RuleDraft.validate` | 68 | one concept | A straight sequence of field checks for one form. (was 43 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests.testDecisionsAndReportsFeedPerUserStatisticsOnTheServiceClock` | 59 | one concept | One end-to-end flow on the service clock. (was 43 before the wave 1 formatting, same code) |
| `cli/Tests/OpenConnectionCLITests/ServiceExtrasTests.swift` | `ServiceExtrasTests.testMetricsViewShowsCardsAndStaleness` | 43 | one concept | One metrics view rendered fresh and stale. |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.sampleConfiguration` | 43 | one concept | A fixture: one configuration built from literals. |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.testExportOmitsRulesThatCannotBeStated` | 43 | one concept | One table of rules the format cannot state, each omitted with a finding. |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `DaemonFeatureTests.testRestoredOlderStatisticsAreSurfacedInHostStatusAndTheHostKeepsRunning` | 43 | one concept | One restore scenario read through the host status. |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoAndDNSHostTests.testWithoutAnyDatabaseOnlyLocalNetworkIsPlacedAndSwitchesTurnItOff` | 43 | one concept | One host without a database: only local network is placed and the switches turn it off. |
| `app/Sources/OpenConnectionKit/Views/MainWindowView.swift` | `MainWindowView.body` | 53 | one concept | One `NavigationSplitView`; routing leaves under SRP-CFG-08. (was 42 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.remote` | 57 | one concept | One endpoint decision. (was 42 before the wave 1 formatting, same code) |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.rule` | 70 | one concept | One strict read of one rule. (was 42 before the wave 1 formatting, same code) |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.testSpecBackupDecodesAndMaps` | 60 | one concept | One specification document asserted whole. (was 42 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/Simulation.swift` | `SampleData.load` | 42 | one concept | A table of sample rules and groups built with one local helper; its length is data. |
| `platform/DNSProxyTelemetry.swift` | `DNSTelemetryCollector.queryEnded` | 42 | split planned | Recording, aggregation and buffering share one lock; a pure `DNSMetricsAggregator` takes the aggregation (SRP-PLAT-06). |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSDashboardView.resolverCard` | 42 | one concept | One card of seven labelled facts. |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView.actionButtons` | 42 | one concept | Six buttons over one selection; the action text leaves under SRP-ACT-06. |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.summaryInspector` | 42 | one concept | One inspector summarising the selected connections. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.ruleList` | 42 | one concept | One list with its rows; layout only. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `CodeRequirementsSection.body` | 42 | one concept | One list of remembered signatures, a row per program, plus the not-connected note. |
| `wire/Tests/AgentClientTests/AgentClientTests.swift` | `testNewCallsEncodePayloadsAndDecodeReplies` | 42 | split planned | Five unrelated calls (cancel, active profile, traffic status, filter verification, subscription) under a round name: each joins the test of its RPC group (TST-MDL-01). |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests.testRestoredOlderStatisticsAreReportedNotTrustedAndRecordingPauses` | 42 | one concept | One restore scenario: old statistics are reported, not trusted, and recording pauses. |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests.testPromptDeadlinesExpireOnTheServiceClockWithoutAnyRPC` | 42 | one concept | One timeline on the service clock. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `BlocklistInspector.body` | 70 | one concept | One form of five sections. (was 41 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `NewProfileSheet.body` | 51 | split planned | Its network list duplicates `ProfileInspector`'s and becomes the shared view. (was 41 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.body` | 75 | one concept | Lays out the columns only; it shrinks once the first-open policy and the `onChange` blocks move to the model. (was 41 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `AlertPane.body` | 58 | one concept | One pane of twelve rows; its length is line width and a table (OCP-CFG-01). (was 41 before the wave 1 formatting, same code) |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.testWriterFormatFollowsTheSpec` | 60 | one concept | One specification document asserted whole. (was 41 before the wave 1 formatting, same code) |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `DaemonFeatureTests.testNetworkChangesSwitchTheProfileAndAreSavedAndPushedToAgents` | 51 | one concept | One scenario from the path report to the agent push. (was 41 before the wave 1 formatting, same code) |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoSupportTests.testSchedulerChecksAfterTheStartDelayInstallsAndNotifies` | 41 | one concept | One timer-driven timeline. |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoSupportTests.testDownloaderStoresAFileAndRefusesEverythingElse` | 44 | one concept | One table of the downloader's answers and refusals over a scripted transport. (was 38 with the URLProtocol stub; the HTTP port adds the user agent, timeout and timed-out rows) |
| `monitor/Sources/TrafficStats/PublicSuffixList.swift` | `Punycode.encode` | 58 | one concept | RFC 3492 is one straight algorithm. (was 41 before the wave 1 formatting, same code) |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `TrafficStatsTests.testIngestOneMillionSyntheticEvents` | 66 | split planned | A 50,000-event conservation test in the default run and the one-million run tagged as performance (TST-MON-03). (was 41 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/ConfigurationRPCTests.swift` | `ConfigurationRPCTests.testConfigurationReadWriteRevisionsAndValidation` | 62 | split planned | Several behaviours in one body: one test each. (was 41 before the wave 1 formatting, same code) |
| `service/Tests/PolicyServiceTests/TrafficControlsTests.swift` | `TrafficControlsTests.testBlockAllExemptions` | 77 | one concept | One table of exemptions; becomes a parameterised test. (was 41 before the wave 1 formatting, same code) |
| `subscriptions/Sources/SubscriptionUpdater/Lists.swift` | `AdblockListParser.parse` | 54 | split planned | The exception rule becomes a named `applyExceptions`; the length drops as a consequence (CC-SUB-08). (was 41 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.metricsText` | 41 | one concept | One text layout of the metrics: a line per group of counters. |
| `cli/Sources/OpenConnectionCLI/OtherCommands.swift` | `OtherCommands.debug` | 41 | one concept | One command: validate the flags, resolve the categories, apply one of four modes. |
| `subscriptions/Sources/SubscriptionUpdater/Fetcher.swift` | `HTTPSFetcher.fetch` | 41 | one concept | One bounded HTTPS request: a locked-down session, the request, the status mapping. |
| `app/Sources/OpenConnectionKit/Views/BackupViews.swift` | `BackupWizardView.review` | 41 | one concept | One wizard step: the preview of what a restore carries, with its warnings. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `ResolverEditor.body` | 41 | one concept | One form for one resolver. |
| `app/Tests/OpenConnectionKitTests/ServiceBackedTests.swift` | `FakeBackend.apply` | 41 | one concept | The fake's switch over operations; the fake moves to test support (TST-MDL-05). |
| `service/Tests/PolicyServiceTests/ApplicationChangeTests.swift` | `ApplicationChangeTests.testStoredRequirementsPersistEncryptedAndSurviveARestartAndReKey` | 41 | one concept | One store lifecycle: persist encrypted, restart, re-key. |
| `service/Tests/PolicyServiceTests/ConfigurationRPCTests.swift` | `ConfigurationRPCTests.testLifetimeTokensComeFromTheServiceAndOnceIsNotStored` | 41 | one concept | One lifetime-token path: minted by the service, `once` never stored. |
| `service/Tests/PolicyServiceTests/DNSTelemetryTests.swift` | `DNSTelemetryTests.testFilters` | 41 | one concept | One table of filter cases over one set of records. |
| `service/Tests/PolicyServiceTests/ProfileAndSubscriptionTests.swift` | `ProfileAndSubscriptionTests.testSubscriptionRPCsReachTheHostManagerAndAreWritesForAdministrators` | 41 | split planned | new: routing to the host manager and administrator-only writes are two behaviours: one test each. |
| `clone/Tests/PolicyCoreTests/GoldenConfiguration.swift` | `GoldenConfiguration.make` | 75 | one concept | new in wave 2: the one fixed configuration behind the golden files, which sets every rule-model property at least once. |
| `platform/Tests/FilterPlatformTests/FilterDataProviderFailModeTests.swift` | `FilterDataProviderFailModeTests.table` | 65 | one concept | new in wave 2: the fail-mode table, one entry per "no decision" case (F01 to F13). |
| `service/Tests/PolicyServiceTests/ProcessLifecycleContractTests.swift` | `ProcessLifecycleContractTests.testBatchLimitsOnTheListener` | 53 | split planned | new in wave 2: the nested `send` helper (one reply from either the proxy or its error handler) moves to test support, leaving the four limit checks. |
| `service/Tests/PolicyServiceTests/PolicyCoordinatorVerdictTests.swift` | `PolicyCoordinatorVerdictTests.testTheFourVerdictPathsOverTheSameInputs` | 47 | one concept | new in wave 2: one table of inputs run through the four verdict paths (SRP-SVC-02), with each difference commented. |
| `service/Tests/PolicyServiceTests/PolicyCoordinatorVerdictTests.swift` | `PolicyCoordinatorVerdictTests.testServiceDenyReasons` | 43 | one concept | new in wave 2: one table of the service's deny reasons. |
| `clone/Tests/PolicyCoreTests/DNSBlockMatcherParityTests.swift` | `DNSBlockMatcherParityTests.testGeneratedPoliciesNeverBlockWhatTheEngineAllows` | 42 | one concept | new in wave 2: one generated-policy loop comparing the matcher with the engine (TST-CORE-01). |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `(file)` | 413 | split planned | new with the defect fixes: two subjects, traffic recording and the settle scheduler, one file each (TST-SVC-01). |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `AppSettings` | 308 | split planned | new with the defect fixes: the defaulting decoders of the sections grew it; each section type moves to its own file. |
| `app/Sources/OpenConnectionKit/Models/AppModel.swift` | `AppModel` | 307 | split planned | new with the defect fixes: the composition root with the new capability flags; wiring moves to a factory in wave 6. |
| `monitor/Sources/TrafficStats/PersistentTrafficHistory.swift` | `PersistentTrafficHistory` | 305 | split planned | new with the defect fixes: journal repair and compaction recovery go with the journal, behind the file port of wave 3 (SRP-MON-06). |
| `clone/Tests/PolicyCoreTests/DNSBlockMatcherParityTests.swift` | `DNSBlockMatcherParityTests` | 302 | one concept | new with the defect fixes: one parity suite, its case table and its policy generator (TST-CORE-01). |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.start` | 57 | split planned | new with the defect fixes: option parsing (the code-hash check) leaves for a pure function, the connection setup stays. |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `CommandTests.testGeoSummaryPrintsPlacesAndSendsItsQuery` | 49 | one concept | new with the defect fixes: one command, its output and the query it sends. |
| `clone/Sources/PolicyCore/DNSBlockMatcher.swift` | `DNSBlockMatcher.decision` | 47 | one concept | new with the defect fixes: one ranking walk that mirrors the engine's, so both credit the same rule (BUG-CORE-02). |
| `clone/Tests/PolicyCoreTests/DNSBlockMatcherParityTests.swift` | `DNSBlockMatcherParityTests.testSeveralDeniesCreditTheRuleTheEngineCredits` | 43 | one concept | new with the defect fixes: one table of overlapping deny rules. |
| `service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator.resolveIdentityPrompt` | 41 | split planned | new with the defect fixes: one of the verdict paths that become one pipeline (SRP-SVC-02). |
| `updater/Sources/OpenConnectionUpdater/Unarchive.swift` | `run` | 45 | one concept | One bounded child-process run: log file, launch, a poll loop for the deadline and the unpacked size, then the exit check. (grew with the injected file system and clock) |
| `ports/Sources/PortsTestSupport/Contracts.swift` | `FileSystemContract.verify` | 75 | one concept | One contract: each clause is one operation and the property it must keep, in the order a store uses them (wave 3 added the copy clause). |
| `monitor/Sources/TrafficStats/PersistentTrafficHistory.swift` | `PersistentTrafficHistory.init` | 101 | split planned | new in wave 3 (the report did not see it whole before): the one recovery sequence, now with the injected file system and journal port. Load snapshot, replay journal and the rollback check become three functions of a recovery type (SRP-MON-01). |
