# Open items

> Part of the [OpenConnection standards audit](README.md). Written 2 November 2026 against commit `4373dbb` (branch
> `wave-7-tests-and-tooling`), after waves 0 to 7. One list of what is still open, from the "Done" and "Progress" entries of
> [fix-waves.md](fix-waves.md), [defects.md](defects.md), the "Not wired" lines of `deployment/dead-code-allow.txt`, the "split
> planned" rows of [size-review.md](size-review.md), and a review of the code itself ([rule-status.md](rule-status.md)).

The list has 101 items in four groups: 24 need an owner decision, 32 are real defects or gaps, 15 are left from the UI rebuild and
30 are remaining refactors (updated 1 January 2027: an uninstall can take all data along, demonstration content and developer switches are out of distribution builds, and the
question about a new network and what it is answered with work). Each item is one line and names where it is recorded. Behind the refactors are the 309
findings of the audit that are still open: [finding-status.md](finding-status.md) lists every one of the 538 with its status, and the area
documents hold the findings themselves. An item that needs a run (VM, timing, a fault test) says so; the review ran nothing.

Where this list disagrees with fix-waves.md, it follows the code as read for this review: see "Where a wave's claim did not hold"
in rule-status.md.

## 1. Needs an owner decision

- Whether `filterFailMode` governs the DNS side too: the DNS proxy resolves normally when the service is unavailable, and ignores the setting.
  Recorded in platform.md DIP-PLAT-03; fix-waves.md decision 1.
- Whether the unanswered-alert `.deny` after the TCP/UDP limit stays outside `FailMode` (`XPCDecisionBridge.swift:302`). Recorded in fix-waves.md wave
  4; finding-status.md PLAT.
- `DNSDomain` folds U+212A to `k` where `HostnameNormalizer` refuses it: share the PolicyCore rule, or pin the difference with a test. Recorded in
  fix-waves.md wave 5 "Still open"; platform.md.
- Move `FilterPlatform` and its tests to Swift 6 (needs a replacement for the `NEAppProxyUDPFlow` datagram calls, a change to the live DNS path).
  Recorded in fix-waves.md wave 5; filter-platform/Package.swift:35-38.
- Give `deployment/Package.swift` a Swift 6 mode, or record why it is Swift 5 while Xcode builds the same files in Swift 6. Recorded in
  deployment/Package.swift:34; areas/cross-cutting.md CC-ARCH-04.
- Rule IDs: keep hashing the `Codable` layout of `Rule` (frozen by `RuleIdentityGoldenTests`) or introduce a versioned canonical form, which orphans
  stored IDs, usage counters and history rows. Recorded in policy-core.md CC-CORE-05.
- Whether `PolicyCore` returns typed reason and limitation codes with the app owning all words, or keeps English plus the app's text-keyed table.
  Recorded in policy-core.md CC-CORE-04; rule-status.md FR-10, FR-46.
- Demo and sample code in release builds: `Simulation` (the "Try Your Rules" page, whose fields start with an example app, site and address) and the
  service-pin editor still ship: decide before the first release. Recorded in fix-waves.md decision 4; app-models.md DIP-MDL-06.
- The app has its own registrable-domain policy (`RegistrableDomain.swift`) beside the one in `traffic-stats`; the two differ on IP addresses.
  Recorded in monitor.md DIP-MON-03; rule-status.md FR-04.
- Display names ("All traffic", "Hidden Connections") are persisted in traffic snapshots: a format change to version 5 and new goldens. Recorded in
  monitor.md CC-MON-03.
- Inject the Public Suffix List into the history, journal the derived domain, and say how a failed list load is reported. Recorded in monitor.md
  DIP-MON-03, CC-MON-08.
- Require a non-empty `allowedHosts` for updates, or default to the feed host. Recorded in updater.md CC-UPD-03.
- The shipped update endpoint is empty: no release path exists until the owner supplies a feed URL and key. Recorded in app Updates.swift:22
  (`UpdateEndpoint.builtIn`); updater.md.
- The Endpoint Security activation path stays unwired until Apple grants the entitlement. Recorded in dead-code-allow.txt (five Not wired lines);
  defects.md BUG-DEP-03.
