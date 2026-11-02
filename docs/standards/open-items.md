# Open items

> Part of the [OpenConnection standards audit](README.md). Written 2 November 2026 against commit `4373dbb` (branch
> `wave-7-tests-and-tooling`), after waves 0 to 7. One list of what is still open, from the "Done" and "Progress" entries of
> [fix-waves.md](fix-waves.md), [defects.md](defects.md), the "Not wired" lines of `deployment/dead-code-allow.txt`, the "split
> planned" rows of [size-review.md](size-review.md), and a review of the code itself ([rule-status.md](rule-status.md)).

The list has 142 items in four groups: 33 need an owner decision, 60 are real defects or gaps, 19 wait for the UI rebuild and
30 are remaining refactors (updated after branch `fix-worst-defects`, which fixed five items and settled one decision). Each item is one line and names where it is recorded. Behind the refactors are the 315 findings of
the audit that are still open: [finding-status.md](finding-status.md) lists every one of the 538 with its status, and the area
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
- Who removes token-bound (lifetime) rules: `PolicyEngine.apply` models a sweep nothing runs; decide an owner or delete it. Recorded in policy-core.md
  CC-CORE-09; dead-code-allow.txt.
- Demo and sample code in release builds (`Simulation`, `DemoData`, "Load Example Rules", the service-pin editor, 15 `OPENCONNECTION_*` reads): decide
  before the first release. Recorded in fix-waves.md decision 4; app-models.md DIP-MDL-06.
- Retire the app's `destinations.csv` / `DestinationLog` in favour of the destination table, and its second registrable-domain policy. Recorded in
  history-store-design.md question 5; rule-status.md FR-04.
- Display names ("All traffic", "Hidden Connections") are persisted in traffic snapshots: a format change to version 5 and new goldens. Recorded in
  monitor.md CC-MON-03.
- Inject the Public Suffix List into the history, journal the derived domain, and say how a failed list load is reported. Recorded in monitor.md
  DIP-MON-03, CC-MON-08.
- Require a non-empty `allowedHosts` for updates, or default to the feed host. Recorded in updater.md CC-UPD-03.
- The shipped update endpoint is empty: no release path exists until the owner supplies a feed URL and key. Recorded in app Updates.swift:22
  (`UpdateEndpoint.builtIn`); updater.md.
- `UpgradePlan`: keep as a runbook in code, move it to the docs, or implement it. Recorded in dead-code-allow.txt (Not wired); fix-waves.md wave 7.
- The Endpoint Security activation path stays unwired until Apple grants the entitlement. Recorded in dead-code-allow.txt (five Not wired lines);
  defects.md BUG-DEP-03.
- Stop tracking the generated `OpenConnection.xcodeproj` (27 team-ID occurrences) and drop the pbxproj regex patch. Recorded in deployment.md
  CC-DEP-04.
- Enforce the `ProviderOperation` and `LifecycleOperation` authorization tables in the listeners, or delete them. Recorded in dead-code-allow.txt (Not
  wired); service.md SRP-SVC-06.
- A bare prompt answer and cancel skip the origin gate by design: confirm the owner wants it. Recorded in invariants.md F32; wire
  ServiceAuthorization.swift:47.
- `AgentRPC` has 44 requirements (it grew from 41): split into capability protocols or record a reason. Recorded in service.md ISP-SVC-02;
  rule-status.md FR-26.
- Keep the legacy plain-text error replies (history, prompts, respond, provider evaluate and poll) for old peers, or move them to typed codes.
  Recorded in fix-waves.md wave 5; service.md.
- No CI or hook runs `check.py`: decide whether to add one. Recorded in fix-waves.md TST-ARCH-03; rule-status.md FR-49.
- Record exceptions for the 24 types over 15 stored properties, or split them. Recorded in rule-status.md FR-02; facts in review-checklist.json FR-02.
- Is the CLI localised? All its text is inline English. Recorded in cli.md; rule-status.md FR-46.
- Split the app's Models and Views into separate targets, or accept one target with 199 public declarations. Recorded in app-models.md DIP-MDL-05.
- Delete or keep `ProfileController.networkChanged`, `lastSwitchNote` and the "new network" question UI nothing can set (the service switches
  profiles). Recorded in app-models.md CC-MDL-10; dead-code-allow.txt.
