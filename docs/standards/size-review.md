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

**19 files, 18 types and 75 functions** cross the review thresholds. Each has a row below: **83 split planned** and
**29 one concept**. With this register the report passes on the snapshot.

What the numbers do not show:

- **Line counts understate size here.** 2,668 Swift lines exceed 160 characters, and the house style puts several
  statements on one line ([CC-ARCH-01](areas/cross-cutting.md#cc-arch-01-2668-lines-exceed-the-160-character-limit)).
  After a formatter pass, more items will cross the thresholds. Rerun the report then, and expect new rows.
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
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `(file)` | 921 | split planned | Window, shared row components, text tables and a rules feature: the components get a file, each pane group a file, the text tables go to models and `InstalledAppsSheet` to the rules feature (SRP-CFG-01). |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `(file)` | 761 | split planned | Row views and the chart get files of their own, signature facts and the icon source are shared, and `DemoHistory` leaves production (SRP-ACT-02). |
| `resolver/Tests/DNSResolverTests/ConnectionReuseTests.swift` | `(file)` | 642 | split planned | Five suites and four doubles: one file per subject (`HTTP2DoHConnection`, `HTTP1DoHSession`, `DoHConnectionPool`, `DoHSessionCache`, loopback integration), doubles to test support (TST-RES-04). |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `(file)` | 550 | split planned | The list pipeline moves to the models, then the content view, the blocklist table and the rule rows get files of their own (SRP-CFG-05). |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `(file)` | 526 | split planned | `MyLocation` to Models, `GeoArc` and framing to `MapFraming`, the search sheet and the places list to files of their own (SRP-ACT-03). |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `(file)` | 505 | split planned | Follows the split of the type. |
| `clone/Tests/PolicyCoreTests/ParityTests.swift` | `(file)` | 505 | split planned | Pins six production types under a round name: each test moves to the suite of the type it pins (TST-CORE-03). |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView` | 492 | split planned | List state, chart window, three inspectors, the log and the window shell change for different reasons; state moves to a screen model (SRP-ACT-01). |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine` | 489 | split planned | Seven reasons to change: `PolicyValidator`, `RuleMatcher`, `CandidateRanking`, `PresentationMatcher`, `LifetimeLedger` and a thin engine that composes them (SRP-CORE-01). |
| `clone/Tests/PolicyCoreTests/ParityTests.swift` | `ParityTests` | 484 | split planned | The same: one suite per pinned type. |
| `service/Sources/PolicyService/AgentIPC.swift` | `(file)` | 483 | split planned | Peer pin and gate, the RPC contract, the endpoint and the listener change for different reasons; the contract goes to the wire package (DIP-ARCH-01). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `(file)` | 474 | split planned | The projection, `BootIdentity` and the configuration actor leave; the service splits as SRP-SVC-03 describes. |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `(file)` | 471 | split planned | The DNS settings types (about 200 lines) are a second concept and move to a module the app and the filter share (DIP-ARCH-02). |
| `app/Tests/OpenConnectionKitTests/ServiceBackedTests.swift` | `(file)` | 453 | split planned | Four suites for four types plus fakes: one file per type, fakes to test support. |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `(file)` | 451 | split planned | By protocol: `DoHWire` (target, response policy), `HTTP2Wire` (frames, buffer, connection), `HTTP1Wire` (session); the test-only sessions leave (SRP-RES-01). |
| `app/Tests/OpenConnectionKitTests/ThirdPassTests.swift` | `(file)` | 447 | split planned | Nine unrelated suites: each moves to a file named after its type (TST-ARCH-01). |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `(file)` | 445 | split planned | One suite per production type plus shared test support (TST-MON-04). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService` | 443 | split planned | Ten jobs behind one lock: the facade and the lock stay, the jobs move to collaborators (SRP-SVC-03). |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `(file)` | 435 | split planned | `AlertRuleBuilder` leaves with the policy move to PolicyCore, and the countdown becomes `AlertCountdown` (SRP-MDL-04). |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `(file)` | 433 | split planned | `MenuBarRates` out, the label's lifecycle work to an `AppLifecycle`, the panel sections to views of their own (SRP-ACT-04, SRP-ACT-05). |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `TrafficStatsTests` | 433 | split planned | The same. |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `(file)` | 428 | split planned | The card with its identity panels apart from the general, new-network and queue views and `ProcessIcon`. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `(file)` | 428 | split planned | One file per aggregate (group, blocklist, profile) with its sheet. |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `(file)` | 421 | split planned | By production type: routing, model, settings, log, rule group, profile (TST-CLI-01). |
| `cli/Tests/OpenConnectionCLITests/CommandTests.swift` | `CommandTests` | 410 | split planned | The same. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView` | 383 | split planned | Nine responsibilities over 16 stored properties; query, classification and auto-approve move to a screen model (SRP-CFG-05). |
| `service/Tests/PolicyServiceTests/TrafficControlsTests.swift` | `TrafficControlsTests` | 368 | split planned | Three production types, one suite each. |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests` | 353 | split planned | Pins four production types: one suite each. |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader` | 348 | one concept | One tolerant reader of one format; its length is the 59 keys of that format. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView` | 331 | one concept | After the extractions it is the map screen alone, and `fit()` calls `MapFraming`. |
| `service/Sources/PolicyService/AgentIPC.swift` | `AgentEndpoint` | 331 | split planned | The binding shell stays; the RPC bodies group into capability handlers (SRP-SVC-04). |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView` | 329 | split planned | Filtering, status scheduling, export and action text move to a screen model (SRP-ACT-06). |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent` | 317 | split planned | Six independent panel sections. |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter` | 313 | one concept | One document-to-configuration mapper. |
| `updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift` | `UpdateControllerTests` | 305 | split planned | Pins eight production types: split by type (TST-UPD-01). |
| `service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator` | 302 | split planned | Flows, prompts and leases stay as one aggregate; the decision pipeline and the liveness bookkeeping move out (SRP-SVC-01, SRP-SVC-02). |
| `monitor/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory` | 301 | split planned | `KeyTable` and `TierBuckets` leave as value types; ingestion, hide and the ledger stay together (SRP-MON-01). |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.map` | 147 | split planned | One function per commented stage, shared with the `.lsrules` stages (SRP-CORE-05, CC-CORE-06). |
| `clone/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.convert` | 107 | split planned | Shares its stages with `LSRulesExporter.convert` (CC-CORE-06). |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine.evaluate` | 101 | split planned | Named stages: combine candidates, requirement overlay, make the decision (SRP-CORE-02). |
| `clone/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.run` | 95 | split planned | Groups, profiles and triggers, rules, blocklist downgrade and disabled entries are stages. |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.rule` | 94 | one concept | Straight one-key reads; a cursor value would shorten it, a split would not help. |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP2DoHConnection.handle` | 94 | split planned | A dispatcher with one method per frame type and one big-endian reader (SRP-RES-02). |
| `monitor/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.decodeSnapshot` | 91 | split planned | One format written in two halves: per-section encode and decode pairs keep each section in one place (SRP-MON-04). |
| `daemon/Sources/DaemonHost/DaemonRuntime.swift` | `DaemonRuntime.prepare` | 88 | split planned | Preflight, feature decisions and wiring are three stages; it stays the one entry point (SRP-DMN-01). |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine.init` | 79 | split planned | Validation and indexing move to `PolicyValidator`, which returns a compiled policy (SRP-CORE-03). |
| `platform/DNSProxySettings.swift` | `DNSProxySettings.init` | 79 | split planned | Four independent sections (source, limits, exceptions, profiles), or none once the settings are a `Codable` document. |
| `clone/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.convert` | 77 | split planned | The same shared stages as `LSBackupExporter.convert`. |
| `service/Tests/PolicyServiceTests/ApplicationChangeTests.swift` | `ApplicationChangeTests.testRuleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt` | 77 | split planned | Several behaviours in one body: one test each. |
| `clone/Sources/PolicyCore/DNSHostnameCache.swift` | `DNSHostnameCache.observeResponse` | 75 | split planned | A pure `DNSAnswerInterpreter`; the cache keeps match, store and evict (SRP-CORE-08). |
| `clone/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.run` | 74 | split planned | Groups, profiles, policy level and rules are stages. |
| `app/Sources/OpenConnectionKit/Views/RuleEditorView.swift` | `RuleEditorView.body` | 68 | split planned | Named sections become views. |
| `service/Tests/PolicyServiceTests/ProviderIPCTests.swift` | `ProviderIPCTests.testRealProviderIdentityAgentResponseAndConnectionOwnership` | 67 | split planned | Several behaviours in one body: one test each. |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.document` | 66 | one concept | The top-level key table. |
| `platform/DNSProxyCore.swift` | `DNSQueryHandler.process` | 65 | split planned | Validate, block, forward and deliver are already separate stages and become functions. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `DNSPane.body` | 64 | split planned | Named sections become views. |
| `service/Tests/PolicyServiceTests/CancelAndPushTests.swift` | `CancelAndPushTests.testChangesArePushedToTheSubscribedConnectionAndCoalesced` | 64 | split planned | Several behaviours in one body: one test each. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `UpdatePane.body` | 63 | split planned | Named sections become views. |
| `monitor/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory.applyEvent` | 62 | split planned | `validate`, a pure `admitOpen` decision, then one function per event kind (SRP-MON-03). |
| `platform/DNSProxyTelemetry.swift` | `DNSTelemetryCollector.report` | 61 | split planned | A pure `DNSMetricsAggregator`; the card becomes a method of it (SRP-PLAT-06). |
| `clone/Sources/PolicyCore/PolicyEngine.swift` | `PolicyEngine.evaluateFilter` | 60 | split planned | Winner and gateway, failed-trust alternates and unresolved classification are three steps. |
| `service/Tests/PolicyServiceTests/DNSTelemetryTests.swift` | `DNSTelemetryTests.testProviderToAgentOverRealXPCWithPushAndQueries` | 59 | split planned | Several behaviours in one body: one test each. |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests.testProviderReportsAndDecisionsReachStatisticsOverRealXPC` | 59 | one concept | One end-to-end flow over real XPC. |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands.restore` | 58 | split planned | The settings merge becomes a pure `RestorePlan`; the rest is a short sequence (SRP-CLI-02). |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.rowInspector` | 57 | split planned | One named view per inspector section. |
| `app/Sources/OpenConnectionKit/Models/AppModel.swift` | `AppModel.wire` | 56 | split planned | Each block moves to the model it feeds as `AppModel` dissolves into a composition root (SRP-MDL-01). |
| `cli/Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands.logTraffic` | 56 | split planned | Ranking, totals and list-and-stream are three commands (SRP-CLI-03). |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.ruleGroup` | 55 | split planned | List renderer, plan and apply; the group toggle moves to PolicyCore (SRP-CLI-04). |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.remote` | 55 | one concept | One strict read of one value. |
| `app/Tests/OpenConnectionKitTests/RealServiceTests.swift` | `RealServiceTests.testStoreAlertAndMonitorAgainstTheRealService` | 54 | split planned | Three numbered scenarios become three tests. |
| `cli/Sources/OpenConnectionCLI/ArgumentParsing.swift` | `ArgumentParser.parse` | 54 | split planned | The tokenizer stays whole; the positional arity check (lines 135-142) is extracted. |
| `clone/Sources/PolicyCore/LSBackupDocument.swift` | `LSBackupRule.encode` | 53 | one concept | Mirrors the reader key by key. |
| `clone/Sources/PolicyCore/LSRulesCLI.swift` | `LSRulesCLI.execute` | 53 | split planned | A handler per command; the whole type moves to the `PolicyCLI` executable (SRP-CORE-06). |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.map` | 53 | one concept | One pipeline over one document. |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSLogView.body` | 51 | split planned | Header, columns and footer become subviews. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `AdvancedPane.body` | 51 | split planned | Named sections become views; the backup actions move to their controller. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.body` | 49 | split planned | The importer and auto-approve leave for the model; the rest is layout. |
| `resolver/Sources/DNSResolver/HTTPWire.swift` | `HTTP1DoHSession.step` | 49 | one concept | A state-machine switch with one short case per framing phase. |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView.replyPanel` | 48 | split planned | Pickers, token list and answer buttons become separate views. |
| `cli/Sources/OpenConnectionCLI/CLI.swift` | `CLI.execute` | 48 | split planned | Connection resolution moves to `ConnectionOptions.resolve` (SRP-CLI-06). |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `DaemonFeatureTests.testSubscriptionManagementThroughTheHostWithRealScheduler` | 48 | one concept | One end-to-end scenario. |
| `identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift` | `AuditProcessIdentity.resolveTrustedAuditToken` | 48 | split planned | An inspector shared with `CodeSignatureChecker` plus a short assembly (SRP-IDN-01, SRP-IDN-02). |
| `service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService.respond` | 48 | split planned | The pure lifetime-token binding (lines 388-402) is extracted. |
| `service/Tests/PolicyServiceTests/ProfileAndSubscriptionTests.swift` | `ProfileAndSubscriptionTests.testNetworkChangesSwitchTheProfileAndAreSavedAndAnnounced` | 48 | split planned | Several behaviours in one body: one test each. |
| `geo/Sources/GeoLookup/GeoDatabase.swift` | `GeoDatabase.init` | 46 | split planned | A shared `GeoHeader` for reader and writer; the straight validation moves with it (SRP-GEO-02). |
| `service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator.evaluate` | 46 | split planned | The decision becomes one pipeline call (SRP-SVC-02). |
| `app/Sources/OpenConnectionKit/Models/DeepLink.swift` | `DeepLink.parse` | 45 | one concept | A single command table. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `GroupInspector.body` | 45 | one concept | A single form; the file I/O leaves under SRP-CFG-04. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `ProfileInspector.body` | 45 | split planned | The networks section becomes a view shared with `NewProfileSheet`. |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.run` | 45 | split planned | Filter and limit parsing move out; the poll loop stays. |
| `service/Tests/PolicyServiceTests/ServiceTestSupport.swift` | `ServiceHarness.make` | 45 | one concept | One assembler; its 20 parameters become an options value. |
| `service/Tests/PolicyServiceTests/SettingsEnforcementTests.swift` | `SettingsEnforcementTests.testFilterVerificationFlagsMismatchesBetweenReportsAndDecisions` | 45 | one concept | One table of cases; becomes a parameterised test. |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.connect` | 44 | split planned | The supervision loop separates from building the client (SRP-MDL-06). |
| `geo/Sources/GeoLookup/GzipStream.swift` | `GzipStreamDecoder.process` | 44 | split planned | The body inflate loop and the trailer check are extracted; the state switch stays (SRP-GEO-03). |
| `app/Sources/OpenConnectionKit/Models/RuleDraft.swift` | `RuleDraft.validate` | 43 | one concept | A straight sequence of field checks for one form. |
| `service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `TrafficAndSchedulerTests.testDecisionsAndReportsFeedPerUserStatisticsOnTheServiceClock` | 43 | one concept | One end-to-end flow on the service clock. |
| `app/Sources/OpenConnectionKit/Views/MainWindowView.swift` | `MainWindowView.body` | 42 | one concept | One `NavigationSplitView`; routing leaves under SRP-CFG-08. |
| `clone/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.remote` | 42 | one concept | One endpoint decision. |
| `clone/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.rule` | 42 | one concept | One strict read of one rule. |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.testSpecBackupDecodesAndMaps` | 42 | one concept | One specification document asserted whole. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `BlocklistInspector.body` | 41 | one concept | One form of five sections. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `NewProfileSheet.body` | 41 | split planned | Its network list duplicates `ProfileInspector`'s and becomes the shared view. |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.body` | 41 | one concept | Lays out the columns only; it shrinks once the first-open policy and the `onChange` blocks move to the model. |
| `app/Sources/OpenConnectionKit/Views/SettingsView.swift` | `AlertPane.body` | 41 | one concept | One pane of twelve rows; its length is line width and a table (OCP-CFG-01). |
| `clone/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.testWriterFormatFollowsTheSpec` | 41 | one concept | One specification document asserted whole. |
| `daemon/Tests/DaemonHostTests/DaemonFeatureTests.swift` | `DaemonFeatureTests.testNetworkChangesSwitchTheProfileAndAreSavedAndPushedToAgents` | 41 | one concept | One scenario from the path report to the agent push. |
| `daemon/Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoSupportTests.testSchedulerChecksAfterTheStartDelayInstallsAndNotifies` | 41 | one concept | One timer-driven timeline. |
| `monitor/Sources/TrafficStats/PublicSuffixList.swift` | `Punycode.encode` | 41 | one concept | RFC 3492 is one straight algorithm. |
| `monitor/Tests/TrafficStatsTests/TrafficStatsTests.swift` | `TrafficStatsTests.testIngestOneMillionSyntheticEvents` | 41 | split planned | A 50,000-event conservation test in the default run and the one-million run tagged as performance (TST-MON-03). |
| `service/Tests/PolicyServiceTests/ConfigurationRPCTests.swift` | `ConfigurationRPCTests.testConfigurationReadWriteRevisionsAndValidation` | 41 | split planned | Several behaviours in one body: one test each. |
| `service/Tests/PolicyServiceTests/TrafficControlsTests.swift` | `TrafficControlsTests.testBlockAllExemptions` | 41 | one concept | One table of exemptions; becomes a parameterised test. |
| `subscriptions/Sources/SubscriptionUpdater/Lists.swift` | `AdblockListParser.parse` | 41 | split planned | The exception rule becomes a named `applyExceptions`; the length drops as a consequence (CC-SUB-08). |