- Stop tracking the generated `OpenConnection.xcodeproj` (27 team-ID occurrences) and drop the pbxproj regex patch. Recorded in deployment.md
  CC-DEP-04.
- Enforce the `ProviderOperation` and `LifecycleOperation` authorization tables in the listeners, or delete them. Recorded in dead-code-allow.txt (Not
  wired); service.md SRP-SVC-06.
- `AgentRPC` has 44 requirements (it grew from 41): split into capability protocols or record a reason. Recorded in service.md ISP-SVC-02;
  rule-status.md FR-26.
- Keep the legacy plain-text error replies (history, prompts, respond, provider evaluate and poll) for old peers, or move them to typed codes.
  Recorded in fix-waves.md wave 5; service.md.
- No CI or hook runs `check.py`: decide whether to add one. Recorded in fix-waves.md TST-ARCH-03; rule-status.md FR-49.
- Record exceptions for the 24 types over 15 stored properties, or split them. Recorded in rule-status.md FR-02; facts in review-checklist.json FR-02.
- Is the CLI localised? All its text is inline English. Recorded in cli.md; rule-status.md FR-46.
- Split the app's Models and Views into separate targets, or accept one target with 199 public declarations. Recorded in app-models.md DIP-MDL-05.
- Record a strong reason for the three view files over 500 code lines (`MonitorView` 530, `GeoMapView` 628, `MenuBarView` 567).
  Recorded in size-review.md; app-views-activity.md.
- Route `DispatchTime.now()` and implicit `.now` (`Unarchive.swift:60,68`, `AgentClient.swift:389`, `MonitorView.swift:558`) through `WallClock`, or
  record an exception. Recorded in rule-status.md FR-33.

## 2. Real defects and gaps

### Features that look meant to run and do not ("Not wired")

- Nine settings that nothing read were removed on 29 December 2026: Traffic meter, Warn before denying, Save locations of networks, Distinguish OpenVPN
  remote servers, the asserted-names check in Security, three notifications (denied during an update, ignored simulated input, list update failures)
  and Keep a diagnostic log. The UI rebuild removed one more, a notification for apps decided without a question, and built the one for failed
  list updates.
- `ProviderOperation` and `LifecycleOperation` tables are read by tests only; each handler checks its bound connection itself. Recorded in
  dead-code-allow.txt (Not wired); review of policy-service.
- The Endpoint Security path (`activateEndpointSecurity`, status and step) is wired to no route, and `ESProcessLifecycleSource.subscribe` is untested.
  Recorded in dead-code-allow.txt (five Not wired lines); platform.md TST-PLAT-01.
- Local blocklist download is stubbed in the shipped app (`UnavailableSubscriptionFetcher`), because the service downloads the lists; the views hide
  the control. Recorded in app AppGraphLive.swift; defects.md BUG-MDL-09.
- Request `version` fields (31 request types) are written and never read: a newer-version request is handled as if current. Recorded in policy-wire
  WireCoding.swift:25-53; service.md CC-SVC-06.

### Failures that are hidden

- The legacy `hide` reply says nothing about a hide that failed. Recorded in service.md CC-SVC-02.
- Endpoint Security calls ignore results (`es_mute_process`, `es_unsubscribe_all`, `es_delete_client`); never run with the entitlement. Recorded in
  platform.md CC-PLAT-12.
- Rule origin is stored in free text (`alertTimeoutMarker` in `rule.notes`, an id prefix, a translated update-result sentence, a locale-formatted
  date). Recorded in app-models.md CC-MDL-09, CC-MDL-11.

### Other defects and gaps

- Online lists, after the changes of 29 December 2026 (M22, M23):
  - A download cut off by a server that announces no length (chunked) is reported as complete by macOS (measured over plain HTTP on this Mac). Only
    the half-size rule catches it, so a smaller cut, a list under 100 entries and a first download are not caught.
  - A list switched off or removed in the moment between the last look at it and the write of its new rules still gets them; the look comes right
    before the write. A removed list can come back as a group only when its group was missing already when the download began.
  - One entry of a blocklist may cover an IPv4 /8 at most, but a hostile list can still name all 256 of them. A list decides what is blocked, so
    it has to come from someone trusted; switching it off is one click.