- Wire or delete Erase History in the app (`ConfigurationMirror.eraseHistory`, `ConfigurationBackend.eraseHistory`). Recorded in dead-code-allow.txt
  (Not wired); fix-waves.md wave 7.
- The `includeExtensionTraffic` setting is stored with no control and no reader: remove or implement. Recorded in app-models.md BUG-MDL-10 remainder.
- Record a strong reason for the four view files over 500 code lines (`MonitorView` 530, `GeoMapView` 628, `MenuBarView` 567, `AlertViews` 592).
  Recorded in size-review.md; app-views-activity.md.
- Is the monitor's log/map choice a setting or a per-run default? Today the first open of every run overwrites it. Recorded in app-views-activity.md
  CC-ACT-14.
- Fix or accept per pair the 15 of 23 colour pairs that miss WCAG AA, now frozen as known failures. Recorded in fix-waves.md wave 6;
  ThemeTests+Contrast.swift.
- Route `DispatchTime.now()` and implicit `.now` (`Unarchive.swift:60,68`, `AgentClient.swift:389`, `MonitorView.swift:558`) through `WallClock`, or
  record an exception. Recorded in rule-status.md FR-33.
- One UI name for blocklists, online lists and subscriptions, and for Dashboard, Centre and Center. Recorded in glossary.md section 3;
  app-views-configuration.md CC-CFG-11.

## 2. Real defects and gaps

### Features that look meant to run and do not ("Not wired")

- The app's Erase History action never runs (only the CLI's `erase-history` does). Recorded in dead-code-allow.txt (Not wired); fix-waves.md wave 7.
- `LogRedaction.url` is called by no log line. Recorded in dead-code-allow.txt (Not wired); fix-waves.md wave 7.
- `UpgradePlan` is a runbook no installer runs; only tests read it. Recorded in dead-code-allow.txt (Not wired).
- `ProfileController.networkChanged` and `DNSHostnameCache.negativeResult` are dead in production and pinned by tests; the "new network" question UI
  cannot appear. Recorded in dead-code-allow.txt; app-models.md CC-MDL-10; policy-core.md CC-CORE-09.
- `ProviderOperation` and `LifecycleOperation` tables are read by tests only; each handler still calls `authorize` by hand. Recorded in
  dead-code-allow.txt (Not wired); review of policy-service.
- The Endpoint Security path (`activateEndpointSecurity`, status and step) is wired to no route, and `ESProcessLifecycleSource.subscribe` is untested.
  Recorded in dead-code-allow.txt (five Not wired lines); platform.md TST-PLAT-01.
- "Run Test" (DNS) and local blocklist download are stubbed in the shipped app (`UnavailableDNSLookupTester`, `UnavailableSubscriptionFetcher`); the
  views hide the controls. Recorded in app AppGraphLive.swift:41-43; defects.md BUG-MDL-09.
- Request `version` fields (31 request types) are written and never read: a newer-version request is handled as if current. Recorded in policy-wire
  WireCoding.swift:25-53; service.md CC-SVC-06.
- Not a gap, a stale record: the app does subscribe to the DNS push (`DNSDashboardModel.start()`), so the "Not wired" reasons for
  `AgentClient.onDNSUpdate` and `ChangeReceiver.setDNSHandler` and the wave 7 sentence are wrong. Recorded in dead-code-allow.txt lines 105-106;
  fix-waves.md wave 7; app DNS.swift:108-111.

### Failures that are hidden

- An unreadable or oversized `geo-state.json` reads as empty and the next write replaces it; `try? store.updateState` drops attempt and failure
  records so the back-off silently stops. Recorded in geo.md CC-GEO-02, CC-GEO-03.
