# Size reviews

The register of design reviews that sizes trigger (rules FR-11 and FR-41 of [rule-status.md](rule-status.md)). `deployment/size-report.py` reads the table
below.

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

## How to read the register

A row is either `one concept`, kept whole with the reason, or `split planned`, with where the parts would go. Several items under the thresholds could
also be split for responsibility; they have no row because the report does not list them. The report reads braces and keywords, not syntax: a declaration it
cannot place stays unmeasured.

## Register

| File | Declaration | Lines | Verdict | Reason |
|---|---|---:|---|---|
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `(file)` | 620 | split planned | The window shell, the chart panel and the row building blocks. List state, chart window, inspectors and log have left; the row views, the chart and the icon source get files of their own; `DemoHistory` should leave production code. It stays large until then because nothing in it decides anything any more. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests` | 344 | one concept | One suite pinning `AgentClient` against an in-process XPC endpoint; its length is 12 tests that share `HoldingEndpoint` (now in `AgentClientTransportFakes.swift`). The gate test left for `ReplyGateTests` and the configuration test for `AgentServiceConfigurationTests`. |
| `app/Sources/OpenConnectionKit/Models/RuleStore.swift` | `(file)` | 99 | one concept | Split done: `RuleRepository` holds the rules and their edits, `ConfigurationMirror` the service link, `SettingsStore` the settings. This file builds the three and forwards for the older models that take a `RuleStore`; views read the parts. |
| `filter-platform/Tests/FilterPlatformTests/FilterDataProviderTests+NoDecision.swift` | `FilterDataProviderTests.outcome` | 51 | one concept | The ten rows of the fail-mode table (F01 to F12) as one switch, so each row is a named case of one parameterised test. |
| `filter-platform/Tests/FilterPlatformTests/XPCDecisionBridgeIntegrationTests+FailOpen.swift` | `XPCDecisionBridgeIntegrationTests` | 301 | one concept | The bridge's decision tables (F05, F07, F08) as enums of named cases, and the tests of its other no-decision cases. |
| `filter-platform/Tests/FilterPlatformTests/XPCDNSObservationSinkIntegrationTests+Blocking.swift` | `XPCDNSObservationSinkIntegrationTests.gateAsksTheRealServiceOverTheCodePinnedChannel` | 45 | one concept | One scenario over a real code-pinned channel. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `(file)` | 695 | split planned | `MyLocation` to Models, `GeoArc` and framing to `MapFraming`, the search sheet and the places list to files of their own. |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `(file)` | 488 | one concept | One document-to-configuration mapper; its stages split inside the type, not across files. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `(file)` | 482 | one concept | One tolerant reader of one format; its length is the key tables. |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `(file)` | 734 | split planned | The DNS settings types (about 200 lines) are a second concept and move to a module the app and the filter share. |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `(file)` | 469 | split planned | The strict `.lsrules` reader (`LSRulesParser`) and the document-to-rule mapper (`LSRulesImporter`) are two concepts; new: the parser gets its own file. |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `(file)` | 589 | split planned | The card with its identity panels apart from the general, new-network and queue views and `ProcessIcon`. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `(file)` | 635 | split planned | One file per aggregate (group, blocklist, profile) with its sheet. |
| `app/Sources/OpenConnectionKit/Models/Services.swift` | `(file)` | 402 | split planned | Ports for prompts, history, configuration, traffic, DNS test, subscription fetch and system-extension activation, plus `AlertRequest` and four text tables: one file per port. |
| `filter-platform/XPCDecisionBridge.swift` | `XPCDecisionBridge` | 523 | one concept | One role, the filter's decisions: the decision, report and connection machines share one queue and one phase enum; only the generic pinned channel leaves. |
| `policy-service/Sources/PolicyService/TrafficStatsHub.swift` | `TrafficStatsHub` | 218 | one concept | Split done: recording, its order and the recording switch are `TrafficRecorder`, the mapping of queries and the merge with the live store `TrafficQueryMapping`, the `history` reply `HistorySnapshotProjection` and the map's grouping `GeoSummaryBuilder`; integrity, composition and per-user scoping stay. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader` | 481 | one concept | One tolerant reader of one format; its length is the 59 keys of that format. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView` | 525 | one concept | After the extractions it is the map screen alone, and `fit()` calls `MapFraming`. |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertCoordinator` | 132 | one concept | Split done: the order of the jobs and the status line; views read the jobs themselves. |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView` | 318 | one concept | Split done: the filter, the statuses and the actions are `DestinationsScreenState` and `DestinationsScreenModel`; this is one table, its inspector and its toolbar. |
| `deployment/Sources/DeploymentController.swift` | `(file)` | 402 | split planned | The file is its one type: see the row of `DeploymentController`. The uninstall that asks for no password without need took it over the limit. |
| `deployment/Sources/DeploymentController.swift` | `DeploymentController` | 337 | split planned | The plain failure texts and the login item took it over again. A change moved the platform calls behind ports (`DeploymentPorts.swift`, `DeploymentPlatform.swift`). Still four components and 22 stored properties (the platform managers and the property-lookup list went to the adapters, five ports came in): a pending-request registry and one small controller per component. |
| `policy-core/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter` | 315 | one concept | One configuration-to-document mapper. |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter` | 476 | one concept | One document-to-configuration mapper. |
| `traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory` | 276 | one concept | Split done: `KeyTable` and `TierBuckets` are value types that carry the key bound, the capped roll-up and the sweep's choice of names; the destination table, hiding and the name sweep have files of their own. Rows, ledgers and ingestion stay, because `hide` undoes exactly what ingestion added. |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands` | 301 | split planned | The backup file format, format detection and the restore decisions leave the two commands. |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.map` | 213 | split planned | One function per commented stage, shared with the `.lsrules` stages. |
| `policy-core/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.convert` | 148 | split planned | Shares its stages with `LSRulesExporter.convert`. |
| `policy-core/Sources/PolicyCore/LSBackupImporter.swift` | `LSBackupImporter.run` | 147 | split planned | Groups, profiles and triggers, rules, blocklist downgrade and disabled entries are stages. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.rule` | 148 | one concept | Straight one-key reads; a cursor value would shorten it, a split would not help. |
| `traffic-stats/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.decodeSnapshot` | 38 | one concept | Split done: each section's writer and reader sit side by side in `SnapshotSections.swift` or with their type; this reads the sections in order. |
| `filter-platform/DNSProxyCore/DNSProxySettings.swift` | `DNSProxySettings.init` | 85 | split planned | Four independent sections (source, limits, exceptions, profiles), or none once the settings are a `Codable` document. |
| `policy-core/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.convert` | 118 | split planned | The same shared stages as `LSBackupExporter.convert`. |
| `policy-service/Tests/PolicyServiceTests/ApplicationIdentityGuardIntegrationTests.swift` | `ApplicationIdentityGuardIntegrationTests.ruleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt` | 92 | split planned | Several behaviours in one body: one test each. |
| `policy-core/Sources/PolicyCore/DNSHostnameCache.swift` | `DNSHostnameCache.observeResponse` | 96 | split planned | A pure `DNSAnswerInterpreter`; the cache keeps match, store and evict. |
| `policy-core/Sources/PolicyCore/LSBackupExporter.swift` | `LSBackupExporter.run` | 123 | split planned | Groups, profiles, policy level and rules are stages. |
| `traffic-stats/Sources/TrafficStats/Snapshot.swift` | `UserTrafficHistory.encodeSnapshot` | 21 | one concept | Split done: writes the sections in order. |
| `app/Sources/OpenConnectionKit/Views/RuleEditorView.swift` | `RuleEditorView.body` | 86 | split planned | Named sections become views. |
| `policy-service/Tests/PolicyServiceTests/ProviderEndpointIntegrationTests.swift` | `ProviderEndpointIntegrationTests.realProviderIdentityAgentResponseAndConnectionOwnership` | 97 | split planned | Several behaviours in one body: one test each. |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.toolbarContent` | 50 | one concept | The window's toolbar: four pickers and five toggles; the formatter spreads their arguments. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.document` | 95 | one concept | The top-level key table. |
| `filter-platform/DNSProxyCore/DNSQueryHandler.swift` | `DNSQueryHandler.process` | 117 | split planned | Validate, block, forward and deliver are already separate stages and become functions. |
| `app/Sources/OpenConnectionKit/Views/DNSPane.swift` | `DNSPane.body` | 109 | split planned | Named sections become views. |
| `policy-service/Tests/PolicyServiceTests/ServiceChangeHubIntegrationTests.swift` | `ServiceChangeHubIntegrationTests.changesArePushedToTheSubscribedConnectionAndCoalesced` | 73 | split planned | Several behaviours in one body: one test each. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests.dnsAndGeoCallsEncodePayloadsDecodeRepliesAndReceivePushes` | 59 | split planned | DNS calls, geo calls and push delivery are three behaviours: one test each. |
| `traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory.applyEvent` | 16 | one concept | Split done: `isValid`, then one function per event kind (`openConnection`, `recordData`, `recordHiddenData`, `closeConnection`). |
| `app/Sources/OpenConnectionKit/Views/ToolViews.swift` | `ActivationView.body` | 73 | one concept | One screen: a status header, a row per component, the actions and a log; two dialogs ride on it. |
| `dns-resolver/Sources/DNSResolver/FailoverResolver.swift` | `FailoverResolver.resolveWithinBudget` | 61 | one concept | One hedged request: primary first, secondary after the delay or on failure, first valid answer wins; the task-group state is the algorithm. |
| `cli/Tests/OpenConnectionCLITests/ClientServiceIntegrationTests.swift` | `ClientServiceIntegrationTests.commandsAgainstTheRealService` | 61 | split planned | new: settings, rule groups, profiles and backup are four command families: one test each. |
| `app/Sources/OpenConnectionKit/Views/GeoMapView.swift` | `GeoMapView.mapContent` | 60 | one concept | One `Map` content builder with its layers in drawing order (grid, arcs, pins, pills); geometry already leaves separately. |
| `app/Sources/OpenConnectionKit/Views/ProfilesPane.swift` | `ProfilesPane.body` | 49 | one concept | Split done: the network question, the remembered networks and the status are views of their own; what is left is the settings. |
| `policy-service/Tests/PolicyServiceTests/DNSTelemetryHubIntegrationTests.swift` | `DNSTelemetryHubIntegrationTests.providerToAgentOverRealXPCWithPushAndQueries` | 89 | split planned | Several behaviours in one body: one test each. |
| `policy-service/Tests/PolicyServiceTests/TrafficStatsHubIntegrationTests.swift` | `TrafficStatsHubIntegrationTests.providerReportsAndDecisionsReachStatisticsOverRealXPC` | 83 | one concept | One end-to-end flow over real XPC. |
| `app/Sources/OpenConnectionKit/Views/AlertViews.swift` | `AlertCardView.servicePanel` | 62 | one concept | One table: stored against current identity for each subject, one row per fact. |
| `cli/Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands.restore` | 58 | split planned | The settings merge becomes a pure `RestorePlan`; the rest is a short sequence. |
| `app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift` | `AlertCoordinator.submit` | 16 | one concept | Split done: `AlertAnswering.send` builds the rule, answers and composes the text; an `AlertAnswer` says who answered. |
| `policy-wire/Tests/PolicyWireTests/WireVersionTests.swift` | `WireVersionTests.requests` | 57 | one concept | new: one table, one row per request type of the three families, each row the same two decodes; the formatter spreads the long initializers. (was `WireContractTests.requestCarriesItsFamilyVersionAndDecodesWithoutIt` once, now a parameterised test over the table) |
| `policy-core/Sources/PolicyCore/LSRulesExporter.swift` | `LSRulesExporter.export` | 57 | split planned | Convert, fold into the short form and report are stages shared with the other exporters. |
| `app/Sources/OpenConnectionKit/Views/SecurityPane.swift` | `SecurityPane.body` | 57 | split planned | Editing, automation, privacy and verification, and remembered signatures are named sections: each becomes a view. |
| `cli/Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands.logTraffic` | 87 | split planned | Ranking, totals and list-and-stream are three commands. |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.ruleGroup` | 88 | split planned | List renderer, plan and apply; the group toggle moves to PolicyCore. |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.remote` | 81 | one concept | One strict read of one value. |
| `dns-resolver/Sources/DNSResolver/HTTP1Wire.swift` | `HTTP1DoHSession.parseHead` | 55 | one concept | One strict parse of one response head: the status line, then a switch over four header names. |
| `app/Tests/OpenConnectionKitTests/RealServiceIntegrationTests.swift` | `RealServiceIntegrationTests.storeAlertAndMonitorWorkAgainstTheRealService` | 89 | split planned | Three numbered scenarios become three tests. |
| `cli/Sources/OpenConnectionCLI/ArgumentParsing.swift` | `ArgumentParser.parse` | 87 | split planned | The tokenizer stays whole; the positional arity check (lines 135-142) is extracted. |
| `policy-service/Tests/PolicyServiceTests/TrafficGeoIntegrationTests.swift` | `TrafficGeoIntegrationTests.summaryPerPlaceAndPerCountry` | 56 | one concept | One set of connections summarised two ways; the fixture is most of the lines. |
| `policy-core/Sources/PolicyCore/LSBackupDocument.swift` | `LSBackupRule.encode` | 53 | one concept | Mirrors the reader key by key. |
| `policy-core/Sources/PolicyCore/LSRulesCLI.swift` | `LSRulesCLI.execute` | 78 | split planned | A handler per command; the whole type moves to the `PolicyCLI` executable. |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.map` | 53 | one concept | One pipeline over one document. |
| `cli/Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.updateRuleGroups` | 53 | split planned | new: choosing the lists (a pure filter), the schedule change and the update-and-report loop are three stages. |
| `app/Tests/OpenConnectionKitTests/RealServiceIntegrationTests.swift` | `RealServiceIntegrationTests.profilePushStatusAndCancelWorkAgainstTheRealService` | 52 | split planned | new: push and status endpoints, profile choice and cancel are three scenarios: one test each. |
| `app/Sources/OpenConnectionKit/Views/AdvancedPane.swift` | `AdvancedPane.body` | 98 | split planned | Named sections become views; the backup actions move to their controller. |
| `traffic-stats/Sources/TrafficStats/PublicSuffixList.swift` | `PublicSuffixList.init` | 51 | split planned | A byte-level ASCII path and a `String` fallback parse the same list; one path remains. |
| `policy-service/Sources/PolicyService/TrafficStatsHub.swift` | `TrafficStatsHub.geoSummary` | 24 | one concept | Split done: paging stays in the hub, the grouping is the pure `GeoSummaryBuilder`. |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesImporter.ordinaryRule` | 50 | one concept | One rule mapped from the document: a switch over the remote kinds, then process, direction and ports. |
| `traffic-stats/Sources/TrafficStats/JournalCodec.swift` | `HistoryOperation.encode` | 40 | one concept | One switch over the journal operation kinds; the tag comes from the one `JournalTag` table, and `decode` mirrors it. |
| `cli/Tests/OpenConnectionCLITests/SettingsCommandsTests.swift` | `SettingsCommandsTests.preferencesListReadWriteRemove` | 50 | one concept | One `preferences` command driven through its verbs against one store. |
| `policy-service/Tests/PolicyServiceTests/PinnedListenerIntegrationTests.swift` | `PinnedListenerIntegrationTests.anonymousXPCPinnedToActualCodeResolvesOwnedPrompt` | 50 | one concept | One end-to-end scenario: an anonymous pinned connection resolves an owned prompt. |
| `policy-service/Tests/PolicyServiceTests/DNSAttributionIntegrationTests.swift` | `DNSAttributionIntegrationTests.realProviderIPCRecordsDNSAndLaterFlowCarriesVerifiedName` | 50 | one concept | One end-to-end flow: DNS is recorded, then the flow carries the verified name. |
| `dns-resolver/Sources/DNSResolver/HTTP1Wire.swift` | `HTTP1DoHSession.step` | 67 | one concept | A state-machine switch with one short case per framing phase. |
| `policy-core/Sources/PolicyCore/StrictJSON.swift` | `Reader.string` | 49 | one concept | One JSON string unescaper: a loop over bytes with a switch over the escapes. |
| `cli/Sources/OpenConnectionCLI/CLI.swift` | `CLI.execute` | 72 | split planned | Connection resolution moves to `ConnectionOptions.resolve`. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Profiles.swift` | `ConfigurationServiceIntegrationTests.networkChangesSwitchTheProfileAndAreSavedAndAnnounced` | 57 | split planned | Several behaviours in one body: one test each. |
| `filter-platform/DNSProxyCore/DNSProxyFlows.swift` | `DNSProxyEngine.runStream` | 48 | split planned | The per-frame task body leaves the read loop. |
| `subscription-updater/Sources/SubscriptionUpdater/Updater.swift` | `SubscriptionUpdater.parse` | 48 | split planned | A named result instead of the three-tuple, one function per list format and the kind guard written once. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests.changeProtectionCallsEncodePayloadsAndDecodeReplies` | 41 | one concept | One RPC group: each call's payload and reply asserted in turn. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Enforcement.swift` | `ConfigurationServiceIntegrationTests.otherUsersConnectionsAreHiddenUnlessAnAdministratorMayAndTheSettingIsOff` | 48 | one concept | One visibility scenario over administrator, standard user and the setting. |
| `filter-platform/DNSProxyCore/DNSProxyFlows.swift` | `DNSProxyEngine.runDatagram` | 47 | split planned | The per-datagram task body leaves the flow loop. |
| `traffic-stats/Tests/TrafficStatsTests/PersistentTrafficHistoryTests.swift` | `PersistentTrafficHistoryTests.corruptedTailIsDiscardedAndEarlierDataSurvives` | 45 | one concept | One corruption scenario per argument (garbage, truncation, bit flip, partial header): the damaged tail is dropped and earlier data survives. |
| `traffic-stats/Tests/TrafficStatsTests/HistoryOperationTests+Via.swift` | `HistoryOperationTests.oldFormatOpenBytesStillDecodeWithoutVia` | 41 | one concept | Two hand-assembled records of the earlier layout (tags 17 and 33) are decoded and re-encoded: one scenario. |
| `policy-service/Tests/PolicyServiceTests/ProcessLifecycleIntegrationTests.swift` | `ProcessLifecycleIntegrationTests.exitEventEndsAPromptThroughTheCoordinatorEvenWhenSecCodeSaysAlive` | 48 | one concept | One scenario: an exit event ends a prompt although `SecCode` says the program is alive. |
| `app/Sources/OpenConnectionKit/Models/DeepLink.swift` | `DeepLink.parse` | 50 | one concept | A single command table. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `GroupInspector.body` | 63 | one concept | A single form; the file I/O leaves separately. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `ProfileInspector.body` | 72 | split planned | The networks section becomes a view shared with `NewProfileSheet`. |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.run` | 64 | split planned | Filter and limit parsing move out; the poll loop stays. |
| `policy-service/Tests/PolicyServiceTests/ServiceHarness.swift` | `ServiceHarness.make` | 71 | one concept | One assembler; its 20 parameters become an options value. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceTests.swift` | `ConfigurationServiceTests` | 331 | one concept | One suite for the revisions, serialization and authorization of `ConfigurationService`; its tests share one fixture, and the authorization matrix is a table of 52 parameterised cases. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Enforcement.swift` | `ConfigurationServiceIntegrationTests` | 306 | one concept | One topic file of the suite: the settings the service enforces over real XPC, with the helpers they share. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+Prompts.swift` | `AgentEndpointIntegrationTests.replyRuleValidationLeavesPromptPendingAndOldRespondStillWorks` | 41 | one concept | One prompt: three refused rules leave it pending, then the bare reply and the old call answer it. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests+Enforcement.swift` | `ConfigurationServiceIntegrationTests.filterVerificationFlagsMismatchesBetweenReportsAndDecisions` | 54 | one concept | One table of cases; becomes a parameterised test. |
| `app/Sources/OpenConnectionKit/Models/Navigator.swift` | `Navigator.handle` | 45 | one concept | One switch over the deep-link actions; the monitor presets are its largest case. |
| `geo-lookup/Sources/GeoLookup/DBIPCSVReader.swift` | `DBIPCSVReader.parseCoordinate` | 45 | one concept | One fixed-point decimal parser: sign, whole part, fraction with rounding. |
| `traffic-stats/Sources/TrafficStats/Queries.swift` | `UserTrafficHistory.timeSeries` | 45 | one concept | One query: resolve the counter key, then fold each tier's buckets into step slots. |
| `traffic-stats/Sources/TrafficStats/JournalCodec.swift` | `HistoryOperation.decode` | 46 | one concept | The mirror of `encode`: one switch over the `JournalTag` table's operations, now with the report-state and open-with-detail forms. |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.connect` | 44 | split planned | The supervision loop separates from building the client. |
| `geo-lookup/Sources/GeoLookup/GzipStream.swift` | `GzipStreamDecoder.process` | 62 | split planned | The body inflate loop and the trailer check are extracted; the state switch stays. |
| `app/Sources/OpenConnectionKit/Models/AlertRuleBuilder.swift` | `AlertRuleBuilder.rule` | 44 | one concept | One rule from one request and choice: process pattern, direction, a switch over the scopes, ports; it moves to PolicyCore as it is. |
| `app/Sources/OpenConnectionKit/Models/MonitorFeed.swift` | `MonitorFeed.refresh` | 26 | one concept | Split done: one full fetch of five calls; `adopt` fills what the views read and `MonitorScreenModel` makes the lists. |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSDashboardView.body` | 44 | one concept | One screen: header, cards and the log link; the allow-rule building leaves separately. |
| `app/Tests/OpenConnectionKitTests/AgentClientServiceIntegrationTests.swift` | `AgentClientServiceIntegrationTests.pinnedClientFetchesRespondsAndReadsHistory` | 49 | one concept | One real pinned channel exercised through fetch, respond and snapshot; the channel setup is the cost. |
| `cli/Tests/OpenConnectionCLITests/LogCommandsTests.swift` | `LogCommandsTests.logTrafficTotalsRangeFiltersAndPaging` | 44 | split planned | Totals, range filters and paging are three behaviours: one test each. |
| `policy-core/Tests/PolicyCoreTests/LSBackupTests.swift` | `LSBackupTests.aRoundTripWithTheExtensionKeysIsLossless` | 44 | one concept | One lossless round trip over one configuration. |
| `app/Sources/OpenConnectionKit/Models/RuleDraft.swift` | `RuleDraft.validate` | 58 | one concept | A straight sequence of field checks for one form. |
| `policy-service/Tests/PolicyServiceTests/TrafficStatsHubTests+Statistics.swift` | `TrafficStatsHubTests.decisionsAndReportsFeedPerUserStatisticsOnTheServiceClock` | 56 | one concept | One end-to-end flow on the service clock. |
| `cli/Tests/OpenConnectionCLITests/DNSCommandsTests.swift` | `DNSCommandsTests.metricsViewShowsCardsAndStaleness` | 43 | one concept | One metrics view rendered fresh and stale. |
| `policy-core/Tests/PolicyCoreTests/LSBackupFakes.swift` | `LSBackupFixture.sampleConfiguration` | 43 | one concept | A fixture: one configuration built from literals. |
| `policy-core/Tests/PolicyCoreTests/LSBackupExporterTests.swift` | `LSBackupExporterTests.theExportOmitsRulesThatCannotBeStatedAndSaysWhy` | 46 | one concept | One table of rules the format cannot state, each omitted with a finding. |
| `policy-core/Sources/PolicyCore/LSBackupReader.swift` | `LSBackupReader.remote` | 57 | one concept | One endpoint decision. |
| `policy-core/Sources/PolicyCore/LSRulesImporter.swift` | `LSRulesParser.rule` | 70 | one concept | One strict read of one rule. |
| `policy-core/Tests/PolicyCoreTests/LSBackupImporterTests.swift` | `LSBackupImporterTests.aHandWrittenBackupDecodesAndMapsToTheModel` | 60 | one concept | One specification document asserted whole. |
| `app/Sources/OpenConnectionKit/Models/DemoData.swift` | `SampleData.load` | 43 | one concept | A table of sample rules and groups built with one local helper; its length is data. |
| `app/Sources/OpenConnectionKit/Views/DNSViews.swift` | `DNSDashboardView.resolverCard` | 43 | one concept | One card of seven labelled facts. |
| `app/Sources/OpenConnectionKit/Views/DestinationsView.swift` | `DestinationsView.actionButtons` | 47 | one concept | Six buttons over one selection; the action text is the model's. |
| `policy-wire/Sources/AgentClient/AgentClient.swift` | `AgentClient.request` | 42 | one concept | One call from start to end: register, wait with a deadline, send, check the reply. Every way it can end goes through the same gate. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `AgentClientIntegrationTests.newCallsEncodePayloadsAndDecodeReplies` | 42 | split planned | Five unrelated calls (cancel, active profile, traffic status, filter verification, subscription) under a round name: each joins the test of its RPC group. |
| `policy-service/Tests/PolicyServiceTests/TrafficStatsHubTests+Statistics.swift` | `TrafficStatsHubTests.restoredOlderStatisticsAreReportedNotTrustedAndRecordingPauses` | 42 | one concept | One restore scenario: old statistics are reported, not trusted, and recording pauses. |
| `policy-service/Tests/PolicyServiceTests/ServiceTickerTests.swift` | `ServiceTickerTests.promptDeadlinesExpireOnTheServiceClockWithoutAnyRPC` | 42 | one concept | One timeline on the service clock. |
| `app/Sources/OpenConnectionKit/Views/GroupViews.swift` | `BlocklistInspector.body` | 71 | one concept | One form of five sections. |
| `app/Sources/OpenConnectionKit/Views/MonitorView.swift` | `MonitorWindowView.body` | 67 | one concept | Lays out the columns and hands each change to `MonitorListState`, `ChartWindow` or the screen model. |
| `policy-core/Tests/PolicyCoreTests/LSBackupExporterTests.swift` | `LSBackupExporterTests.theWriterFollowsTheBackupFormat` | 60 | one concept | One specification document asserted whole. |
| `traffic-stats/Sources/TrafficStats/PublicSuffixList.swift` | `Punycode.encode` | 58 | one concept | RFC 3492 is one straight algorithm. |
| `traffic-stats/Tests/TrafficStatsTests/TrafficHistoryIntegrationTests.swift` | `TrafficHistoryIntegrationTests.oneMillionSyntheticEventsConserveTheirBytesAndStayBounded` | 66 | one concept | Split done: the 50,000-event conservation test stays in the default run and this one-million run is tagged `.integration`. The function builds the seeded stream, feeds it and checks the totals: one scenario. |
| `policy-service/Tests/PolicyServiceTests/ConfigurationServiceIntegrationTests.swift` | `ConfigurationServiceIntegrationTests.configurationReadWriteRevisionsAndValidation` | 72 | split planned | Several behaviours in one body: one test each. |
| `policy-service/Tests/PolicyServiceTests/TrafficControlsTests+BlockAll.swift` | `TrafficControlsTests.blockAllExemptions` | 77 | one concept | One table of exemptions; becomes a parameterised test. |
| `subscription-updater/Sources/SubscriptionUpdater/Lists.swift` | `AdblockListParser.parse` | 54 | split planned | The exception rule becomes a named `applyExceptions`; the length drops as a consequence. |
| `cli/Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.metricsText` | 41 | one concept | One text layout of the metrics: a line per group of counters. |
| `cli/Sources/OpenConnectionCLI/OtherCommands.swift` | `OtherCommands.debug` | 41 | one concept | One command: validate the flags, resolve the categories, apply one of four modes. |
| `subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift` | `HTTPSFetcher.fetch` | 41 | one concept | One bounded HTTPS request: a locked-down session, the request, the status mapping. |
| `app/Sources/OpenConnectionKit/Views/BackupViews.swift` | `BackupWizardView.review` | 42 | one concept | One wizard step: the preview of what a restore carries, with its warnings. |
| `app/Sources/OpenConnectionKit/Views/DNSPane.swift` | `ResolverEditor.body` | 41 | one concept | One form for one resolver. |
| `app/Tests/OpenConnectionKitTests/ConfigurationBackendFakes.swift` | `FakeBackend.apply` | 41 | one concept | The fake's switch over operations; the fake is a test double in its own file. |
| `policy-service/Tests/PolicyServiceTests/CodeRequirementStoreTests.swift` | `CodeRequirementStoreTests.storedRequirementsPersistEncryptedAndSurviveARestartAndReKey` | 41 | one concept | One store lifecycle: persist encrypted, restart, re-key. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+Prompts.swift` | `AgentEndpointIntegrationTests.lifetimeTokensComeFromTheServiceAndOnceIsNotStored` | 41 | one concept | One lifetime-token path: minted by the service, `once` never stored. |
| `policy-service/Tests/PolicyServiceTests/DNSTelemetryHubTests.swift` | `DNSTelemetryHubTests.filters` | 41 | one concept | One table of filter cases over one set of records. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+Subscriptions.swift` | `AgentEndpointIntegrationTests.subscriptionRPCsReachTheHostManagerAndAreWritesForAdministrators` | 41 | split planned | new: routing to the host manager and administrator-only writes are two behaviours: one test each. |
| `policy-core/Tests/PolicyCoreTests/GoldenConfiguration.swift` | `GoldenConfiguration.make` | 75 | one concept | The one fixed configuration behind the golden files, which sets every rule-model property at least once. |
| `policy-service/Tests/PolicyServiceTests/ProcessLifecycleIntegrationTests.swift` | `ProcessLifecycleIntegrationTests.batchLimitsOnTheListener` | 53 | split planned | The nested `send` helper (one reply from either the proxy or its error handler) moves to test support, leaving the four limit checks. |
| `policy-service/Tests/PolicyServiceTests/PolicyCoordinatorTests+Verdict.swift` | `PolicyCoordinatorTests.theFourVerdictPathsOverTheSameInputs` | 47 | one concept | One table of inputs run through the four verdict paths, with each difference commented. |
| `policy-service/Tests/PolicyServiceTests/PolicyCoordinatorTests+Verdict.swift` | `PolicyCoordinatorTests.serviceDenyReasons` | 43 | one concept | One table of the service's deny reasons. |
| `policy-core/Tests/PolicyCoreTests/DNSBlockMatcherTests+EngineParity.swift` | `DNSBlockMatcherTests.overGeneratedPoliciesTheMatcherNeverBlocksWhatTheEngineAllows` | 42 | one concept | One generated-policy loop comparing the matcher with the engine. |
| `app/Sources/OpenConnectionKit/Models/AppSettings.swift` | `AppSettings` | 308 | split planned | new with the defect fixes: the defaulting decoders of the sections grew it; each section type moves to its own file. |
| `traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift` | `PersistentTrafficHistory` | 336 | split planned | new with the defect fixes: journal repair and compaction recovery go with the journal, behind the file port. |
| `app/Sources/OpenConnectionKit/Models/ServiceConnection.swift` | `ServiceConnection.start` | 61 | split planned | new with the defect fixes: option parsing (the code-hash check) leaves for a pure function, the connection setup stays. |
| `policy-service/Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService` | 396 | one concept | new with the clean-up of ended rules: one actor owns every change of the stored configuration, so all of them pass one revision check; what to change is decided by the pure `ConfigurationEdits`. |
| `policy-service/Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator` | 302 | one concept | new with the aliases of `explain`: one actor owns the policy in force and the waiting flows, so a policy change and the answers it ends are one step; the rules for flows, endings, name blocking and observed aliases are types of their own (`FlowLedger`, `FlowEndings`, `DNSBlockMatcher`, `ObservedAliases`). |
| `cli/Tests/OpenConnectionCLITests/LogCommandsTests.swift` | `LogCommandsTests.geoSummaryPrintsPlacesAndSendsItsQuery` | 49 | one concept | new with the defect fixes: one command, its output and the query it sends. |
| `policy-core/Sources/PolicyCore/DNSBlockMatcher.swift` | `DNSBlockMatcher.decision` | 47 | one concept | new with the defect fixes: one ranking walk that mirrors the engine's, so both credit the same rule. |
| `app-updater/Sources/OpenConnectionUpdater/Unarchive.swift` | `DittoUnarchiver.run` | 45 | one concept | One bounded child-process run: log file, launch, a poll loop for the deadline and the unpacked size, then the exit check. (grew with the injected file system and clock) |
| `ports/Sources/PortsTestSupport/Contracts.swift` | `FileSystemContract.verify` | 75 | one concept | One contract: each clause is one operation and the property it must keep, in the order a store uses them. |
| `traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift` | `PersistentTrafficHistory.init` | 101 | split planned | The one recovery sequence, now with the injected file system and journal port. Load snapshot, replay journal and the rollback check become three functions of a recovery type. |
| `policy-service/Tests/PolicyServiceTests/HistoryParityTests.swift` | `HistoryParityTests.twoDayScenarioAnswersAsRecorded` | 46 | one concept | One scripted two-day scenario whose checkpoints pin both history stores' answers; its steps are the scenario. |
| `filter-platform/XPCDecisionBridge.swift` | `(file)` | 543 | split planned | Strong reason until then: every member runs on the one queue and reads the one phase, so a part taken out alone would need its own lock. The bridge and the 10-line extension entry point; the `filterAvailability` exchange leaves with the generic pinned channel, which brings the file under 400. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+Subscriptions.swift` | `DaemonRuntimeIntegrationTests.listIsManagedThroughTheHostWithTheRealScheduler` | 80 | one concept | One end-to-end scenario over real XPC: add, update, fail, reschedule, disable, remove. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+NetworkDiscovery.swift` | `DaemonRuntimeIntegrationTests.networkChangesSwitchTheProfileAndAreSavedAndPushedToAgents` | 52 | one concept | One scenario from the path report to the agent push, and the restart that restores it. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+DNSTelemetry.swift` | `DaemonRuntimeIntegrationTests.dnsTelemetryFlowsFromTheProviderRoleToTheAgentsThroughTheHost` | 49 | one concept | One end-to-end flow from the provider role through the host to an agent. |
| `daemon-host/Tests/DaemonHostTests/HostIntegrationTests.swift` | `HostIntegrationTests.listsRunOnTheirScheduleAndReachTheLivePolicyThroughTheConfigurationStore` | 85 | one concept | One end-to-end timeline over the live host: the lists' schedule, the download, and the policy the store ends with. |
| `daemon-host/Tests/DaemonHostTests/GeoUpdateSchedulerTests.swift` | `GeoUpdateSchedulerTests.schedulerChecksAfterTheStartDelayInstallsAndNotifies` | 44 | one concept | One timer-driven timeline. |
| `daemon-host/Tests/DaemonHostTests/DaemonRuntimeIntegrationTests+Statistics.swift` | `DaemonRuntimeIntegrationTests.restoredOlderStatisticsAreSurfacedInTheHostStatusAndTheHostKeepsRunning` | 41 | one concept | One restore scenario read through the host status. |
| `app/Sources/OpenConnectionKit/Views/MonitorInspectors.swift` | `MonitorRowInspector.body` | 62 | one concept | One inspector: its header and the sections of one row, in order; what they show comes from `MonitorRowFacts`. |
| `app/Sources/OpenConnectionKit/Views/MonitorLogPane.swift` | `MonitorLogPane.body` | 44 | one concept | One log table with its section header, row actions and overlays. |
| `app/Sources/OpenConnectionKit/Models/AppGraph.swift` | `AppGraph.init` | 61 | one concept | The composition root: one line per part, in the order they depend on each other. |
| `cli/Tests/OpenConnectionCLITests/CLIFakes.swift` | `(file)` | 402 | one concept | The one scripted service behind the command tests and the environment around it: per call, what it answers and what it was sent. |
| `policy-wire/Tests/AgentClientTests/AgentClientIntegrationTests.swift` | `(file)` | 419 | one concept | What the client accepts and refuses from a service, over real XPC: one short test per rule. |
| `cli/Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands` | 303 | split planned | Leaves with `logTraffic`: ranking, totals and list-and-stream are three commands. |
| `policy-wire/Sources/AgentClient/AgentClient.swift` | `AgentClient` | 302 | one concept | One connection to the service: one short method per call, and the check of what comes back. |
| `policy-service/Sources/PolicyService/DNSTelemetry.swift` | `DNSTelemetryHub.query` | 41 | one concept | One walk over the ring under the lock: one line per filter, then the page and what was missed. |
| `policy-service/Tests/PolicyServiceTests/AgentEndpointIntegrationTests+SystemAccounts.swift` | `AgentEndpointIntegrationTests.seen` | 41 | one concept | Asks every call that shows connections once and sums each answer up; no behaviour of its own. |
| `policy-wire/Sources/PolicyWire/ConfigurationWire.swift` | `(file)` | 402 | split planned | The statistics rows and queries leave for a file of their own, as the destination and geo ones did; the rest is the configuration. |
| `app/Sources/OpenConnectionKit/Models/ConfigurationMirror.swift` | `ConfigurationMirror` | 307 | one concept | The app's copy of what the service has: read it, follow it, send edits. Letting go of long lists while no window is open is the same copy, held shorter. |
| `app/Tests/OpenConnectionKitTests/ConfigurationBackendFakes.swift` | `FakeBackend` | 301 | one concept | One in-memory service for the app's tests, a method per call of the protocol. |
| `policy-core/Sources/PolicyCore/SplitConfiguration.swift` | `SplitConfiguration.split` | 43 | one concept | One pass over the rules that takes the long lists out and writes down where they were; the counters belong to the pass. |
| `policy-service/Tests/PolicyServiceTests/DamagedPayloadsIntegrationTests.swift` | `DamagedPayloadsIntegrationTests.reads` | 41 | one concept | A table of every reading call, one line each. |
