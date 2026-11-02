# Single responsibility

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

**What the principle means for this firewall.** Each type has one reason to change: one security decision (the final
connection verdict, who may call the service, which bundle may replace the running app), one persisted format, one
screen, one platform adapter, or one store for one aggregate. A change to the trust pin, the `.ocgeo` header, the alert
countdown or the rule-precedence table should each edit one type in one file. Today such a change edits `AppModel`,
`RuleStore`, `PolicyCoordinator`, a view body, or a file that holds several other things. In a firewall that matters
twice. A second owner of a security decision is a second place where the decision can be forgotten.

This document merges section 4.1 and the section 3 responsibility maps of the fifteen area documents with the
[size-review register](../size-review.md). It adds no finding of its own. Every ID links to the area document that
states it, and "§3.1" means section 3.1 of the area document named beside it. The cross-cutting document states no
SRP finding. Its verdict for this principle is Mixed because the packages follow processes and concerns well (see
S9), and its one gap, the wire contract inside `PolicyService`, is an interface finding
([DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library)).

## 1. Verdict by area

| Area | Verdict | Worst offender | One-line reason |
|---|---|---|---|
| [Policy core](../areas/policy-core.md) (8: 0 H, 7 M, 1 L) | Mixed | [SRP-CORE-01](../areas/policy-core.md#srp-core-01-policyengine-holds-seven-reasons-to-change) (Medium) | `PolicyEngine` is the one place that decides a flow, but one 489-line type holds seven reasons to change. The importers and exporters do 7 to 8 stages in one function. |
| [Service](../areas/service.md) (9: 3 H, 5 M, 1 L) | Weak | [SRP-SVC-02](../areas/service.md#srp-svc-02-the-final-connection-verdict-is-assembled-in-four-places-with-four-different-subsets-of-the-rules) (High) | `PolicyCoordinator`, `ConfigurationService`, `AgentEndpoint` and `ProviderSession` carry 6 to 10 jobs each. The verdict is assembled in four places and caller authority in four. |
| [Platform](../areas/platform.md) (6: 1 H, 3 M, 2 L) | Mixed | [SRP-PLAT-01](../areas/platform.md#srp-plat-01-filterdataprovider-mixes-the-ne-adapter-with-the-decision-table-timers-reconnect-and-fail-open-policy) (High) | The DNS stack is cut along real seams. `FilterDataProvider` mixes the NE adapter with the pending table, timers, reconnect and the fail-open policy. |
| [Daemon](../areas/daemon.md) (6: 0 H, 4 M, 2 L) | Mixed | [SRP-DMN-02](../areas/daemon.md#srp-dmn-02-daemonruntime-is-listener-host-history-checkpointer-and-shutdown-sequencer-with-28-stored-properties) (Medium) | `DaemonRuntime` is listener host, history checkpointer and shutdown sequencer with 28 stored properties. `DaemonSettings` is schema, defaults and validation in 34 fields. |
| [Identity](../areas/identity.md) (5: 1 H, 4 M, 0 L) | Weak | [SRP-IDN-01](../areas/identity.md#srp-idn-01-two-resolvers-decide-the-same-identity-facts-with-different-tables) (High) | Two resolvers decide the same identity facts with different status tables. `CodeSignatureChecker` is adapter, classifier and two caches. |
| [Resolver](../areas/resolver.md) (5: 0 H, 3 M, 2 L) | Mixed | [SRP-RES-01](../areas/resolver.md#srp-res-01-httpwireswift-holds-two-protocols-a-codec-and-shared-policy) (Medium) | The wire sessions and the pool are well separated. `HTTPWire.swift` holds two protocols, `handle` decodes nine frame types inline and one exchange is written three times. |
| [Monitor](../areas/monitor.md) (8: 0 H, 5 M, 3 L) | Mixed | [SRP-MON-01](../areas/monitor.md#srp-mon-01-usertraffichistory-bundles-a-key-table-tier-buckets-ingestion-hiding-and-retention) (Medium) | `UserTrafficHistory` is one aggregate with two extractable value types. `PersistentTrafficHistory.init` runs five jobs and two stores overlap. |
| [Geo](../areas/geo.md) (6: 0 H, 3 M, 3 L) | Mixed | [SRP-GEO-01](../areas/geo.md#srp-geo-01-geodatabasebuilder-holds-a-db-ip-csv-parser-place-tables-and-the-ocgeo-writer) (Medium) | `GeoDatabaseBuilder` holds a CSV parser, interning tables and the file writer. The file header is defined once in the reader and once in the writer. |
| [Subscriptions](../areas/subscriptions.md) (3: 0 H, 3 M, 0 L) | Mixed | [SRP-SUB-01](../areas/subscriptions.md#srp-sub-01-subscriptionupdaterupdate-decides-state-transitions-and-also-performs-the-io-sequence) (Medium) | `SubscriptionUpdater.update` interleaves decisions and I/O and `Lists.swift` holds five concepts. The other files are tight. |
| [Updater](../areas/updater.md) (3: 1 H, 1 M, 1 L) | Mixed | [SRP-UPD-01](../areas/updater.md#srp-upd-01-the-may-this-bundle-replace-the-running-app-decision-is-spread-over-four-places-and-rollback-skips-it) (High) | The flow is one concept. The "may this bundle replace the running app" decision lives in four places and the preferences struct holds settings and replay state. |
| [App models](../areas/app-models.md) (7: 4 H, 2 M, 1 L) | Weak | [SRP-MDL-01](../areas/app-models.md#srp-mdl-01-appmodel-is-the-application-wide-aggregate-and-the-only-wiring-site) (High) | `AppModel`, `MonitorModel`, `RuleStore` and `AlertCoordinator` each own several features. Rule policy that belongs to PolicyCore or the service is copied into the app. |
| [App views, activity](../areas/app-views-activity.md) (9: 1 H, 6 M, 2 L) | Weak | [SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle) (High) | `MonitorWindowView`, `GeoMapView.swift`, `MenuBarContent` and `DestinationsView` own several jobs. Views run application startup and window lifecycle. |
| [App views, configuration](../areas/app-views-configuration.md) (9: 0 H, 8 M, 1 L) | Weak | [SRP-CFG-02](../areas/app-views-configuration.md#srp-cfg-02-installedappssheet-scans-disks-reads-signatures-decides-who-is-trusted-and-writes-allow-rules) (Medium) | Views scan disks, fetch lists, decode file formats, build rules and re-derive rule status. 22 call sites remember a follow-up `simulation.refresh()`. |
| [CLI](../areas/cli.md) (7: 0 H, 5 M, 2 L) | Mixed | [SRP-CLI-01](../areas/cli.md#srp-cli-01-modelcommands-owns-a-persisted-format-format-detection-and-the-restore-decisions-as-well-as-two-commands) (Medium) | Each command is a spec plus a function. `ModelCommands` also owns a persisted file format and the settings merge, and three commands decide and act in one function. |
| [Deployment](../areas/deployment.md) (4: 1 H, 2 M, 1 L) | Weak | [SRP-DEP-01](../areas/deployment.md#srp-dep-01-generatepy-does-seven-jobs-in-one-golfed-file) (High) | `generate.py` does seven jobs, `verify.py` is a flat list of about 60 assertions and `DeploymentController` manages four components with 19 stored properties. |

**Overall: Mixed.** Six areas are Weak, nine Mixed, none Good. The 95 SRP findings are 12 High, 61 Medium and
22 Low. The app (three areas) holds 25 of them and the service 9. Ten of the twelve High findings sit in the six
Weak areas. The other two are the fail-open filter adapter ([SRP-PLAT-01](../areas/platform.md#srp-plat-01-filterdataprovider-mixes-the-ne-adapter-with-the-decision-table-timers-reconnect-and-fail-open-policy)) and the update admission decision
([SRP-UPD-01](../areas/updater.md#srp-upd-01-the-may-this-bundle-replace-the-running-app-decision-is-spread-over-four-places-and-rollback-skips-it)). The packages below the app are mostly well cut, and the findings there are about one decision with
several owners, long functions that decide and act, and files that hold several concepts.

**Already right, and the shape to copy:** `ResponsibleProcess` with its injected `Environment` port (identity §5),
`RuleEditorView` over `RuleDraft` and `RuleQuery` (configuration views §5), the `CLI.commands` table with
`CLIEnvironment.live()` as the one place that builds adapters (CLI §5), `GzipStreamDecoder` as an enum state machine
(geo §5), the `Recovered*` comparators in PolicyCore (policy core §5) and the sans-I/O wire sessions of the resolver
(resolver §5). Pattern S9 lists them with links.

## 2. Systemic patterns

Nine patterns cover all 95 findings. Each finding is listed once, under its main pattern. S9 groups none.

### S1. One object is the app

`AppModel` owns 17 feature models and services, builds adapters from default arguments, and links the alert, monitor,
rule store, DNS and service models to each other in a 56-line `wire()`
([`AppModel.swift:9-41`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L9),
[`:97-152`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L97)). `RuleStore` is one type over six files
with 41 stored properties
([`RuleStore.swift:89-162`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L89)). The same shape recurs in
every process. `ConfigurationService` holds ten jobs behind one lock
([`ConfigurationService.swift:49-583`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L49)),
`PolicyCoordinator` holds admission, prompts, overlays, leases, liveness and policy swap
([`PolicyCoordinator.swift:87-114`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L87)), `DaemonRuntime`
holds the listeners, the history checkpointer and the shutdown sequence
([`DaemonRuntime.swift:87-120`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L87)) and `DeploymentController`
manages four components
([`DeploymentController.swift:18-41`](../../../deployment/Sources/DeploymentController.swift#L18)). FR-01 names five of
these types as the application-wide aggregates it forbids.

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-MDL-01](../areas/app-models.md#srp-mdl-01-appmodel-is-the-application-wide-aggregate-and-the-only-wiring-site) | [`AppModel.swift:9-41`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L9) | 28 stored properties, 17 collaborators, `wire()` is the only link between the models | High |
| [SRP-MDL-02](../areas/app-models.md#srp-mdl-02-monitormodel-carries-seven-jobs-and-two-data-sources) | [`MonitorModel.swift:244-430`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L244) | 28 stored properties, 7 jobs and two data sources | High |
| [SRP-MDL-03](../areas/app-models.md#srp-mdl-03-rulestore-is-a-repository-a-service-mirror-and-the-settings-holder-in-one-type) | [`RuleStore.swift:89-162`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L89) | 41 stored properties over six files, the mode is five Booleans | High |
| [SRP-MDL-04](../areas/app-models.md#srp-mdl-04-alertcoordinator-joins-queue-countdown-answering-identity-and-cancel) | [`AlertCoordinator.swift:234-533`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L234) | 27 stored properties, 12 of them assigned by `AppModel.wire` | Medium |
| [SRP-DMN-02](../areas/daemon.md#srp-dmn-02-daemonruntime-is-listener-host-history-checkpointer-and-shutdown-sequencer-with-28-stored-properties) | [`DaemonRuntime.swift:87-120`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L87) | 28 stored properties, listener host, checkpointer and shutdown sequencer | Medium |
| [SRP-DEP-03](../areas/deployment.md#srp-dep-03-deploymentcontroller-manages-four-components-with-19-stored-properties) | [`DeploymentController.swift:18-41`](../../../deployment/Sources/DeploymentController.swift#L18) | 19 stored properties, four components and the uninstall order | Medium |
| [SRP-SVC-01](../areas/service.md#srp-svc-01-policycoordinator-is-admission-prompt-book-overlays-leases-liveness-and-policy-swap-in-one-actor) | [`PolicyCoordinator.swift:87-114`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L87) | 21 stored properties, six jobs, prompt state in four parallel collections | Medium |
| [SRP-SVC-03](../areas/service.md#srp-svc-03-configurationservice-holds-ten-jobs-and-the-authorization-matrix-behind-one-lock) | [`ConfigurationService.swift:49-583`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L49) | 20 stored properties, ten jobs behind one lock | Medium |

**Cost.** The path "alert answered, rule saved, service notified, simulation refreshed" exists only inside `wire()`, so
it cannot be tested without building the whole graph, and the existing tests do that with `AppModel()` and its real
defaults ([SRP-MDL-01](../areas/app-models.md#srp-mdl-01-appmodel-is-the-application-wide-aggregate-and-the-only-wiring-site)). `RuleStore` reads its mode from five Booleans (`isRemote`, `applyingRemote`, `flushing`,
`settingsPushInFlight`, `pushActive`), so a reader cannot see which combinations are possible ([SRP-MDL-03](../areas/app-models.md#srp-mdl-03-rulestore-is-a-repository-a-service-mirror-and-the-settings-holder-in-one-type)). In
`MonitorModel`, totals, filters and fetching are entangled with one range preference, and three confirmed defects live
there (BUG-MDL-02, 05, 06, [SRP-MDL-02](../areas/app-models.md#srp-mdl-02-monitormodel-carries-seven-jobs-and-two-data-sources)). A timer-driven deny and a user click share the stored flag
`automaticAnswer`, and the countdown loses its state on a failed answer ([SRP-MDL-04](../areas/app-models.md#srp-mdl-04-alertcoordinator-joins-queue-countdown-answering-identity-and-cancel)). In the service, the
aggregates are where the verdict, the prompt book and the configuration lock meet, which is why S4 exists.

**Rule.** No type owns state for more than one feature, and the composition root builds the graph and holds no state or
logic (rules 2, 3 and 15).

### S2. Single types and scripts carry six to ten jobs

Below the process-wide objects, single types still carry several reasons to change. `AgentEndpoint` implements 41 RPC
methods and decides authority inside them
([`AgentIPC.swift:169-510`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L169)). `FilterDataProvider` holds the
NetworkExtension adapter, the pending-flow table, the expiry timers, the reconnect back-off and the fail-open policy in
8 stored properties and 139 lines
([`FilterDataProvider.swift:87-225`](../../../filter-platform/FilterDataProvider.swift#L87)). `PolicyEngine` is one 489-line type
with seven reasons to change
([`PolicyEngine.swift:28-590`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L28)). `XPCDNSObservationSink` is six
XPC clients over one connection
([`DNSProxyProvider.swift:256-497`](../../../filter-platform/DNSProxyProvider.swift#L256)). `generate.py` does seven jobs in
one golfed file ([`generate.py:6-164`](../../../deployment/generate.py#L6)).

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-SVC-04](../areas/service.md#srp-svc-04-agentendpoint-implements-41-rpcs-and-decides-authority-inside-them) | [`AgentIPC.swift:169-510`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L169) | 41 RPC methods, authority decided inside them | Medium |
| [SRP-SVC-05](../areas/service.md#srp-svc-05-providersession-mixes-flow-admission-report-accounting-and-dns-pass-through) | [`ProviderIPC.swift:73-262`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L73) | 21 stored properties, flow admission, report accounting and DNS pass-through | Medium |
| [SRP-SVC-09](../areas/service.md#srp-svc-09-trafficstatshub-also-aggregates-the-world-map-summary) | [`TrafficStatsHub.swift:253-294`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L253) | world-map summary grouped inside the statistics hub | Low |
| [SRP-PLAT-01](../areas/platform.md#srp-plat-01-filterdataprovider-mixes-the-ne-adapter-with-the-decision-table-timers-reconnect-and-fail-open-policy) | [`FilterDataProvider.swift:87-225`](../../../filter-platform/FilterDataProvider.swift#L87) | pending table, timers, reconnect and fail-open in the NE adapter, no test reaches it | High |
| [SRP-PLAT-02](../areas/platform.md#srp-plat-02-xpcdnsobservationsink-is-six-xpc-clients-in-one-class) | [`DNSProxyProvider.swift:256-497`](../../../filter-platform/DNSProxyProvider.swift#L256) | six XPC request kinds in one class, three repeat one 9-line block | Medium |
| [SRP-PLAT-04](../areas/platform.md#srp-plat-04-xpcdnsproxyproviderstart-builds-the-whole-graph-and-startproxy-runs-settings-retry) | [`DNSProxyProvider.swift:165-220`](../../../filter-platform/DNSProxyProvider.swift#L165) | `start` builds the whole graph and `startProxy` runs the settings retry | Medium |
| [SRP-PLAT-06](../areas/platform.md#srp-plat-06-dnstelemetrycollector-records-aggregates-and-buffers-in-one-lock) | [`DNSProxyTelemetry.swift:112-272`](../../../filter-platform/DNSProxyTelemetry.swift#L112) | aggregation runs inside the collector lock | Low |
| [SRP-CORE-01](../areas/policy-core.md#srp-core-01-policyengine-holds-seven-reasons-to-change) | [`PolicyEngine.swift:28-590`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L28) | 489 code lines, 9 stored properties, seven reasons to change | Medium |
| [SRP-CORE-04](../areas/policy-core.md#srp-core-04-rule-is-three-kinds-of-rule-and-a-review-flag-in-one-24-property-struct) | [`Model.swift:108-146`](../../../policy-core/Sources/PolicyCore/Model.swift#L108) | 24 properties, three kinds of rule and a review flag | Medium |
| [SRP-IDN-03](../areas/identity.md#srp-idn-03-codesignaturechecker-is-adapter-classifier-and-two-caches-in-one-class) | [`CodeSignatureChecker.swift:114-385`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L114) | 12 stored properties, adapter, classifier and two caches | Medium |
| [SRP-MON-01](../areas/monitor.md#srp-mon-01-usertraffichistory-bundles-a-key-table-tier-buckets-ingestion-hiding-and-retention) | [`UserTrafficHistory.swift:15-368`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L15) | 10 stored properties, key table and tier buckets are extractable | Medium |
| [SRP-GEO-01](../areas/geo.md#srp-geo-01-geodatabasebuilder-holds-a-db-ip-csv-parser-place-tables-and-the-ocgeo-writer) | [`GeoDatabaseBuilder.swift:57-301`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L57) | 15 stored properties, three reasons to change in about 245 lines | Medium |
| [SRP-DMN-04](../areas/daemon.md#srp-dmn-04-daemonsettings-holds-schema-defaults-and-validation-policy-with-34-fields-and-a-34-parameter-initializer) | [`DaemonSettings.swift:7-130`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L7) | 34 fields and a 34-parameter initializer, validation policy inside | Medium |
| [SRP-DEP-01](../areas/deployment.md#srp-dep-01-generatepy-does-seven-jobs-in-one-golfed-file) | [`generate.py:6-164`](../../../deployment/generate.py#L6) | seven jobs in 144 code lines, lines of up to 1,797 characters | High |
| [SRP-DEP-02](../areas/deployment.md#srp-dep-02-verifypy-is-one-flat-script-that-grows-by-feature) | [`verify.py:3-173`](../../../deployment/verify.py#L3) | about 60 assertions in one flat script | Medium |

**Cost.** The rules that decide whether a paused connection is allowed, dropped or left hanging (late reply, duplicate
reply, stop during a pause, cap reached, timer first) cannot run without an `NEFilterSocketFlow`, which the SDK does not
let a test construct, so no test references the type ([SRP-PLAT-01](../areas/platform.md#srp-plat-01-filterdataprovider-mixes-the-ne-adapter-with-the-decision-table-timers-reconnect-and-fail-open-policy)). `DNSBlockMatcher` and four importers build a
whole `PolicyEngine` to borrow validation or name lists, because the validator has no home of its own (policy core §3.1).
The key table and the roll-up in `UserTrafficHistory` carry the memory bound and the "totals never double count"
guarantee, and today they run only through whole-history tests ([SRP-MON-01](../areas/monitor.md#srp-mon-01-usertraffichistory-bundles-a-key-table-tier-buckets-ingestion-hiding-and-retention)). The `generate.py` jobs change for
different reasons (a trust pin, a new module, an Xcode format quirk, a signing mode), so one edit risks the others
([SRP-DEP-01](../areas/deployment.md#srp-dep-01-generatepy-does-seven-jobs-in-one-golfed-file)).

**Rule.** A type owns one aggregate and one kind of work, and an adapter converts and calls (rules 1, 7, 14 and 17).

### S3. Views run application work

`Scenes.swift` starts the service connection, the ticker and the built-in blocklist install from one `.onAppear` of the
main window, and `MenuBarLabel` is the only owner of the alert window and the global shortcuts
([`Scenes.swift:23-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23),
[`MenuBarView.swift:34-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L34)).
`InstalledAppsSheet` scans disks, reads signatures, decides which apps are trusted and writes allow rules
([`SettingsView.swift:953-983`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L953)). The blocklist
download runs inside two views
([`GroupViews.swift:204-221`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L204)).
`MonitorWindowView` has five reasons to change in 492 code lines
([`MonitorView.swift:8-563`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L8)).

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-ACT-01](../areas/app-views-activity.md#srp-act-01-monitorwindowview-owns-list-state-chart-maths-three-inspectors-the-log-and-a-first-open-policy) | [`MonitorView.swift:8-563`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L8) | 492 code lines, 12 `@State` fields, five reasons to change | Medium |
| [SRP-ACT-04](../areas/app-views-activity.md#srp-act-04-menubarcontent-is-one-317-line-type-for-six-panel-sections) | [`MenuBarView.swift:106-458`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L106) | 317 code lines, six panel sections in one type | Low |
| [SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle) | [`Scenes.swift:23-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23) | seven statements in one `.onAppear` start the app | High |
| [SRP-ACT-06](../areas/app-views-activity.md#srp-act-06-destinationsview-owns-filtering-status-scheduling-export-and-action-composition) | [`DestinationsView.swift:7-373`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L7) | 329 code lines, filtering, a 10 s status loop, export and actions | Medium |
| [SRP-ACT-08](../areas/app-views-activity.md#srp-act-08-dnsdashboardview-builds-and-stores-an-allow-rule) | [`DNSViews.swift:89-92`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L89) | the view builds and stores an allow rule | Low |
| [SRP-CFG-02](../areas/app-views-configuration.md#srp-cfg-02-installedappssheet-scans-disks-reads-signatures-decides-who-is-trusted-and-writes-allow-rules) | [`SettingsView.swift:953-983`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L953) | scans disks, reads signatures, decides trust, writes allow rules | Medium |
| [SRP-CFG-03](../areas/app-views-configuration.md#srp-cfg-03-blocklist-add-and-update-are-orchestrated-twice-inside-views-including-the-download) | [`GroupViews.swift:204-221`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L204) | blocklist add and update, with the download, written twice | Medium |
| [SRP-CFG-05](../areas/app-views-configuration.md#srp-cfg-05-the-rules-list-adds-a-second-query-stage-and-rule-classification-inside-the-view) | [`RulesView.swift:60-122`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L60) | second query stage and classification, 16 stored properties | Medium |

**Cost.** The service connection, the alert window and the shortcuts exist only while two views are instantiated, which
is the cause of BUG-ACT-01 and BUG-ACT-02 and makes the start sequence untestable ([SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle)). "Which signed apps
may reach any server by default" is firewall policy in a view with no test, and it ignores `preferPathBasedRules` that
`AlertCoordinator` honours, so there are now three rule builders ([SRP-CFG-02](../areas/app-views-configuration.md#srp-cfg-02-installedappssheet-scans-disks-reads-signatures-decides-who-is-trusted-and-writes-allow-rules)). The two blocklist paths already
differ in how they record an error ([SRP-CFG-03](../areas/app-views-configuration.md#srp-cfg-03-blocklist-add-and-update-are-orchestrated-twice-inside-views-including-the-download)). The visible rules list is a second pipeline that the `RuleQuery`
tests never see, which is how BUG-CFG-04 arose ([SRP-CFG-05](../areas/app-views-configuration.md#srp-cfg-05-the-rules-list-adds-a-second-query-stage-and-rule-classification-inside-the-view)). The status rules in `DestinationsView` are policy the
owner will want to pin, and they cannot be reached without SwiftUI ([SRP-ACT-06](../areas/app-views-activity.md#srp-act-06-destinationsview-owns-filtering-status-scheduling-export-and-action-composition)).

**Rule.** A view renders state and forwards intents, and only a lifecycle object started by the composition root starts
the app (rules 3, 8 and 15).

### S4. One decision has several owners

The final connection verdict is assembled in four places in the service, and each place applies a different subset of
the overlays.

| Site in `PolicyCoordinator` | Block all | Own traffic | Apple programs | Pending limit |
|---|---|---|---|---|
| `evaluate` | yes | yes | yes | yes |
| `setControls` | yes | no | yes | no |
| `replacePolicy(.reevaluate)` | no | no | yes | no |
| `resolveIdentityPrompt` | no | no | no | no |

Caller authority is decided in four places as well: the listener pin, the endpoint (administrator, other users' rows),
the service (rule matrix, origin) and the coordinator (principal owns the prompt)
([`AgentIPC.swift:271-275`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L271),
[`ConfigurationService.swift:150-195`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L150)). Identity
facts are decided by two resolvers with different tables: `resolveTrustedAuditToken` counts 5 status codes as invalid
and `CodeSignatureChecker` counts 8
([`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80),
[`CodeSignatureChecker.swift:173-203`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L173)).
The downgrade rule for updates is written three times
([`UpdateController.swift:98`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L98), and the
lines `:114` and `:136`) and rollback passes no check at all.

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-SVC-02](../areas/service.md#srp-svc-02-the-final-connection-verdict-is-assembled-in-four-places-with-four-different-subsets-of-the-rules) | [`PolicyCoordinator.swift:159-191`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L159) and 3 more | verdict assembled in four places with four subsets of the rules | High |
| [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers) | [`AgentIPC.swift:271-275`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L271) and 5 more sites | caller authority decided in four places, bare prompt answers skip the origin gate | High |
| [SRP-SVC-07](../areas/service.md#srp-svc-07-the-administrator-default-is-fail-open) | [`AgentIPC.swift:194`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L194) | the writer list defaults to "any pinned agent connection" | High |
| [SRP-IDN-01](../areas/identity.md#srp-idn-01-two-resolvers-decide-the-same-identity-facts-with-different-tables) | [`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80) and CodeSignatureChecker.swift:173-203 | two resolvers, 5 and 8 status codes that mean invalid | High |
| [SRP-IDN-05](../areas/identity.md#srp-idn-05-flow-identity-carries-team-and-code-identifiers-without-the-signature-anchor) | [`AuditProcessIdentity.swift:97-131`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L97) | team identifier carried without the signature anchor | Medium |
| [SRP-UPD-01](../areas/updater.md#srp-upd-01-the-may-this-bundle-replace-the-running-app-decision-is-spread-over-four-places-and-rollback-skips-it) | [`UpdateController.swift:98`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L98) and 5 more sites | downgrade rule written three times, rollback skips admission | High |
| [SRP-MDL-05](../areas/app-models.md#srp-mdl-05-rules-that-policycore-the-service-or-the-resolver-own-are-re-implemented-in-the-app) | [`MonitorModel.swift:137`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L137) and 5 more sites | six rules of PolicyCore, the service or the resolver copied into the app | High |
| [SRP-CLI-05](../areas/cli.md#srp-cli-05-restrictions-re-derives-the-services-authorization-decision-on-the-client) | [`SettingsCommands.swift:79-95`](../../../cli/Sources/OpenConnectionCLI/SettingsCommands.swift#L79) | the client re-derives the service authorization | Medium |
| [SRP-ACT-07](../areas/app-views-activity.md#srp-act-07-alertcardview-re-derives-what-an-automatic-answer-will-be) | [`AlertViews.swift:74-77`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L74) | the card re-derives the automatic answer | Medium |
| [SRP-CFG-06](../areas/app-views-configuration.md#srp-cfg-06-views-re-derive-rule-status-that-the-store-already-decides) | [`RuleEditorView.swift:201-209`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L201) | views re-derive rule status the store decides | Medium |
| [SRP-MON-07](../areas/monitor.md#srp-mon-07-two-history-stores-overlap-and-follow-different-rules) | [`ConnectionHistoryStore.swift:56`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L56) and TrafficHistory.swift:14 | two history stores overlap on tiers, hiding and retention | Medium |
| [SRP-DMN-05](../areas/daemon.md#srp-dmn-05-subscriptionmanager-decides-the-subscription-phase-and-maps-wire-strings-by-hand) | [`SubscriptionManager.swift:51-76`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L51) | subscription phase decided in an RPC adapter | Low |

**Cost.** The same flow can get a different verdict depending on which event reaches it first (BUG-SVC-02), and a new
overlay must be added in four places or it silently applies in some of them ([SRP-SVC-02](../areas/service.md#srp-svc-02-the-final-connection-verdict-is-assembled-in-four-places-with-four-different-subsets-of-the-rules)). A bare prompt answer
and a prompt cancel return before `authorizeOrigin`, so the setting "Allow access via Terminal" does not cover them
([SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers)). When the writer list is absent, any pinned agent connection is an administrator of the system
firewall, and seven public service methods default `as actor:` to `nil`, which means no checks ([SRP-SVC-07](../areas/service.md#srp-svc-07-the-administrator-default-is-fail-open)). A
status that one identity resolver maps to unknown the other maps to invalid ([SRP-IDN-01](../areas/identity.md#srp-idn-01-two-resolvers-decide-the-same-identity-facts-with-different-tables)). The update admission
rule has already been forgotten in a fifth path (BUG-UPD-02, [SRP-UPD-01](../areas/updater.md#srp-upd-01-the-may-this-bundle-replace-the-running-app-decision-is-spread-over-four-places-and-rollback-skips-it)). In the app, the Monitor switch "Include
local network" disagrees with the service's `.localNetwork` kind because the app keeps a four-prefix copy of the test
(BUG-MDL-06, [SRP-MDL-05](../areas/app-models.md#srp-mdl-05-rules-that-policycore-the-service-or-the-resolver-own-are-re-implemented-in-the-app)). The filter's own fail-open choice at nine sites is a dependency finding
([DIP-PLAT-03](../areas/platform.md#dip-plat-03-the-no-decision-policy-is-not-a-named-value-and-is-repeated-in-nine-places))
and is not grouped here. [SRP-SVC-07](../areas/service.md#srp-svc-07-the-administrator-default-is-fail-open) is the service's version of the same choice.

**Rule.** Each security decision has one owner, a pure type with a table test. Callers apply the result and never add a
condition or keep a copy. The fail mode is a named policy value (rules 4, 5 and 12).

### S5. One format or mechanism has several authors

A persisted format or a shared mechanism is written in more than one place, or its writer and reader sit apart. The
`.ocgeo` header is read in `GeoDatabase` and written in the builder
([`GeoDatabase.swift:41-87`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L41),
[`GeoDatabaseBuilder.swift:256-293`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L256)). The traffic snapshot
has an encoder and a 91-line decoder 70 lines apart
([`Snapshot.swift:68-102`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L68),
[`:104-194`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L104)). Atomic file replacement exists twice with
different durability
([`Generation.swift:57-68`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L57),
[`PersistentTrafficHistory.swift:278-292`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L278)).
The backup model file lives in the middle of a command file
([`ModelCommands.swift:6-19`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L6)).

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-CLI-01](../areas/cli.md#srp-cli-01-modelcommands-owns-a-persisted-format-format-detection-and-the-restore-decisions-as-well-as-two-commands) | [`ModelCommands.swift:6-19`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L6) | backup format, sniffing and restore decisions inside a command file | Medium |
| [SRP-CFG-04](../areas/app-views-configuration.md#srp-cfg-04-views-read-and-write-the-rule-and-backup-file-formats-and-run-the-file-panels) | [`GroupViews.swift:62-71`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L62) and 4 more sites | export encoder in the store, decoder in a view, four views write files | Medium |
| [SRP-GEO-02](../areas/geo.md#srp-geo-02-the-file-header-is-read-in-one-file-and-written-in-another) | [`GeoDatabase.swift:41-87`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L41) and 2 more files | header read in `GeoDatabase`, written in the builder | Medium |
| [SRP-GEO-06](../areas/geo.md#srp-geo-06-the-state-file-is-encoded-and-written-three-times) | [`GeoDatabaseStore.swift:56-60`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L56) | state file encoded three times, one copy is not atomic | Low |
| [SRP-MON-04](../areas/monitor.md#srp-mon-04-the-snapshot-format-is-defined-half-in-the-encoder-and-half-in-a-91-line-decoder) | [`Snapshot.swift:68-102`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L68) | snapshot encoder and a 91-line decoder 70 lines apart | Medium |
| [SRP-MON-06](../areas/monitor.md#srp-mon-06-atomic-file-replacement-exists-twice-and-the-copies-differ) | [`Generation.swift:57-68`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L57) and 1 more | atomic replace exists twice, the copies differ on durability | Medium |
| [SRP-MON-08](../areas/monitor.md#srp-mon-08-the-query-surface-is-written-twice) | [`Queries.swift:24-142`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L24) | the query surface is written twice | Low |
| [SRP-IDN-04](../areas/identity.md#srp-idn-04-the-instance-id-is-a-string-whose-codec-lives-in-two-modules) | [`AuditProcessIdentity.swift:75`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L75) | instance ID codec lives in two modules | Medium |
| [SRP-RES-03](../areas/resolver.md#srp-res-03-one-exactly-once-exchange-with-a-deadline-is-written-three-times) | [`NetworkTransport.swift:36-151`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L36) and 2 more | exactly-once exchange with a deadline written three times | Medium |
| [SRP-UPD-02](../areas/updater.md#srp-upd-02-updatepreferences-mixes-user-settings-with-replay-protection-state-and-two-owners-write-the-file) | [`Preferences.swift:5-15`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L5) | user settings and replay state in one file with two writers | Medium |

**Cost.** The counter in `Generation.swift` is the anti-rollback record. After a crash the rename can be lost while the
journal it vouches for is durable, which then reads as an older counter, and the two copies will drift further
([SRP-MON-06](../areas/monitor.md#srp-mon-06-atomic-file-replacement-exists-twice-and-the-copies-differ)). The third state-file write in geo skips the temporary file and the permissions, so a crash can leave
a half-written file that `readState` turns into an empty state ([SRP-GEO-06](../areas/geo.md#srp-geo-06-the-state-file-is-encoded-and-written-three-times)). The instance ID crosses modules as a
string each side re-parses, and a malformed string quietly means "not Apple" or "not alive" ([SRP-IDN-04](../areas/identity.md#srp-idn-04-the-instance-id-is-a-string-whose-codec-lives-in-two-modules)). A user
settings save in the app can overwrite a check result written a moment before, and a reset of preferences also resets
replay protection ([SRP-UPD-02](../areas/updater.md#srp-upd-02-updatepreferences-mixes-user-settings-with-replay-protection-state-and-two-owners-write-the-file)). The backup file is the user's safety net for the whole rule set, and it has no
golden test ([SRP-CLI-01](../areas/cli.md#srp-cli-01-modelcommands-owns-a-persisted-format-format-detection-and-the-restore-decisions-as-well-as-two-commands)). A fix to one copy of the exactly-once exchange must be repeated in two others
([SRP-RES-03](../areas/resolver.md#srp-res-03-one-exactly-once-exchange-with-a-deadline-is-written-three-times)).

**Rule.** One author per persisted format, side by side, frozen by a golden test, and one copy of each shared mechanism
(rules 11 and 12).

### S6. Decisions and I/O share one function

A function decides and acts in the same body, so the decision cannot be tested without the I/O around it.
`PolicyEngine.evaluate` combines, converts, overlays, matches presentation and consumes in 101 lines
([`PolicyEngine.swift:194-307`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L194)). `DaemonRuntime.prepare` runs
14 stages in 88 lines, mixing preflight, feature defaults and wiring
([`DaemonRuntime.swift:131-222`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131)).
`PersistentTrafficHistory.init` is a whole recovery procedure
([`PersistentTrafficHistory.swift:49-131`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L49)).
`ModelCommands.restore` decides the settings merge inline
([`ModelCommands.swift:213-271`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L213)).

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-CORE-02](../areas/policy-core.md#srp-core-02-evaluate-combines-converts-overlays-matches-presentation-and-consumes-in-101-lines) | [`PolicyEngine.swift:194-307`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L194) | `evaluate`, 101 lines, combines, converts, overlays and consumes | Medium |
| [SRP-CORE-03](../areas/policy-core.md#srp-core-03-policyengineinit-validates-a-policy-and-builds-the-indexes-in-79-lines) | [`PolicyEngine.swift:59-137`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L59) | `PolicyEngine.init`, 79 lines, validates and builds indexes | Medium |
| [SRP-CORE-05](../areas/policy-core.md#srp-core-05-the-importers-run-and-map-each-do-7-to-8-named-stages-in-one-function) | [`LSBackupImporter.swift:13-118`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L13) | importer `run` (95 lines) and `map` (147 lines), 7 to 8 stages each | Medium |
| [SRP-CORE-08](../areas/policy-core.md#srp-core-08-dnshostnamecacheobserveresponse-interprets-a-dns-answer-and-stores-it-in-one-actor-method) | [`DNSHostnameCache.swift:136-212`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L136) | `observeResponse`, 75 lines, interprets an answer and stores it | Medium |
| [SRP-DMN-01](../areas/daemon.md#srp-dmn-01-daemonruntimeprepare-wires-the-host-and-also-validates-reads-files-and-decides-feature-defaults) | [`DaemonRuntime.swift:131-222`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131) | `prepare`, 88 lines, 14 stages | Medium |
| [SRP-DMN-06](../areas/daemon.md#srp-dmn-06-mainswift-rewrites-the-settings-file-and-nothing-tests-it) | [`main.swift:65-81`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L65) | `main.swift` rewrites the settings file, no test | Medium |
| [SRP-DEP-04](../areas/deployment.md#srp-dep-04-deploymentactivatoractivate-mixes-conversion-publication-activation-and-waiting) | [`DeploymentActivator.swift:51-77`](../../../deployment/Sources/DeploymentActivator.swift#L51) | `activate` mixes conversion, publication, activation and waiting | Low |
| [SRP-GEO-03](../areas/geo.md#srp-geo-03-gzipstreamdecoderprocess-mixes-the-state-machine-and-the-inflate-loop) | [`GzipStream.swift:22-67`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L22) | `process` mixes the state machine and the inflate loop | Low |
| [SRP-GEO-04](../areas/geo.md#srp-geo-04-geodatabasestoreopencurrent-decides-which-file-to-use-and-also-installs-the-seed) | [`GeoDatabaseStore.swift:64-79`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L64) | `openCurrent` chooses the file and installs the seed | Medium |
| [SRP-MON-02](../areas/monitor.md#srp-mon-02-persistenttraffichistoryinit-runs-five-jobs-in-80-code-lines) | [`PersistentTrafficHistory.swift:49-131`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L49) | `init`, 80 lines, five jobs | Medium |
| [SRP-MON-03](../areas/monitor.md#srp-mon-03-applyevent-validates-decides-admission-evicts-and-credits) | [`UserTrafficHistory.swift:236-300`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L236) | `applyEvent`, 62 lines, four jobs | Low |
| [SRP-RES-02](../areas/resolver.md#srp-res-02-http2dohconnectionhandle-decodes-nine-frame-types-inline) | [`HTTPWire.swift:217-314`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L217) | `handle`, 94 lines, nine frame types inline | Medium |
| [SRP-SUB-01](../areas/subscriptions.md#srp-sub-01-subscriptionupdaterupdate-decides-state-transitions-and-also-performs-the-io-sequence) | [`Updater.swift:68-109`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L68) | `update` mixes state transitions and the I/O sequence | Medium |
| [SRP-SUB-03](../areas/subscriptions.md#srp-sub-03-subscriptionupdater-persists-success-before-the-caller-has-applied-the-rules) | [`Updater.swift:89-98`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L89) | success persisted before the rules are applied | Medium |
| [SRP-CLI-02](../areas/cli.md#srp-cli-02-modelcommandsrestore-decides-the-settings-merge-inline-and-the-logic-is-untestable-without-a-service) | [`ModelCommands.swift:213-271`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L213) | `restore`, 58 lines, decides the settings merge inline | Medium |
| [SRP-CLI-03](../areas/cli.md#srp-cli-03-logcommandslogtraffic-is-three-commands-in-one-function) | [`LogCommands.swift:110-166`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L110) | `logTraffic`, 56 lines, three commands | Medium |
| [SRP-CLI-04](../areas/cli.md#srp-cli-04-managementcommandsrulegroup-lists-plans-and-applies-and-repeats-the-apply-tail) | [`ManagementCommands.swift:58-112`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L58) | `ruleGroup`, 55 lines, lists, plans and applies | Medium |
| [SRP-CLI-06](../areas/cli.md#srp-cli-06-cliexecute-resolves-the-connection-and-checks-the-user-inside-the-dispatcher) | [`CLI.swift:90-111`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L90) | `CLI.execute` resolves the connection and checks the user | Low |
| [SRP-IDN-02](../areas/identity.md#srp-idn-02-resolvetrustedaudittoken-mixes-lookup-validation-fallback-classification-and-prose) | [`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80) | `resolveTrustedAuditToken`, 48 lines, five jobs | Medium |

**Cost.** "Which features run with these settings" cannot be tested without a keychain fake, an encrypted store and a
temporary directory, and a default such as the geo start delay appears in `prepare` and again in
`GeoUpdateScheduler.init` ([SRP-DMN-01](../areas/daemon.md#srp-dmn-01-daemonruntimeprepare-wires-the-host-and-also-validates-reads-files-and-decides-feature-defaults)). Constructing a geo provider writes to disk, a damaged `current` file is
overwritten by the seed copy and is not moved aside ([SRP-GEO-04](../areas/geo.md#srp-geo-04-geodatabasestoreopencurrent-decides-which-file-to-use-and-also-installs-the-seed)). The settings-file rewrite in `main.swift` runs
after a successful key rotation. If it fails the service rolls the rotation back, and if it succeeds with wrong content
the next start cannot open the stores. It is the one write to the daemon's own trust configuration and it has no test
([SRP-DMN-06](../areas/daemon.md#srp-dmn-06-mainswift-rewrites-the-settings-file-and-nothing-tests-it)). The subscription updater persists "success" before the caller has applied the rules, so two owners
hold one fact (BUG-SUB-05, [SRP-SUB-03](../areas/subscriptions.md#srp-sub-03-subscriptionupdater-persists-success-before-the-caller-has-applied-the-rules)). The restore settings merge is untestable without a service
([SRP-CLI-02](../areas/cli.md#srp-cli-02-modelcommandsrestore-decides-the-settings-merge-inline-and-the-logic-is-untestable-without-a-service)).

**Rule.** Decide, then do. A function either decides (pure, inputs and `now` in, a value or plan out) or performs I/O and
sequencing (rules 6, 16 and 17).

### S7. One state is spread over flags, writers and follow-up calls

The monitor's centre pane is two Booleans, `showLog` and `geo.visible`, with four writers, and the invalid state "both
true" is resolved by precedence in a getter
([`MonitorView.swift:47-48`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L47)). `MainWindowView`
routes over three vocabularies and holds one fact in two states
([`MainWindowView.swift:5-9`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L5)). 22 call sites in the
configuration views remember a follow-up `simulation.refresh()` and about ten omit it
([`RulesView.swift:243`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L243)). The app counts 33 such calls
in all, 26 of them in views (app models summary). `ServiceConnection` implies its link state from flags
([`ServiceConnection.swift:9-120`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L9)).

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-ACT-09](../areas/app-views-activity.md#srp-act-09-the-monitors-centre-pane-is-two-booleans-with-four-writers) | [`MonitorView.swift:47-48`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L47) | two Booleans for a three-state choice, four writers | Medium |
| [SRP-CFG-08](../areas/app-views-configuration.md#srp-cfg-08-mainwindowview-owns-routing-across-three-vocabularies-and-splits-one-fact-in-two-states) | [`MainWindowView.swift:5-9`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L5) | routing over three vocabularies, one fact held in two states | Medium |
| [SRP-CFG-09](../areas/app-views-configuration.md#srp-cfg-09-22-call-sites-remember-a-follow-up-simulationrefresh-and-about-ten-omit-it) | [`RulesView.swift:243`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L243) and 4 more sites | 22 call sites remember `simulation.refresh()`, about ten omit it | Medium |
| [SRP-MDL-06](../areas/app-models.md#srp-mdl-06-serviceconnection-mixes-configuration-pin-building-and-a-supervised-polling-loop) | [`ServiceConnection.swift:9-120`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L9) | 19 stored properties, the link state is implied by flags | Medium |

**Cost.** The Simulation tab is stale after the paths that omit the refresh, and a refresh after an unrelated edit bumps
rule use counts and can queue a duplicate simulated alert, which "Unused rules" and "Recently Used" then read
([SRP-CFG-09](../areas/app-views-configuration.md#srp-cfg-09-22-call-sites-remember-a-follow-up-simulationrefresh-and-about-ten-omit-it)). A new settings section needs edits in the enum, `init`, `go`, the request switch, `detail` and
`sidebarSelection`, and a mapping slip opens the wrong page ([SRP-CFG-08](../areas/app-views-configuration.md#srp-cfg-08-mainwindowview-owns-routing-across-three-vocabularies-and-splits-one-fact-in-two-states)). Every transient XPC error runs the full
detach and attach path (BUG-MDL-04, [SRP-MDL-06](../areas/app-models.md#srp-mdl-06-serviceconnection-mixes-configuration-pin-building-and-a-supervised-polling-loop)). Each writer of the monitor flags must remember to clear the other
([SRP-ACT-09](../areas/app-views-activity.md#srp-act-09-the-monitors-centre-pane-is-two-booleans-with-four-writers)).

**Rule.** A flow with more than two states is an enum in a model, changed through intents, and no caller remembers a
follow-up call (rules 9 and 10).

### S8. Files bundle unrelated concepts

Several files carry a bucket name or hold unrelated types. `Services.swift` declares the ports for prompts, history,
configuration, traffic, the DNS test, subscription fetch and system extension activation, plus `AlertRequest` and four
text tables
([`Services.swift:210-228`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L210)).
`SettingsView.swift` holds a window, its row components, text tables and a rules feature in 921 code lines
([`SettingsView.swift:1-984`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L1)). `DNSProxyCore.swift` holds
five concepts
([`DNSProxyCore.swift:10-415`](../../../filter-platform/DNSProxyCore.swift#L10)) and `HTTPWire.swift` holds two protocols, a
codec and shared policy
([`HTTPWire.swift:8-524`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L8)). `LSRulesCLI` is a command-line
program inside the rule library
([`LSRulesCLI.swift:1-144`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L1)).

| Finding | Where | Fact | Severity |
|---|---|---|---|
| [SRP-MDL-07](../areas/app-models.md#srp-mdl-07-several-files-hold-unrelated-concepts) | [`Services.swift:210-228`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L210) | `Services.swift` declares eight ports and four text tables | Low |
| [SRP-ACT-02](../areas/app-views-activity.md#srp-act-02-monitorviewswift-is-not-one-concept-14-types-an-icon-cache-and-a-demo-seeder) | [`MonitorView.swift:566-862`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L566) | 14 types, an icon cache and a demo seeder in one file | Medium |
| [SRP-ACT-03](../areas/app-views-activity.md#srp-act-03-geomapviewswift-mixes-data-tables-geometry-a-platform-search-and-the-view) | [`GeoMapView.swift:7-55`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L7) | tables, geometry, a platform search and the view in one file | Medium |
| [SRP-CFG-01](../areas/app-views-configuration.md#srp-cfg-01-settingsviewswift-holds-a-window-its-row-components-text-tables-and-a-rules-feature) | [`SettingsView.swift:1-984`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L1) | 921 code lines, a window, components, text tables and a rules feature | Medium |
| [SRP-CFG-07](../areas/app-views-configuration.md#srp-cfg-07-five-files-are-named-for-a-bucket-instead-of-a-concept) | [`Sections.swift`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift) and 4 more files | five files named for a bucket | Low |
| [SRP-CLI-07](../areas/cli.md#srp-cli-07-bucket-names-and-a-seven-type-file) | [`OtherCommands.swift:4`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L4) | bucket names and a seven-type file | Low |
| [SRP-DMN-03](../areas/daemon.md#srp-dmn-03-several-files-declare-unrelated-types-and-ports-adapters-and-logic-share-files) | [`DaemonRuntime.swift:10-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L10) | unrelated types, ports and adapters share files | Low |
| [SRP-GEO-05](../areas/geo.md#srp-geo-05-file-and-type-names-do-not-match) | [`GzipStream.swift:108-130`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L108) | file and type names do not match | Low |
| [SRP-MON-05](../areas/monitor.md#srp-mon-05-connectionhistorystoreswift-holds-state-types-tier-math-the-actor-and-73-lines-of-validation) | [`ConnectionHistoryStore.swift:4-52`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L4) | state types, tier math, the actor and 73 lines of validation | Low |
| [SRP-PLAT-03](../areas/platform.md#srp-plat-03-dnsproxycoreswift-holds-five-concepts) | [`DNSProxyCore.swift:10-415`](../../../filter-platform/DNSProxyCore.swift#L10) | five concepts in one file | Medium |
| [SRP-PLAT-05](../areas/platform.md#srp-plat-05-dnsproxyproviderswift-holds-four-concepts) | [`DNSProxyProvider.swift:14-497`](../../../filter-platform/DNSProxyProvider.swift#L14) | four concepts in one file | Low |
| [SRP-CORE-06](../areas/policy-core.md#srp-core-06-lsrulescli-is-a-command-line-program-inside-the-rule-library) | [`LSRulesCLI.swift:1-144`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L1) | a command-line program inside the rule library | Medium |
| [SRP-CORE-07](../areas/policy-core.md#srp-core-07-three-files-hold-several-concepts-under-a-name-that-fits-one) | [`Subscriptions.swift`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift) | three files hold several concepts under one name | Low |
| [SRP-RES-01](../areas/resolver.md#srp-res-01-httpwireswift-holds-two-protocols-a-codec-and-shared-policy) | [`HTTPWire.swift:8-524`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L8) | two protocols, a codec and shared policy in one file | Medium |
| [SRP-RES-04](../areas/resolver.md#srp-res-04-modelswift-is-a-grab-bag) | [`Model.swift:5-98`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L5) | `Model.swift` is a grab bag | Low |
| [SRP-RES-05](../areas/resolver.md#srp-res-05-httpstransportswift-holds-the-whole-urlsession-path-and-httpsbootstrapswift-holds-nwdohlink) | [`HTTPSTransport.swift:64-212`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L64) | the whole `URLSession` path and `NWDoHLink` in files named for others | Low |
| [SRP-SVC-08](../areas/service.md#srp-svc-08-six-files-hold-several-unrelated-concepts) | [`TrafficControls.swift`](../../../policy-service/Sources/PolicyService/TrafficControls.swift) | six files hold several unrelated concepts | Medium |
| [SRP-SUB-02](../areas/subscriptions.md#srp-sub-02-listsswift-holds-five-unrelated-concepts) | [`Lists.swift:7`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L7) | five concepts in a file under 400 lines | Medium |
| [SRP-UPD-03](../areas/updater.md#srp-upd-03-three-files-hold-a-second-unrelated-concept) | [`Appcast.swift:115-125`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L115) | three files hold a second concept | Low |

**Cost.** A reader who looks for the alert port opens a 380-line file of eight concepts ([SRP-MDL-07](../areas/app-models.md#srp-mdl-07-several-files-hold-unrelated-concepts)). Every consumer
of `PolicyCore` (app, daemon, service, platform, resolver) links a CLI and its usage text, and the CLI is tested through
the library, which is the only reason given for the placement ([SRP-CORE-06](../areas/policy-core.md#srp-core-06-lsrulescli-is-a-command-line-program-inside-the-rule-library)). `Lists.swift` is under 400 lines and
still holds five concepts, so this is a split by responsibility and not by size ([SRP-SUB-02](../areas/subscriptions.md#srp-sub-02-listsswift-holds-five-unrelated-concepts)). File names mislead:
`GeoArchive` lives in `GzipStream.swift` and `GeoAddress` in two other files ([SRP-GEO-05](../areas/geo.md#srp-geo-05-file-and-type-names-do-not-match)). The size-review register
already lists `SettingsView.swift` (921), `MonitorView.swift` (761) and `GeoMapView.swift` (526) as split planned.

**Rule.** One concept per file, named after its primary type (rules 13 and 1).

### S9. What already works

This pattern groups no findings. The area documents name these shapes as the ones to keep and copy.

- **Packages follow processes and concerns.** Each process and concern is its own Swift package, so the compiler
  enforces dependency direction. `PolicyCore`, `identity`, `monitor`, `geo` and `updater` depend on nothing in the
  repository (cross-cutting §5).
- **Injected ports with one reason to change.** `ResponsibleProcess.Environment` makes every race a deterministic unit test
  ([`ResponsibleProcess.swift:9-34`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L9)).
  `HostEnvironment` injects the clock, timer and fetcher of every daemon schedule
  ([`DaemonRuntime.swift:48-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L48)).
  `CLIEnvironment` injects streams, files, clock and connection, and `CLIEnvironment.live()` is the one place that builds
  adapters ([`Environment.swift:71-98`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L71),
  [`LiveEnvironment.swift:8-38`](../../../cli/Sources/OpenConnectionCLI/LiveEnvironment.swift#L8)).
- **Pure decisions kept apart from I/O.** `PrecedenceRuleComparator`, `PrecedenceEndpointComparator` and
  `PrecedenceBlocklistGateway` are pure functions over plain facts
  ([`PrecedenceRuleComparator.swift`](../../../policy-core/Sources/PolicyCore/PrecedenceRuleComparator.swift)).
  `Configuration.policy(forProfile:)` is the one place profile effects are applied
  ([`Configuration.swift:75-84`](../../../policy-core/Sources/PolicyCore/Configuration.swift#L75)).
  `DNSProxyRoutingModel` is a pure routing policy with stated precedence
  ([`DNSProxyRoutingModel.swift:91-119`](../../../filter-platform/DNSProxyRoutingModel.swift#L91)).
- **State as a named enum.** `GzipStreamDecoder` is an enum state machine with bounded memory
  ([`GzipStream.swift:7-67`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L7)). `XPCDecisionBridge` has a real phase enum
  and one-completion discipline ([`XPCDecisionBridge.swift:14`](../../../filter-platform/XPCDecisionBridge.swift#L14)).
  `BackupWizardView` renders `BackupController.Page`, a closed enum changed through intents
  ([`BackupViews.swift:26-30`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L26)).
- **Views over models that own the rules.** `RuleEditorView` edits a `RuleDraft` and keeps validation in the model
  ([`RuleEditorView.swift:58-82`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L58)).
  `RuleQuery` owns list queries ([`RulesView.swift:162`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L162)).
  In the alert window the coordinator owns the answer and the card sends intents (activity views §5).
- **Tables instead of branches.** `CLI.commands` is a spec plus a function per row, and help text is generated from it
  ([`CLI.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11)).
- **Roles kept apart.** The service has separate listeners and interfaces for the agent, provider and lifecycle roles
  ([`AgentIPC.swift:558-573`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L558)).
- **Sans-I/O wire code.** The resolver's HTTP/2 and HTTP/1 sessions take bytes in and give bytes out
  ([`HTTPWire.swift:96`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L96)).
- **One aggregate kept whole on purpose.** `UserTrafficHistory` keeps ingestion, `hide` and the per-connection ledger on
  one type because `hide` must subtract exactly what ingestion added
  ([`UserTrafficHistory.swift:40-42`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L40)).

## 3. Largest responsibility bundles

Sizes are code lines from [size-review.md](../size-review.md) where a register row exists. Where none exists, the size is
the declaration span in the area document, marked "span". Types under the review thresholds have no register row and
are still split planned for responsibility (the register says so). Responsibility counts are the area document's: the
finding's own number first, then the number of rows in its section 3 map where they differ. Stored-property counts are
the area documents'. The code at `1464e3b` supports them (checked for `DaemonRuntime` 28, `FilterDataProvider` 8,
`ConfigurationService` 20 and `AppModel` 28).

| Type or file | Size | Stored properties | Responsibilities | Where each responsibility should go | Findings |
|---|---:|---:|---|---|---|
| `AppModel` (app models §3.1) | 225 span | 28 | 12 map rows | The composition root builds the graph and holds no state. Each block of `wire()` moves to the model it feeds. Navigation and deep links become one `Navigator`. Ticker, service start, shortcuts and window opener become `AppLifecycle`. Quick controls go to the models that own the settings. | [SRP-MDL-01](../areas/app-models.md#srp-mdl-01-appmodel-is-the-application-wide-aggregate-and-the-only-wiring-site), [SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle) |
| `MonitorModel` (app models §3.2) | 187 span | 28 | 7 jobs, 9 map rows | `MonitorFeed` (poll schedule, fetch, row mapping), `MonitorProjection` (filters, rows, totals as pure functions), `DailySummary` for Control Center, `HideConnections` as its own intent. The local-history source leaves production. | [SRP-MDL-02](../areas/app-models.md#srp-mdl-02-monitormodel-carries-seven-jobs-and-two-data-sources), [SRP-MDL-05](../areas/app-models.md#srp-mdl-05-rules-that-policycore-the-service-or-the-resolver-own-are-re-implemented-in-the-app) |
| `RuleStore` (six files, app models §3.3) | not in register | 41 | 3 jobs, 12 map rows | `ConfigurationMirror` (local, attaching, remote, with queue and push inside), `RuleRepository` for local rules, a typed `SettingsStore`. The five extension files become the features' own services over the repository. | [SRP-MDL-03](../areas/app-models.md#srp-mdl-03-rulestore-is-a-repository-a-service-mirror-and-the-settings-holder-in-one-type) |
| `AlertCoordinator` (app models §3.4) | 300 span, file 435 | 27 | 5 jobs in the finding, 9 map rows | `AlertQueue`, `AlertCountdown` (a deadline), an `AlertAnswer` value that says who answered, a small identity and cancel model. `AlertRuleBuilder` leaves with the rule policy to PolicyCore. | [SRP-MDL-04](../areas/app-models.md#srp-mdl-04-alertcoordinator-joins-queue-countdown-answering-identity-and-cancel), [SRP-ACT-07](../areas/app-views-activity.md#srp-act-07-alertcardview-re-derives-what-an-automatic-answer-will-be) |
| `ServiceConnection` | 112 span | 19 | 3 | `ServiceLinkState` enum driven by a supervisor with an injected clock, a health call that is not `fetchPrompts`, the development pin supplied only by a development composition. | [SRP-MDL-06](../areas/app-models.md#srp-mdl-06-serviceconnection-mixes-configuration-pin-building-and-a-supervised-polling-loop) |
| `MonitorWindowView` (activity views §3.1) | 492 | 12 `@State` | 5 reasons to change, 8 map rows | A list-state model, a chart-window value type, three inspector views, a log pane and the window shell. A `MonitorCentre` enum replaces the two Booleans. | [SRP-ACT-01](../areas/app-views-activity.md#srp-act-01-monitorwindowview-owns-list-state-chart-maths-three-inspectors-the-log-and-a-first-open-policy), [SRP-ACT-09](../areas/app-views-activity.md#srp-act-09-the-monitors-centre-pane-is-two-booleans-with-four-writers) |
| `DestinationsView` (activity views §3.4) | 329 | 12 `@State` | 7 map rows | `DestinationsScreenModel` with the filter, rows, statuses and intents. The view renders rows and forwards intents. | [SRP-ACT-06](../areas/app-views-activity.md#srp-act-06-destinationsview-owns-filtering-status-scheduling-export-and-action-composition) |
| `MenuBarContent` and `MenuBarLabel` (activity views §3.3) | 317 | not stated | 9 map rows | One view per panel section. `MenuBarRates` out. The label's alert window and shortcut jobs move to `AppLifecycle`. | [SRP-ACT-04](../areas/app-views-activity.md#srp-act-04-menubarcontent-is-one-317-line-type-for-six-panel-sections), [SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle) |
| `RulesContentView` (configuration views §3.1) | 383 | 16 (13 `@State`) | 9 jobs | `RuleListQuery` with `RuleProcessKind` and `RuleOwnerKind` in the models, `BlocklistEntryTable`, `RuleLine` and `RuleRow` in their own files, the importer behind a store method. | [SRP-CFG-05](../areas/app-views-configuration.md#srp-cfg-05-the-rules-list-adds-a-second-query-stage-and-rule-classification-inside-the-view), [SRP-CFG-06](../areas/app-views-configuration.md#srp-cfg-06-views-re-derive-rule-status-that-the-store-already-decides) |
| `SettingsView.swift` (configuration views §3.3) | 921, file | not applicable | 12 blocks | A components file, one file per pane group, text tables beside the models they describe, `InstalledAppsSheet` into the rules feature. | [SRP-CFG-01](../areas/app-views-configuration.md#srp-cfg-01-settingsviewswift-holds-a-window-its-row-components-text-tables-and-a-rules-feature), [SRP-CFG-02](../areas/app-views-configuration.md#srp-cfg-02-installedappssheet-scans-disks-reads-signatures-decides-who-is-trusted-and-writes-allow-rules) |
| `PolicyEngine` (policy core §3.1) | 489 | 9 | 7 reasons to change, 10 map rows | `PolicyValidator` (returns a compiled policy), `RuleMatcher` (shared with the DNS matcher), `CandidateRanking` with the blocklist gateway, `PresentationMatcher`, `LifetimeLedger`, and a thin `PolicyEngine` that assembles the `Decision`. | [SRP-CORE-01](../areas/policy-core.md#srp-core-01-policyengine-holds-seven-reasons-to-change), [SRP-CORE-02](../areas/policy-core.md#srp-core-02-evaluate-combines-converts-overlays-matches-presentation-and-consumes-in-101-lines), [SRP-CORE-03](../areas/policy-core.md#srp-core-03-policyengineinit-validates-a-policy-and-builds-the-indexes-in-79-lines) |
| `Rule` (`Model.swift`) | 39 span | 24 | 4 (three kinds and a review flag) | A `RuleRole` enum (`filter`, `presentation`, `bpf`) with a decoding shim, goldens first. | [SRP-CORE-04](../areas/policy-core.md#srp-core-04-rule-is-three-kinds-of-rule-and-a-review-flag-in-one-24-property-struct) |
| `PolicyCoordinator` (service §3.1) | 302 | 21 | 6 jobs, 10 map rows | The actor stays the owner of flows, prompts and leases. The decision overlays and the re-evaluation rules become one pure `ConnectionDecisionPipeline`. The ended-process bookkeeping becomes its own small type. | [SRP-SVC-01](../areas/service.md#srp-svc-01-policycoordinator-is-admission-prompt-book-overlays-leases-liveness-and-policy-swap-in-one-actor), [SRP-SVC-02](../areas/service.md#srp-svc-02-the-final-connection-verdict-is-assembled-in-four-places-with-four-different-subsets-of-the-rules) |
| `ConfigurationService` (service §3.2) | 443 | 20 | 10 jobs, 11 map rows | The facade and the lock stay as the one writer. `ConfigurationAuthority` (pure), `EnforcedSettingsStore`, `ActiveProfileTracker`, `StoreRekeyer`, and the profile projection to PolicyCore. | [SRP-SVC-03](../areas/service.md#srp-svc-03-configurationservice-holds-ten-jobs-and-the-authorization-matrix-behind-one-lock), [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers), [SRP-SVC-07](../areas/service.md#srp-svc-07-the-administrator-default-is-fail-open) |
| `AgentEndpoint` (service §3.3) | 331 | not stated | 41 RPCs, 9 map rows | The binding shell stays. The bodies group into capability handlers (configuration, prompts, traffic, subscriptions, DNS, administration) that receive an `Authority` value from one `RequestAuthority` table. | [SRP-SVC-04](../areas/service.md#srp-svc-04-agentendpoint-implements-41-rpcs-and-decides-authority-inside-them), [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers) |
| `ProviderSession` (service §3.4) | 190 span | 21 | 3 jobs, 6 map rows | `ProviderFlowSession` keeps admission, poll, retire and report. `ProviderDNSHandler` takes the DNS calls. One shared operation gate. | [SRP-SVC-05](../areas/service.md#srp-svc-05-providersession-mixes-flow-admission-report-accounting-and-dns-pass-through) |
| `FilterDataProvider` (platform §3.1) | 139 | 8 | 7 map rows | `FlowDecisionTable` (cap, timers, late-reply and stop rules, with a scheduler and a `FlowResumer` port), `BridgeConnection` (connect, publish, failure, back-off as one enum), and an NE adapter that only converts flows and calls both. | [SRP-PLAT-01](../areas/platform.md#srp-plat-01-filterdataprovider-mixes-the-ne-adapter-with-the-decision-table-timers-reconnect-and-fail-open-policy) |
| `XPCDNSObservationSink` (platform §3.3) | about 225 | 10 | 6 request kinds | One `PinnedXPCChannel` with one `call` method and four thin role clients, each behind its own port. | [SRP-PLAT-02](../areas/platform.md#srp-plat-02-xpcdnsobservationsink-is-six-xpc-clients-in-one-class) |
| `XPCDNSProxyProvider` (platform §3.4) | 96 | not stated | 4 map rows | `DNSProxyComposition.make(settings:channel:system:)` returns the graph, a `SettingsFetcher` with an injected sleeper, and a provider that owns one start task. | [SRP-PLAT-04](../areas/platform.md#srp-plat-04-xpcdnsproxyproviderstart-builds-the-whole-graph-and-startproxy-runs-settings-retry) |
| `DNSTelemetryCollector` (platform §3.6) | 161 | 10 | 5 map rows | A pure `DNSMetricsAggregator` outside the lock, and a collector that only stores. | [SRP-PLAT-06](../areas/platform.md#srp-plat-06-dnstelemetrycollector-records-aggregates-and-buffers-in-one-lock) |
| `DaemonRuntime` (daemon §3.2) | 241 span | 28 | 6 map rows | `HistoryCheckpointer` (history, key, writer, maintenance loop, `flush`, `finish`), a `HostPhase` enum for the three flags, and a runtime that keeps start, stop and status. | [SRP-DMN-02](../areas/daemon.md#srp-dmn-02-daemonruntime-is-listener-host-history-checkpointer-and-shutdown-sequencer-with-28-stored-properties) |
| `DaemonRuntime.prepare` (daemon §3.1) | 88 | not applicable | 14 stages | `HostPreflight` (validate and load), a pure `HostFeatures` value, and a builder that only wires. `prepare` stays the one entry point. | [SRP-DMN-01](../areas/daemon.md#srp-dmn-01-daemonruntimeprepare-wires-the-host-and-also-validates-reads-files-and-decides-feature-defaults) |
| `DaemonSettings` (daemon §3.3) | 131 span | 34 | 6 map rows | Nested values that match the JSON (`Pins`, `Locations`, `Features`, `KeyNames`), each with its own `validate()`, pinned by a golden settings file first. | [SRP-DMN-04](../areas/daemon.md#srp-dmn-04-daemonsettings-holds-schema-defaults-and-validation-policy-with-34-fields-and-a-34-parameter-initializer) |
| `DeploymentController` (deployment §3.2) | 247 | 19 | 4 components plus the uninstall order, 10 map rows | One small controller per component (filter, DNS proxy, Endpoint Security, daemon registration) behind a port, a `PendingRequest` registry, and an `UninstallPlan`. | [SRP-DEP-03](../areas/deployment.md#srp-dep-03-deploymentcontroller-manages-four-components-with-19-stored-properties), [SRP-DEP-04](../areas/deployment.md#srp-dep-04-deploymentactivatoractivate-mixes-conversion-publication-activation-and-waiting) |
| `generate.py` (deployment §3.1) | 144 | not applicable | 7 jobs, 11 map rows | `bundle_identity`, `info_plists`, `entitlements`, `daemon_settings_template`, `target_graph`, `xcode_project_patch`, with pure functions, one `write` step and a golden test per output. | [SRP-DEP-01](../areas/deployment.md#srp-dep-01-generatepy-does-seven-jobs-in-one-golfed-file) |
| `CodeSignatureChecker` (identity §3.1) | 231 | 12 | 9 map rows | A bounded TTL cache primitive, a `CodeSigningInspecting` port with the live Security adapter, and a pure `SignatureClassifier`. Both identity resolvers sit on one inspector. | [SRP-IDN-03](../areas/identity.md#srp-idn-03-codesignaturechecker-is-adapter-classifier-and-two-caches-in-one-class), [SRP-IDN-01](../areas/identity.md#srp-idn-01-two-resolvers-decide-the-same-identity-facts-with-different-tables) |
| `UserTrafficHistory` (monitor §3.1) | 301 | 10 | 9 map rows, one aggregate | `KeyTable` and `TierBuckets` leave as value types. Ingestion, `hide` and the ledger stay together. | [SRP-MON-01](../areas/monitor.md#srp-mon-01-usertraffichistory-bundles-a-key-table-tier-buckets-ingestion-hiding-and-retention), [SRP-MON-03](../areas/monitor.md#srp-mon-03-applyevent-validates-decides-admission-evicts-and-credits) |
| `PersistentTrafficHistory` (monitor §3.2) | 239 | 13 | 5 jobs in `init` | A `JournalFrame` type, a pure `recoveryPlan`, and an init that performs the plan. | [SRP-MON-02](../areas/monitor.md#srp-mon-02-persistenttraffichistoryinit-runs-five-jobs-in-80-code-lines) |
| `GeoDatabaseBuilder` (geo §3.2) | 245 | 15 | 3 reasons to change, 6 map rows | `DBIPCSVReader`, `GeoPlaceTable`, `OCGeoWriter`, and a short coordinator. `GeoRangeEncoder` stays. | [SRP-GEO-01](../areas/geo.md#srp-geo-01-geodatabasebuilder-holds-a-db-ip-csv-parser-place-tables-and-the-ocgeo-writer), [SRP-GEO-02](../areas/geo.md#srp-geo-02-the-file-header-is-read-in-one-file-and-written-in-another) |
| `ModelCommands` (CLI §3.1) | 260 | not applicable | 3 kinds of thing, 9 map rows | `ModelFile.swift` with its encoder and decoder, a pure `RestorePlan`, and two thin commands over the plan. | [SRP-CLI-01](../areas/cli.md#srp-cli-01-modelcommands-owns-a-persisted-format-format-detection-and-the-restore-decisions-as-well-as-two-commands), [SRP-CLI-02](../areas/cli.md#srp-cli-02-modelcommandsrestore-decides-the-settings-merge-inline-and-the-logic-is-untestable-without-a-service) |

The area documents also map types that they keep whole. A size alone did not make them a finding.

| Type | Size | Why it stays whole |
|---|---:|---|
| `XPCDecisionBridge` (platform §3.2) | 262, 16 stored | One role and a real phase enum. Only the generic pinned-channel part leaves ([DIP-PLAT-02](../areas/platform.md#dip-plat-02-the-pinned-xpc-client-exists-three-times)). |
| `HTTP2DoHConnection` (resolver §3.2) | 261, 12 stored | The sans-I/O state of one HTTP/2 connection. Only `handle` needs its frames extracted ([SRP-RES-02](../areas/resolver.md#srp-res-02-http2dohconnectionhandle-decodes-nine-frame-types-inline)). |
| `DoHPooledConnection` and `DoHConnectionPool` (resolver §3.3, §3.4) | 166 and 97 span | One concept each. The retry rule is three lines kept beside the I/O and covered by pool tests. |
| `UpdateController` (updater §3.1) | 112 span, 7 stored | A facade over small collaborators. Only the admission rules leave ([SRP-UPD-01](../areas/updater.md#srp-upd-01-the-may-this-bundle-replace-the-running-app-decision-is-spread-over-four-places-and-rollback-skips-it)). |
| `SubscriptionUpdater` (subscriptions §3.1) | 163 span, 5 stored | Eight small jobs, no state of its own. Two seams to cut: the pure state transitions and the format dispatch ([SRP-SUB-01](../areas/subscriptions.md#srp-sub-01-subscriptionupdaterupdate-decides-state-transitions-and-also-performs-the-io-sequence)). |
| `GeoDatabase`, `GeoDatabaseStore`, `GeoDatabaseUpdater` (geo §3.1, §3.3, §3.4) | 220, 92 and 97 | One read-only view of one format, one directory with one lock, one procedure. Only the header and the seed install move ([SRP-GEO-02](../areas/geo.md#srp-geo-02-the-file-header-is-read-in-one-file-and-written-in-another), [SRP-GEO-04](../areas/geo.md#srp-geo-04-geodatabasestoreopencurrent-decides-which-file-to-use-and-also-installs-the-seed)). |
| `ConnectionHistoryStore` (monitor §3.3) | 253 | A tidy actor (copy, mutate, validate, commit). Its file holds four concerns ([SRP-MON-05](../areas/monitor.md#srp-mon-05-connectionhistorystoreswift-holds-state-types-tier-math-the-actor-and-73-lines-of-validation)). |
| `AgentClient` (app models §3.5) | 274 span | One code-pinned connection with 41 typed calls. Repetitive but cohesive. |
| `LSBackupReader`, `LSBackupImporter`, `GeoMapView` (size-review register) | 348, 313, 331 | One tolerant reader of one format, one document-to-configuration mapper, and after the extractions the map screen alone. |

Of the types in the register, nine are split planned for responsibility (`PolicyEngine` 489, `MonitorWindowView` 492,
`ConfigurationService` 443, `RulesContentView` 383, `AgentEndpoint` 331, `DestinationsView` 329, `MenuBarContent` 317,
`PolicyCoordinator` 302, `UserTrafficHistory` 301). Many types in the table have no register row because they are under the
thresholds, for example `AppModel`, `MonitorModel`, `RuleStore`, `DaemonRuntime`, `DeploymentController`,
`GeoDatabaseBuilder` and `CodeSignatureChecker`. They are split planned all the same, because the split follows the
responsibilities and not the line count.

Two area documents state different counts. `service.md` §3.2 gives `ConfigurationService` 20 stored properties and
`rule-status.md` (FR-02) gives 21. The code at `1464e3b` has 20 (`store`, `settingsStore`, `keyIdentifier`, `coordinator`,
`traffic`, `stateStore`, `changes`, `filterVerifier`, `serviceSettings`, `state`, `stateRevision`, `stateDirty`,
`configuration`, `revision`, `settingsData`, `settingsRevision`, `activeProfileID`, `keyRotationHandler`, `busy`,
`waiters`), so the service document is right. The `MonitorModel` finding says seven jobs and its map lists nine rows, and
`RuleStore` is "three jobs" in the finding and twelve rows in the map. These are different counting units, not a conflict.

## 4. Finding index

Every SRP ID in the area documents. The ID links to its area document.

| ID | Severity | Title | Pattern |
|---|---|---|---|
| [SRP-CORE-01](../areas/policy-core.md#srp-core-01-policyengine-holds-seven-reasons-to-change) | Medium | `PolicyEngine` holds seven reasons to change | S2 |
| [SRP-CORE-02](../areas/policy-core.md#srp-core-02-evaluate-combines-converts-overlays-matches-presentation-and-consumes-in-101-lines) | Medium | `evaluate` combines, converts, overlays, matches presentation and consumes in 101 lines | S6 |
| [SRP-CORE-03](../areas/policy-core.md#srp-core-03-policyengineinit-validates-a-policy-and-builds-the-indexes-in-79-lines) | Medium | `PolicyEngine.init` validates a policy and builds the indexes in 79 lines | S6 |
| [SRP-CORE-04](../areas/policy-core.md#srp-core-04-rule-is-three-kinds-of-rule-and-a-review-flag-in-one-24-property-struct) | Medium | `Rule` is three kinds of rule and a review flag in one 24-property struct | S2 |
| [SRP-CORE-05](../areas/policy-core.md#srp-core-05-the-importers-run-and-map-each-do-7-to-8-named-stages-in-one-function) | Medium | The importers' `run` and `map` each do 7 to 8 named stages in one function | S6 |
| [SRP-CORE-06](../areas/policy-core.md#srp-core-06-lsrulescli-is-a-command-line-program-inside-the-rule-library) | Medium | `LSRulesCLI` is a command-line program inside the rule library | S8 |
| [SRP-CORE-07](../areas/policy-core.md#srp-core-07-three-files-hold-several-concepts-under-a-name-that-fits-one) | Low | Three files hold several concepts under a name that fits one | S8 |
| [SRP-CORE-08](../areas/policy-core.md#srp-core-08-dnshostnamecacheobserveresponse-interprets-a-dns-answer-and-stores-it-in-one-actor-method) | Medium | `DNSHostnameCache.observeResponse` interprets a DNS answer and stores it in one actor method | S6 |
| [SRP-SVC-01](../areas/service.md#srp-svc-01-policycoordinator-is-admission-prompt-book-overlays-leases-liveness-and-policy-swap-in-one-actor) | Medium | `PolicyCoordinator` is admission, prompt book, overlays, leases, liveness and policy swap in one actor | S1 |
| [SRP-SVC-02](../areas/service.md#srp-svc-02-the-final-connection-verdict-is-assembled-in-four-places-with-four-different-subsets-of-the-rules) | High | The final connection verdict is assembled in four places with four different subsets of the rules | S4 |
| [SRP-SVC-03](../areas/service.md#srp-svc-03-configurationservice-holds-ten-jobs-and-the-authorization-matrix-behind-one-lock) | Medium | `ConfigurationService` holds ten jobs and the authorization matrix behind one lock | S1 |
| [SRP-SVC-04](../areas/service.md#srp-svc-04-agentendpoint-implements-41-rpcs-and-decides-authority-inside-them) | Medium | `AgentEndpoint` implements 41 RPCs and decides authority inside them | S2 |
| [SRP-SVC-05](../areas/service.md#srp-svc-05-providersession-mixes-flow-admission-report-accounting-and-dns-pass-through) | Medium | `ProviderSession` mixes flow admission, report accounting and DNS pass-through | S2 |
| [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers) | High | Who may call what is decided in four places, and the origin gate skips bare prompt answers | S4 |
| [SRP-SVC-07](../areas/service.md#srp-svc-07-the-administrator-default-is-fail-open) | High | The administrator default is fail-open | S4 |
| [SRP-SVC-08](../areas/service.md#srp-svc-08-six-files-hold-several-unrelated-concepts) | Medium | Six files hold several unrelated concepts | S8 |
| [SRP-SVC-09](../areas/service.md#srp-svc-09-trafficstatshub-also-aggregates-the-world-map-summary) | Low | `TrafficStatsHub` also aggregates the world-map summary | S2 |
| [SRP-PLAT-01](../areas/platform.md#srp-plat-01-filterdataprovider-mixes-the-ne-adapter-with-the-decision-table-timers-reconnect-and-fail-open-policy) | High | `FilterDataProvider` mixes the NE adapter with the decision table, timers, reconnect and fail-open policy | S2 |
| [SRP-PLAT-02](../areas/platform.md#srp-plat-02-xpcdnsobservationsink-is-six-xpc-clients-in-one-class) | Medium | `XPCDNSObservationSink` is six XPC clients in one class | S2 |
| [SRP-PLAT-03](../areas/platform.md#srp-plat-03-dnsproxycoreswift-holds-five-concepts) | Medium | `DNSProxyCore.swift` holds five concepts | S8 |
| [SRP-PLAT-04](../areas/platform.md#srp-plat-04-xpcdnsproxyproviderstart-builds-the-whole-graph-and-startproxy-runs-settings-retry) | Medium | `XPCDNSProxyProvider.start` builds the whole graph and `startProxy` runs settings retry | S2 |
| [SRP-PLAT-05](../areas/platform.md#srp-plat-05-dnsproxyproviderswift-holds-four-concepts) | Low | `DNSProxyProvider.swift` holds four concepts | S8 |
| [SRP-PLAT-06](../areas/platform.md#srp-plat-06-dnstelemetrycollector-records-aggregates-and-buffers-in-one-lock) | Low | `DNSTelemetryCollector` records, aggregates and buffers in one lock | S2 |
| [SRP-DMN-01](../areas/daemon.md#srp-dmn-01-daemonruntimeprepare-wires-the-host-and-also-validates-reads-files-and-decides-feature-defaults) | Medium | `DaemonRuntime.prepare` wires the host and also validates, reads files and decides feature defaults | S6 |
| [SRP-DMN-02](../areas/daemon.md#srp-dmn-02-daemonruntime-is-listener-host-history-checkpointer-and-shutdown-sequencer-with-28-stored-properties) | Medium | `DaemonRuntime` is listener host, history checkpointer and shutdown sequencer with 28 stored properties | S1 |
| [SRP-DMN-03](../areas/daemon.md#srp-dmn-03-several-files-declare-unrelated-types-and-ports-adapters-and-logic-share-files) | Low | Several files declare unrelated types, and ports, adapters and logic share files | S8 |
| [SRP-DMN-04](../areas/daemon.md#srp-dmn-04-daemonsettings-holds-schema-defaults-and-validation-policy-with-34-fields-and-a-34-parameter-initializer) | Medium | `DaemonSettings` holds schema, defaults and validation policy, with 34 fields and a 34-parameter initializer | S2 |
| [SRP-DMN-05](../areas/daemon.md#srp-dmn-05-subscriptionmanager-decides-the-subscription-phase-and-maps-wire-strings-by-hand) | Low | `SubscriptionManager` decides the subscription phase and maps wire strings by hand | S4 |
| [SRP-DMN-06](../areas/daemon.md#srp-dmn-06-mainswift-rewrites-the-settings-file-and-nothing-tests-it) | Medium | `main.swift` rewrites the settings file and nothing tests it | S6 |
| [SRP-IDN-01](../areas/identity.md#srp-idn-01-two-resolvers-decide-the-same-identity-facts-with-different-tables) | High | Two resolvers decide the same identity facts, with different tables | S4 |
| [SRP-IDN-02](../areas/identity.md#srp-idn-02-resolvetrustedaudittoken-mixes-lookup-validation-fallback-classification-and-prose) | Medium | `resolveTrustedAuditToken` mixes lookup, validation, fallback, classification and prose | S6 |
| [SRP-IDN-03](../areas/identity.md#srp-idn-03-codesignaturechecker-is-adapter-classifier-and-two-caches-in-one-class) | Medium | `CodeSignatureChecker` is adapter, classifier and two caches in one class | S2 |
| [SRP-IDN-04](../areas/identity.md#srp-idn-04-the-instance-id-is-a-string-whose-codec-lives-in-two-modules) | Medium | The instance ID is a string whose codec lives in two modules | S5 |
| [SRP-IDN-05](../areas/identity.md#srp-idn-05-flow-identity-carries-team-and-code-identifiers-without-the-signature-anchor) | Medium | Flow identity carries team and code identifiers without the signature anchor | S4 |
| [SRP-RES-01](../areas/resolver.md#srp-res-01-httpwireswift-holds-two-protocols-a-codec-and-shared-policy) | Medium | `HTTPWire.swift` holds two protocols, a codec and shared policy | S8 |
| [SRP-RES-02](../areas/resolver.md#srp-res-02-http2dohconnectionhandle-decodes-nine-frame-types-inline) | Medium | `HTTP2DoHConnection.handle` decodes nine frame types inline | S6 |
| [SRP-RES-03](../areas/resolver.md#srp-res-03-one-exactly-once-exchange-with-a-deadline-is-written-three-times) | Medium | One "exactly-once exchange with a deadline" is written three times | S5 |
| [SRP-RES-04](../areas/resolver.md#srp-res-04-modelswift-is-a-grab-bag) | Low | `Model.swift` is a grab bag | S8 |
| [SRP-RES-05](../areas/resolver.md#srp-res-05-httpstransportswift-holds-the-whole-urlsession-path-and-httpsbootstrapswift-holds-nwdohlink) | Low | `HTTPSTransport.swift` holds the whole URLSession path and `HTTPSBootstrap.swift` holds `NWDoHLink` | S8 |
| [SRP-MON-01](../areas/monitor.md#srp-mon-01-usertraffichistory-bundles-a-key-table-tier-buckets-ingestion-hiding-and-retention) | Medium | `UserTrafficHistory` bundles a key table, tier buckets, ingestion, hiding and retention | S2 |
| [SRP-MON-02](../areas/monitor.md#srp-mon-02-persistenttraffichistoryinit-runs-five-jobs-in-80-code-lines) | Medium | `PersistentTrafficHistory.init` runs five jobs in 80 code lines | S6 |
| [SRP-MON-03](../areas/monitor.md#srp-mon-03-applyevent-validates-decides-admission-evicts-and-credits) | Low | `applyEvent` validates, decides admission, evicts and credits | S6 |
| [SRP-MON-04](../areas/monitor.md#srp-mon-04-the-snapshot-format-is-defined-half-in-the-encoder-and-half-in-a-91-line-decoder) | Medium | The snapshot format is defined half in the encoder and half in a 91-line decoder | S5 |
| [SRP-MON-05](../areas/monitor.md#srp-mon-05-connectionhistorystoreswift-holds-state-types-tier-math-the-actor-and-73-lines-of-validation) | Low | `ConnectionHistoryStore.swift` holds state types, tier math, the actor and 73 lines of validation | S8 |
| [SRP-MON-06](../areas/monitor.md#srp-mon-06-atomic-file-replacement-exists-twice-and-the-copies-differ) | Medium | Atomic file replacement exists twice and the copies differ | S5 |
| [SRP-MON-07](../areas/monitor.md#srp-mon-07-two-history-stores-overlap-and-follow-different-rules) | Medium | Two history stores overlap and follow different rules | S4 |
| [SRP-MON-08](../areas/monitor.md#srp-mon-08-the-query-surface-is-written-twice) | Low | The query surface is written twice | S5 |
| [SRP-GEO-01](../areas/geo.md#srp-geo-01-geodatabasebuilder-holds-a-db-ip-csv-parser-place-tables-and-the-ocgeo-writer) | Medium | `GeoDatabaseBuilder` holds a DB-IP CSV parser, place tables and the `.ocgeo` writer | S2 |
| [SRP-GEO-02](../areas/geo.md#srp-geo-02-the-file-header-is-read-in-one-file-and-written-in-another) | Medium | The file header is read in one file and written in another | S5 |
| [SRP-GEO-03](../areas/geo.md#srp-geo-03-gzipstreamdecoderprocess-mixes-the-state-machine-and-the-inflate-loop) | Low | `GzipStreamDecoder.process` mixes the state machine and the inflate loop | S6 |
| [SRP-GEO-04](../areas/geo.md#srp-geo-04-geodatabasestoreopencurrent-decides-which-file-to-use-and-also-installs-the-seed) | Medium | `GeoDatabaseStore.openCurrent` decides which file to use and also installs the seed | S6 |
| [SRP-GEO-05](../areas/geo.md#srp-geo-05-file-and-type-names-do-not-match) | Low | File and type names do not match | S8 |
| [SRP-GEO-06](../areas/geo.md#srp-geo-06-the-state-file-is-encoded-and-written-three-times) | Low | The state file is encoded and written three times | S5 |
| [SRP-SUB-01](../areas/subscriptions.md#srp-sub-01-subscriptionupdaterupdate-decides-state-transitions-and-also-performs-the-io-sequence) | Medium | `SubscriptionUpdater.update` decides state transitions and also performs the I/O sequence | S6 |
| [SRP-SUB-02](../areas/subscriptions.md#srp-sub-02-listsswift-holds-five-unrelated-concepts) | Medium | `Lists.swift` holds five unrelated concepts | S8 |
| [SRP-SUB-03](../areas/subscriptions.md#srp-sub-03-subscriptionupdater-persists-success-before-the-caller-has-applied-the-rules) | Medium | `SubscriptionUpdater` persists "success" before the caller has applied the rules | S6 |
| [SRP-UPD-01](../areas/updater.md#srp-upd-01-the-may-this-bundle-replace-the-running-app-decision-is-spread-over-four-places-and-rollback-skips-it) | High | The "may this bundle replace the running app" decision is spread over four places, and rollback skips it | S4 |
| [SRP-UPD-02](../areas/updater.md#srp-upd-02-updatepreferences-mixes-user-settings-with-replay-protection-state-and-two-owners-write-the-file) | Medium | `UpdatePreferences` mixes user settings with replay-protection state, and two owners write the file | S5 |
| [SRP-UPD-03](../areas/updater.md#srp-upd-03-three-files-hold-a-second-unrelated-concept) | Low | Three files hold a second, unrelated concept | S8 |
| [SRP-MDL-01](../areas/app-models.md#srp-mdl-01-appmodel-is-the-application-wide-aggregate-and-the-only-wiring-site) | High | `AppModel` is the application-wide aggregate and the only wiring site | S1 |
| [SRP-MDL-02](../areas/app-models.md#srp-mdl-02-monitormodel-carries-seven-jobs-and-two-data-sources) | High | `MonitorModel` carries seven jobs and two data sources | S1 |
| [SRP-MDL-03](../areas/app-models.md#srp-mdl-03-rulestore-is-a-repository-a-service-mirror-and-the-settings-holder-in-one-type) | High | `RuleStore` is a repository, a service mirror and the settings holder in one type | S1 |
| [SRP-MDL-04](../areas/app-models.md#srp-mdl-04-alertcoordinator-joins-queue-countdown-answering-identity-and-cancel) | Medium | `AlertCoordinator` joins queue, countdown, answering, identity and cancel | S1 |
| [SRP-MDL-05](../areas/app-models.md#srp-mdl-05-rules-that-policycore-the-service-or-the-resolver-own-are-re-implemented-in-the-app) | High | Rules that PolicyCore, the service or the resolver own are re-implemented in the app | S4 |
| [SRP-MDL-06](../areas/app-models.md#srp-mdl-06-serviceconnection-mixes-configuration-pin-building-and-a-supervised-polling-loop) | Medium | `ServiceConnection` mixes configuration, pin building and a supervised polling loop | S7 |
| [SRP-MDL-07](../areas/app-models.md#srp-mdl-07-several-files-hold-unrelated-concepts) | Low | Several files hold unrelated concepts | S8 |
| [SRP-ACT-01](../areas/app-views-activity.md#srp-act-01-monitorwindowview-owns-list-state-chart-maths-three-inspectors-the-log-and-a-first-open-policy) | Medium | `MonitorWindowView` owns list state, chart maths, three inspectors, the log and a first-open policy | S3 |
| [SRP-ACT-02](../areas/app-views-activity.md#srp-act-02-monitorviewswift-is-not-one-concept-14-types-an-icon-cache-and-a-demo-seeder) | Medium | `MonitorView.swift` is not one concept: 14 types, an icon cache and a demo seeder | S8 |
| [SRP-ACT-03](../areas/app-views-activity.md#srp-act-03-geomapviewswift-mixes-data-tables-geometry-a-platform-search-and-the-view) | Medium | `GeoMapView.swift` mixes data tables, geometry, a platform search and the view | S8 |
| [SRP-ACT-04](../areas/app-views-activity.md#srp-act-04-menubarcontent-is-one-317-line-type-for-six-panel-sections) | Low | `MenuBarContent` is one 317-line type for six panel sections | S3 |
| [SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle) | High | Views run application startup and window lifecycle | S3 |
| [SRP-ACT-06](../areas/app-views-activity.md#srp-act-06-destinationsview-owns-filtering-status-scheduling-export-and-action-composition) | Medium | `DestinationsView` owns filtering, status scheduling, export and action composition | S3 |
| [SRP-ACT-07](../areas/app-views-activity.md#srp-act-07-alertcardview-re-derives-what-an-automatic-answer-will-be) | Medium | `AlertCardView` re-derives what an automatic answer will be | S4 |
| [SRP-ACT-08](../areas/app-views-activity.md#srp-act-08-dnsdashboardview-builds-and-stores-an-allow-rule) | Low | `DNSDashboardView` builds and stores an allow rule | S3 |
| [SRP-ACT-09](../areas/app-views-activity.md#srp-act-09-the-monitors-centre-pane-is-two-booleans-with-four-writers) | Medium | The monitor's centre pane is two booleans with four writers | S7 |
| [SRP-CFG-01](../areas/app-views-configuration.md#srp-cfg-01-settingsviewswift-holds-a-window-its-row-components-text-tables-and-a-rules-feature) | Medium | `SettingsView.swift` holds a window, its row components, text tables and a rules feature | S8 |
| [SRP-CFG-02](../areas/app-views-configuration.md#srp-cfg-02-installedappssheet-scans-disks-reads-signatures-decides-who-is-trusted-and-writes-allow-rules) | Medium | `InstalledAppsSheet` scans disks, reads signatures, decides who is trusted and writes allow rules | S3 |
| [SRP-CFG-03](../areas/app-views-configuration.md#srp-cfg-03-blocklist-add-and-update-are-orchestrated-twice-inside-views-including-the-download) | Medium | Blocklist add and update are orchestrated twice inside views, including the download | S3 |
| [SRP-CFG-04](../areas/app-views-configuration.md#srp-cfg-04-views-read-and-write-the-rule-and-backup-file-formats-and-run-the-file-panels) | Medium | Views read and write the rule and backup file formats and run the file panels | S5 |
| [SRP-CFG-05](../areas/app-views-configuration.md#srp-cfg-05-the-rules-list-adds-a-second-query-stage-and-rule-classification-inside-the-view) | Medium | The rules list adds a second query stage and rule classification inside the view | S3 |
| [SRP-CFG-06](../areas/app-views-configuration.md#srp-cfg-06-views-re-derive-rule-status-that-the-store-already-decides) | Medium | Views re-derive rule status that the store already decides | S4 |
| [SRP-CFG-07](../areas/app-views-configuration.md#srp-cfg-07-five-files-are-named-for-a-bucket-instead-of-a-concept) | Low | Five files are named for a bucket instead of a concept | S8 |
| [SRP-CFG-08](../areas/app-views-configuration.md#srp-cfg-08-mainwindowview-owns-routing-across-three-vocabularies-and-splits-one-fact-in-two-states) | Medium | `MainWindowView` owns routing across three vocabularies and splits one fact in two states | S7 |
| [SRP-CFG-09](../areas/app-views-configuration.md#srp-cfg-09-22-call-sites-remember-a-follow-up-simulationrefresh-and-about-ten-omit-it) | Medium | 22 call sites remember a follow-up `simulation.refresh()` and about ten omit it | S7 |
| [SRP-CLI-01](../areas/cli.md#srp-cli-01-modelcommands-owns-a-persisted-format-format-detection-and-the-restore-decisions-as-well-as-two-commands) | Medium | `ModelCommands` owns a persisted format, format detection and the restore decisions as well as two commands | S5 |
| [SRP-CLI-02](../areas/cli.md#srp-cli-02-modelcommandsrestore-decides-the-settings-merge-inline-and-the-logic-is-untestable-without-a-service) | Medium | `ModelCommands.restore` decides the settings merge inline and the logic is untestable without a service | S6 |
| [SRP-CLI-03](../areas/cli.md#srp-cli-03-logcommandslogtraffic-is-three-commands-in-one-function) | Medium | `LogCommands.logTraffic` is three commands in one function | S6 |
| [SRP-CLI-04](../areas/cli.md#srp-cli-04-managementcommandsrulegroup-lists-plans-and-applies-and-repeats-the-apply-tail) | Medium | `ManagementCommands.ruleGroup` lists, plans and applies, and repeats the apply tail | S6 |
| [SRP-CLI-05](../areas/cli.md#srp-cli-05-restrictions-re-derives-the-services-authorization-decision-on-the-client) | Medium | `restrictions` re-derives the service's authorization decision on the client | S4 |
| [SRP-CLI-06](../areas/cli.md#srp-cli-06-cliexecute-resolves-the-connection-and-checks-the-user-inside-the-dispatcher) | Low | `CLI.execute` resolves the connection and checks the user inside the dispatcher | S6 |
| [SRP-CLI-07](../areas/cli.md#srp-cli-07-bucket-names-and-a-seven-type-file) | Low | Bucket names and a seven-type file | S8 |
| [SRP-DEP-01](../areas/deployment.md#srp-dep-01-generatepy-does-seven-jobs-in-one-golfed-file) | High | `generate.py` does seven jobs in one golfed file | S2 |
| [SRP-DEP-02](../areas/deployment.md#srp-dep-02-verifypy-is-one-flat-script-that-grows-by-feature) | Medium | `verify.py` is one flat script that grows by feature | S2 |
| [SRP-DEP-03](../areas/deployment.md#srp-dep-03-deploymentcontroller-manages-four-components-with-19-stored-properties) | Medium | `DeploymentController` manages four components with 19 stored properties | S1 |
| [SRP-DEP-04](../areas/deployment.md#srp-dep-04-deploymentactivatoractivate-mixes-conversion-publication-activation-and-waiting) | Low | `DeploymentActivator.activate` mixes conversion, publication, activation and waiting | S6 |

## 5. Rewrite rules

1. **Split by responsibility, never by size.** A size over the thresholds of [size-review.md](../size-review.md) opens a
   review, and the verdict (`split planned` or `one concept`) is recorded there. A type under the thresholds still splits
   when its parts change for different reasons (`RuleStore`, `GeoDatabaseBuilder`, `Lists.swift`).
   Serves FR-11, FR-41. Answers S2, S8.
   Enforced by: `deployment/size-report.py` for the recorded verdicts, review for the responsibility test.

2. **No type owns state for more than one feature.** `AppModel`, `RuleStore`, `MonitorModel`, `AlertCoordinator`,
   `ConfigurationService`, `DaemonRuntime` and `DeploymentController` each split along their section 3 map. A type with
   more than 15 stored properties carries a recorded exception with its reason (the lock facade of
   `ConfigurationService` and the persisted document `DaemonSettings` are the candidates).
   Serves FR-01, FR-02. Answers S1, S2.
   Enforced by: a stored-property count check in the planned `deployment/check.py`, against exception rows in `docs/standards/size-review.md`.

3. **One composition root per process, and nothing else builds the graph.** The app's launch builds the models and
   starts the service connection, the ticker and the shortcuts through one `AppLifecycle`. A view never starts the app,
   and no `.onAppear` holds start-up statements. `DaemonRuntime.prepare` is the daemon's root and
   `XPCDNSProxyProvider.start` the extension's, and each only wires.
   Serves FR-01, FR-08, FR-30. Answers S1, S3, S6.
   Enforced by: a launch characterization test (menu bar item hidden, main window closed, an alert still arrives), and a lint rule in the planned `deployment/check.py` (no service start inside a `View`).

4. **Make each security decision once.** The connection verdict is one pure `ConnectionDecisionPipeline`. Caller authority
   is one `RequestAuthority` table. Identity facts come from one inspector. Update admission is one `UpdateAdmission`
   that both `stage` and rollback call. The app and the CLI call these owners for local network, rule activity and the
   authorization report. A caller applies the result and never adds a condition.
   Serves FR-03, FR-04, FR-10. Answers S4.
   Enforced by: a characterization suite per owner, written before the move (the four-site table of [SRP-SVC-02](../areas/service.md#srp-svc-02-the-final-connection-verdict-is-assembled-in-four-places-with-four-different-subsets-of-the-rules), the RPC authority matrix, the two identity status tables, the three downgrade sites of `UpdateController`), then table tests on the owner.

5. **The fail mode of a decision point is a named policy value.** The administrator default is required or derived from
   the console owner or the `admin` group, never "any pinned agent". The internal caller is an explicit authority and not
   `nil`, and the seven public service methods stop defaulting `as actor:` to `nil`. The change alters installed
   behaviour and needs the owner's decision ([SRP-SVC-07](../areas/service.md#srp-svc-07-the-administrator-default-is-fail-open)).
   Serves FR-04, FR-30. Answers S4.
   Enforced by: a `DaemonSettings` validation test that refuses a missing writer list, and the compiler once `as actor:` has no default.

6. **Decide, then do.** A function either decides (pure, inputs and `now` in, a value or plan out) or performs I/O and
   sequencing. Named stages carry the decisions: `PolicyValidator`, `RestorePlan`, `ConnectionOptions.resolve`,
   `recoveryPlan`, `OpenPlan`, the pure transitions on `SubscriptionState`. An initializer performs a plan and never
   decides inside the I/O.
   Serves FR-03, FR-41. Answers S6.
   Enforced by: table tests on each pure function, and `deployment/size-report.py` for functions over 40 lines.

7. **An adapter converts and calls.** NetworkExtension, Endpoint Security, XPC, Security, MapKit and AppKit adapters hold
   no decision table, timer policy or aggregation. `FlowDecisionTable`, `BridgeConnection`, `DNSMetricsAggregator` and
   `DNSProxyComposition` own them behind a port that their consumer declares.
   Serves FR-02, FR-03, FR-32. Answers S2, S6.
   Enforced by: unit tests that run `FlowDecisionTable` and the aggregator without NetworkExtension, and the package boundary that keeps NetworkExtension out of the pure target.

8. **A view renders state and forwards intents.** A file that declares a `View` references no `FileManager`,
   `NSSavePanel`, `NSWorkspace`, `MKLocalSearch`, list fetcher, signature reader or `Task.sleep`. Screen models own
   filtering, scheduling, export and action composition (`DestinationsScreenModel`, `RuleListQuery`,
   `InstalledAppAllowPlan`, `BlocklistRefresher`).
   Serves FR-08, FR-02, FR-37. Answers S3.
   Enforced by: a lint rule in the planned `deployment/check.py` (a grep over files that declare a `View`).

9. **A flow with more than two states is an enum in a model, changed through intents.** `MonitorCentre`,
   `MainNavigation.Destination`, `ServiceLinkState`, `HostPhase`, the `RuleStore` mode and `BridgeConnection` replace
   Boolean groups. A getter never resolves an invalid combination.
   Serves FR-05, FR-14. Answers S7, S1, S2.
   Enforced by: the compiler (no `default:` over an app enum once it exists) and review, because nothing automatic detects a Boolean group.

10. **No follow-up call keeps derived state right.** `simulation.refresh()` leaves every view. The store publishes a change
    signal and `Simulation` observes it. A mutation and its follow-up are one method.
    Serves FR-06, FR-07. Answers S7.
    Enforced by: a lint rule in the planned `deployment/check.py` (no `simulation.refresh()` in a file that declares a `View`), and a test that every rule mutation reaches the simulation.

11. **One author per persisted format.** The encoder and the decoder sit side by side, a value type owns the layout, and a
    golden test freezes the bytes: `ModelFile`, the rules export, `GeoHeader`, each snapshot section, the journal frame,
    `ProcessInstanceID`, and `FeedTrustState` apart from `UpdatePreferences`.
    Serves FR-23, FR-40. Answers S5.
    Enforced by: one golden test per format (model file, `.lsrules` export, `.ocgeo` header, traffic snapshot, instance ID, daemon settings).

12. **One copy of each mechanism, and one owner of each fact.** Atomic replace (`AtomicFile.replace`), the exactly-once
    exchange with a deadline, the state-file writer and the query surface each exist once. Before any code moves, the two
    history stores name an owner for each fact ([SRP-MON-07](../areas/monitor.md#srp-mon-07-two-history-stores-overlap-and-follow-different-rules)).
    Serves FR-04, FR-32, FR-39. Answers S4, S5.
    Enforced by: a contract test run against every user of the shared primitive, and review for the owner decision.

13. **One concept per file, named after its primary type.** Bucket names (`Sections.swift`, `Services.swift`,
    `Model.swift`, `Lists.swift`, `OtherCommands.swift`) do not exist. A port gets its own file with the `AgentClient`
    conformance beside it. A program such as `LSRulesCLI` is an executable target and not part of a library.
    Serves FR-11. Answers S8.
    Enforced by: a lint rule in the planned `deployment/check.py` (the file name matches a type declared in it, and several top-level types need a recorded reason), and `deployment/size-report.py` for the thresholds.

14. **A split creates ports owned by the consumer.** Each collaborator taken out of a bundle is used through a protocol
    declared next to its consumer. The XPC wire contract moves to its own target so that no client links the server
    library to reach message types ([DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library)).
    Serves FR-32, FR-34. Answers S1, S2.
    Enforced by: the package boundary (the compiler).

15. **No default argument builds I/O.** `AppModel.init` stops building `SystemNotifier`, `CarbonHotKeys`,
    `SystemAdminAuthorizer` and the backup vault from defaults, and the service's eight I/O-building default arguments move to
    the root of their process.
    Serves FR-30. Answers S1, S3.
    Enforced by: a lint rule in the planned `deployment/check.py` (a default argument that constructs a type from the adapter list).

16. **Pin behaviour before moving it.** No split of `PolicyEngine`, `ConfigurationService`, `PolicyCoordinator`,
    `AgentEndpoint`, `DaemonRuntime` or `FilterDataProvider` moves code before a characterization test pins the current
    behaviour at the public seam. The existing suites stay green at every step.
    Serves FR-03, FR-49. Answers S1, S2, S6.
    Enforced by: `ParityTests` for the policy engine, `RealServiceTests` and the real-XPC service suites for the service, `HostIntegrationTests` for the daemon, run by the planned CI.

17. **Keep one concept whole.** A state machine, a reader of one format or an aggregate with one invariant stays whole and
    gets a `one concept` row: `XPCDecisionBridge`, `HTTP2DoHConnection`, `UpdateController`, `LSBackupReader`, and the
    ingestion, `hide` and ledger of `UserTrafficHistory`. Cohesion over fragmentation: no `step1()` and no `Part1`.
    Serves FR-11, FR-41. Answers S2, S6.
    Enforced by: `deployment/size-report.py` (the `one concept` rows) and review.