- `destinations.state.json` is read with `try?` and dropped when unreadable, then overwritten. Recorded in app-models.md BUG-MDL-08 remainder;
  DestinationLog.swift:286.
- `EncryptedSettingsStore.load` reads a failed stat as "no file yet", so a save with a nil revision can start revision 1 over it. Recorded in
  service.md CC-SVC-09.
- Re-encryption rollback failures are never logged, so the files and the key record can disagree silently. Recorded in service.md;
  StoreRekeyer.swift:67-77.
- Silent failures: `ActiveProfileTracker.persist`, the network re-evaluation after a settings change, the legacy `hide` reply, an undecodable push in
  `AgentClient`. Recorded in service.md CC-SVC-02.
- `ResponsibleProcess.identity` returns one `nil` for every failure and logs nothing (fail-silent, not fail-closed). Recorded in identity.md
  CC-IDN-02.
- `PersistentTrafficHistory.compact()` can fail after the snapshot or log rename succeeded; later appends are then acknowledged but lost (plausible,
  needs a fault test). Recorded in monitor.md BUG-MON-01 residue; PersistentTrafficHistory.swift:313-317.
- The unpacked-size cap fails open: a listing failure counts as size 0. Recorded in updater.md; Unarchive.swift:87-88.
- A cancelled update check is recorded as a failed check and shortens the retry interval. Recorded in updater.md; UpdateController.swift:113-118.
- The app's update-preference writes swallow failures; a skipped version or channel change may not be saved and the user is not told. Recorded in
  updater.md; app Updates.swift:128,147.
- Decision-path `try?` in the filter is counted but not logged and has no reason. Recorded in platform.md CC-PLAT-04.
- Endpoint Security calls ignore results (`es_mute_process`, `es_unsubscribe_all`, `es_delete_client`); never run with the entitlement. Recorded in
  platform.md CC-PLAT-12.
- `persistConfigurationKey` rewrites the daemon's trust settings after a key rotation and has no test. Recorded in daemon.md SRP-DMN-06, TST-DMN-02;
  main.swift:91-101.
- The persisted settings enums throw on an unknown raw value, so a file from a newer build makes the local configuration unreadable and the app starts
  with no rules (data is kept aside). Recorded in app-models.md FR-15; AppSettings.swift.
- A cancelled `check()` still builds and installs the geo database (the build runs in `Task.detached`). Recorded in geo.md DIP-GEO-03 (needs a run).
- Rule origin is stored in free text (`alertTimeoutMarker` in `rule.notes`, an id prefix, a translated update-result sentence, a locale-formatted
  date). Recorded in app-models.md CC-MDL-09, CC-MDL-11.

### Other defects and gaps

- After the extension crashes or is killed, macOS can take up to about 70 seconds to restart the DNS proxy, and a lookup failed in that gap in the VM. The
  delay grew from about 0 to 72 seconds over repeated kills and was 10 seconds right after an update, so it looks like macOS's own back-off; the cause is
  not confirmed. The proxy cannot act until it is restarted.
- On the very first start ever, or if the saved DNS settings cannot be read, a proxy with the service down still uses cleartext system DNS until the
  service answers. Owner's choice of 2 November 2026: accepted, against blocking DNS. Recorded in DNSProxyProvider.swift.
- After a failed uninstall the filter and DNS rows read "Not installed" while the extension is still there, because the configurations were removed first.
  The log gives the real reason, in macOS's raw words ("OSSystemExtensionErrorDomain error 13"). Waits for the UI rebuild's wording. Seen in the VM.
- `check.py` skipped a new, untracked Swift file: it passed with a line over the limit until the file was added to git.
- `write-preference settings.dnsProxy '{...}'` stores an object where the service reads only text, so the proxy gets no settings. `--string` is needed.
- An install writes no `generationCounterPath` or `generationCounterKeychainAccount`, so the statistics rollback counter sits inside the statistics
  directory and restoring the whole directory is not detected; only a partial restore is. `TrafficStatsHub`'s comment says production keeps it outside.
  Seen in the test VM's settings.json. Recorded in DaemonSettingsLocations.swift:17-19.
