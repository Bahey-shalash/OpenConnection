# Status of the audit's findings

> Part of the [OpenConnection standards audit](README.md). Written 2 November 2026 against commit `4373dbb` (branch
> `wave-7-tests-and-tooling`). The area documents keep the audit as it was written at `1464e3b`; this page says where each of
> its 538 findings stands now. Each was checked by reading the code it names (none by sampling), and the status is the
> reviewer's reading, not a run: where a finding needs the VM or a timing, it is Open.

- **Closed:** the code no longer has the problem.
- **Open:** the problem remains. "Partly" means a part is fixed.
- **Superseded:** the code it described is gone or replaced by a different design, so the finding does not apply as written.

Totals: **538 findings, 225 closed, 309 open, 4 superseded.**

| Area | Document | Findings | Closed | Open | Superseded |
|---|---|---:|---:|---:|---:|
| [CORE](#core) | [policy-core.md](areas/policy-core.md) | 41 | 19 | 22 | 0 |
| [SVC](#svc) | [service.md](areas/service.md) | 51 | 23 | 28 | 0 |
| [PLAT](#plat) | [platform.md](areas/platform.md) | 36 | 17 | 19 | 0 |
| [DMN](#dmn) | [daemon.md](areas/daemon.md) | 27 | 10 | 17 | 0 |
| [IDN](#idn) | [identity.md](areas/identity.md) | 21 | 9 | 12 | 0 |
| [RES](#res) | [resolver.md](areas/resolver.md) | 32 | 10 | 22 | 0 |
| [MON](#mon) | [monitor.md](areas/monitor.md) | 37 | 17 | 17 | 3 |
| [GEO](#geo) | [geo.md](areas/geo.md) | 29 | 11 | 18 | 0 |
| [SUB](#sub) | [subscriptions.md](areas/subscriptions.md) | 29 | 16 | 13 | 0 |
| [UPD](#upd) | [updater.md](areas/updater.md) | 29 | 16 | 12 | 1 |
| [MDL](#mdl) | [app-models.md](areas/app-models.md) | 53 | 23 | 30 | 0 |
| [ACT](#act) | [app-views-activity.md](areas/app-views-activity.md) | 43 | 18 | 25 | 0 |
| [CFG](#cfg) | [app-views-configuration.md](areas/app-views-configuration.md) | 38 | 12 | 26 | 0 |
| [CLI](#cli) | [cli.md](areas/cli.md) | 30 | 11 | 19 | 0 |
| [DEP](#dep) | [deployment.md](areas/deployment.md) | 32 | 7 | 25 | 0 |
| [ARCH](#arch) | [cross-cutting.md](areas/cross-cutting.md) | 10 | 5 | 5 | 0 |

## CORE

policy-core/: [policy-core.md](areas/policy-core.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-CORE-01 | Closed | PolicyEngine 133 lines over PolicyValidator, RuleMatcher, CandidateRanking, PresentationMatcher, LifetimeLedger; importers call PolicyValidator |
| SRP-CORE-02 | Closed | decide() pure, Verdict and NameEvaluation named stages (PolicyEngine.swift:63, Verdict.swift) |
| SRP-CORE-03 | Closed | PolicyValidator.validate returns CompiledPolicy (PolicyValidator.swift:50) |
| SRP-CORE-04 | Open | Rule still 24 properties, no role enum (Model.swift:134-168) |
| SRP-CORE-05 | Open | LSBackupImporter.map 213 and run 162 lines unsplit |
| SRP-CORE-06 | Open | LSRulesCLI.swift still inside the library, uses FileManager |
| SRP-CORE-07 | Open | (partly: LifetimeEvent moved to LifetimeLedger.swift; Subscriptions.swift, LifetimeOptions.swift, PolicyError placement unchanged) |
| SRP-CORE-08 | Open | observeResponse still 96 lines (DNSHostnameCache.swift:162) |
| OCP-CORE-01 | Open | (partly: about 10 app-owned defaults remain, PolicyValidator.swift:128,152, CandidateRanking.swift:18,103,110) |
| OCP-CORE-02 | Open | endpoint vocabulary still in DestinationKind, LSRulesRemote, LSBackupRemote, recovered kinds |
| OCP-CORE-03 | Closed | one tokenBinding table, hasExpired and lifetimeInEffect shared by engine and DNS matcher (LifetimeOptions.swift:51, RuleMatcher.swift:110) |
| LSP-CORE-01 | Open | (partly: store validates after decode; Model.swift types still decode invalid states) |
| LSP-CORE-02 | Open | (partly: priority helpers gone, protocolNumber moved to tests; direction(vendorValue:) test-only, reader has own switch) |
| ISP-CORE-01 | Closed | DNSBlockMatcher takes CompiledPolicy, RuleMatcher, CandidateRanking (DNSBlockMatcher.swift:100-110) |
| ISP-CORE-02 | Open | (partly: LSBackupKeys used by cli, but upperExemplar, LSRulesCLI, option lists public without users) |
| DIP-CORE-01 | Closed | no Date() default anywhere in sources; Flow.timestamp, decision(now:), import options required |
| DIP-CORE-02 | Open | FileManager and POSIX calls still in EncryptedConfigurationStore.swift:42,94-107, LSRulesCLI.swift:156 |
| CC-CORE-01 | Closed | 0 lines over 160 characters in Sources and Tests |
| CC-CORE-02 | Open | 17 functions over 40 lines, 8 over 90 |
| CC-CORE-03 | Open | per-flow scan of all rules (PolicyEngine.swift:93, PresentationMatcher.swift:20); no index |
| CC-CORE-04 | Open | (partly: app catalogues limitation notes, AlertPresentation.swift:78; Core still builds the English) |
| CC-CORE-05 | Open | (partly: RuleIdentity throws on encode failure and goldens pin IDs; recipes still hash Codable Rule) |
| CC-CORE-06 | Open | transport and protocol mapping at LSRulesImporter.swift:205, LSBackupImporter.swift:420, LSRulesExporter.swift:245, LSBackupExporter.swift:301 |
| CC-CORE-07 | Open | (partly: IPv4-mapped unmapped in IPAddress.init and `_` agreed; CIDR split in 3 places, two port types remain) |
| CC-CORE-08 | Open | 25 uncommented try?, PolicyError.invalid(String) at 73 sites |
| CC-CORE-09 | Open | (partly: dead helpers, PolicyEngine.apply, LifetimeEvent and VendorValueLimits.direction deleted; the negative cache stays because its entries count against the limit) |
| CC-CORE-10 | Open | 74 comments cite spec rows or policy-analysis |
| CC-CORE-11 | Open | (partly: folder and manifest renamed PolicyCore; README stale, 102 "clone" mentions) |
| TST-CORE-01 | Closed | DNSBlockMatcherTests+EngineParity.swift and +ParityTable.swift compare matcher with engine |
| TST-CORE-02 | Closed | Tests/Golden has envelope, PolicyJSON, LSBackup, LSRules, RuleIDs with golden tests |
| TST-CORE-03 | Closed | ParityTests gone; files named by type (PolicyEngineTests+*, RuleMatcherTests, LifetimeKindTests) |
| TST-CORE-04 | Open | (partly: XCTest gone; message-text asserts LSBackupImporterTests.swift:159,291,316) |
| BUG-CORE-01 | Closed | keyed equivalence index (Subscriptions.swift:105-124), RuleImporterTests+LargeLists.swift |
| BUG-CORE-02 | Closed | matcher credits through CandidateRanking; parity tests |
| BUG-CORE-03 | Closed | exporter blockers for presentation and bpfTarget (LSRulesExporter.swift:174-178) |
| BUG-CORE-04 | Closed | group-state loss findings (LSRulesExporter.swift:94-108, LSBackupExporter.swift:100-115) |
| BUG-CORE-05 | Closed | IPAddress.init unmaps ::ffff: addresses (IPAddress.swift:7-10) |
| BUG-CORE-06 | Closed | RuleIdentity.id throws on encode failure (RuleIdentity.swift:7), tested |
| BUG-CORE-07 | Closed | DNSName.canonicalHostname accepts underscore (DNSWire.swift:13-23) |
| BUG-CORE-08 | Closed | writePrivately creates temp with mode 0600 then renames (EncryptedConfigurationStore.swift:93) |
| BUG-CORE-09 | Closed | enabledAddressValues compares parsed sets (PolicyValidator.swift:186-203) |

## SVC

policy-service/ and policy-wire/: [service.md](areas/service.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-SVC-01 | Closed | 21 to 13 properties; FlowLedger and pipeline extracted, no `now:` parameters (svc/PolicyCoordinator.swift:17-32) |
| SRP-SVC-02 | Closed | ConnectionVerdictPipeline serves all four paths (svc/ConnectionVerdictPipeline.swift:56; PolicyCoordinator.swift:91,148,232,290) |
| SRP-SVC-03 | Closed | Six collaborators extracted, 13 properties; projection still in svc/ConfigurationProjection.swift |
| SRP-SVC-04 | Open | (partly: six capability handlers done; legacy history/prompts/respond still plain text, svc/AgentEndpoint.swift:181-214) |
| SRP-SVC-05 | Closed | ProviderFlowSession plus ProviderDNSHandler share one gate (svc/ProviderIPC.swift:211-217) |
| SRP-SVC-06 | Closed | Table in wire/ServiceAuthorization.swift, RequestAuthorizer, ruleUsage uses mayShowOthers (AgentTrafficCalls.swift:29) |
| SRP-SVC-07 | Closed | Writers default to admin group, explicit `.internal`, no nil actor (svc/RequestAuthorizer.swift:40-57) |
| SRP-SVC-08 | Open | (partly: AgentIPC split; svc/TrafficControls.swift 7 types, DNSTelemetry.swift 4, wire/ServiceSettings.swift still mixed) |
| SRP-SVC-09 | Closed | GeoSummaryBuilder is pure (svc/GeoSummaryBuilder.swift) |
| OCP-SVC-01 | Open | (partly: shared `run` shell and AgentPayload; RPC still edits protocol, table, endpoint, handler, client) |
| OCP-SVC-02 | Open | `default:` still at svc/ApplicationIdentityGuard.swift:238 and wire/DNSTelemetryWire.swift:230 |
| OCP-SVC-03 | Open | Setting still needs parse line, TrafficControls mapping, update comparison (wire/ServiceSettings.swift:69-91) |
| LSP-SVC-01 | Open | 8 optional RPCs (wire/AgentWire.swift:132-156), `attribution` default body (svc/TrafficGeo.swift:14-17) |
| LSP-SVC-02 | Open | Unknown outcome still `.dropped`, comment still contradicts (wire/DNSTelemetryWire.swift:225-239) |
| ISP-SVC-01 | Closed | PolicyWire package; clients' production targets link wire only, daemon-host alone links PolicyService |
| ISP-SVC-02 | Open | (partly: FlowAdmission/DNSPolicyReading views; AgentRPC now 44 requirements, ProviderRPC 12) |
| ISP-SVC-03 | Open | (partly: AgentEndpoint.init 6 params; listeners 10 and 14, Coordinator 12, ConfigurationService 10, optionals remain) |
| DIP-SVC-01 | Open | Same 8 initializers default I/O; daemon omits bootID (daemon-host/HostListeners.swift:44-52) |
| DIP-SVC-02 | Open | (partly: setLookupForTesting gone; ServiceLog.shared at wire/ServiceLog.swift:65, TrustedFlowResolver.live remain) |
| DIP-SVC-03 | Closed | No `{ Date() }` or `now:` parameters; DNSAttributionService takes the clock (svc/DNSAttribution.swift:38) |
| DIP-SVC-04 | Closed | One ConnectionBinding and PinnedConnections for three roles, one gate (svc/PinnedListener.swift:6-90) |
| DIP-SVC-05 | Open | (partly: hub uses FileSystem port; EncryptedSettingsStore.swift:43,98 FileManager, ConfigurationService holds concretes) |
| CC-SVC-01 | Closed | No line over 160 in either package; check.py enforces it |
| CC-SVC-02 | Open | (partly: settings load now logs; 42 try? remain uncommented, rollback unlogged svc/StoreRekeyer.swift:67-77) |
| CC-SVC-03 | Open | Still `[String: Any]` with nested and flat keys (wire/ServiceSettings.swift:69-91) |
| CC-SVC-04 | Open | (partly: svc has 3 reasoned in ReviewedSendables.swift, race fixed; ServiceLog now wire/ServiceLog.swift:63 unjustified) |
| CC-SVC-05 | Open | (partly: BUG-SVC-09 fixed; 26 Task sites, TrafficRecorder.swift:90, PolicyCoordinator.swift:131, detached guard tasks) |
| CC-SVC-06 | Closed | WireCoding, RequestVersion, named schema versions, 73 wire goldens plus store goldens |
| CC-SVC-07 | Closed | 9 WireVocabulary enums with unknown(text) replace the string fields (wire/WireCoding.swift:58) |
| CC-SVC-08 | Open | (partly: ServiceFailure has 4 codes; reasons still English, invalid(String), storageFailure default, legacy strings) |
| CC-SVC-09 | Open | (partly: BUG-SVC-01 fixed; EncryptedSettingsStore.swift:43 fileExists, DNSAttribution.swift:74-76 nil, ServiceSettings(json:) defaults) |
| CC-SVC-10 | Open | About 60 literal limits remain (svc/ProviderIPC.swift:20-141, TrafficStatsHub.swift:192-324) |
| CC-SVC-11 | Open | 28 dated lines, about 25 vendor mentions, 51 audit IDs in comments |
| CC-SVC-12 | Open | (partly: setLookupForTesting gone; svc/TrafficStatsHub.swift:346 history(userID:), setSink, 23 allowlisted hooks) |
| CC-SVC-13 | Open | (partly: test-*.txt gone, Verification/ ignored; policy-service/WORKLOG.md tracked and stale) |
| CC-SVC-14 | Open | (partly: no function over 40 lines now; 11 svc and 22 wire inits over 6 parameters) |
| TST-SVC-01 | Closed | 0 XCTest, 253 Swift Testing tests, files named after types (Tests/PolicyServiceTests) |
| TST-SVC-02 | Open | (partly: ProgramFixture/swiftc and global hook gone; fixed /private/tmp folder at ApplicationIdentityGuardIntegrationTests.swift:26, real kernel) |
| TST-SVC-03 | Open | (partly: sleeps down to ServiceHarness.swift:39,70; Date() fixtures remain) |
| TST-SVC-04 | Open | Reason text asserted (TrafficControlsTests+BlockAll.swift, PolicyCoordinatorTests+Verdict.swift:284-308) |
| TST-SVC-05 | Open | OneShot (ServiceHarness.swift:128) and ReplyOnce (ProviderEndpointIntegrationTests.swift:13) duplicated; make has 22 parameters |
| TST-SVC-06 | Open | (partly: verdict, authorizer, pinned-listener, writer-default tests added; no contract suites for 7 protocols) |
| BUG-SVC-01 | Closed | Only the bad range is dropped and logged (svc/EnforcedSettingsStore.swift:26-35); test ConfigurationServiceTests.swift:358 |
| BUG-SVC-02 | Closed | Pipeline applies the same overlays (PolicyCoordinatorTests+Verdict.swift:137-185) |
| BUG-SVC-03 | Closed | Trusted service time stamps the flow (svc/ProviderFlowSession.swift:59-62); tests ProviderEndpointIntegrationTests+Flows.swift:91,109 |
| BUG-SVC-04 | Closed | LocalAddress uses PolicyCore.LocalNetwork (wire/TrafficGeoWire.swift:44-47); test TrafficGeoTests.swift:10 |
| BUG-SVC-05 | Closed | rejectedRecords read under the lock (svc/DNSTelemetry.swift:91) |
| BUG-SVC-06 | Closed | Failed hide ids kept and retried, logged (svc/TrafficRecorder.swift:96-128); test TrafficStatsHubTests+Statistics.swift:216 |
| BUG-SVC-07 | Closed | Mode set on the temp file before rename (svc/EncryptedSettingsStore.swift:76-96); test EncryptedSettingsStoreTests.swift:48 |
| BUG-SVC-08 | Closed | Reply says ruleStored true after save, apply error separate (svc/ConfigurationService.swift:273-276) |
| BUG-SVC-09 | Closed | Subscription replaced under the lock (svc/AgentPushCalls.swift:5-40); tests AgentEndpointIntegrationTests.swift:233,258 |

## PLAT

filter-platform/, endpoint-security/: [platform.md](areas/platform.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-PLAT-01 | Closed | FilterDataProvider.swift 196 lines over FlowDecisionTable.swift and BridgeConnection.swift |
| SRP-PLAT-02 | Closed | One `call` plus ReplyGate (XPCDNSObservationSink.swift:73), roles in XPCDNSServiceRoles.swift, still one class |
| SRP-PLAT-03 | Closed | DNSProxyCore/ has one file per concept (17 files) |
| SRP-PLAT-04 | Closed | DNSProxyComposition.swift:26 builds graph; DNSStoredSettingsFetch (DNSStoredSettings.swift:12) runs the retry |
| SRP-PLAT-05 | Closed | DNSProxyProvider.swift 162 lines; NEDNSFlowIO.swift, DNSProxySystemResolvers.swift, XPCDNSObservationSink.swift split out |
| SRP-PLAT-06 | Closed | DNSMetricsAggregator.swift built from a copy outside the lock (DNSTelemetryCollector.swift:115-120) |
| OCP-PLAT-01 | Open | default: still at DNSMetricsAggregator.swift:78, DNSTelemetryCollector.swift:85, new FailMode.swift:62 |
| OCP-PLAT-02 | Open | keys still in topKeys, dictionary(), init(dictionary:) (DNSProxySettings.swift:60-139) |
| ISP-PLAT-01 | Open | ProviderRPC now 12 requirements in policy-wire ProviderWire.swift:57 |
| DIP-PLAT-01 | Closed | DNSProxyCore target (Package.swift:18-23); app links the module (deployment/Package.swift:17) |
| DIP-PLAT-02 | Open | XPCDecisionBridge, XPCDNSObservationSink, XPCLifecycleSender each keep their own pinned connection |
| DIP-PLAT-03 | Closed | FailMode.swift:52 decides all 13 NoDecision cases; every site calls failMode.verdict(for:) |
| DIP-PLAT-04 | Closed | FakeProcessLifecycleSource only in ES Tests/ProcessLifecycleFakes.swift:40 |
| DIP-PLAT-05 | Open | (partly: hook and applyActiveProfile gone; default live transport and `.main` bundle defaults remain, DNSUpstream.swift:28, XPCLifecycleSender.swift:51) |
| CC-PLAT-01 | Closed | All @unchecked in ReviewedSendables.swift per package; DNSProxyCore and ES Swift 6 (FilterPlatform stays Swift 5, documented) |
| CC-PLAT-02 | Open | process 117 lines, init(dictionary:) 85, runDatagram/runStream 47/48, CapturedFlow.init 12 parameters |
| CC-PLAT-03 | Closed | no production line over 160 characters in FP or ES (grep) |
| CC-PLAT-04 | Open | (partly: failures now counted by FailModeState, reported, and logged with their reason; ~26 `try?` still without a comment) |
| CC-PLAT-05 | Closed | all time via WallClock; no Date()/DispatchTime in FP or ES sources |
| CC-PLAT-06 | Open | (partly: start task owned and cancelled; settings poll loop and unowned Tasks remain, DNSStoredSettings.swift:21, DNSBlockGate.swift:112) |
| CC-PLAT-07 | Open | literal caps and timeouts remain; 256 and 30/8 vs 29/7 in two types (FlowDecisionTable.swift:27, XPCDecisionBridge.swift:57) |
| CC-PLAT-08 | Open | 29 `[String: Any]` remain (DNSProxySettings.swift, DNSStoredSettings.swift:6) |
| CC-PLAT-09 | Open | invalid(String), English DNSDescribe text, invalidBundleConfiguration for datagram read (NEDNSFlowIO.swift:55) |
| CC-PLAT-10 | Open | (partly: dead hook and stale routing comment gone; README.md:138 stale, WORKLOG.md and Verification/ in folders) |
| CC-PLAT-11 | Open | DNSProxyProvider.swift:146 still reads system resolvers per flow |
| CC-PLAT-12 | Open | EndpointSecurityClient.swift:31,47-48 still discard results |
| TST-PLAT-01 | Open | (partly: provider tests exist; NEUDPFlowIO/NETCPFlowIO still no test) |
| TST-PLAT-02 | Open | (partly: sleeps replaced by ManualClock; 3 wall-clock assertions remain in integration tests) |
| TST-PLAT-03 | Open | (partly: all Swift Testing, split by type; @testable in 52 of 56 files, 9 Mirror reach-ins) |
| TST-PLAT-04 | Open | no shared contract suite for any multi-conformer protocol in FP or ES |
| TST-PLAT-05 | Open | (partly: XCTSkip gone, 13 tests; no ESClientAPI port, es_new_client path still never run) |
| BUG-PLAT-01 | Closed | DNSBlockGate.swift:109 checks `!Task.isCancelled` before finishing |
| BUG-PLAT-02 | Closed | unreportedFailure replayed in setFailureHandler (XPCDecisionBridge.swift:29,313-321) |
| BUG-PLAT-03 | Closed | canonicalAddress strips scope and maps IPv4-mapped (XPCDecisionBridge.swift:483-491, CapturedFlow.swift:75) |
| BUG-PLAT-04 | Closed | startTask and `stopped` checked under lock (DNSProxyProvider.swift:58-72,112-141) |
| BUG-PLAT-05 | Closed | FlowDecisionTable.returnFromNewFlow keeps early verdict (FlowDecisionTable.swift:47) |

## DMN

daemon-host/: [daemon.md](areas/daemon.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-DMN-01 | Closed | `prepare` is 5 lines over `HostPreflight`, `HostFeatures`, `HostWiring` (DaemonRuntime.swift:48-54) |
| SRP-DMN-02 | Closed | 6 stored properties and `HostPhase` enum; checkpointer gone with the retired archive (DaemonRuntime.swift:14-19, HostPhase.swift:5) |
| SRP-DMN-03 | Open | (partly: `HostEnvironment`, `HostStatus`, `ListenerOverride` split out; KeychainKeyProvider, NetworkDiscovery, GeoSupport files still multi-concept) |
| SRP-DMN-04 | Open | (partly: six groups and golden tests; flat 34-parameter init remains, DaemonSettings.swift:38-49) |
| SRP-DMN-05 | Open | Phase and wire mapping still in the daemon (SubscriptionManager.swift:90-123) |
| SRP-DMN-06 | Closed | `DaemonSettings.recordConfigurationKey` (DaemonSettings+KeyedStores.swift), run by InterruptedRekeyTests |
| OCP-DMN-01 | Closed | `HostService` registry; start and shutdown iterate it (HostService.swift:11-38, DaemonRuntime.swift:75,105) |
| OCP-DMN-02 | Open | Kind and outcome still mapped by hand (SubscriptionManager.swift:34,90-102,119) |
| LSP-DMN-01 | Open | No contract suites; `KeychainGenerationBackend` unrun (KeychainGenerationBackendTests.swift) |
| ISP-DMN-01 | Open | `HostEnvironment` 16 properties, 13 public runtime accessors (HostEnvironment.swift:56-88, DaemonRuntime.swift:22-37) |
| DIP-DMN-01 | Open | (partly: clocks injected; two `SecurityKeychainReadBackend()` defaults remain, KeychainKeyProvider.swift:25,50) |
| DIP-DMN-02 | Open | (partly: five adapters in main.swift; network adapters in OptionalHostFeatures.swift:16, listeners in `start`, HostListeners.swift:20) |
| DIP-DMN-03 | Open | (partly: `FileManager` replaced by `FileSystem`; four platform frameworks still in the one target, Package.swift:21) |
| DIP-DMN-04 | Open | (partly: checkpoint stderr write gone; `Log` still forwards to `ServiceLog.shared`) |
| CC-DMN-01 | Closed | No production or test line over 160; Package.swift wrapped (check.py line-length, awk run) |
| CC-DMN-02 | Open | (partly: `prepare`, `start` short; flat init 34 and `HostEnvironment.init` 16 parameters remain) |
| CC-DMN-03 | Open | (partly: store reads now logged; 4 uncommented `try?`, SubscriptionScheduler.swift:85,199, GeoSupport.swift:62,70) |
| CC-DMN-04 | Closed | Named, unit-bearing constants in `HostPolicy` (HostPolicy.swift:5-31); remaining small literals are not those listed |
| CC-DMN-05 | Open | (partly: one `MachServiceLabel`, one `ScheduledLoop`; key read, derivations, `LAContext` still copied) |
| CC-DMN-06 | Open | (partly: damaged history no longer stops the host; unapplied retry has no back-off) |
| CC-DMN-07 | Open | (partly: dates and `made2` gone; "Original design." in 5 headers) |
| CC-DMN-08 | Open | (partly: fakes moved to tests, `protocolClasses` gone; `ListenerOverride`, `UnusedKeychainBackend`, test accessors remain) |
| TST-DMN-01 | Closed | Files named after types, Swift Testing (daemon-host/Tests/DaemonHostTests listing) |
| TST-DMN-02 | Open | (partly: argument handling run by DaemonCommandLineIntegrationTests, the key record by InterruptedRekeyTests; Keychain and CoreWLAN adapters still unrun) |
| TST-DMN-03 | Closed | `waitForSleepers` on the manual clock; real monitor in a tagged integration suite (SystemNetworkPathSourceIntegrationTests.swift) |
| BUG-DMN-01 | Closed | Rules removed first, announce on failure (SubscriptionManager.swift:42-68) |
| BUG-DMN-02 | Closed | Store failures logged in `runDue` and `perform` (SubscriptionScheduler.swift:104-109,146-149) |

## IDN

process-identity/: [identity.md](areas/identity.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-IDN-01 | Closed | One `CodeIdentityInspector` and one status table, resolver and checker are projections (CodeIdentityInspector.swift:52-190) |
| SRP-IDN-02 | Closed | `resolve` is 10 lines over `inspect`; prose now in a private helper (ProcessIdentityResolver.swift:26-55) |
| SRP-IDN-03 | Open | Port and classifier split out, but two LRU caches, lock and `@unchecked` remain (CodeSignatureChecker.swift:91-310) |
| SRP-IDN-04 | Open | `"audit-token:"` still in AuditProcessIdentity.swift:75 and three policy-service files |
| SRP-IDN-05 | Open | Result still carries no signature kind; team id gated only on `metadataValidated` (TrustedFlowResolver.swift:104-111) |
| LSP-IDN-01 | Open | `isAlive` still `kernelExecutablePath != nil` (ResponsibleProcess.swift:48); no live contract |
| ISP-IDN-01 | Open | Tokens still bare `Data` (CodeSigningInspecting.swift:91) |
| ISP-IDN-02 | Open | `limitations`, `resolvedAt`, `resolveTrustedAuditToken`, cache hooks still unread (dead-code-allow.txt); `developerTrust` is read by `TrustedFlowResolver` |
| DIP-IDN-01 | Open | (partly: ports, fake, contracts, daemon injection done, `setLookupForTesting` gone; `.live`/`.shared` and service defaults remain) |
| DIP-IDN-02 | Open | (partly: `resolvedAt` uses the clock; `CodeSignatureChecker.init` and `identity(forAuditToken:)` still default to live) |
| CC-IDN-01 | Closed | Dictionary decoded once into `SigningInformation` inside the adapter (SecurityCodeSigning.swift:55-65) |
| CC-IDN-02 | Closed | Each guard has its own `ResponsibleProcessMiss`; failures are logged, without process names; `identity` answers as before (ResponsibleProcessMissTests). |
| CC-IDN-03 | Open | `300`, `1024`, `16 * 1024` remain, limit duplicated in policy-service (CodeSignatureChecker.swift:129-130) |
| CC-IDN-04 | Open | (partly: no line over 160; dated vendor header and absolute README path remain, CodeSignatureChecker.swift:5-11, README.md:52) |
| CC-IDN-05 | Open | `guestLookupFailed` still used for path creation (SecurityCodeSigning.swift:30); fake status at CodeIdentityInspector.swift:88 |
| CC-IDN-06 | Open | Static `oc_responsibility` and ignored return value remain (AuditTokenSupport.c:43, AuditProcessIdentity.swift:69) |
| TST-IDN-01 | Closed | Unit suites run on `FakeCodeSigning`; live tests tagged integration (CodeSignatureCheckerTests.swift, *IntegrationTests) |
| TST-IDN-02 | Closed | Table tests for every anchor, status, outcome (CodeSignatureCheckerTests.swift:27-40, DynamicSignatureValidityTests, RequirementOutcomeTests) |
| TST-IDN-03 | Closed | Swift Testing, no `print` assertions, `AuditProcessIdentityTests` is 2 plain tests; offsets isolated in one fixture (Contracts.swift:19-20) |
| BUG-IDN-01 | Closed | Unclassified status gives `.unknown`, not `.unsigned` (CodeIdentityInspector.swift:182-185) |
| BUG-IDN-02 | Closed | One `DynamicSignatureValidity(securityStatus:)` table (CodeIdentityInspector.swift:144-153) |

## RES

dns-resolver/: [resolver.md](areas/resolver.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-RES-01 | Closed | HTTP2Wire.swift, HTTP1Wire.swift, DoHWire.swift split; test-only sessions removed |
| SRP-RES-02 | Closed | handle dispatches to per-frame methods; word(at:) readers (HTTP2Wire.swift:191-210, :19-27) |
| SRP-RES-03 | Closed | DeadlineExchange.swift used by NetworkExchange, DoHURLExchange, DoHPooledRequest |
| SRP-RES-04 | Open | Model.swift still holds error, endpoint, port, evidence, validation, decoder |
| SRP-RES-05 | Open | HTTPSTransport.swift still holds URLSession types; NWDoHLink in HTTPSBootstrap.swift |
| OCP-RES-01 | Open | about 19 `kind` sites remain (Model.swift:26, NetworkTransport.swift:34-102) |
| OCP-RES-02 | Open | default: at DoHConnectionPool.swift:205,231,260,282 |
| OCP-RES-03 | Open | ResolverProtocol has no unknown; ResolverEndpoint decoder synthesized; no golden (Model.swift:9-10) |
| LSP-RES-01 | Open | HTTPSDNSTransport rejects non-DoH (HTTPSTransport.swift:44); no contract suite |
| LSP-RES-02 | Open | NetworkTransport.swift:129 `.cancelled` vs CancellationError still two forms |
| ISP-RES-01 | Open | ResolverEndpoint still one struct for five protocols with runtime guards (Model.swift:20-45) |
| ISP-RES-02 | Open | (partly: closeConnections and test inits moved to tests; evidence API public and test accessors kept, dead-code-allow.txt:53-60) |
| DIP-RES-01 | Open | (partly: composition passes one transport; FailoverResolver.swift:16 and NetworkDNSTransport.init() still build live ones) |
| DIP-RES-02 | Open | sharedPool/sharedSessions still statics (HTTPSTransport.swift:16-18), now internal not private |
| DIP-RES-03 | Open | testAnchorsDER branch still in TLSVerificationContext.refusal (TLSAuthentication.swift:73-81) |
| DIP-RES-04 | Closed | WallClock in all timers; ClockTimer.swift, DeadlineExchange.swift:46 |
| CC-RES-01 | Closed | no production line over 160 characters in DR (grep) |
| CC-RES-02 | Open | `transport(String)` and String(describing:) still carry causes (NetworkTransport.swift:126,144,173) |
| CC-RES-03 | Open | (partly: some named constants; 65_535 x4, 60 s, default 5 s literals remain) |
| CC-RES-04 | Open | 7 `try?` without same-line reason (Model.swift:83,91, FailoverResolver.swift:70,76) |
| CC-RES-05 | Open | h2! x4 (DoHConnectionPool.swift:256-292), Port(rawValue:)! (NetworkTransport.swift:105) |
| CC-RES-06 | Open | HTTPSBootstrap.swift:13 names removed HTTPWire.swift; "configured200ms"; incident comment; README.md:60 |
| CC-RES-07 | Closed | trustFailure, pinMismatch, invalidCertificate now thrown (TLSAuthentication.swift:71-91) |
| CC-RES-08 | Closed | all 10 in ReviewedSendables.swift; three exchanges folded into DeadlineExchange |
| TST-RES-01 | Open | (partly: ManualClock everywhere; one real sleep, one asyncAfter, one Date() poll, one `< 5` assertion remain) |
| TST-RES-02 | Open | (partly: typed negatives replace `catch {}`; no transport contract suite) |
| TST-RES-03 | Open | three private URLProtocol fakes; ScriptedLink and LocalDoHServer still built on production codec |
| TST-RES-04 | Closed | split into HTTP2DoHConnectionTests, HTTP1DoHSessionTests, DoHConnectionPoolTests, DoHSessionCacheTests; all Swift Testing |
| TST-RES-05 | Open | (partly: DoT pin and DoH trust tests exist; SPKIFingerprint/DER and DoQ untested) |
| TST-RES-06 | Open | (partly: loopback suites tagged integration; Node test `.enabled(if:)` hides a missing node) |
| BUG-RES-01 | Closed | TLSRefusal records the reason; typed errors reported (TLSAuthentication.swift:99-111, FailoverResolver.swift:104) |
| BUG-RES-02 | Closed | stray UDP datagram ignored, exchange keeps waiting (NetworkTransport.swift:180-185) |

## MON

traffic-stats/: [monitor.md](areas/monitor.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-MON-01 | Closed | KeyTable.swift, TierBuckets.swift, DestinationTable.swift, NameSweep.swift carry the parts; type is 279 code lines. |
| SRP-MON-02 | Open | `PersistentTrafficHistory.init` still 101 lines parsing frames inline (PTH:85-189); in the size register as split planned. |
| SRP-MON-03 | Closed | `applyEvent` is 16 lines (UTH:226-242), one function per kind; eviction still inside capacity test (:246-249). |
| SRP-MON-04 | Closed | Snapshot.swift 82 lines plus SnapshotSections.swift; each section's encode and decode side by side. |
| SRP-MON-05 | Superseded | ConnectionHistory target and file deleted; LegacyConnectionHistoryArchive.swift is a read-only decoder. |
| SRP-MON-06 | Closed | Counter, snapshot and log header all use `FileSystem.replace(... durable:)` (Generation.swift:69, PTH:424-426). |
| SRP-MON-07 | Closed | One store; owner decisions applied; no ConnectionHistory import anywhere (the app's DestinationLog only shows the service's list). |
| SRP-MON-08 | Open | `connections`, `top`, `counters`, `timeSeries`, `topX` still on both types (Queries.swift, TrafficHistory.swift:144-253). |
| OCP-MON-01 | Open | (partly: UTH switch fixed) / `default:` remains at Queries.swift:120,141 and DestinationQueries.swift:43. |
| OCP-MON-02 | Closed | One `JournalTag` table drives encode and decode (JournalCodec.swift:9-70). |
| LSP-MON-01 | Open | Four conformers of `GenerationCounterStore`, no shared contract suite (grep GenerationCounterStore). |
| ISP-MON-01 | Open | (partly) / Dead types gone and fake moved to TestSupport; test seams remain (PTH:338-340, TrafficHistory.swift:255-259). |
| DIP-MON-01 | Closed | `FileSystemPort` plus `JournalFiles`; `FileManager.default` 0; fault-injection fakes in tests. |
| DIP-MON-02 | Closed | `Date()` defaults gone; clock injected as closure or `WallClock` (PTH:62,76-80). |
| DIP-MON-03 | Open | `PublicSuffixList.bundled` global still read by `DomainGrouping.domain(of:)` (PublicSuffixList.swift:215,287). |
| DIP-MON-04 | Open | `generationProtection = .directoryFile` default remains (PTH:61,75; TrafficStatsHub.swift:55). |
| CC-MON-01 | Closed | 0 source lines over 160; formatter and check.py enforce it. |
| CC-MON-02 | Open | (partly: truncate/seek fixed) / 13 uncommented `try?` remain (FR-38 row). |
| CC-MON-03 | Open | Reserved names persisted and used as identity (UTH:76-78,254; KeyTable.swift:23,58). |
| CC-MON-04 | Open | (partly) / `maxTime` unified, `slotMask` named; shift 28 and `10_000`, `200_000` inline. |
| CC-MON-05 | Open | `invalidConfiguration("time in the future")` and free-text `.io`/`.corrupt` remain (PTH:226; Codec.swift:5-12). |
| CC-MON-06 | Open | (partly: README, WORKLOG, checkpoint deleted) / Vendor and history comments remain (Model.swift:204, UTH:12, PTH:8, Generation.swift:73). |
| CC-MON-07 | Open | Snapshot and log names still written twice (PTH:51-52,99-100). |
| CC-MON-08 | Open | `try? loadBundled()` and silent last-two-labels fallback remain (PublicSuffixList.swift:215,291-296); `Bundle.module` direct. |
| CC-MON-09 | Open | Fast path and `String` path both exist (PublicSuffixList.swift:26-85); no test through both. |
| CC-MON-10 | Partly | `forgetRules` takes the whole batch and compacts once, and not at all when nothing was known (R-31). `localizedCaseInsensitiveContains` remains (Queries.swift). |
| TST-MON-01 | Closed | Swift Testing, suites named by production type, no fix- or vendor-named tests (grep). |
| TST-MON-02 | Closed | Goldens: snapshot v1+v3, v4, journal, generation file, legacy archives (Tests/Golden). |
| TST-MON-03 | Closed | 1M run tagged integration (TrafficHistoryIntegrationTests.swift:13); 50k conservation test in default run. |
| TST-MON-04 | Closed | Suites per type, shared `ScratchFolder`, fakes files; no copied `tempDir`. |
| TST-MON-05 | Closed | PersistentTrafficHistoryTests+Faults.swift and +CompactionFailure.swift inject append, truncate, reopen, counter faults. |
| TST-MON-06 | Open | PublicSuffixListTests.swift:10 uses `bundled!`; no test for the U+2028/U+0085 path. |
| BUG-MON-01 | Closed | A failed compaction loses nothing acknowledged afterwards: the snapshot number is never reused, the handle follows the journal path and a reopen keeps newer records (PersistentTrafficHistoryTests+CompactionFailure). |
| BUG-MON-02 | Closed | Failed truncate sets `journalFailed`, later appends refused (PTH:364-374); test in Faults.swift:104. |
| BUG-MON-03 | Superseded | ConnectionHistoryStore gone; `sweep` retires open rows by `lastSeen` (UTH:155-162); provider close tests in policy-service. |
| BUG-MON-04 | Superseded | Persisted watermark of the retired store is gone; TrafficStats ignores older times, refuses only future skew. |
| BUG-MON-05 | Closed | `Conn.overflowed` ledger and `TierBuckets.subtract(spilled:)` (TierBuckets.swift:46-63); KeyCapHide test. |

## GEO

geo-lookup/: [geo.md](areas/geo.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-GEO-01 | Closed | GeoDatabaseBuilder 45 code lines, 7 properties over DBIPCSVReader, GeoPlaceTable, OCGeoWriter |
| SRP-GEO-02 | Closed | GeoHeader parses and writes the header (GeoHeader.swift:50,94) |
| SRP-GEO-03 | Open | GzipStreamDecoder.process 62 lines (GzipStream.swift:25) |
| SRP-GEO-04 | Open | openCurrent still decides and installs the seed (GeoDatabaseStore.swift:118-141) |
| SRP-GEO-05 | Closed | GeoAddress.swift, GeoArchive.swift, GeoDatabaseUpdater.swift now match their types |
| SRP-GEO-06 | Closed | single writeState through durable replace (GeoDatabaseStore.swift:108) |
| OCP-GEO-01 | Open | (partly: golden pins shape; no version field in GeoMetadata or GeoState) |
| LSP-GEO-01 | Open | no shared contract suite for GeoDownloading or GeoStoring conformers |
| ISP-GEO-01 | Open | (partly: @unchecked gone from sources; builder, decoder, GeoState still public) |
| DIP-GEO-01 | Open | (partly: GeoStoring port and FileSystem for writes; reads direct GeoDatabase.swift:23,29) |
| DIP-GEO-02 | Closed | clock injected in store and updater, builtAt passed in, no Date() |
| DIP-GEO-03 | Closed | The build is a child task that checks cancellation between chunks and before install; a cancelled check records no failure (GeoHiddenFailureTests). |
| CC-GEO-01 | Closed | 0 lines over 160 characters |
| CC-GEO-02 | Open | (partly) the updater's state writes are logged and the back-off is kept when they fail; other `try?` have no reason. |
| CC-GEO-03 | Open | (partly) an unusable state file is kept as `.damaged`, logged and counted as a failed attempt; a damaged current database is still replaced by the seed copy. |
| CC-GEO-04 | Open | failed(String), persisted lastFailure string, notPublishedMessage compared (GeoDatabaseUpdater.swift:73) |
| CC-GEO-05 | Open | (partly: renamex_np gone; 65_536, 1 << 20, TimeInterval products remain) |
| CC-GEO-06 | Open | (partly: dead `_ =` gone, builtSeconds still unused; two dates unchecked) |
| CC-GEO-07 | Open | findPlace 7 parameters, ternary decode repeated (GeoDatabase.swift:104,111-113,230-252) |
| CC-GEO-08 | Open | main.swift single exit code 2, month check conditional, no tool test |
| CC-GEO-09 | Open | README names OpenConnectionGeo, OCGeoWriter.swift:95 history comment, WORKLOG kept |
| TST-GEO-01 | Closed | Tests/Golden/GeoDatabase/small.ocgeo and GeoState golden tests |
| TST-GEO-02 | Closed | updater tests use ManualClock, no real sleep (GeoUpdaterFakes.swift:29) |
| TST-GEO-03 | Open | corruption fuzz still SystemRandomNumberGenerator (GeoDatabaseTests+Robustness.swift:46) |
| TST-GEO-04 | Open | message-text asserts remain (GeoDatabaseUpdaterTests.swift:132,221,229,259,269,289) |
| TST-GEO-05 | Open | (partly: Swift Testing, static cleanup gone; gzip child process Fixture.swift:43, @unchecked fakes) |
| TST-GEO-06 | Open | (partly: IPv6 overlap row and state-write failure tests exist; geo-build untested) |
| BUG-GEO-01 | Closed | encoder rejects IPv6 start before previous end (GeoRangeEncoder.swift:38), builder test table |
| BUG-GEO-02 | Closed | unsavedState keeps install record after failed write (GeoDatabaseStore.swift:57,189-194), test |

## SUB

subscription-updater/: [subscriptions.md](areas/subscriptions.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-SUB-01 | Closed | Pure transitions in SubscriptionTransitions.swift:15-66 |
| SRP-SUB-02 | Open | Lists.swift still holds four unrelated concepts (Lists.swift:7,76,204,263) |
| SRP-SUB-03 | Closed | `prepare` then `commit` (Updater.swift:105,140) |
| OCP-SUB-01 | Open | Format list spread over Content.swift:4,36-37 and Updater.swift:189-236 |
| OCP-SUB-02 | Open | `parseCounts` still string keys (Updater.swift:211-225) |
| ISP-SUB-01 | Open | 10 public methods; daemon still reads the store (SubscriptionManager.swift:29,43) |
| DIP-SUB-01 | Closed | `HTTPTransport` port, shared `ResponsePolicy`, hook removed (Fetcher.swift:43,60-62) |
| DIP-SUB-02 | Closed | `FileSystem` port, no `FileManager` (Store.swift:18,42,73) |
| DIP-SUB-03 | Open | (partly: clock required; `lsrulesParser` still defaults to nil, Updater.swift:30) |
| DIP-SUB-04 | Closed | Conformance in ReviewedSendables.swift, Swift 6 package (Package.swift:2) |
| CC-SUB-01 | Closed | No source line over 160 (awk over the package) |
| CC-SUB-02 | Open | Two `try?` still uncommented (Fetcher.swift:53, Store.swift:23) |
| CC-SUB-03 | Open | Prose still persisted in `lastError` (Updater.swift:127-130) |
| CC-SUB-04 | Closed | an undecodable or other-version store is set aside and reported (`unreadableCopy`, Store.swift; `fix-worst-defects`) |
| CC-SUB-05 | Open | 64 MiB fetch cap vs 16 MiB parse cap, literals in 4 files (Fetcher.swift:30, Lists.swift:8) |
| CC-SUB-06 | Open | Phase computed twice (SubscriptionTransitions.swift:60, SubscriptionManager.swift:115); `statuses`, `updateDue` test-only |
| CC-SUB-07 | Open | Unnamed 3-tuple and repeated kind guard (Updater.swift:189-218) |
| CC-SUB-08 | Closed | 29 December 2026: one parser for every list of names, `BlocklistParser`; a line is classified apart from the exception rule |
| CC-SUB-09 | Open | (partly: IDs comment corrected, Lists.swift:189-191; computed `encoder` and redundant clause remain, Store.swift:80, Content.swift:16) |
| TST-SUB-01 | Closed | Swift Testing, `ScriptedHTTPTransport` per test, no global stub (no `StubProtocol`) |
| TST-SUB-02 | Open | (partly: rule IDs and store golden pinned; parsers still tested with inline snippets, no real-list fixtures) |
| TST-SUB-03 | Closed | Corrupt store, cancel, commit-after-apply, CRLF covered (SubscriptionStoreTests.swift:53-87, +Robustness.swift:10, AdblockListParserTests.swift:110) |
| TST-SUB-04 | Closed | One suite per production type (test file listing) |
| BUG-SUB-01 | Closed | `.cancelled` rethrown without state change (Updater.swift:120-124, Fetcher.swift:85) |
| BUG-SUB-02 | Closed | One splitter for CR, LF, CRLF (Lists.swift:21-42) |
| BUG-SUB-03 | Closed | One recipe for every list format since 29 December 2026 (`RuleIdentity.listEntry`), pinned by AdblockListParserTests+RuleIDs.swift |
| BUG-SUB-04 | Closed | `$important` blocks survive ordinary exceptions (Lists.swift:176-180) |
| BUG-SUB-05 | Closed | Commit only after apply; 304 restores last-good (Updater.swift:136-157, SubscriptionScheduler.swift:178-196) |
| BUG-SUB-06 | Closed | Earlier results kept when a later list fails (Updater.swift:88-94) |

## UPD

app-updater/: [updater.md](areas/updater.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-UPD-01 | Closed | `BundleAdmission` used by select, stage, install, rollback (BundleAdmission.swift; UC:126,140,154,168,174). |
| SRP-UPD-02 | Closed | `FeedTrustState` with one writer (UC:106), atomic `update` under a lock (Preferences.swift:86-93). |
| SRP-UPD-03 | Closed | URLPolicy.swift, BundleInfo.swift, BundleFinder.swift exist as separate files. |
| OCP-UPD-01 | Open | Channel rule still a boolean inside `select` (UC:125). |
| LSP-UPD-01 | Open | (partly) / Throwing variants added; `load/save/update` still swallow; no contract suite for the two stores. |
| LSP-UPD-02 | Superseded | `InstallFileOps` is gone; `AtomicInstaller` takes the `FileSystem` port, which has a contract suite in ports/Tests. |
| ISP-UPD-01 | Open | `public let store`, `install(over:)`, `rollbackToPrevious(over:)` remain (UC:65-66,165,173). |
| DIP-UPD-01 | Open | (partly) / Four defaults remain in the controller init (UC:78-82) and one in `FilePreferencesStore` (Preferences.swift:68). |
| DIP-UPD-02 | Closed | `HTTPTransport` port and ports' `ResponsePolicy` (Network.swift:13-30,57); no URLSession in the package. |
| DIP-UPD-03 | Closed | `FileManager.default` from 12 lines to 1 (release tool, FeedBuilder.swift:73); installer, staging, prefs via `FileSystem`. |
| DIP-UPD-04 | Closed | `signerRequirement` "anchor apple generic ..." applied by `requireSigner` (BundleSecurity.swift:17-64). |
| DIP-UPD-05 | Open | (partly) / Swift 6 done; controller still non-Sendable, app wraps it `@unchecked` (app ReviewedSendables.swift:10). |
| CC-UPD-01 | Open | 30 `try?` in Sources, 1 with a reason (FR-38 row). |
| CC-UPD-02 | Open | (partly) Transport errors mapped, cancellation distinct and no longer recorded as a failed check; strings and prose remain. |
| CC-UPD-03 | Open | `if !hosts.isEmpty` (URLPolicy.swift:12); init default `[]` (UC:33); app doc says empty means any host. |
| CC-UPD-04 | Closed | `admit(sibling)` runs before the swap (Installer.swift:45) and again after (:83). |
| CC-UPD-05 | Closed | Download streams through the transport, hash and count from `HTTPDownload` (Network.swift:43-53). |
| CC-UPD-06 | Open | (partly) / Timeouts named (Network.swift:19-21) but `timeout: 30` (:25) and Unarchive literals remain. |
| CC-UPD-07 | Open | (partly) / In-memory store moved to tests; `UpgradePlan` deleted; `currentVersion`, `swapped`/`assert` remain (Installer.swift:50-53,70). |
| CC-UPD-08 | Open | (partly) / `SystemClock` instead of `Date()` (main.swift:43); string switch with `default:` and late `--output` (main.swift:45,55) remain. |
| TST-UPD-01 | Closed | 22 test structs by type (AtomicInstallerTests, BundleAdmissionTests, HTTPSClientTests, ...); controller tests split by `+Stage`, `+Install`, `+Rollback`. |
| TST-UPD-02 | Open | (partly) / Rollback verifier, corrupt prefs, keygen, dotted build, listing failure tested; no test for empty `allowedHosts` policy or cancelled check. |
| TST-UPD-03 | Closed | Swift Testing, no XCTest and no `StubURLProtocol` (grep); fake `HTTPTransport` from ports. |
| BUG-UPD-01 | Closed | `O_CREAT / O_EXCL` (FeedBuilder.swift:62); FeedBuilderTests "keygen refuses an existing key file". |
| BUG-UPD-02 | Closed | Restore goes through `admit(.restore)` before the swap (UC:174); rollback tests with failing signature and Team ID. |
| BUG-UPD-03 | Closed | `loadOrThrow`, `loadTrust`, `saveTrust` throw; unreadable file never overwritten; StateFile tests. |
| BUG-UPD-04 | Closed | `BundleInfo.read` refuses dotted or oversized builds with the value named (BundleInfo.swift:15-25); generate.py:79 owns the format. |
| BUG-UPD-05 | Closed | stderr to a file, 300 s timeout, unpacked-size cap (Unarchive.swift:14-80); integration tests for each. |
| BUG-UPD-06 | Closed | Failed move-back keeps staging and says where (Installer.swift:136-141); test "a failed move back keeps the previous version". |

## MDL

app/ models: [app-models.md](areas/app-models.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-MDL-01 | Closed | AppModel deleted; AppGraph.swift is the root, startup in AppLifecycle.swift, links in Navigator |
| SRP-MDL-02 | Open | (partly: MonitorFeed/MonitorScreenModel split; feed has 22 props and still two sources) / MonitorFeed.swift:12-14 |
| SRP-MDL-03 | Closed | RuleRepository, ConfigurationMirror, SettingsStore; RuleStore.swift 115-line front |
| SRP-MDL-04 | Closed | AlertCoordinator.swift:10-15 runs queue, countdown, identity, cancellation, answering |
| SRP-MDL-05 | Open | (partly: LocalNetwork, RuleActivity, RulePriority, hostnames now Core) / DNS validate AppSettings.swift:559, AlertRuleBuilder.swift:145, ProfileController.swift:75 |
| SRP-MDL-06 | Open | ServiceConnection.swift: 21 props, three Bools, start() 61 lines |
| SRP-MDL-07 | Open | Services.swift 460 lines, ProfileController.swift holds ActivationModel, AppSettings.swift 792 |
| OCP-MDL-01 | Open | per-section decoders remain in AppSettings.swift (94 decodeIfPresent) |
| OCP-MDL-02 | Open | (partly: service outcomes are typed ServiceReply) / 29 `default:` in Models, e.g. RulesScreenModel.swift:21-105 |
| LSP-MDL-01 | Open | default bodies in PromptSource, ConfigurationBackend, TrafficSource, SystemExtensionActivating, ConfigurationPersisting |
| LSP-MDL-02 | Closed | LocalConfigurationFile.swift handles the load throw (ConfigurationPersistence.swift:75); no contract suite (FR-19) |
| ISP-MDL-01 | Open | ConfigurationBackend 26 requirements, PromptSource 10, ConfigurationLink 10 |
| ISP-MDL-02 | Open | (partly: moved into AlertContext struct) / AppGraph.swift:137-180 still assigns 30+ closures after init |
| ISP-MDL-03 | Open | (partly: AppModel gone) / main.swift:18-23 reaches graph.store.settings.dns and dnsProxy |
| DIP-MDL-01 | Closed | AppGraph.live AppGraphLive.swift:33, AppPorts without defaults AppGraph.swift:9-41 |
| DIP-MDL-02 | Open | (partly: network location lookup gone) / ServiceConnection.swift:89 AgentClient, CodeSignature Security, DestinationActions NSWorkspace |
| DIP-MDL-03 | Open | (partly: wall time injected everywhere) / countdown still counts ticks AlertCountdown.swift:5 |
| DIP-MDL-04 | Open | (partly: env passed as parameters, one Mutex list) / RegistrableDomain.swift:10, BuiltInBlocklists.swift:52, CodeSignature.swift:43 |
| DIP-MDL-05 | Open | (partly: PolicyService no longer linked, only tests) / Models and Views still one target (Package.swift) |
| DIP-MDL-06 | Open | (partly: XCTestCase lookup, RecordingNotifier gone from production) / Simulation, DemoData, 2 `try!` DemoData.swift:91,125 |
| CC-MDL-01 | Open | (partly: 160-column check enforced) / 13 functions over 6 parameters, 26 in Services.swift:192,229 |
| CC-MDL-02 | Open | 57 try? in Models, none commented (ServiceStatus.swift:34-42) |
| CC-MDL-03 | Open | (partly: no spin loops, clock injected) / about 15 unowned Task{} ConfigurationMirror.swift:70,132,247,281 |
| CC-MDL-04 | Closed | config, CSV, envelope moved aside; saving blocked when that fails (ConfigurationPersistence.swift:62-114) |
| CC-MDL-05 | Open | (partly: ServiceReply matched by case) / status String on 7 models, 40 String(describing: error) |
| CC-MDL-06 | Open | (partly: some named constants) / 86_400 MonitorFeed.swift:161, 300 MonitorScreenModel.swift:135, n % 900 AppLifecycle.swift:113 |
| CC-MDL-07 | Open | (partly: one lookup, whole sentences, plurals) / English literals AlertRuleBuilder.swift:234, TemporaryVerdicts.swift:53, Deployment |
| CC-MDL-08 | Open | (partly: most cleaned) / AppLifecycle.swift:81, ServiceSettingsSync.swift:113, ServiceConnection.swift:8 |
| CC-MDL-09 | Open | alertTimeoutMarker RuleRepository.swift:63, RuleQuery.swift:170, Updates.swift:208, TemporaryVerdicts.swift:28 |
| CC-MDL-10 | Open | (partly: the app no longer switches profiles, `NetworkFollower` asks and reports) eraseHistory, UpdateEndpoint.builtIn empty Updates.swift:22 |
| CC-MDL-11 | Open | AlertRuleBuilder.rule 9 parameters, DateFormatter AlertRuleBuilder.swift:195,230 |
| CC-MDL-12 | Open | simulation.refresh() 30 sites; flushRemote then lastChangeFailed Backup.swift:335 |
| TST-MDL-01 | Closed | 206 test files named after types, no round names |
| TST-MDL-02 | Closed | Swift Testing, 645 @Test with sentence names, no XCTest |
| TST-MDL-03 | Open | (partly: 2 sleeps left) / RealServiceIntegrationTests.swift:146,252 |
| TST-MDL-04 | Closed | real XPC/system suites tagged integration (AgentClientServiceIntegrationTests.swift:14); unit graphs from fakes |
| TST-MDL-05 | Open | fakes in six app test files, no contract suite |
| TST-MDL-06 | Open | (partly: defect tests added, e.g. AlertRuleBuilderTests+WithoutSuffixList) / 87 `.contains("message")` asserts remain |
| BUG-MDL-01 | Closed | LocalConfigurationFile moves file aside, blocks saving; RuleStoreTests+UnreadableConfiguration |
| BUG-MDL-02 | Closed | MonitorFeed.blockedCount(from:) pages the service's 24 h denials, MonitorFeed.swift:176-194 |
| BUG-MDL-03 | Closed | AlertCountdown.retryNextTick keeps the deadline, AlertCountdown.swift:38; AlertCoordinator.swift:111-113 |
| BUG-MDL-04 | Closed | ConfigurationMirror.State.away keeps snapshot read-only; guardEditing refuses RuleRepository.swift:98-101 |
| BUG-MDL-05 | Closed | availableFilters hides Incoming/Outgoing without direction, MonitorScreenModel.swift:103-106 |
| BUG-MDL-06 | Closed | MonitorAggregator.swift:19,30 uses PolicyCore LocalNetwork with additional ranges |
| BUG-MDL-07 | Closed | RuleActionDispatcher evicts oldest half, Notifier.swift:51-65 |
| BUG-MDL-08 | Superseded | The app writes and reads no destinations CSV since merge `c6123ef`; the list is the service's. |
| BUG-MDL-09 | Open | (partly: the DNS test is real, `DNSTestRunner`) / the local list download is a stub, AppGraphLive.swift; the service downloads |
| BUG-MDL-10 | Closed | refreshSeconds and floatOnTop are read; includeExtensionTraffic was removed on 30 December 2026 |
| BUG-MDL-11 | Closed | AlertWindowPresenter in the model layer, attached by the scene Scenes.swift:20-23 |
| BUG-MDL-12 | Closed | RegistrableDomain.of returns nil without a list, RegistrableDomain.swift:34 |
| BUG-MDL-13 | Closed | protected switches kept unless confirmed, Backup.swift:116-140 and BackupControllerTests+Settings |
| BUG-MDL-14 | Closed | envelopeUnreadable stops pushes, ServiceSettingsSync.swift:79-83,100 |
| BUG-MDL-15 | Closed | addProfile/updateProfile/deleteProfile call guardEditing, RuleRepositoryConfiguration.swift:7-21 |

## ACT

app/ activity views: [app-views-activity.md](areas/app-views-activity.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-ACT-01 | Closed | MonitorListState, ChartWindow, MonitorInspectors.swift, MonitorLogPane.swift took the logic; MonitorWindowView 5 @State |
| SRP-ACT-02 | Open | (partly: DemoHistory left the file) / MonitorView.swift still 10 types incl. IconCache, EntityIcon, PaneHeader, TrafficChart |
| SRP-ACT-03 | Open | (partly: MyLocation to Models) / GeoMapView.swift still holds GeoArc, framed/rect, PlaceSearchSheet, GeoPlacesList, MapScrollZoom |
| SRP-ACT-04 | Open | MenuBarContent still one type (MenuBarView.swift:105-588), sections are computed properties |
| SRP-ACT-05 | Closed | AppLifecycle + AlertWindowPresenter started from delegate (main.swift:36, AppLifecycle.swift:62) |
| SRP-ACT-06 | Closed | DestinationsScreenState/DestinationsScreenModel own filter, statuses, actions |
| SRP-ACT-07 | Closed | one AlertPresentation.automaticAction used by card (AlertViews.swift:97) and coordinator tick |
| SRP-ACT-08 | Open | DNSViews.swift:123-130 still builds Rule(id: UUID()) and calls repository.add |
| SRP-ACT-09 | Open | (partly: MonitorCentre enum, setLogShown/setMapShown) / still two stored Bools, MonitorScreenModel.swift:57,71,73-83 |
| OCP-ACT-01 | Closed | OperationMode.symbol/verdict.tint exhaustive in Common.swift:~38-60 |
| OCP-ACT-02 | Open | DestinationsScreenModel.swift:23 `default: 2`; Common.swift:131 hand list |
| OCP-ACT-03 | Closed | AlertShortcut.all table drives buttons and tooltips (AlertShortcutPolicy.swift:59) |
| ISP-ACT-01 | Closed | AppModel deleted (grep 0); views read typed @Environment parts (AppPartsTests) |
| ISP-ACT-02 | Closed | Navigator.showRules/open(MainDestination); no NotificationCenter use in app |
| DIP-ACT-01 | Closed | MyLocation now Models/MyLocation.swift |
| DIP-ACT-02 | Open | NSWorkspace, FileManager, NSSavePanel, MKLocalSearch, NSPasteboard still in views |
| DIP-ACT-03 | Open | (partly: AppGraph.live, AppLifecycle, FirstOpen/Located gone) / icon caches and MapScrollZoom static remain |
| DIP-ACT-04 | Open | (partly: Date() defaults removed) / `?? .now` remains MonitorView.swift:558 |
| DIP-ACT-05 | Open | demo button MonitorView.swift:152, DemoData.swift, env hooks still ship |
| CC-ACT-01 | Closed | 0 lines over 160 in all ACT files (formatter, check.py) |
| CC-ACT-02 | Open | (partly: ThemeTokens, ThemeTests, contrast pairs) / frame/spacing/opacity/named-colour literals remain; 15 pairs fail AA |
| CC-ACT-03 | Open | records/rows/placed recompute per access (MonitorScreenModel.swift:107, Geo.swift:60); label renders image |
| CC-ACT-04 | Open | (partly: HangingPills gone) / MenuBarView.swift:119,173 `now` written every second, never read |
| CC-ACT-05 | Open | (partly: loop now in DestinationsScreenModel.swift:154 with injected clock) / still 10 s polling plus unowned Task DestinationsView.swift:248 |
| CC-ACT-06 | Open | String(describing: error) at 13 sites, no presenter for rule/store errors |
| CC-ACT-07 | Open | (partly: plural tr for %lld connections/places) / MonitorView.swift:158 hasPrefix on English; DNS chart keys; counts without plural |
| CC-ACT-08 | Open | (partly: limits moved to named constants) / 300/86_400/36*3600/5_000/40_000, key codes, "200ms" text remain |
| CC-ACT-09 | Open | (partly: Show Rules, DashboardLayout.rows fixed) / icons 3x, pasteboard 6x, rateUnit 9x, menus 2x, radio row 2x |
| CC-ACT-10 | Open | (partly: rowSpacing gone, DNS widget wired) / GeoMapView.swift:415, AlertViews.swift:51,425 remain |
| CC-ACT-11 | Open | MonitorView.swift:229, GeoMapView.swift:377, Theme.swift:38 still narrate fixed bugs |
| CC-ACT-12 | Open | (partly: recorded in size-review.md) / 15 functions over 40 lines; DockItem 9, ConnectionListRow 8 values |
| CC-ACT-13 | Open | DashboardView name, "Map Centre" (GeoMapView.swift:180) vs "Control Center" |
| CC-ACT-14 | Closed | `MonitorScreenModel.prepareForOpen` follows the saved showLog |
| TST-ACT-01 | Open | (partly) / pure rules now pinned (ListState, ChartWindow, facts, shortcuts, screen model); view bodies, fit/dock, identity panel untested |
| TST-ACT-02 | Closed | XCTest gone (ban passes); MapFramingTests/ThirdPassTests replaced by type-named suites |
| TST-ACT-03 | Open | (partly: contrast pairs, OperationMode/Action table test) / no per-case tests for Direction, Transport, DestinationKind, LifetimeKind |
| BUG-ACT-01 | Closed | alert window opened by AlertWindowPresenter in AppLifecycle, no view needed (AlertWindowPresenterTests) |
| BUG-ACT-02 | Closed | service connection and ticker start from AppGraph.launch (AppLifecycle.start) |
| BUG-ACT-03 | Closed | AlertShortcutPolicy disables plain keys while Notes field focused (AlertViews.swift:326,340) |
| BUG-ACT-04 | Closed | Navigator.pending holds the request until the main window takes it (NavigatorTests) |
| BUG-ACT-05 | Open | (partly: TableScrollAnchor over NSTableView, unit-tested) / needs run in a real SwiftUI Table |
| BUG-ACT-06 | Closed | identityPanel takes `issue` as parameter, no force unwrap (AlertViews.swift:63,347) |
| BUG-ACT-07 | Closed | DNSLookupsFigure/DNSLookupsWidgetContent show dns.summary.queryCount (DashboardView.swift:180-209) |

## CFG

app/ configuration views: [app-views-configuration.md](areas/app-views-configuration.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-CFG-01 | Closed | `SettingsView.swift` is 30 lines; one file per pane, `SettingsBlocks.swift`, `InstalledAppsSheet.swift`, texts in `SettingsText`. |
| SRP-CFG-02 | Open | (partly: allow plan and all-or-none add extracted and tested; disk scan and signature reading still in `InstalledAppsSheet.swift:52-65`) |
| SRP-CFG-03 | Partly | Adding is in the model now (`ListAdder` in `AddingLists.swift`, 31 December 2026). `BlocklistInspector.update` still fetches, imports and records errors in `GroupViews.swift`. |
| SRP-CFG-04 | Open | Panels and rules-file decode remain in views: `GroupViews.swift:82-84,116`, `AdvancedPane.swift:106-126`, `BackupViews.swift:89,197`. |
| SRP-CFG-05 | Closed | `RuleListQuery` and `RulesScreenModel` own filter, sort, classification; tested (`RuleListQueryTests`, `RulesScreenModelTests`). |
| SRP-CFG-06 | Open | (partly: reasons from `repository.inactiveReasons`; `RuleOwnerInfo` with `getuid()` still duplicates `RuleOwnerKind`, `RuleEditorView.swift:9-21`) |
| SRP-CFG-07 | Open | `Sections.swift`, `ToolViews.swift`, `GroupViews.swift`, editor shared pieces, `AboutView` in `WelcomeTourView.swift` unchanged. |
| SRP-CFG-08 | Closed | `MainDestination`, `MainSection`, `MainLocation` and `Navigator.pending` replace the three vocabularies (`MainNavigation.swift`). |
| SRP-CFG-09 | Open | (partly: `RulesScreenModel` composes 5 actions; 13 view sites and the rule context menu still manual, `RulesView.swift:316-319`) |
| OCP-CFG-01 | Open | (partly: `SettingsPane.tabs` is the one pane list with heights; rows stay hand-written, `SettingsView.pane` still switches) |
| OCP-CFG-02 | Open | (partly: `MainSelection` defaults gone; `RuleSidebarItem` defaults in `RulesView.swift:230,454,518`, `RulesScreenModel.swift:21,38,47,92,105`) |
| OCP-CFG-03 | Open | (partly: `CaseIterable` and `Theme.Kind` used; `ToolViews.swift:~265`, `WelcomeTourView.swift:135`, `SubscriptionViews.swift:75,109` still repeat lists or colours) |
| OCP-CFG-04 | Open | Tour `page` and DNS `tab` are still `Int` (`WelcomeTourView.swift:46-56`, `Sections.swift` DNSPage). |
| OCP-CFG-05 | Closed | `TrafficStoreState`, `SubscriptionOutcome` typed with unknown case; views compare enums (`AdvancedPane.swift:~50`, `GroupViews.swift:282`). |
| LSP-CFG-01 | Open | `ImportKind.id = hashValue` `RulesView.swift:61`; `.id(rule.id + "\(timeIntervalSince1970)")` `:477-478`. |
| ISP-CFG-01 | Open | (partly: `AppModel` deleted, typed `@Environment` parts; 103 `store.settings.x.y` chains remain) |
| ISP-CFG-02 | Open | `@Binding var error` in four inspectors (`GroupViews.swift:27,131,181,311`); `report` callback `BackupViews.swift`. |
| DIP-CFG-01 | Open | Panels, `FileManager`, `NSWorkspace`, `getuid()`, `Bundle.main` still in views (see FR-08/FR-32). |
| DIP-CFG-02 | Open | "Load Example Rules" `RulesView.swift:419`, service-pin editor `ToolViews.swift:171-246`, `OPENCONNECTION_*` in views. |
| DIP-CFG-03 | Open | (partly: `NotificationCenter` and `ruleSearchRequest` gone; views still install window openers into `Navigator`, `MainWindowView.swift:62-66`) |
| CC-CFG-01 | Closed | `check.py` enforces 160 characters; no line over 160 in the CFG files. |
| CC-CFG-02 | Open | 29 bodies over 40 lines; recorded "split planned" in size-review. |
| CC-CFG-03 | Open | (partly: padding, radius, font-size and RGB tokens and a lint; frame literals and system colours remain) |
| CC-CFG-04 | Open | (partly: catalogue and tests cover literals, plurals exist; hand plural `RulesView.swift:126`, concatenated `countText`) |
| CC-CFG-05 | Open | 22 `String(describing: error)` in views; no presenter. |
| CC-CFG-06 | Open | (partly: the profile answer shows its error and a group is created inactive in one step; `InstalledAppsSheet.swift` and `RuleEditorView.swift` still have a `try?` without a comment) |
| CC-CFG-07 | Open | `Note`/`ToolNote`, `CardSection`/`ToolCard`, `EditorNotice`/`Banner`, three creation sheets unchanged. |
| CC-CFG-08 | Open | (partly: query moved to the model, still evaluated in `body` `RulesView.swift:85`; `RuleProcessIcon.body` touches disk `RuleEditorView.swift:28`) |
| CC-CFG-09 | Open | (partly: `Date()` replaced by `repository.now`; `5...300`, `1...60`, "200 ms", "2 minutes" remain) |
| CC-CFG-10 | Open | About 27 `Task {` in CFG views and `Task.detached` `InstalledAppsSheet.swift:53`. |
| CC-CFG-11 | Open | (partly: dead `MainSelection` cases gone; blocklist / online list / subscription naming still mixed in views) |
| TST-CFG-01 | Closed | Characterization and unit tests now pin tour mode, inactive reasons, approve-next, installed-apps plan, lock on import; view bodies stay untested. |
| BUG-CFG-01 | Closed | `TourPresetChoice` changes the mode only when a preset was picked (`WelcomeTourView.swift`); `TourPresetChoiceTests`. |
| BUG-CFG-02 | Closed | `importBackup` calls `guardEditing()` (`RuleRepositoryConfiguration.swift:58`); button disabled while locked (`AdvancedPane.swift:92`). |
| BUG-CFG-03 | Closed | `InactiveRuleReasons` maps every `RuleActivity.InactiveReason`, incl. group off in profile; `InactiveRuleReasonsTests`. |
| BUG-CFG-04 | Closed | `RulesScreenModel.approveAndNext` takes the visible rows (`RulesScreenModel.swift:121-128`); `RulesScreenModelTests`. |
| BUG-CFG-05 | Closed | One batch `repository.add(rules)` all-or-none (`RuleRepository.swift:136-147`); `InstalledAppsAllowingTests`. |
| BUG-CFG-06 | Closed | `Navigator.pending` is kept until `deliverPending` on appear (`Navigator.swift:55-72`, `MainWindowView.swift:63`); `NavigatorTests`. |

## CLI

cli/: [cli.md](areas/cli.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-CLI-01 | Open | `ModelFile` and format sniffing still in `ModelCommands.swift:6-19,126-140`; built twice (`:61,334`); no golden. |
| SRP-CLI-02 | Open | Settings merge and terminal-access rule inline in `restore` (`ModelCommands.swift:282-303`); recorded "split planned". |
| SRP-CLI-03 | Open | (partly: `destinations` and `geoSummary` extracted; `logTraffic` still 87 lines with ranking, totals, list, stream) |
| SRP-CLI-04 | Open | `ruleGroup` still lists, plans both modes and repeats the apply tail (`ManagementCommands.swift:97-185`). |
| SRP-CLI-05 | Closed | `restrictions` reads `ServiceAuthorization`/`AgentOperation.authority` (`SettingsCommands.swift:118-146,176`). |
| SRP-CLI-06 | Open | Connection resolution still 15 lines in `CLI.execute` (`CLI.swift:134-152`); no `ConnectionOptions.resolve`. |
| SRP-CLI-07 | Open | `OtherCommands`, `ManagementCommands`, `Environment.swift` (7 types) unchanged. |
| OCP-CLI-01 | Open | (partly: outcomes typed via `TrafficOutcome`/`DNSLogOutcome`; formats, schedules, debug modes, `outcome`/`direction` strings remain) |
| OCP-CLI-02 | Open | Test still hard-codes `vendor.count + 2` (`CLITests.swift:107`); globals still a separate array. |
| LSP-CLI-01 | Open | Six default bodies remain in `public extension ServiceAPI` (`Environment.swift:38-49`), though `ClientService` overrides all. |
| ISP-CLI-01 | Open | `ServiceAPI` has 23 requirements; commands get the whole context. |
| ISP-CLI-02 | Open | `CLIEnvironment` 14 members, 11-parameter init (`Environment.swift:81-120`). |
| DIP-CLI-01 | Closed | `cli/Package.swift` has no `../app`; `AgentClient` from `policy-wire`. |
| DIP-CLI-02 | Open | (partly: `ServiceNames` shared with the app; `OPENCONNECTION_*` names literal in `CLI.swift:140-143`; deployment-template check not found) |
| CC-CLI-01 | Open | Nine functions over 40 lines (list under FR-41), all recorded "split planned". |
| CC-CLI-02 | Closed | No line over 160 in `cli/Sources` (awk); `check.py` line-length passes. |
| CC-CLI-03 | Open | (partly: `restrictions` fixed; own `JSONValue`, hex parse, `"user mapping"` text match, group toggle remain) |
| CC-CLI-04 | Open | `3650 * 86400`, `500`, 8 uncommented `try?` (`JSONValue.swift:11-54`), `encoded()` falls back to `null`. |
| CC-CLI-05 | Open | `help <command>` prints the overview (`CLI.swift:110`); `O_TRUNC` (`LiveEnvironment.swift:18`); `describe` ends in `String(describing:)`. |
| CC-CLI-06 | Open | (partly: `BufferSink` moved to tests, `trafficGeoSummary` used; dated comments `Environment.swift:22,24,33` and duplicate branch `CLI.swift:114` remain) |
| TST-CLI-01 | Closed | Split into `CLITests`, `ModelCommandsTests`, `ManagementCommandsTests`, `LogCommandsTests`, `DNSCommandsTests` and others; Swift Testing. |
| TST-CLI-02 | Closed | `ClientServiceIntegrationTests.swift:148` calls `dns-log` and geo through `ClientService` against the real service. |
| TST-CLI-03 | Open | (partly: regression tests for BUG-CLI-02..06 and a `writeFile` test exist; partial-write paths untested; what `ownTeam` goes by is tested, a tool with a real certificate only by hand) |
| TST-CLI-04 | Open | (partly: duplicate `TestDirectoryCleanup` gone for `ScratchFolder`; tests still match message text, e.g. `CLIEnvironmentTests.swift:22`) |
| BUG-CLI-01 | Closed | `ClientService.swift:29-31` forwards the three calls; real-service test. |
| BUG-CLI-02 | Closed | `codeHashBytes` checks 40 ASCII hex digits as bytes (`ClientService.swift:63-77`); `ServiceConnectorTests.swift:109`. |
| BUG-CLI-03 | Closed | Stream polls newest first (`LogCommands.swift:246`); `LogCommandsTests.swift:162`. |
| BUG-CLI-04 | Closed | `refuse` rejects options a mode ignores (`LogCommands.swift:159-163`); `LogCommandsTests.swift:184`. |
| BUG-CLI-05 | Closed | `takesNextArgument` handles `-vu root` (`CLI.swift:62-72`); `CLITests.swift:62`. |
| BUG-CLI-06 | Closed | `fetch` filters on `lastSeen` (`LogCommands.swift:142-156`); `LogCommandsTests.swift:143`. |

## DEP

deployment/: [deployment.md](areas/deployment.md).

| Finding | Status | Where it stands |
|---|---|---|
| SRP-DEP-01 | Open | O (partly): named functions, no long lines; still one 907-line file, seven jobs, no golden (generate.py) |
| SRP-DEP-02 | Closed | verify.py named checks over BuiltApp (:133), explicit `require` (:107), fixed order |
| SRP-DEP-03 | Open | O (partly): platform calls in ports; still 22 stored properties, isEndpointSecurity chains (DeploymentController.swift:12-42) |
| SRP-DEP-04 | Open | DeploymentActivator.activate (:65-94) unchanged mix of conversion, publish, activate, poll |
| OCP-DEP-01 | Open | product lists generate.py:425-440 and verify.py:58 regex still hand-kept |
| OCP-DEP-02 | Open | per-file source lists generate.py:582-598,688-695 and filter-platform/Package.swift:31 |
| OCP-DEP-03 | Open | `default:` over ActivationComponent at DeploymentActivator.swift:101; another at DeploymentController.swift:96 |
| ISP-DEP-01 | Open | activator sets dnsProxySettings/onProxySettings and reads four steps (DeploymentActivator.swift:35,57-59,73) |
| DIP-DEP-01 | Open | deployment/Package.swift:18 still depends on OpenConnectionKit; conversion takes DNSSettings |
| DIP-DEP-02 | Closed | five ports DeploymentPorts.swift, adapters DeploymentPlatform.swift, 49 tests on fakes |
| DIP-DEP-03 | Open | app main.swift:7 `#if canImport(DNSResolver)`; loose files generate.py:529-535 |
| CC-DEP-01 | Open | O (partly): generate.py and verify.py rewritten; build.py:9-26 golfed, six lines over 160 |
| CC-DEP-02 | Open | O (partly): names from identities.json; team ID value, Info.plist keys, team format retyped |
| CC-DEP-03 | Closed | generate.py has no package draft or pops; one target graph |
| CC-DEP-04 | Open | pbxproj tracked with 27 team IDs; regex patch generate.py:817-863 remains |
| CC-DEP-05 | Open | O (partly): `assert` gone (verify.py:107); embedded entitlements unread (:371-373) |
| CC-DEP-06 | Open | O (partly): names from identities.json; TEAM hard-coded install-local.sh:19, daemon-only check, unconfirmed rm -rf |
| CC-DEP-07 | Open | O (partly): 3 s sleep and Date() gone; five unowned Task{}, poll loop DeploymentActivator.swift:87-92 |
| CC-DEP-08 | Open | NSError code 1 DeploymentController.swift:122; `"\(error)"` DeploymentActivator.swift:74; untyped English strings |
| CC-DEP-09 | Open | O (partly): README.md:48,:70 stale; FilterMain.swift:3 unused import; dead members now allowlisted |
| CC-DEP-10 | Open | DNSSettingsConversion.swift:62-63 drops invalid pin; :74 `UInt16($0)` can trap |
| CC-DEP-11 | Open | O (partly): checkpoint.json deleted; WORKLOG.md keeps 73 build bullets; tools stay in deployment/ |
| CC-DEP-12 | Open | make_frames.py: 28 lines over 160, activity() 112 lines, palette duplicated |
| CC-DEP-13 | Open | build.py:15 hard-coded Europe/Zurich; :33 only CalledProcessError sets failed |
| TST-DEP-01 | Open | O (partly): 49 controller tests on fakes; activator, adapters, scripts, port contracts untested |
| TST-DEP-02 | Open | O (partly): per-key tests via --output-directory; no checked-in golden of any document |
| TST-DEP-03 | Open | O (partly): @testable gone, Swift Testing; package Swift 5 mode, activator excluded (Package.swift:22,34) |
| BUG-DEP-01 | Closed | verify.py:94-97 LIMITATIONS names the daemon run; VerifyClaimsTests pins it |
| BUG-DEP-02 | Closed | generate.py:78-99 integer build number, validated; BuildNumberTests |
| BUG-DEP-03 | Open | O (partly): the System page no longer lists the part (ActivationComponent in Services.swift); activateEndpointSecurity has no caller |
| BUG-DEP-04 | Closed | uninstall awaits PendingRequests (DeploymentController.swift:278, 300 s on clock); 3 s sleep gone |
| BUG-DEP-05 | Closed | registerPolicyDaemon follows daemon.step after register (DeploymentController.swift:85-99) |

## ARCH

cross-cutting: [cross-cutting.md](areas/cross-cutting.md).

| Finding | Status | Where it stands |
|---|---|---|
| DIP-ARCH-01 | Closed | policy-wire holds the wire types; production importers of PolicyService: daemon-host only |
| DIP-ARCH-02 | Open | O (partly): cli no longer depends on app (cli/Package.swift:9-11); deployment/Package.swift:18 still does |
| DIP-ARCH-03 | Closed | ports/Sources/Clocks/WallClock.swift; Date() only at :44 (but `.now` MonitorView.swift:558) |
| CC-ARCH-01 | Closed | check.py:124 line-length gate passes for tracked Swift; Python tools still exceed 160 |
| CC-ARCH-02 | Open | O (partly): 12 renames and glossary; process-identity, app-updater, endpoint-security, deployment still differ |
| CC-ARCH-03 | Closed | PolicyWire ServiceNames.swift, identities.json, check.py identities step; residuals under CC-DEP-02 |
| CC-ARCH-04 | Open | O (partly): 4 of 6 now Swift 6; FilterPlatform v5 documented (Package.swift:35-38), deployment v5 (:34) unexplained |
| TST-ARCH-01 | Closed | no XCTest import (check.py:257) and no round-named test files |
| TST-ARCH-02 | Open | O (partly): 51 down to about 9 real-sleep sites (RealServiceIntegrationTests, ServiceHarness, Occurrence.swift:35) |
| TST-ARCH-03 | Open | O (partly): check.py is a local gate; no CI or hook; no import-direction or Date() check yet |
