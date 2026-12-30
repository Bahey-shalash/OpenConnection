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
- **The report lost a declaration that followed a body-less one (fixed in wave 7).** A protocol requirement such as
  `func add(_:)` stayed pending and hid the next `class` or `func`: `RuleRepository`, after the `RuleAuthoring` protocol
  in the same file, was never measured. The report now lets the next declaration at the same depth replace a pending one.
  `RuleRepository` is 251 code lines, under the type threshold, so it needs no row. Two functions came into view and have
  rows (`HostIntegrationTests.listsRunOnTheirScheduleAndReachTheLivePolicyThroughTheConfigurationStore`,
  `DittoUnarchiver.run`, whose row now carries its type name). The report still reads braces and keywords, not syntax: a
  declaration it cannot place stays unmeasured.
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
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `(file)` | 524 | split planned | The window shell, the chart panel and the row building blocks. List state, chart window, inspectors and log have left (SRP-ACT-01); the row views, the chart and the icon source get files of their own when the UI is rebuilt (SRP-ACT-02), and `DemoHistory` leaves production with wave 6 item 8. It stays large until then because nothing in it decides anything any more. (was 1021) |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests` | 344 | one concept | One suite pinning `AgentClient` against an in-process XPC endpoint; its length is 12 tests that share `HoldingEndpoint` (now in `AgentClientTransportFakes.swift`). The gate test left for `ReplyGateTests` and the configuration test for `AgentServiceConfigurationTests` in wave 7. |
| `app/Sources/OpenConnectionKit/Models/RuleStore.swift` | `(file)` | 99 | one concept | Split done (SRP-MDL-03): `RuleRepository` holds the rules and their edits, `ConfigurationMirror` the service link, `SettingsStore` the settings. This file builds the three and forwards for the older models that take a `RuleStore`; views read the parts. (was 559 before the split) |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `(file)` | 556 | split planned | The list pipeline, the classification and the texts moved to `RuleListQuery` and `RulesScreenModel` (SRP-CFG-05); what is left is layout. The content view, the blocklist table and the rule rows get files of their own when the UI is rebuilt. (was 797) |
| `filter-platform/Tests/FilterPlatformTests/FilterDataProviderTests+NoDecision.swift` | `FilterDataProviderTests.outcome` | 51 | one concept | wave 7: the ten rows of the wave 2 fail-mode table (F01 to F12) as one switch, so each row is a named case of one parameterised test. |
| `filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeIntegrationTests+FailOpen.swift` | `XPCDecisionBridgeIntegrationTests` | 301 | one concept | wave 7: the bridge's wave 2 decision tables (F05, F07, F08) as enums of named cases, and the tests of its other no-decision cases. |
| `filter-platform/Tests/FilterPlatformTests/XPCDNSObservationSinkIntegrationTests+Blocking.swift` | `XPCDNSObservationSinkIntegrationTests.gateAsksTheRealServiceOverTheCodePinnedChannel` | 45 | one concept | One scenario over a real code-pinned channel. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `(file)` | 628 | split planned | `MyLocation` to Models, `GeoArc` and framing to `MapFraming`, the search sheet and the places list to files of their own (SRP-ACT-03). (was 526 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `(file)` | 488 | one concept | One document-to-configuration mapper; its stages split inside the type, not across files (SRP-CORE-05). |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `(file)` | 482 | one concept | One tolerant reader of one format; its length is the key tables. |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `(file)` | 734 | split planned | The DNS settings types (about 200 lines) are a second concept and move to a module the app and the filter share (DIP-ARCH-02). (was 471 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `(file)` | 469 | split planned | The strict `.lsrules` reader (`LSRulesParser`) and the document-to-rule mapper (`LSRulesImporter`) are two concepts; new: the parser gets its own file. |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `(file)` | 567 | split planned | `MenuBarRates` out, the label's lifecycle work to an `AppLifecycle`, the panel sections to views of their own (SRP-ACT-04, SRP-ACT-05). (was 433 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `(file)` | 589 | split planned | The card with its identity panels apart from the general, new-network and queue views and `ProcessIcon`. (was 428 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `(file)` | 576 | split planned | One file per aggregate (group, blocklist, profile) with its sheet. (was 428 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/Services.swift` | `(file)` | 402 | split planned | Ports for prompts, history, configuration, traffic, DNS test, subscription fetch and system-extension activation, plus `AlertRequest` and four text tables: one file per port (SRP-MDL-07). |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView` | 366 | split planned | Header and tabs, reply panel, keyboard table and the two identity panels become views of their own; the automatic-answer derivation moves to the coordinator (SRP-ACT-07). |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView` | 464 | split planned | Selection, sheets and the layout of one screen; one view per selection state of the inspector when the UI is rebuilt. Query, classification, auto-approve and the composed actions moved to `RulesScreenModel` (SRP-CFG-05). (was 582) |
| `filter-platform/XPCDecisionBridge.swift` | `XPCDecisionBridge` | 432 | one concept | One role, the filter's decisions: the decision, report and connection machines share one queue and one phase enum; only the generic pinned channel leaves (DIP-PLAT-02). (was 355 before wave 4: the fail mode's per-situation verdicts and the `filterAvailability` exchange) |
| `policy-service/Sources/PolicyService/TrafficStatsHub.swift` | `TrafficStatsHub` | 218 | one concept | Split done (SRP-SVC-09): recording, its order and the recording switch are `TrafficRecorder`, the mapping of queries and the merge with the live store `TrafficQueryMapping`, the `history` reply `HistorySnapshotProjection` and the map's grouping `GeoSummaryBuilder`; integrity, composition and per-user scoping stay. (was 350 before the split) |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader` | 481 | one concept | One tolerant reader of one format; its length is the 59 keys of that format. (was 348 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView` | 462 | one concept | After the extractions it is the map screen alone, and `fit()` calls `MapFraming`. (was 331 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertCoordinator` | 132 | one concept | Split done (SRP-MDL-04): the order of the jobs and the status line; views read the jobs themselves. (was 330 before the split) |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView` | 318 | one concept | Split done (SRP-ACT-06): the filter, the statuses and the actions are `DestinationsScreenState` and `DestinationsScreenModel`; this is one table, its inspector and its toolbar. (was 490) |
| `deployment/Sources/DeploymentController.swift` | `DeploymentController` | 337 | split planned | Wave 7 brought it under 300; the plain failure texts and the login item took it over again. Wave 7 moved the platform calls behind ports (DIP-DEP-02, `DeploymentPorts.swift`, `DeploymentPlatform.swift`). Still four components and 22 stored properties (the platform managers and the property-lookup list went to the adapters, five ports came in): a pending-request registry and one small controller per component (SRP-DEP-03). (was 329) |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent` | 448 | split planned | Six independent panel sections. (was 317 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter` | 315 | one concept | One configuration-to-document mapper; the stages it shares with the other exporters are CC-CORE-06. |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter` | 476 | one concept | One document-to-configuration mapper. (was 313 before the wave 1 formatting, same code) |
| `traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory` | 276 | one concept | Split done (SRP-MON-01): `KeyTable` and `TierBuckets` are value types that carry the key bound, the capped roll-up and the sweep's choice of names; the destination table, hiding and the name sweep have files of their own. Rows, ledgers and ingestion stay, because `hide` undoes exactly what ingestion added. (was 368 before the split, 301 before the defect fixes) |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands` | 301 | split planned | The backup file format, format detection and the restore decisions leave the two commands (SRP-CLI-01, SRP-CLI-02). |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.map` | 213 | split planned | One function per commented stage, shared with the `.lsrules` stages (SRP-CORE-05, CC-CORE-06). (was 147 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.convert` | 148 | split planned | Shares its stages with `LSRulesExporter.convert` (CC-CORE-06). (was 107 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.run` | 147 | split planned | Groups, profiles and triggers, rules, blocklist downgrade and disabled entries are stages. (was 95 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.rule` | 148 | one concept | Straight one-key reads; a cursor value would shorten it, a split would not help. (was 94 before the wave 1 formatting, same code) |
| `traffic-stats/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.decodeSnapshot` | 38 | one concept | Split done (SRP-MON-04): each section's writer and reader sit side by side in `SnapshotSections.swift` or with their type; this reads the sections in order. (was 119 before the split, 91 before the wave 1 formatting) |
| `filter-platform/DNSProxyCore/DNSProxySettings.swift` | `DNSProxySettings.init` | 85 | split planned | Four independent sections (source, limits, exceptions, profiles), or none once the settings are a `Codable` document. (moved from `platform/` in wave 5, same code) |
| `policy-core/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.convert` | 118 | split planned | The same shared stages as `LSBackupExporter.convert`. (was 77 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/ApplicationIdentityGuardIntegrationTests.swift` | `ApplicationIdentityGuardIntegrationTests.ruleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt` | 92 | split planned | Several behaviours in one body: one test each. |
| `policy-core/Sources/PolicyCore/DNSHostnameCache.swift` | `DNSHostnameCache.observeResponse` | 96 | split planned | A pure `DNSAnswerInterpreter`; the cache keeps match, store and evict (SRP-CORE-08). (was 75 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.run` | 123 | split planned | Groups, profiles, policy level and rules are stages. (was 74 before the wave 1 formatting, same code) |
| `traffic-stats/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.encodeSnapshot` | 21 | one concept | Split done (SRP-MON-04): writes the sections in order. (was 71 before the split) |
| `app/Sources/OpenConnectionKit/Views/RuleEditorView.swift` | `RuleEditorView.body` | 86 | split planned | Named sections become views. (was 68 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/ProviderEndpointIntegrationTests.swift` | `ProviderEndpointIntegrationTests.realProviderIdentityAgentResponseAndConnectionOwnership` | 97 | split planned | Several behaviours in one body: one test each. (was 67 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.toolbarContent` | 50 | one concept | The window's toolbar: four pickers and five toggles; the formatter spreads their arguments. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.document` | 95 | one concept | The top-level key table. (was 66 before the wave 1 formatting, same code) |
| `filter-platform/DNSProxyCore/DNSQueryHandler.swift` | `DNSQueryHandler.process` | 117 | split planned | Validate, block, forward and deliver are already separate stages and become functions (CC-PLAT-02). (was 65 before the wave 1 formatting, same code; moved from `platform/DNSProxyCore.swift` in wave 5) |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.inspector` | 65 | split planned | One view per selection state (expired suggestion, one rule, several rules), with the UI rebuild. |
| `app/Sources/OpenConnectionKit/Views/DNSPane.swift` | `DNSPane.body` | 109 | split planned | Named sections become views. (was 64 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/ServiceChangeHubIntegrationTests.swift` | `ServiceChangeHubIntegrationTests.changesArePushedToTheSubscribedConnectionAndCoalesced` | 73 | split planned | Several behaviours in one body: one test each. |
| `app/Sources/OpenConnectionKit/Views/UpdatePane.swift` | `UpdatePane.body` | 81 | split planned | Named sections become views. (was 63 before the wave 1 formatting, same code) |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests.dnsAndGeoCallsEncodePayloadsDecodeRepliesAndReceivePushes` | 59 | split planned | DNS calls, geo calls and push delivery are three behaviours: one test each. |
| `traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory.applyEvent` | 16 | one concept | Split done (SRP-MON-03): `isValid`, then one function per event kind (`openConnection`, `recordData`, `recordHiddenData`, `closeConnection`). (was 75 before the split, 62 before the defect fixes) |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `ActivationView.body` | 62 | one concept | One screen: a status header, a row per component, the actions and a log; two dialogs ride on it. |
| `dns-resolver/Sources/DNSResolver/FailoverResolver.swift` | `FailoverResolver.resolveWithinBudget` | 61 | one concept | One hedged request: primary first, secondary after the delay or on failure, first valid answer wins; the task-group state is the algorithm. |
| `app/Sources/OpenConnectionKit/Views/AdvancedPane.swift` | `EncryptionAndLoggingSection.body` | 60 | split planned | Re-encryption and logging are two named sections: each becomes a view (CC-CFG-02). |
| `app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift` | `SubscriptionsView.row` | 60 | one concept | One list's card: identity, a facts grid and the actions. |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `ServicePanel.body` | 61 | split planned | The connection settings and the "what connecting changes" card are named sections: each becomes a view (CC-CFG-02). |
| `cli/Tests/OpenConnectionCLITests/ClientServiceIntegrationTests.swift` | `ClientServiceIntegrationTests.commandsAgainstTheRealService` | 61 | split planned | new: settings, rule groups, profiles and backup are four command families: one test each. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView.mapContent` | 60 | one concept | One `Map` content builder with its layers in drawing order (grid, arcs, pins, pills); geometry already leaves under SRP-ACT-03. |
| `app/Sources/OpenConnectionKit/Views/ProfilesPane.swift` | `ProfilesPane.body` | 62 | split planned | Unknown network, network and profiles are named sections: each becomes a view (CC-CFG-02). |
| `policy-service/Tests/PolicyServiceTests/DNSTelemetryHubIntegrationTests.swift` | `DNSTelemetryHubIntegrationTests.providerToAgentOverRealXPCWithPushAndQueries` | 89 | split planned | Several behaviours in one body: one test each. (was 59 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/TrafficStatsHubIntegrationTests.swift` | `TrafficStatsHubIntegrationTests.providerReportsAndDecisionsReachStatisticsOverRealXPC` | 83 | one concept | One end-to-end flow over real XPC. (was 59 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView.servicePanel` | 62 | one concept | One table: stored against current identity for each subject, one row per fact. |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands.restore` | 58 | split planned | The settings merge becomes a pure `RestorePlan`; the rest is a short sequence (SRP-CLI-02). |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertCoordinator.submit` | 16 | one concept | Split done (SRP-MDL-04): `AlertAnswering.send` builds the rule, answers and composes the text; an `AlertAnswer` says who answered. (was 58 before the split) |
| `policy-wire/Tests/PolicyWireTests/WireVersionTests.swift` | `WireVersionTests.requests` | 57 | one concept | new: one table, one row per request type of the three families, each row the same two decodes; the formatter spreads the long initializers. (was `WireContractTests.testEveryRequestCarriesItsFamilyVersionAndDecodesWithoutIt` before wave 7, now a parameterised test over the table) |
| `policy-core/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.export` | 57 | split planned | Convert, fold into the short form and report are stages shared with the other exporters (SRP-CORE-05, CC-CORE-06). |
| `app/Sources/OpenConnectionKit/Views/SecurityPane.swift` | `SecurityPane.body` | 57 | split planned | Editing, automation, privacy and verification, and remembered signatures are named sections: each becomes a view (CC-CFG-02). |
| `cli/Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands.logTraffic` | 87 | split planned | Ranking, totals and list-and-stream are three commands (SRP-CLI-03). (was 56 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent.chart` | 56 | one concept | One chart with its empty states; the formatter spreads the marks. |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.ruleGroup` | 88 | split planned | List renderer, plan and apply; the group toggle moves to PolicyCore (SRP-CLI-04). (was 55 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.remote` | 81 | one concept | One strict read of one value. (was 55 before the wave 1 formatting, same code) |
| `dns-resolver/Sources/DNSResolver/HTTP1Wire.swift` | `HTTP1DoHSession.parseHead` | 55 | one concept | One strict parse of one response head: the status line, then a switch over four header names. |
| `app/Tests/OpenConnectionKitTests/RealServiceIntegrationTests.swift` | `RealServiceIntegrationTests.storeAlertAndMonitorWorkAgainstTheRealService` | 89 | split planned | Three numbered scenarios become three tests. (was 54 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/ArgumentParsing.swift` | `ArgumentParser.parse` | 87 | split planned | The tokenizer stays whole; the positional arity check (lines 135-142) is extracted. (was 54 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/TrafficGeoIntegrationTests.swift` | `TrafficGeoIntegrationTests.summaryPerPlaceAndPerCountry` | 56 | one concept | One set of connections summarised two ways; the fixture is most of the lines. |
| `policy-core/Sources/PolicyCore/LSBackupDocument.swift` | `LSBackupRule.encode` | 53 | one concept | Mirrors the reader key by key. |
| `policy-core/Sources/PolicyCore/LSRulesCLI.swift` | `LSRulesCLI.execute` | 78 | split planned | A handler per command; the whole type moves to the `PolicyCLI` executable (SRP-CORE-06). (was 53 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.map` | 53 | one concept | One pipeline over one document. |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.updateRuleGroups` | 53 | split planned | new: choosing the lists (a pure filter), the schedule change and the update-and-report loop are three stages. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.empty` | 50 | one concept | One switch over the sidebar items choosing an empty-state message and its action; the texts are the model's. |
| `app/Sources/OpenConnectionKit/Views/GeneralPane.swift` | `GeneralPane.body` | 61 | one concept | One card of settings rows separated by dividers; its length is modifier arguments. |
| `app/Sources/OpenConnectionKit/Models/DestinationLog.swift` | `DestinationLog.splitRows` | 52 | one concept | One CSV state machine over quote, field and row. |
| `app/Sources/OpenConnectionKit/Views/MonitorPane.swift` | `MonitorPane.body` | 52 | one concept | One card of rows; the destinations card is already a property of its own. |
| `app/Sources/OpenConnectionKit/Views/NotificationsPane.swift` | `NotificationsPane.body` | 52 | split planned | Rule actions and other notifications are two named sections: each becomes a view (CC-CFG-02). |
| `app/Tests/OpenConnectionKitTests/RealServiceIntegrationTests.swift` | `RealServiceIntegrationTests.profilePushStatusAndCancelWorkAgainstTheRealService` | 52 | split planned | new: push and status endpoints, profile choice and cancel are three scenarios: one test each. |
| `app/Sources/OpenConnectionKit/Views/DNSLogView.swift` | `DNSLogView.body` | 101 | split planned | Header, columns and footer become subviews. (was 51 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/AdvancedPane.swift` | `AdvancedPane.body` | 88 | split planned | Named sections become views; the backup actions move to their controller. (was 51 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/DestinationLog.swift` | `DestinationLog.merge` | 51 | one concept | Folds one connection into its destination record; each block updates one field group of that record. |
| `traffic-stats/Sources/TrafficStats/PublicSuffixList.swift` | `PublicSuffixList.init` | 51 | split planned | A byte-level ASCII path and a `String` fallback parse the same list; one path remains (CC-MON-09). |
| `policy-service/Sources/PolicyService/TrafficStatsHub.swift` | `TrafficStatsHub.geoSummary` | 24 | one concept | Split done (SRP-SVC-09): paging stays in the hub, the grouping is the pure `GeoSummaryBuilder`. (was 51 before the split) |
| `app/Sources/OpenConnectionKit/Views/ControlCenterPane.swift` | `ControlCenterPane.body` | 51 | one concept | One card of pickers and toggles. |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.ordinaryRule` | 50 | one concept | One rule mapped from the document: a switch over the remote kinds, then process, direction and ports. |
| `traffic-stats/Sources/TrafficStats/JournalCodec.swift` | `HistoryOperation.encode` | 40 | one concept | One switch over the journal operation kinds; the tag comes from the one `JournalTag` table (OCP-MON-02), and `decode` mirrors it. (was 50 in `Snapshot.swift`) |
| `cli/Tests/OpenConnectionCLITests/SettingsCommandsTests.swift` | `SettingsCommandsTests.preferencesListReadWriteRemove` | 50 | one concept | One `preferences` command driven through its verbs against one store. |
| `policy-service/Tests/PolicyServiceTests/PinnedListenerIntegrationTests.swift` | `PinnedListenerIntegrationTests.anonymousXPCPinnedToActualCodeResolvesOwnedPrompt` | 50 | one concept | One end-to-end scenario: an anonymous pinned connection resolves an owned prompt. |
| `policy-service/Tests/PolicyServiceTests/DNSAttributionIntegrationTests.swift` | `DNSAttributionIntegrationTests.realProviderIPCRecordsDNSAndLaterFlowCarriesVerifiedName` | 50 | one concept | One end-to-end flow: DNS is recorded, then the flow carries the verified name. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.body` | 67 | one concept | Layout, sheets and dialogs of the list; importing and auto-approve went to the model. (was 86) |
| `dns-resolver/Sources/DNSResolver/HTTP1Wire.swift` | `HTTP1DoHSession.step` | 67 | one concept | A state-machine switch with one short case per framing phase. (was 49 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/StrictJSON.swift` | `Reader.string` | 49 | one concept | One JSON string unescaper: a loop over bytes with a switch over the escapes. |
| `app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift` | `SubscriptionsView.body` | 49 | one concept | One screen: header, intro, banners, the lists and the add sheet. |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView.replyPanel` | 71 | split planned | Pickers, token list and answer buttons become separate views. (was 48 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/CLI.swift` | `CLI.execute` | 72 | split planned | Connection resolution moves to `ConnectionOptions.resolve` (SRP-CLI-06). (was 48 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Profiles.swift` | `ConfigurationServiceIntegrationTests.networkChangesSwitchTheProfileAndAreSavedAndAnnounced` | 57 | split planned | Several behaviours in one body: one test each. |
| `filter-platform/DNSProxyCore/DNSProxyFlows.swift` | `DNSProxyEngine.runStream` | 48 | split planned | The per-frame task body leaves the read loop (CC-PLAT-02). (moved from `platform/` in wave 5, same code) |
| `subscription-updater/Sources/SubscriptionUpdater/Updater.swift` | `SubscriptionUpdater.parse` | 48 | split planned | A named result instead of the three-tuple, one function per list format and the kind guard written once (CC-SUB-07). |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `NewNetworkAlertCard.body` | 48 | one concept | One card: heading, a row per profile choice and a field to create a profile. |
| `app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift` | `WelcomeTourView.body` | 48 | one concept | One page switch with a short case per step, plus the navigation row. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests.changeProtectionCallsEncodePayloadsAndDecodeReplies` | 41 | one concept | One RPC group: each call's payload and reply asserted in turn. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Enforcement.swift` | `ConfigurationServiceIntegrationTests.otherUsersConnectionsAreHiddenUnlessAnAdministratorMayAndTheSettingIsOff` | 48 | one concept | One visibility scenario over administrator, standard user and the setting. |
| `filter-platform/DNSProxyCore/DNSProxyFlows.swift` | `DNSProxyEngine.runDatagram` | 47 | split planned | The per-datagram task body leaves the flow loop (CC-PLAT-02). (moved from `platform/` in wave 5, same code) |
| `traffic-stats/Tests/TrafficStatsTests/PersistentTrafficHistoryTests.swift` | `PersistentTrafficHistoryTests.corruptedTailIsDiscardedAndEarlierDataSurvives` | 45 | one concept | One corruption scenario per argument (garbage, truncation, bit flip, partial header): the damaged tail is dropped and earlier data survives. |
| `traffic-stats/Tests/TrafficStatsTests/HistoryOperationTests+Via.swift` | `HistoryOperationTests.oldFormatOpenBytesStillDecodeWithoutVia` | 41 | one concept | Two hand-assembled records of the earlier layout (tags 17 and 33) are decoded and re-encoded: one scenario. |
| `app/Sources/OpenConnectionKit/Views/DashboardView.swift` | `DashboardView.tile` | 44 | one concept | One widget tile with its edit-mode remove button and value. |
| `app/Sources/OpenConnectionKit/Views/MenuBarView.swift` | `MenuBarContent.body` | 51 | one concept | The panel shell: one switch over the pages, each case a short picker table; the pages themselves are MenuBarContent's own split. |
| `policy-service/Tests/PolicyServiceTests/ProcessLifecycleIntegrationTests.swift` | `ProcessLifecycleIntegrationTests.exitEventEndsAPromptThroughTheCoordinatorEvenWhenSecCodeSaysAlive` | 48 | one concept | One scenario: an exit event ends a prompt although `SecCode` says the program is alive. |
| `app/Sources/OpenConnectionKit/Models/DeepLink.swift` | `DeepLink.parse` | 50 | one concept | A single command table. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `GroupInspector.body` | 63 | one concept | A single form; the file I/O leaves under SRP-CFG-04. (was 45 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `ProfileInspector.body` | 72 | split planned | The networks section becomes a view shared with `NewProfileSheet`. (was 45 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.run` | 64 | split planned | Filter and limit parsing move out; the poll loop stays. (was 45 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/ServiceHarness.swift` | `ServiceHarness.make` | 71 | one concept | One assembler; its 20 parameters become an options value. (was 45 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceTests.swift` | `ConfigurationServiceTests` | 331 | one concept | One suite for the revisions, serialization and authorization of `ConfigurationService`; its tests share one fixture, and the authorization matrix is a table of 52 parameterised cases. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Enforcement.swift` | `ConfigurationServiceIntegrationTests` | 306 | one concept | One topic file of the suite: the settings the service enforces over real XPC, with the helpers they share. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+Prompts.swift` | `AgentEndpointIntegrationTests.replyRuleValidationLeavesPromptPendingAndOldRespondStillWorks` | 41 | one concept | One prompt: three refused rules leave it pending, then the bare reply and the old call answer it. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Enforcement.swift` | `ConfigurationServiceIntegrationTests.filterVerificationFlagsMismatchesBetweenReportsAndDecisions` | 54 | one concept | One table of cases; becomes a parameterised test. |
| `app/Sources/OpenConnectionKit/Models/Navigator.swift` | `Navigator.handle` | 45 | one concept | One switch over the deep-link actions; the monitor presets are its largest case (SRP-MDL-01). |
| `geo-lookup/Sources/GeoLookup/DBIPCSVReader.swift` | `DBIPCSVReader.parseCoordinate` | 45 | one concept | One fixed-point decimal parser: sign, whole part, fraction with rounding. (moved from `GeoDatabaseBuilder.swift` in wave 5, same code) |
| `traffic-stats/Sources/TrafficStats/Queries.swift` | `UserTrafficHistory.timeSeries` | 45 | one concept | One query: resolve the counter key, then fold each tier's buckets into step slots; the duplicated query surface is SRP-MON-08. |
| `traffic-stats/Sources/TrafficStats/JournalCodec.swift` | `HistoryOperation.decode` | 46 | one concept | The mirror of `encode`: one switch over the `JournalTag` table's operations, now with the report-state and open-with-detail forms. (was 45 in `Snapshot.swift`) |
| `app/Sources/OpenConnectionKit/Views/SubscriptionViews.swift` | `AddSubscriptionSheet.body` | 45 | one concept | One form: address, kind, schedule and review option. |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `SimulationView.body` | 45 | one concept | One screen: the synthetic connection, the run controls and the result list. |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.connect` | 44 | split planned | The supervision loop separates from building the client (SRP-MDL-06). |
| `geo-lookup/Sources/GeoLookup/GzipStream.swift` | `GzipStreamDecoder.process` | 62 | split planned | The body inflate loop and the trailer check are extracted; the state switch stays (SRP-GEO-03). (was 44 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Models/AlertRuleBuilder.swift` | `AlertRuleBuilder.rule` | 44 | one concept | One rule from one request and choice: process pattern, direction, a switch over the scopes, ports; it moves to PolicyCore as it is (SRP-MDL-04, CC-MDL-11). |
| `app/Sources/OpenConnectionKit/Models/MonitorFeed.swift` | `MonitorFeed.refresh` | 26 | one concept | Split done (SRP-MDL-02): one full fetch of five calls; `adopt` fills what the views read and `MonitorScreenModel` makes the lists. (was 44 before the split) |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSDashboardView.body` | 44 | one concept | One screen: header, cards and the log link; the allow-rule building leaves under SRP-ACT-08. |
| `app/Tests/OpenConnectionKitTests/AgentClientServiceIntegrationTests.swift` | `AgentClientServiceIntegrationTests.pinnedClientFetchesRespondsAndReadsHistory` | 49 | one concept | One real pinned channel exercised through fetch, respond and snapshot; the channel setup is the cost. |
| `cli/Tests/OpenConnectionCLITests/LogCommandsTests.swift` | `LogCommandsTests.logTrafficTotalsRangeFiltersAndPaging` | 44 | split planned | Totals, range filters and paging are three behaviours: one test each (TST-CLI-01). |
| `policy-core/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.aRoundTripWithTheExtensionKeysIsLossless` | 44 | one concept | One lossless round trip over one configuration. |
| `app/Sources/OpenConnectionKit/Models/RuleDraft.swift` | `RuleDraft.validate` | 58 | one concept | A straight sequence of field checks for one form. (was 43 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/TrafficStatsHubTests+Statistics.swift` | `TrafficStatsHubTests.decisionsAndReportsFeedPerUserStatisticsOnTheServiceClock` | 56 | one concept | One end-to-end flow on the service clock. (was 43 before the wave 1 formatting, same code) |
| `cli/Tests/OpenConnectionCLITests/DNSCommandsTests.swift` | `DNSCommandsTests.metricsViewShowsCardsAndStaleness` | 43 | one concept | One metrics view rendered fresh and stale. |
| `policy-core/Tests/PolicyCoreTests/LSBackupFakes.swift` | `LSBackupFixture.sampleConfiguration` | 43 | one concept | A fixture: one configuration built from literals. |
| `policy-core/Tests/PolicyCoreTests/LSBackupExporterTests.swift` | `LSBackupExporterTests.theExportOmitsRulesThatCannotBeStatedAndSaysWhy` | 46 | one concept | One table of rules the format cannot state, each omitted with a finding. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.remote` | 57 | one concept | One endpoint decision. (was 42 before the wave 1 formatting, same code) |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.rule` | 70 | one concept | One strict read of one rule. (was 42 before the wave 1 formatting, same code) |
| `policy-core/Tests/PolicyCoreTests/LSBackupImporterTests.swift` | `LSBackupImporterTests.aBackupWrittenFromTheSpecificationDecodesAndMapsToTheModel` | 60 | one concept | One specification document asserted whole. |
| `app/Sources/OpenConnectionKit/Models/Simulation.swift` | `SampleData.load` | 42 | one concept | A table of sample rules and groups built with one local helper; its length is data. |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSDashboardView.resolverCard` | 43 | one concept | One card of seven labelled facts. |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView.actionButtons` | 42 | one concept | Six buttons over one selection; the action text is the model's. |
| `app/Sources/OpenConnectionKit/Views/RulesView.swift` | `RulesContentView.ruleList` | 44 | one concept | One list with its rows; layout only. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests.newCallsEncodePayloadsAndDecodeReplies` | 42 | split planned | Five unrelated calls (cancel, active profile, traffic status, filter verification, subscription) under a round name: each joins the test of its RPC group (TST-MDL-01). |
| `policy-service/Tests/PolicyServiceTests/TrafficStatsHubTests+Statistics.swift` | `TrafficStatsHubTests.restoredOlderStatisticsAreReportedNotTrustedAndRecordingPauses` | 42 | one concept | One restore scenario: old statistics are reported, not trusted, and recording pauses. |
| `policy-service/Tests/PolicyServiceTests/ServiceTickerTests.swift` | `ServiceTickerTests.promptDeadlinesExpireOnTheServiceClockWithoutAnyRPC` | 42 | one concept | One timeline on the service clock. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `BlocklistInspector.body` | 71 | one concept | One form of five sections. (was 41 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `NewProfileSheet.body` | 50 | split planned | Its network list duplicates `ProfileInspector`'s and becomes the shared view. (was 41 before the wave 1 formatting, same code) |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.body` | 47 | one concept | Lays out the columns and hands each change to `MonitorListState`, `ChartWindow` or the screen model. (was 75) |
| `app/Sources/OpenConnectionKit/Views/AlertPane.swift` | `AlertPane.body` | 58 | one concept | One pane of twelve rows; its length is line width and a table (OCP-CFG-01). (was 41 before the wave 1 formatting, same code) |
| `policy-core/Tests/PolicyCoreTests/LSBackupExporterTests.swift` | `LSBackupExporterTests.theWriterFollowsTheFormatOfTheSpecification` | 60 | one concept | One specification document asserted whole. |
| `traffic-stats/Sources/TrafficStats/PublicSuffixList.swift` | `Punycode.encode` | 58 | one concept | RFC 3492 is one straight algorithm. (was 41 before the wave 1 formatting, same code) |
| `traffic-stats/Tests/TrafficStatsTests/TrafficHistoryIntegrationTests.swift` | `TrafficHistoryIntegrationTests.oneMillionSyntheticEventsConserveTheirBytesAndStayBounded` | 66 | one concept | Split done (TST-MON-03): the 50,000-event conservation test stays in the default run and this one-million run is tagged `.integration`. The function builds the seeded stream, feeds it and checks the totals: one scenario. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests.swift` | `ConfigurationServiceIntegrationTests.configurationReadWriteRevisionsAndValidation` | 72 | split planned | Several behaviours in one body: one test each. (was 41 before the wave 1 formatting, same code) |
| `policy-service/Tests/PolicyServiceTests/TrafficControlsTests+BlockAll.swift` | `TrafficControlsTests.blockAllExemptions` | 77 | one concept | One table of exemptions; becomes a parameterised test. (was 41 before the wave 1 formatting, same code) |
| `subscription-updater/Sources/SubscriptionUpdater/Lists.swift` | `AdblockListParser.parse` | 54 | split planned | The exception rule becomes a named `applyExceptions`; the length drops as a consequence (CC-SUB-08). (was 41 before the wave 1 formatting, same code) |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.metricsText` | 41 | one concept | One text layout of the metrics: a line per group of counters. |
| `cli/Sources/OpenConnectionCLI/OtherCommands.swift` | `OtherCommands.debug` | 41 | one concept | One command: validate the flags, resolve the categories, apply one of four modes. |
| `subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift` | `HTTPSFetcher.fetch` | 41 | one concept | One bounded HTTPS request: a locked-down session, the request, the status mapping. |
| `app/Sources/OpenConnectionKit/Views/BackupViews.swift` | `BackupWizardView.review` | 42 | one concept | One wizard step: the preview of what a restore carries, with its warnings. |
| `app/Sources/OpenConnectionKit/Views/DNSPane.swift` | `ResolverEditor.body` | 41 | one concept | One form for one resolver. |
| `app/Tests/OpenConnectionKitTests/ConfigurationBackendFakes.swift` | `FakeBackend.apply` | 41 | one concept | The fake's switch over operations; the fake is a test double in its own file (TST-MDL-05). |
| `policy-service/Tests/PolicyServiceTests/CodeRequirementStoreTests.swift` | `CodeRequirementStoreTests.storedRequirementsPersistEncryptedAndSurviveARestartAndReKey` | 41 | one concept | One store lifecycle: persist encrypted, restart, re-key. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+Prompts.swift` | `AgentEndpointIntegrationTests.lifetimeTokensComeFromTheServiceAndOnceIsNotStored` | 41 | one concept | One lifetime-token path: minted by the service, `once` never stored. |
| `policy-service/Tests/PolicyServiceTests/DNSTelemetryHubTests.swift` | `DNSTelemetryHubTests.filters` | 41 | one concept | One table of filter cases over one set of records. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+Subscriptions.swift` | `AgentEndpointIntegrationTests.subscriptionRPCsReachTheHostManagerAndAreWritesForAdministrators` | 41 | split planned | new: routing to the host manager and administrator-only writes are two behaviours: one test each. |
| `policy-core/Tests/PolicyCoreTests/GoldenConfiguration.swift` | `GoldenConfiguration.make` | 75 | one concept | new in wave 2: the one fixed configuration behind the golden files, which sets every rule-model property at least once. |
| `policy-service/Tests/PolicyServiceTests/ProcessLifecycleIntegrationTests.swift` | `ProcessLifecycleIntegrationTests.batchLimitsOnTheListener` | 53 | split planned | new in wave 2: the nested `send` helper (one reply from either the proxy or its error handler) moves to test support, leaving the four limit checks. |
| `policy-service/Tests/PolicyServiceTests/PolicyCoordinatorTests+Verdict.swift` | `PolicyCoordinatorTests.theFourVerdictPathsOverTheSameInputs` | 47 | one concept | new in wave 2: one table of inputs run through the four verdict paths (SRP-SVC-02), with each difference commented. |
| `policy-service/Tests/PolicyServiceTests/PolicyCoordinatorTests+Verdict.swift` | `PolicyCoordinatorTests.serviceDenyReasons` | 43 | one concept | new in wave 2: one table of the service's deny reasons. |
| `policy-core/Tests/PolicyCoreTests/DNSBlockMatcherTests+EngineParity.swift` | `DNSBlockMatcherTests.overGeneratedPoliciesTheMatcherNeverBlocksWhatTheEngineAllows` | 42 | one concept | new in wave 2: one generated-policy loop comparing the matcher with the engine (TST-CORE-01). |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `AppSettings` | 308 | split planned | new with the defect fixes: the defaulting decoders of the sections grew it; each section type moves to its own file. |
| `traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift` | `PersistentTrafficHistory` | 336 | split planned | new with the defect fixes: journal repair and compaction recovery go with the journal, behind the file port of wave 3 (SRP-MON-06). (was 305 before `recordReport`, 317 before the batched `record` and `importLegacy`) |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.start` | 61 | split planned | new with the defect fixes: option parsing (the code-hash check) leaves for a pure function, the connection setup stays. |
| `policy-service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService` | 324 | one concept | new with the clean-up of ended rules: one actor owns every change of the stored configuration, so all of them pass one revision check; what to change is decided by the pure `ConfigurationEdits`. |
| `policy-service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator` | 302 | one concept | new with the aliases of `explain`: one actor owns the policy in force and the waiting flows, so a policy change and the answers it ends are one step; the rules for flows, endings, name blocking and observed aliases are types of their own (`FlowLedger`, `FlowEndings`, `DNSBlockMatcher`, `ObservedAliases`). |
| `cli/Tests/OpenConnectionCLITests/LogCommandsTests.swift` | `LogCommandsTests.geoSummaryPrintsPlacesAndSendsItsQuery` | 49 | one concept | new with the defect fixes: one command, its output and the query it sends. |
| `policy-core/Sources/PolicyCore/DNSBlockMatcher.swift` | `DNSBlockMatcher.decision` | 47 | one concept | new with the defect fixes: one ranking walk that mirrors the engine's, so both credit the same rule (BUG-CORE-02). |
| `app-updater/Sources/OpenConnectionUpdater/Unarchive.swift` | `DittoUnarchiver.run` | 45 | one concept | One bounded child-process run: log file, launch, a poll loop for the deadline and the unpacked size, then the exit check. (grew with the injected file system and clock) |
| `ports/Sources/PortsTestSupport/Contracts.swift` | `FileSystemContract.verify` | 75 | one concept | One contract: each clause is one operation and the property it must keep, in the order a store uses them (wave 3 added the copy clause). |
| `traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift` | `PersistentTrafficHistory.init` | 101 | split planned | new in wave 3 (the report did not see it whole before): the one recovery sequence, now with the injected file system and journal port. Load snapshot, replay journal and the rollback check become three functions of a recovery type (SRP-MON-01). |
| `policy-service/Tests/PolicyServiceTests/HistoryParityTests.swift` | `HistoryParityTests.twoDayScenarioAnswersAsRecorded` | 46 | one concept | new in wave 5 item 5: one scripted two-day scenario whose checkpoints pin both history stores' answers; its steps are the scenario. |
| `filter-platform/XPCDecisionBridge.swift` | `(file)` | 452 | split planned | new in wave 4: the bridge and the 10-line extension entry point; the `filterAvailability` exchange leaves with the generic pinned channel (DIP-PLAT-02), which brings the file under 400. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+Subscriptions.swift` | `DaemonRuntimeIntegrationTests.listIsManagedThroughTheHostWithTheRealScheduler` | 80 | one concept | One end-to-end scenario over real XPC: add, update, fail, reschedule, disable, remove. (wave 7: waits for the scheduler's own pass before the explicit update) |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+NetworkDiscovery.swift` | `DaemonRuntimeIntegrationTests.networkChangesSwitchTheProfileAndAreSavedAndPushedToAgents` | 52 | one concept | One scenario from the path report to the agent push, and the restart that restores it. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+DNSTelemetry.swift` | `DaemonRuntimeIntegrationTests.dnsTelemetryFlowsFromTheProviderRoleToTheAgentsThroughTheHost` | 49 | one concept | One end-to-end flow from the provider role through the host to an agent. |
| `daemon-host/Tests/DaemonHostTests/HostIntegrationTests.swift` | `HostIntegrationTests.listsRunOnTheirScheduleAndReachTheLivePolicyThroughTheConfigurationStore` | 85 | one concept | One end-to-end timeline over the live host: the lists' schedule, the download, and the policy the store ends with. (seen by `size-report.py` since wave 7, which no longer loses a function that follows a protocol requirement) |
| `daemon-host/Tests/DaemonHostTests/GeoUpdateSchedulerTests.swift` | `GeoUpdateSchedulerTests.schedulerChecksAfterTheStartDelayInstallsAndNotifies` | 44 | one concept | One timer-driven timeline. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+Statistics.swift` | `DaemonRuntimeIntegrationTests.restoredOlderStatisticsAreSurfacedInTheHostStatusAndTheHostKeepsRunning` | 41 | one concept | One restore scenario read through the host status. |
| `app/Sources/OpenConnectionKit/Views/MonitorInspectors.swift` | `MonitorRowInspector.body` | 62 | one concept | One inspector: its header and the sections of one row, in order; what they show comes from `MonitorRowFacts`. |
| `app/Sources/OpenConnectionKit/Views/MonitorLogPane.swift` | `MonitorLogPane.body` | 44 | one concept | One log table with its section header, row actions and overlays. |
| `app/Sources/OpenConnectionKit/Views/MainWindowView.swift` | `MainWindowView.sidebar` | 43 | one concept | One sidebar list of sections and rows; its length is the tokens in the modifier arguments. |
| `app/Sources/OpenConnectionKit/Models/AppGraph.swift` | `AppGraph.init` | 41 | one concept | The composition root: one line per part, in the order they depend on each other. |
| `cli/Tests/OpenConnectionCLITests/CLIFakes.swift` | `(file)` | 402 | one concept | The one scripted service behind the command tests and the environment around it: per call, what it answers and what it was sent. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `(file)` | 419 | one concept | What the client accepts and refuses from a service, over real XPC: one short test per rule. |
| `cli/Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands` | 303 | split planned | Leaves with `logTraffic`: ranking, totals and list-and-stream are three commands (SRP-CLI-03). |
| `policy-wire/Sources/AgentClient/AgentClient.swift` | `AgentClient` | 302 | one concept | One connection to the service: one short method per call, and the check of what comes back. |
| `policy-service/Sources/PolicyService/DNSTelemetry.swift` | `DNSTelemetryHub.query` | 41 | one concept | One walk over the ring under the lock: one line per filter, then the page and what was missed. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+SystemAccounts.swift` | `AgentEndpointIntegrationTests.seen` | 41 | one concept | Asks every call that shows connections once and sums each answer up; no behaviour of its own. |
| `policy-wire/Sources/PolicyWire/ConfigurationWire.swift` | `(file)` | 402 | split planned | The statistics rows and queries leave for a file of their own, as the destination and geo ones did; the rest is the configuration. |