- `DNSBlockGateTests` "the cache is bounded and keeps the newest entry" failed once in a loaded full run and passed five runs alone: it uses the system
  clock, so a slow machine can expire an entry. Recorded in DNSBlockGateTests.swift:107. Needs a `ManualClock`.

- The shared DoH pool: `HTTPSDNSTransport.sharedPool` and `sharedSessions` are process-wide statics reached by `public init()`,
  `NetworkDNSTransport.init()` and the `FailoverResolver.init` default; test-only `closeConnections()` closes them for every transport. Production
  composition builds private pools. Recorded in resolver.md DIP-RES-02; fix-waves.md wave 7; HTTPSTransport.swift:16-18.
- The monitor's status line is hidden by comparing English text, so German users always see it. Recorded in app-views-activity.md CC-ACT-07;
  MonitorView.swift:158.
- `DNSLogOutcome` decodes any newer value as `.dropped`, which counts as an error; its comment says the opposite. Recorded in service.md;
  DNSTelemetryWire.swift:225-239.
- `TrafficStatsHub.history(userID:)` is public, ignores the user and returns every user's history; only tests call it, so nothing leaks today. Recorded in service.md;
  TrafficStatsHub.swift:346-351.
- The production daemon leaves `bootID` to its default `BootIdentity.current()` (a sysctl). Recorded in service.md; HostListeners.swift:44-52.
- `AgentClient` times out on real `DispatchQueue` time with no clock port and drops a push that does not decode without a log. Recorded in service.md;
  AgentClient.swift:389.
- The alert countdown counts one-second ticks and the ticker awaits the answer in its loop, so a slow XPC call stretches the timeout. Recorded in
  fix-waves.md wave 6; AlertCountdown.swift, AppLifecycle.swift:106-116.
- The first monitor open of every run overwrites the saved log/map layout. Recorded in app-views-activity.md CC-ACT-14;
  MonitorScreenModel.swift:73-77.
- A filter flow ID is reused across DNS connections (12 of 1,415 flows in the VM had different programs or byte counts in the two old stores).
  Recorded in fix-waves.md wave 5 "Still open".
- `openconnection://` links do not open from outside the app (no `CFBundleURLTypes` declares the scheme). Recorded in fix-waves.md wave 6 "Found".
- The unapplied-retry loop retries every 5 s with no back-off, and a cancelled geo download counts as a failed update. Recorded in daemon.md CC-DMN-06
  b, c.
- The DNS proxy reads `SCDynamicStore` on every DNS flow and long UDP flows keep stale resolvers. Recorded in platform.md CC-PLAT-11.
- The subscription fetcher accepts 64 MiB while the parser refuses above 16 MiB, so a 20 MiB list downloads and then fails. Recorded in
  subscriptions.md CC-SUB-05.
- `DNSSettingsConversion` silently drops an invalid non-empty pin and `UInt16(..)` can trap on a port above 65535. Recorded in deployment.md;
  DNSSettingsConversion.swift:62-74.
- `DeploymentActivator` publishes the proxy JSON twice through two unordered `Task {}` blocks and polls every 0.25 s for up to 20 s; it is not
  compiled by the package, so `check.py` never builds it. Recorded in deployment.md; DeploymentActivator.swift:38-92.
- `build.py` leaves the status "running" for any failure but `CalledProcessError` and hard-codes Europe/Zurich; `verify.py` never reads the
  entitlements embedded in the signed binaries. Recorded in deployment.md CC-DEP-05; build.py:15,33; verify.py:371-373.
- `install-local.sh` checks only the daemon's signature and hard-codes the team; `uninstall-local.sh` runs `rm -rf` without a confirmation. Recorded
  in deployment.md CC-DEP-06; install-local.sh:19.
- CLI: `--force` writes with `O_TRUNC` so a failed write truncates the old backup, `openconnection help <command>` prints the overview, `HandleSink`
  ignores write errors, and six `ServiceAPI` default bodies answer "not supported". Recorded in cli.md CC-CLI-05, LSP-CLI-01; Environment.swift:38-59.