- Site rules, seen in the VM on 29 December 2026:
  - An allow rule for a site needs our DNS proxy: with DNS protection off, or for a program that looks names up over its own encrypted DNS, Block mode
    refuses the site. The same holds after a restart for a program that keeps an address in its own memory.
  - A TCP connection without a name (macOS names one only for about 45 seconds after the lookup, measured on 30 December 2026) is refused when
    every site it used before at its address is blocked, or, when it used none, every site any program looked up there. When a site that is not
    blocked shares the address it goes through, because it may be that one. An allow rule covers such a connection only while its site is the one
    name known at the address; otherwise Block mode refuses it and Ask mode asks. A program with its own encrypted DNS reaches a blocked site,
    unless another program looked the site up. The service keeps these names in memory only, so they are gone after it restarts.
  - The lookups of a blocked program still leave the Mac, in Block mode and with a rule that blocks it everywhere, so it can send data inside
    names. They cannot be refused for one program: macOS merges identical lookups of different programs and gives them one answer
    (`FindDuplicateQuestion` in Apple's published mDNSResponder compares no process), so a refusal would reach programs that are allowed.
    For the same reason a rule for one program and a site leaves the lookup alone and does not see an alias (CNAME) the site points to.
  - On a network that reaches IPv4 only through NAT64, macOS connects to an IPv6 address made from the IPv4 one (`64:ff9b::/96` or a prefix of
    the network's own). A rule for an IPv4 address or range does not match it; rules for sites do.
  - Where one program is allowed everything with a high priority and another looks up a name on a blocklist, the allowed one can get the
    blocked answer from macOS for up to a minute.
  - Block Everything makes lookups time out instead of failing at once, on purpose. For an answer at once the filter would have to let the lookups
    out and rely on macOS handing each one to our DNS proxy. Neither the filter nor the service can see whether it does: a proxy that is being
    stopped or has just crashed still counts as connected for a moment. A lookup let out then could reach the network, and with it data in its name.
- macOS does not tell the filter that a program gave up while its connection was held for a question (measured in the VM on 30 December 2026: the
  program stopped after 6 s). The question stays until its limit of 29 s, and the answer counts from the next try on.
- An answer to a question that came too late is a plain rule. For a program that is signed without a developer certificate it holds the path and the
  identifier only, like a rule made by hand, so another program put in its place matches it without a warning.
- A rule by signature holds a program only while the filter can check it against the running program. When that fails later, for example for an app
  that runs on while its file is replaced, a rule by signature alone does not match until the app starts again, and the mode decides. This is so for
  rules made by hand, for an older Block from a question, and for Allow, where the person is asked again. Block names the program by path as well
  (F42); pressing Block again adds the path to an older one.
- After the extension crashes or is killed, macOS can take up to about 70 seconds to restart the DNS proxy, and a lookup failed in that gap in the VM. The
  delay grew from about 0 to 72 seconds over repeated kills and was 10 seconds right after an update, so it looks like macOS's own back-off; the cause is
  not confirmed. The proxy cannot act until it is restarted.
- The Wi-Fi login page behind an encrypted system resolver (a configuration profile) has not been tried on a real login network. Before the login the
  network's own servers are asked for the login names, unencrypted. The tests cover the routing, not the reading of those servers from the settings
  macOS keeps (`DNSProxySystemResolvers.ofNetwork`). Needs a run in the test VM with such a profile and a network that has a login page.
- On the very first start ever, or if the saved DNS settings cannot be read, a proxy with the service down still uses cleartext system DNS until the
  service answers. Owner's choice of 2 November 2026: accepted, against blocking DNS. Recorded in DNSProxyProvider.swift.
- The shared DoH pool: `HTTPSDNSTransport.sharedPool` and `sharedSessions` are process-wide statics reached by `public init()`,
  `NetworkDNSTransport.init()` and the `FailoverResolver.init` default; test-only `closeConnections()` closes them for every transport. Production
  composition builds private pools. Recorded in resolver.md DIP-RES-02; fix-waves.md wave 7; HTTPSTransport.swift:16-18.
- The production daemon leaves `bootID` to its default `BootIdentity.current()` (a sysctl). Recorded in service.md; HostListeners.swift:44-52.
- `AgentClient` times out on real `DispatchQueue` time with no clock port. Recorded in service.md; AgentClient.swift.
- With 50,000 connections open at once, each further one costs about 6 to 20 ms (29 December 2026, measured in a harness, not live).
- History is written at the service's tick, so a crash can lose about the last second of it. Accepted for the 100 times lower cost.
- The DNS proxy reads `SCDynamicStore` on every DNS flow. Recorded in platform.md CC-PLAT-11, whose other half (long UDP flows keep stale resolvers) is fixed.
- `DeploymentActivator` polls every 0.25 s for up to 20 s, and it is not compiled by the package, so `check.py` never builds it (the Xcode build does).
  Recorded in deployment.md; DeploymentActivator.swift.
- CLI: six `ServiceAPI` default bodies answer "not supported". Recorded in cli.md LSP-CLI-01.
- An installation from before December 2026 keeps its settings file, so its rollback counter stays inside the statistics directory. Accepted: moving a
  counter is how a rollback would look.
- The `version` in a request is written and not checked. Kept on purpose: during an update the app and the service differ for a moment, the formats
  only grow, and refusing a newer peer would cut the filter off from its service.
- `geo-build` exits 2 for every failure, validates the month only without `--source-url`, builds a 1970 header for a bad month, and has no test.
  Recorded in geo.md CC-GEO-08.
- `PersistentTrafficHistory` throws `invalidConfiguration` for a future time in `advance`, `recordRuleMatch` and `recordReport`, while `ingest` and
  `record` filter it; a `Generation.swift` comment says 56 bytes where the file is 48. Recorded in fix-waves.md wave 7; monitor.md CC-MON-05.
- `check.py` gaps: Python scripts are not line-checked (`build.py` and `make_frames.py` exceed 160), the identities step proves names are listed but
  not that Swift reads the file, and the package builds only 5 of 9 deployment files in Swift 5 mode. Recorded in areas/deployment.md; rule-status.md
  FR-41, FR-40.
- Stale documents: `policy-service/WORKLOG.md` and the area docs' code links for service, daemon and platform. Recorded in
  fix-waves.md wave 5 "Still open"; cli.md CC-CLI-06; platform.md CC-PLAT-10.
- Three integration tests assert wall-clock bounds, and test helpers still sleep for real (`ServiceHarness`, `HostEnvironmentFakes`, `Occurrence`,
  `CodeSignatureFixtures`, two app and one resolver integration test). Recorded in platform.md TST-PLAT-02; cross-cutting.md TST-ARCH-02.
- `BUG-ACT-05` (DNS "Now" button) and the `BUG-ACT-01` fix with the menu bar item hidden still want a real-build check. Recorded in
  app-views-activity.md.

## 3. Left from the UI rebuild

The UI was rebuilt on 29 December 2026: Home, Apps, Blocking, Profiles, the menu bar panel, the welcome, Settings and one set of words
(`design/DESIGN.md`, glossary.md section 3), then the DNS page, the online lists, History, the rule sentences and the remaining settings.
A second pass on 30 December 2026 covered the map, the alert window, every sheet, movement, the app icon and the remaining texts. What follows is
still open.

- The Map page costs memory and work while it is open: Apple's map redraws on its own and its engine is never unloaded. The owner decided on
  29 December 2026 to keep Apple's map all the same. Measured in the VM on 31 December 2026: about 260 MB on the Map page and 105 to 185 MB on Home, flat
  over time, about 12% of a core under traffic and 1.4% when nothing happens. Without a window the app replaces itself with a fresh copy
  (`RenewalPolicy` in Renewal.swift). With the ad list of 85,360 sites on, the app then holds 24 to 25 MB, the service 16 to 25 MB and the
  filter 6 to 7 MB; together they used 1.9 s of processor time in 30 quiet minutes.
- Decided: no separate small process for the menu bar. Measured in the VM on 30 December 2026, an empty SwiftUI menu bar app took 56 MB there
  and an empty AppKit one 28 MB, against about 46 MB for the whole app at rest. A second process would add memory, not save it.
- Ten view files call platform APIs directly (`NSSavePanel`/`NSOpenPanel`, `NSWorkspace`, `FileManager`, `MKLocalSearch`, `clock.sleep`): ports for
  icon source, pasteboard, place search, file export and Finder reveal. Recorded in app-views-activity.md DIP-ACT-02; app-views-configuration.md
  DIP-CFG-01; rule-status.md FR-08.
- Blocklist add and update orchestration, the installed-apps disk scan and the rules-file decode sit inside views. Recorded in
  app-views-configuration.md SRP-CFG-02, SRP-CFG-03, SRP-CFG-04.
- Design tokens for `.frame` sizes, stack spacing, opacities and named colours, and a `ThemeTests` that sees multi-line calls.
  Recorded in app-views-activity.md CC-ACT-02; app-views-configuration.md CC-CFG-03.
- Split `MonitorView.swift` (10 types), `GeoMapView.swift` and the 109-line `DNSPane.body` and 88-line `AdvancedPane.body` into
  section views. Recorded in app-views-activity.md SRP-ACT-02.04; app-views-configuration.md CC-CFG-02.
- Recomputed getters per body (monitor records, rows, map markers, the menu bar label image, an icon lookup that reads disk). Recorded in
  app-views-activity.md CC-ACT-03, CC-ACT-04; rule-status.md FR-09.
- Duplicated components (`Note`/`ToolNote`, `CardSection`/`ToolCard`, radio row, accent chip, Allow/Deny duration menus) and
  bucket files (`Sections.swift`, `ToolViews.swift`, `Common.swift`, `GroupViews.swift`). Recorded in app-views-configuration.md CC-CFG-07,
  SRP-CFG-07; app-views-activity.md CC-ACT-09.
- Counted sentences without plural variants (monitor inspector, log pane, destinations) and `String(format:)` fact-in-text such as "exceeds 200ms".
  Recorded in app-views-activity.md CC-ACT-07; app-views-configuration.md CC-CFG-04, CC-CFG-09.
- The DNS tab is an `Int` index with a `default:` branch, settings rows are hand-written per pane and pane heights are literals.
  Recorded in app-views-configuration.md OCP-CFG-01, OCP-CFG-04.
- About 27 unowned `Task {}` blocks each in the configuration and activity views. Recorded in app-views-configuration.md CC-CFG-10;
  app-views-activity.md.
- Views without a test: `GeoMapView` fit/dock/zoom, `AlertCardView` identity panel and "N more" badge, `NewBlocklistSheet` button enabling,
  `DNSPane` profile rows and exception sheet, the installed-apps scan, `MenuBarContent`, `TrafficCapsule` and `AllowDenyChip` tints.
  Recorded in fix-waves.md wave 6 part C; app-views-activity.md TST-ACT-01.
- The controller still writes about 20 English status strings (`status`, `dnsProxyStatus`) that no page shows, only tests read: a typed
  `DeploymentError` in their place. What people see goes through `errorText` and `UninstallText`. Recorded in deployment.md CC-DEP-08.
- Two owner classifications (`RuleOwnerInfo`, `RuleOwnerKind`), identity from `hashValue` and a float string in the rules view, and eight `default:`
  per list kind in `RulesScreenModel`. Recorded in app-views-configuration.md CC-CFG-08, LSP-CFG-01, OCP-CFG-02.
- The monitor centre pane derived from two stored Bools, `default:` over `MainDestination`, and a hand list `DestinationKind.editable`. Recorded in
  app-views-activity.md SRP-ACT-09, OCP-ACT-02.
- `DNSDashboardView` builds and stores an allow rule itself. Recorded in app-views-activity.md SRP-ACT-08.

## 4. Remaining refactors

None changes behaviour. The counts are measured at this commit.

- Contract suites for the protocols with several implementations that have none (`GeoDownloading`, `GeoStoring`, `GenerationCounterStore`,
  `JournalFiles`, `PreferencesStore`, `BundleVerifier`, `Unarchiver`, `NetworkPathSource`, `KeychainReadBackend`, `DNSExchangeTransport`, `DNSFlowIO`,
  `DecisionBridge`, `DNSUpstream`, `PromptSource`, `TrafficSource`, `ConfigurationBackend`, `ConfigurationPersisting`), and the duplicated fakes moved
  to the test-support targets. Recorded in rule-status.md FR-19; finding-status.md (LSP-* rows).
- `try?` in production: 250 of 265 have no reason (app 68, policy-service 38, filter 33, updater 31, policy-core 25, geo 19, traffic-stats 13):
  comment the harmless ones, `do/catch` with a log line for the rest. Recorded in rule-status.md FR-38; each area's CC-*-02.
- 58 default arguments that build `SystemClock()`, `LiveFileSystem()`, `URLSessionTransport(` or a live resolver (app 13, filter 13, service 6, geo 6,
  updater 4, ES 4, others): make the port required. Recorded in rule-status.md FR-30; DIP-*-01 findings; ports/README.md:7.
- 12 `@unchecked Sendable` outside a reviewed file: `process-identity` (4), `policy-wire` (4), `ports` (3), `cli` (1); add `ReviewedSendables.swift`
  with reasons or use `Mutex`. Recorded in rule-status.md FR-24.
- 24 types over 15 stored properties and 82 callables over 6 parameters (`DaemonSettings.init` 34, `AlertRequest` inits 26, wire memberwise inits up
  to 19). Recorded in rule-status.md FR-02, FR-41.
- 75 "split planned" rows of the size register: files, types and functions that cross a threshold and are recorded for a later split (for example
  `XPCDecisionBridge` 507 lines, `LSBackupImporter.map` 213, `DNSQueryHandler.process` 117, `PersistentTrafficHistory.init` 101). Recorded in
  size-review.md.
- Remaining globals: `ServiceLog.shared` (36 call sites), `SecurityCodeSigning.shared`, `ProcessIdentityResolver.live`, `TrustedFlowResolver.live`,
  `PublicSuffixList.bundled`, three static view caches. Recorded in rule-status.md FR-31; DIP-SVC-02, DIP-IDN-01, DIP-MON-03.
- `FileManager.default` at 27 production sites, and file reads that bypass `FileSystem` (geo, the updater, `EncryptedSettingsStore`, `PolicyCore`'s
  store, `LSRulesCLI` inside the library). Recorded in rule-status.md FR-32; DIP-GEO-01, DIP-UPD-03, DIP-SVC-05, DIP-CORE-02.
- One `PinnedXPCChannel` for `XPCDecisionBridge`, `XPCDNSObservationSink` and the Endpoint Security sender, and one one-shot gate. Recorded in
  platform.md DIP-PLAT-02; fix-waves.md wave 5.
- The 60 `[String: Any]` (DNS proxy settings 29, `ServiceSettings` 8): one `Codable` settings document with a schema version and a golden. Recorded in
  platform.md OCP-PLAT-02, CC-PLAT-08; service.md CC-SVC-03.
- Typed errors and failure codes instead of `invalid(String)` (73 sites), `transport(String)`, `.io(String)`, `GeoUpdateOutcome.failed(String)`,
  `lastError` prose. Recorded in rule-status.md FR-37; CC-CORE-08, CC-RES-02, CC-GEO-04, CC-SUB-03, CC-MON-05.
- `PolicyCore`: split the 17 functions over 40 lines (`LSBackupImporter.map` 213, `run` 162), `Subscriptions.swift`, `LifetimeOptions.swift`;
  `DNSHostnameCache.observeResponse`; about 10 `default:` over app enums. Recorded in policy-core.md SRP-CORE-05.08, OCP-CORE-01.
- `DaemonRuntime` accessors name seven feature types; `DaemonSettings` flat 34-parameter init; `HostEnvironment` 16 properties and 16-parameter init;
  `KeychainKeyProvider`, `NetworkDiscovery`, `GeoSupport` multi-concept files; four platform adapters inside the `DaemonHost` target. Recorded in
  daemon.md SRP-DMN-03.05, OCP-DMN-02, DIP-DMN-01.03.
- `SubscriptionManager` in the daemon owns phase and wire mapping; move to the subscription package. Recorded in daemon.md SRP-DMN-05;
  subscriptions.md ISP-SUB-01.
- `policy-service`: 8 initializers default I/O adapters, `ConfigurationService` still builds a whole `PolicyEngine` to validate, address handling in
  three places, 23 test hooks in production, multi-concept files (`TrafficControls.swift` 7 types). Recorded in service.md DIP-SVC-01, SRP-SVC-08,
  CC-SVC-12.
- `policy-wire`: `ServiceLog` and `AgentClient` shared `ReplyGate` copies, six wire value types over 15 properties, `AgentRPC` and `ProviderRPC`
  splits (see decisions). Recorded in service.md ISP-SVC-02; platform.md ISP-PLAT-01.
- Resolver: per-protocol descriptor in place of 19 `kind` switches, a `ServerTrustEvaluating` port in place of the test-anchor branch, one
  cancellation representation, public evidence types with no consumer, two `ClockTimer` copies. Recorded in resolver.md OCP-RES-01.03, DIP-RES-03,
  LSP-RES-02, ISP-RES-02.
- Identity: shared TTL cache primitive, one `ProcessInstanceID` codec, an `AuditToken` value in place of bare `Data`, remove `.live`/`.shared`
  statics. Recorded in identity.md SRP-IDN-03, SRP-IDN-04, ISP-IDN-01, DIP-IDN-01.
- Traffic stats: `PersistentTrafficHistory.init` split, the query surface written twice, `CounterKind` defaults, test seams in production, unrecorded
  exceptions for `Conn` (20 properties) and `ConnectionSummary` (17). Recorded in monitor.md SRP-MON-02, SRP-MON-08, OCP-MON-01, ISP-MON-01.
- Updater: make the controller `Sendable` so the app drops `UpdateControllerReference`, route file reads through `FileSystem`, a typed `UpdateError`,
  `OCP-UPD-01` channel table, replace the `ditto` poll loop. Recorded in updater.md DIP-UPD-05, DIP-UPD-03, CC-UPD-02, OCP-UPD-01.
- Geo: split `GzipStreamDecoder.process` and `GeoDatabaseStore.openCurrent`, version `GeoMetadata` and `GeoState`, typed outcomes, one shared contract
  suite for the downloader and store. Recorded in geo.md SRP-GEO-03, SRP-GEO-04, OCP-GEO-01, LSP-GEO-01.
- Subscriptions: `Lists.swift` holds four concepts, a new format touches several places, one `ListLimits`, real-list fixtures per format. Recorded in
  subscriptions.md SRP-SUB-02, OCP-SUB-01, CC-SUB-05, TST-SUB-02.
- App models: `AppGraph` wiring into the models it feeds, public mutable closures (`AlertContext` 12, `MonitorFeed`, `ServiceConnection`),
  `ConfigurationBackend` (26) and `PromptSource` (10) split with the 30 default bodies removed, `ServiceConnection` link-state enum, the settings
  schema as a table, 15 unowned `Task {}`, split `Services.swift` and `AppSettings.swift`. Recorded in app-models.md ISP-MDL-01, ISP-MDL-02,
  SRP-MDL-06, SRP-MDL-07, OCP-MDL-01.
- CLI: `ModelCommands` format sniffing and restore plan, long command functions, raw-string formats, `ServiceAPI` (23) and `CLIEnvironment` (14)
  splits, duplicate `JSONValue`. Recorded in cli.md SRP-CLI-01.06, OCP-CLI-01, ISP-CLI-01, CC-CLI-03.
- Deployment: a request registry and one small controller per component (22 stored properties), derive `generate.py`'s module and source lists, move
  DNS value types below the UI package (DIP-DEP-01) then build the controller as one module (DIP-DEP-03), contract suites and full goldens for
  generated documents, rewrite `build.py` and `make_frames.py`. Recorded in deployment.md SRP-DEP-03, OCP-DEP-01, DIP-DEP-01, DIP-DEP-03,
  TST-DEP-01.03.
- Ports: `ReviewedSendables.swift` for `URLSessionTransport` and the test support, default bodies on `WallClock` and `FileSystem`, `FileSystem` has 13
  requirements, `FileSink` name clash, split `Contracts.swift`. Recorded in rule-status.md FR-21, FR-24, FR-26; ports review.
- Literals with units: about 60 in the service, plus the app, resolver, geo, updater and filter; `ServiceLimits`, `ListLimits`, `FilterTimeouts`
  types. Recorded in rule-status.md FR-43; CC-SVC-10, CC-PLAT-07, CC-GEO-05, CC-MDL-06.
- Comments and READMEs: audit IDs, dates, vendor and spec-row references (74 in `PolicyCore`, 51 finding IDs in the service), "Original design."
  headers, `WORKLOG.md` and `Verification` logs in source folders. Recorded in rule-status.md FR-45; CC-CORE-10, CC-SVC-11, CC-DMN-07.
- Tests: message-text assertions (at least 87 in the app) need typed states, `@testable` in 52 of 56 filter test files and Mirror reach-ins, no
  `ESClientAPI` port, 35 test files that do not name a production type. Recorded in rule-status.md FR-49, FR-11; TST-*-03/04.
- `Rule` is one 24-property struct of three roles (hide/notify/sound, presentation, decision): a `RuleRole` enum; and about 130 `Task {}` sites in
  production, many without an owner that cancels them. Recorded in policy-core.md SRP-CORE-04; rule-status.md FR-39; CC-MDL-03, CC-SVC-05.

## 5. Left from the bug hunt

Added 1 January 2027, after 489 fixes on the branch `fix-hunted-bugs`. These are not in the count at the top. Items marked "read" were found by
reading the code and have no test yet; look first whether a later fix covers them.

### Owner decisions

- The History page shows a bare address for a connection whose name was only reported by the program, which is every one while another app holds
  the DNS proxy. The live list and the command line show the reported name as "not confirmed"; the history stores none and needs a new field.
- A new rule with nothing chosen but Block can be created without a question, and then blocks every app. A test says this is a choice.
- A temporary rule is stored with its end date, so it lasts longer when the clock is set back. Pauses and program access are measured instead.
- Whether a settings lock also covers the question about a damaged startup file and "Do Nothing" on a new network.
- "Sites" are domains on the Map and hosts on Home, History and Apps, so the numbers differ. These three pages also ignore "All users".
- "Hide" on a list that was cut hides only the connections listed.
- The command line cannot make a rule for a tool inside another program (`--via` is missing), and `--destinations` does not name the tool.

### Seen or measured

- macOS often reports no amount for a connection shorter than about 0.1 s. Two builds on one Mac, twice in turn: 38 to 78 % of such connections
  got no report on the older, 38 to 88 % on the newer, so it is not ours. Rows without any amount say so now (issue 512). A site whose other
  connections were counted still shows too little, and nothing says so.
- One run of the `dns-resolver` tests hung for six minutes. 440 later runs did not, so the test and the cause are unknown.
- With 10,000 connections really open at once, further ones still get the fail mode's verdict.
- A silent connection of a program that still runs stays "active" until it makes room.
- After large changes of the window's width, the table on the History page stays wider than the window.
- A connection to the service lost within 0.4 s of "remove the list, keep its entries" can lose the app's note of it.
- A rule pair (path and signature) loses its pairing when it is exported for other apps, and a block given as an answer to a question is no pair.
- While the history is off, a connection hidden by hand is listed again after the filter reconnects.

### Read, not proven

- Adding a local range has no Undo. The DNS log's menu judges for one's own account only.
- A name typed for an online rule group may be lost when the service is away during its update.
- The tour leaves an ad list switched on that was ticked, added and then unticked after going back.
- A list can still block a site whose row says "Allowed" when a second list blocks the same site.
- After an administrator logs out during a Focus that holds questions, the Mac's profile may go on following that person's Focus.

### Needs a virtual machine or another setting

- Whether the DNS proxy comes back by itself after its extension was disallowed and allowed again in System Settings.
- A pause and program access over a real sleep and a real change of the clock.
- Larger text and increased contrast were not looked at.