- `geo-build` exits 2 for every failure, validates the month only without `--source-url`, builds a 1970 header for a bad month, and has no test.
  Recorded in geo.md CC-GEO-08.
- `MapScrollZoom` keeps a process-wide scroll-wheel `NSEvent` monitor that is never removed. Recorded in app-views-activity.md;
  GeoMapView.swift:681-690.
- `ProfilesPane` swallows a failed "remember profile for this network" and a group created inactive can end up active. Recorded in
  app-views-configuration.md CC-CFG-06.
- `PersistentTrafficHistory` throws `invalidConfiguration` for a future time in `advance`, `recordRuleMatch` and `recordReport`, while `ingest` and
  `record` filter it; a `Generation.swift` comment says 56 bytes where the file is 48. Recorded in fix-waves.md wave 7; monitor.md CC-MON-05.
- `PolicyEngine` and `PresentationMatcher` scan every rule per flow and per name with no index and no 300,000-rule benchmark (needs a run to size).
  Recorded in policy-core.md CC-CORE-03.
- Dead code the scan misses: `PolicyEngine.apply`, `LifetimeEvent`, `LifetimeLedger.removes`, `VendorValueLimits.direction`,
  `GeoMapView.region(fitting:)`, a never-read `notes` state in `AlertCardView`, a permanently disabled "Accept Modification" button. Recorded in
  rule-status.md FR-47; policy-core.md CC-CORE-09; app-views-activity.md.
- `check.py` gaps: Python scripts are not line-checked (`build.py` and `make_frames.py` exceed 160), the identities step proves names are listed but
  not that Swift reads the file, and the package builds only 5 of 9 deployment files in Swift 5 mode. Recorded in areas/deployment.md; rule-status.md
  FR-41, FR-40.
- Stale documents: `cli/README.md:5,39` (old `./app`, `recrypt-config` "Not supported"), `filter-platform/README.md:138-148`, `geo-lookup/README.md`,
  the `ThemeTokens.swift:5` comment, `policy-service/WORKLOG.md`, and the area docs' code links for service, daemon and platform. Recorded in
  fix-waves.md wave 5 "Still open"; cli.md CC-CLI-06; platform.md CC-PLAT-10.
- Three integration tests assert wall-clock bounds, and test helpers still sleep for real (`ServiceHarness`, `HostEnvironmentFakes`, `Occurrence`,
  `CodeSignatureFixtures`, two app and one resolver integration test). Recorded in platform.md TST-PLAT-02; cross-cutting.md TST-ARCH-02.
- `BUG-ACT-05` (DNS "Now" button) and the `BUG-ACT-01` fix with the menu bar item hidden still want a real-build check. Recorded in
  app-views-activity.md.
- The UI-visible misses: the sidebar's labels are clipped ("tivity") on the Activity page with the window fully on screen. Recorded in fix-waves.md
  wave 6 "Found".

## 3. Waits for the UI rebuild

The owner decided on 1 November 2026 that the UI is rethought and rebuilt once the features are done, so these wait. They
stay in the register as the rebuild's input.

- Ten view files call platform APIs directly (`NSSavePanel`/`NSOpenPanel`, `NSWorkspace`, `FileManager`, `MKLocalSearch`, `clock.sleep`): ports for
  icon source, pasteboard, place search, file export and Finder reveal. Recorded in app-views-activity.md DIP-ACT-02; app-views-configuration.md
  DIP-CFG-01; rule-status.md FR-08.
- Blocklist add and update orchestration, the installed-apps disk scan and the rules-file decode sit inside views. Recorded in
  app-views-configuration.md SRP-CFG-02, SRP-CFG-03, SRP-CFG-04.
- An error presenter: 22 `String(describing: error)` in configuration views, 13 in activity views (one a raw enum) and 40 in the app models reach
  users. Recorded in app-views-configuration.md CC-CFG-05; app-views-activity.md CC-ACT-06.
- Design tokens for `.frame` sizes, stack spacing, opacities and named colours, and a `ThemeTests` that sees multi-line calls; `SubscriptionViews`
  paints blocklists indigo while `Theme.Kind.blocklist` is red. Recorded in app-views-activity.md CC-ACT-02; app-views-configuration.md CC-CFG-03.
- The 15 colour pairs below WCAG AA and white symbols on tiles with no pair. Recorded in fix-waves.md wave 6; ThemeTests+Contrast.swift.
- Split `MonitorView.swift` (10 types), `GeoMapView.swift`, `MenuBarContent` and the 109-line `DNSPane.body` and 88-line `AdvancedPane.body` into
  section views. Recorded in app-views-activity.md SRP-ACT-02.04; app-views-configuration.md CC-CFG-02.
- Recomputed getters per body (monitor records, rows, map markers, the menu bar label image, an icon lookup that reads disk). Recorded in
  app-views-activity.md CC-ACT-03, CC-ACT-04; rule-status.md FR-09.
- Duplicated components (`Note`/`ToolNote`, `CardSection`/`ToolCard`, three creation sheets, radio row, accent chip, Allow/Deny duration menus) and
  bucket files (`Sections.swift`, `ToolViews.swift`, `Common.swift`, `GroupViews.swift`). Recorded in app-views-configuration.md CC-CFG-07,
  SRP-CFG-07; app-views-activity.md CC-ACT-09.
- Counted sentences without plural variants (monitor inspector, log pane, destinations) and `String(format:)` fact-in-text such as "exceeds 200ms".
  Recorded in app-views-activity.md CC-ACT-07; app-views-configuration.md CC-CFG-04, CC-CFG-09.
- `simulation.refresh()` still has to be remembered at 13 view call sites (the rules context menu omits it): `Simulation` should observe the
  repository. Recorded in app-views-configuration.md SRP-CFG-09; app-models.md CC-MDL-12.
- The tour page and DNS tab are `Int` indexes with `default:` branches, settings rows are hand-written per pane and pane heights are literals.
  Recorded in app-views-configuration.md OCP-CFG-01, OCP-CFG-04.
- About 27 unowned `Task {}` blocks each in the configuration and activity views. Recorded in app-views-configuration.md CC-CFG-10;
  app-views-activity.md.
- Views without a test: `GeoMapView` fit/dock/zoom, `AlertCardView` identity panel and "N more" badge, `AddSubscriptionSheet` button enabling,
  `DNSPane` profile rows and exception sheet, the installed-apps scan, `MenuBarContent` widget and footer, `TrafficCapsule` and `AllowDenyChip` tints.
  Recorded in fix-waves.md wave 6 part C; app-views-activity.md TST-ACT-01.
- The app's Erase History action. Recorded in dead-code-allow.txt (Not wired).
- Demo and development switches in views (Demonstration button, `OPENCONNECTION_*` hooks, `SimulationView`, "Load Example Rules", the service-pin
  editor). Recorded in fix-waves.md decision 4; app-views-configuration.md DIP-CFG-02.
- A `DeploymentError` type with one presenter in place of about 25 English status strings in the controller and activator. Recorded in deployment.md
  CC-DEP-08.
- Two owner classifications (`RuleOwnerInfo`, `RuleOwnerKind`), identity from `hashValue` and a float string in the rules view, and eight `default:`
  per list kind in `RulesScreenModel`. Recorded in app-views-configuration.md CC-CFG-08, LSP-CFG-01, OCP-CFG-02.
- The monitor centre pane derived from two stored Bools, `default:` over `MainDestination`, and a hand list `DestinationKind.editable`. Recorded in
  app-views-activity.md SRP-ACT-09, OCP-ACT-02.
- `DNSDashboardView` builds and stores an allow rule itself; reduce-motion has no policy for 6 `withAnimation` calls. Recorded in
  app-views-activity.md SRP-ACT-08; rule-status.md FR-46.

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
