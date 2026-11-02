# Open/closed

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

**What the principle means for this firewall.** Adding the next endpoint kind, blocklist format, CLI command, sidebar
section, enforced setting, XPC call or optional daemon service should mean adding one value or one table row in the
module that owns it, and the compiler should name every place that must react. Code that already decides (the rule
engine, the verdict path, the daemon's lifecycle, update admission) should not be edited to make room. Today the same
vocabularies are written several times, and many of the places a new case needs sit behind a `default:`, a ternary or a
hand-kept list that the compiler cannot see through. For a firewall this is more than edit cost. A forgotten place means
a new endpoint kind that validates nothing, a setting that saves but does not apply, an XPC call without a caller check,
or a daemon service that is never stopped.

This document merges the Open/closed findings of 14 of the 16 area documents, 34 in all. `identity.md` has none (its
verdict is Good) and `cross-cutting.md` says "Not assessed here", so neither has a row. It adds no finding of its own.
Every finding ID links to the area document that states it. Section 3 counts the places for seven kinds of change by
reading the code at `1464e3b`. It cites a few findings of other principles (for example SRP-SVC-06) and links them to
their own area documents. They are not grouped here.

## 1. Verdict by area

| Area | Verdict | Worst offender | One-line reason |
|---|---|---|---|
| [Rule engine: `PolicyCore`](../areas/policy-core.md) | Weak | 14 `default:` arms over app-owned types hide new cases ([OCP-CORE-01](../areas/policy-core.md#ocp-core-01-14-default-branches-over-app-owned-types-hide-new-cases)) | The endpoint vocabulary is declared four times and switched at 14 sites ([OCP-CORE-02](../areas/policy-core.md#ocp-core-02-the-endpoint-vocabulary-is-declared-four-times-and-switched-at-14-sites-in-9-files)), and lifetime semantics are written four times, but the lifetime switches themselves are exhaustive. |
| [Policy service](../areas/service.md) | Mixed | A new RPC edits four places and the caller check is a fifth that nothing enforces ([OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell)) | Two `default:` arms hide new identity and DNS outcome cases ([OCP-SVC-02](../areas/service.md#ocp-svc-02-two-default-branches-over-app-enums-hide-new-cases)), but the configuration switches have none and the wire enums are closed. |
| [Network filter, DNS proxy, Endpoint Security](../areas/platform.md) | Mixed | Each setting key is written in three places ([OCP-PLAT-02](../areas/platform.md#ocp-plat-02-each-setting-key-is-written-in-three-places)) | Ports owned by the consumer are real extension points, but two `default:` arms hide new cases ([OCP-PLAT-01](../areas/platform.md#ocp-plat-01-two-default-branches-over-app-enums-hide-new-cases)). |
| [Root daemon](../areas/daemon.md) | Mixed | Each optional host service is hand-wired into `prepare`, `start()` and `completeShutdown()` ([OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand)) | Time, network and fetch seams are injectable, but the next service is a hand edit and the stop order is a comment. |
| [DNS resolver](../areas/resolver.md) | Weak | A new transport protocol touches 20 protocol checks in 3 files ([OCP-RES-01](../areas/resolver.md#ocp-res-01-a-new-transport-protocol-touches-20-protocol-checks-in-3-files)) | `ResolverEndpoint` and `NetworkExchange` compare `ResolverProtocol` with `if`, so most sites are not exhaustive. |
| [Connection history and traffic statistics](../areas/monitor.md) | Mixed | `default:` over `CounterKind` at three sites ([OCP-MON-01](../areas/monitor.md#ocp-mon-01-default-over-counterkind-at-three-sites)) | A seventh counter kind would get the "(other)" table, and the journal tag scheme is a bit layout kept in two branches ([OCP-MON-02](../areas/monitor.md#ocp-mon-02-journal-operations-are-added-in-four-places)). |
| [Location database](../areas/geo.md) | Good | The metadata and state JSON shapes are unversioned ([OCP-GEO-01](../areas/geo.md#ocp-geo-01-the-metadata-and-state-json-shapes-are-unversioned-parts-of-persisted-data)) | A strict versioned format with one reader and a small port owned by the package. Only the JSON metadata cannot gain a field. |
| [Blocklist and rule-group subscriptions](../areas/subscriptions.md) | Mixed | A new list format needs edits in five places ([OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places)) | The `ContentFormat` switch has no `default:`, but `parseCounts` is a stringly vocabulary ([OCP-SUB-02](../areas/subscriptions.md#ocp-sub-02-parsecounts-is-an-unregistered-stringly-vocabulary)). |
| [App updates](../areas/updater.md) | Good | The channel rule is a boolean expression inside `select` ([OCP-UPD-01](../areas/updater.md#ocp-upd-01-the-channel-rule-is-a-boolean-expression-inside-select)) | Small closed enums, one verifier protocol and one file-operations protocol. One Low finding. |
| [App models](../areas/app-models.md) | Mixed | Every new setting edits four places and several tables are declared twice ([OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice)) | `MaintenanceKind`, `WidgetKind` and `DeepLinkAction` are closed enums with tables, but settings sections decode by hand and intervals are declared twice. |
| [App views: activity](../areas/app-views-activity.md) | Mixed | One `default:` over a status kind and an all-cases list that omits new `DestinationKind` cases ([OCP-ACT-02](../areas/app-views-activity.md#ocp-act-02-one-default-over-an-app-enum-and-one-hand-written-all-cases-list)) | Presentation tables for `Action`, `DestinationKind` and `LifetimeKind` are exhaustive, but mode styling is a ternary chain ([OCP-ACT-01](../areas/app-views-activity.md#ocp-act-01-mode-styling-is-a-ternary-chain-over-an-app-enum)) and the alert shortcuts are nine buttons ([OCP-ACT-03](../areas/app-views-activity.md#ocp-act-03-the-alerts-shortcuts-are-nine-hand-written-buttons-not-a-table)). |
| [App views: configuration](../areas/app-views-configuration.md) | Mixed | 11 `default:` arms over `RuleSidebarItem`, `MainSelection` and `DestinationKind` ([OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases)) | Ten settings panes are hand-written rows ([OCP-CFG-01](../areas/app-views-configuration.md#ocp-cfg-01-settings-panes-are-hand-written-rows-and-the-pane-list-exists-three-times)) and the tour is an `Int` index, but `RuleQuery`, `RuleDraft` and the backup `page` enum are model-owned and extensible. |
| [Command line tool](../areas/cli.md) | Good | Formats, modes, dimensions and outcomes are raw strings inside commands ([OCP-CLI-01](../areas/cli.md#ocp-cli-01-formats-modes-dimensions-and-outcomes-are-raw-strings-compared-inside-commands)) | `CLI.commands` is a table and the help derives from the specs, so a new command is one spec, one function and one row ([OCP-CLI-02](../areas/cli.md#ocp-cli-02-adding-a-command-touches-three-places-and-a-hard-coded-test-count)). |
| [Deployment scripts](../areas/deployment.md) | Weak | Sources are listed file by file, so a new file silently misses a target ([OCP-DEP-02](../areas/deployment.md#ocp-dep-02-sources-are-listed-file-by-file-so-a-new-file-silently-misses-a-target)) | A new module is edited into six lists in `generate.py` and a regex in `verify.py` ([OCP-DEP-01](../areas/deployment.md#ocp-dep-01-a-new-module-or-target-is-edited-into-six-lists-in-generatepy-and-a-regex-in-verifypy)), and `generate.py` restates dependency edges that every `Package.swift` already declares. |

**Overall: Mixed.** The 34 findings are 0 High, 16 Medium and 18 Low. Three areas are Weak (`PolicyCore`, the resolver
and the deployment generator), eight are Mixed and three are Good. Severity per finding is moderate because most
describe an edit rather than a live defect, and no area has more than five findings. The cost is spread, not
concentrated: every module that has a closed vocabulary also has a hand-kept copy of it. The two Weak areas that
decide traffic (`PolicyCore` and the resolver) are where a missed place changes what a rule matches or which protocol
runs.

## 2. Systemic patterns

Five patterns cover all 34 findings. Each finding is listed once, under its main pattern. O6 lists the extension points
that already work. The area documents separate boundary defaults (an unknown raw value at a decoder, which FR-13
allows) from defaults over app-owned enums. Only the second kind is a finding here.

### O1. One vocabulary is declared and switched in many places

A closed set of values (endpoint kinds, lifetimes, operation modes, resolver protocols, journal operations, setting
keys) is declared more than once or switched on at many sites. The cases and their facts are restated at each site, so
a new member is a hunt.

- The endpoint vocabulary is `DestinationKind` ([`Model.swift:7`](../../../policy-core/Sources/PolicyCore/Model.swift#L7)), `LSRulesRemote` ([`LSRulesDocument.swift:91`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L91)), `LSBackupRemote`
  ([`LSBackupDocument.swift:44`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L44)) and the recovered raw kinds ([`PolicyEngine.swift:490-502`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L490)). It is switched at 14 sites in 9 files.
- Four exhaustive switches decide when a lifetime applies ([`PolicyEngine.swift:549-559`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L549), [`PolicyEngine.swift:161-179`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L161), [`DNSBlockMatcher.swift:118-132`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L118),
  [`DNSBlockMatcher.swift:135-144`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L135)) and give three different answers for a missing token. The token-bound list is typed again at
  [`PolicyEngine.swift:98`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L98), [`PolicyEngine.swift:169`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L169), [`ConfigurationService.swift:397`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L397) and [`RuleEditorView.swift:124`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L124), although `LifetimeKind.requiresToken`
  ([`LifetimeOptions.swift:55`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift#L55)) exists.
- `ResolverProtocol` is compared on 20 lines in 3 files ([`NetworkTransport.swift:18-32`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L18), [`NetworkTransport.swift:49-69`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L49), [`HTTPSTransport.swift:46`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L46)).
- `[OperationMode.interactive, .silentAllow, .silentDeny]` is spelled in five pickers ([`SettingsView.swift:157`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L157), [`Sections.swift:25`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L25)) and
  three kind colours at 14 sites. The DNS proxy settings keys are listed, written and read in three places
  ([`DNSProxySettings.swift:59-63`](../../../filter-platform/DNSProxySettings.swift#L59), [`DNSProxySettings.swift:73-109`](../../../filter-platform/DNSProxySettings.swift#L73), [`DNSProxySettings.swift:133-212`](../../../filter-platform/DNSProxySettings.swift#L133)).

Findings: [OCP-CORE-02](../areas/policy-core.md#ocp-core-02-the-endpoint-vocabulary-is-declared-four-times-and-switched-at-14-sites-in-9-files), [OCP-CORE-03](../areas/policy-core.md#ocp-core-03-lifetime-semantics-are-written-four-times-and-the-token-bound-list-five-times), [OCP-RES-01](../areas/resolver.md#ocp-res-01-a-new-transport-protocol-touches-20-protocol-checks-in-3-files), [OCP-CFG-03](../areas/app-views-configuration.md#ocp-cfg-03-the-same-value-lists-and-kind-colours-are-repeated), [OCP-PLAT-02](../areas/platform.md#ocp-plat-02-each-setting-key-is-written-in-three-places), [OCP-MON-02](../areas/monitor.md#ocp-mon-02-journal-operations-are-added-in-four-places).

**Why it matters for a firewall.** The engine decides every connection. A new endpoint kind passes validation
unchecked ([`PolicyEngine.swift:85`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L85)) and a new transport is exported with no protocol ([`LSRulesExporter.swift:169`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L169)), so a rule can match or export
wider than its author meant. The lifetime copies already disagree about a missing token, which decides whether a
temporary allow rule stays in force. The DNS proxy keys are a contract between the app, the service and a system
extension, and a typo in one of the three places fails silently or at start. The journal tag scheme
([`Snapshot.swift:4-56`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L4), [`UserTrafficHistory.swift:213-224`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L213), [`TrafficHistory.swift:57-68`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L57)) is a bit layout kept in prose and in two branches.

### O2. Extension slots are hand-written lists, not tables

A feature is added by editing several lists that live in different files, and nothing links them. Some of these are
already tables (the CLI), but the table is not the only place.

- A CLI command needs a spec, a function and a row in [`CLI.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11), and a test counts the rows
  ([`ParsingTests.swift:49-61`](../../../cli/Tests/OpenConnectionCLITests/ParsingTests.swift#L49)).
- Each optional daemon service is named in `prepare`, `start()` and `completeShutdown()` ([`DaemonRuntime.swift:182-218`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L182),
  [`DaemonRuntime.swift:271-273`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L271), [`DaemonRuntime.swift:312-315`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L312)). The stop order is only a comment.
- A new module is edited into six lists in [`generate.py:69-84`](../../../deployment/generate.py#L69), [`generate.py:101-104`](../../../deployment/generate.py#L101), [`generate.py:119`](../../../deployment/generate.py#L119), [`generate.py:148-149`](../../../deployment/generate.py#L148) and
  a regex in [`verify.py:48`](../../../deployment/verify.py#L48). The filter extension lists ten files from `filter-platform/` one by one ([`generate.py:61`](../../../deployment/generate.py#L61),
  [`generate.py:62`](../../../deployment/generate.py#L62), [`generate.py:118`](../../../deployment/generate.py#L118)).
- A new RPC edits `AgentRPC` and its endpoint ([`AgentIPC.swift:61-160`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L61), [`AgentIPC.swift:228-509`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L228)). A new enforced setting edits
  [`ServiceSettings.swift:35-83`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L35), [`TrafficControls.swift:17`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L17) and [`ConfigurationService.swift:278-291`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L278).
- A new list format edits five places in the subscriptions package and the app ([`Content.swift:4`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L4), [`Updater.swift:126-157`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L126),
  [`Subscriptions.swift:23-26`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L23)). A new setting edits four places in the app's models, and the settings window lists its panes
  by hand ([`SettingsView.swift:11-24`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L11), [`SettingsView.swift:35`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L35)). The alert's nine shortcuts are nine `Button("")` lines
  ([`AlertViews.swift:236-249`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L236)).

Findings: [OCP-CLI-02](../areas/cli.md#ocp-cli-02-adding-a-command-touches-three-places-and-a-hard-coded-test-count), [OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand), [OCP-DEP-01](../areas/deployment.md#ocp-dep-01-a-new-module-or-target-is-edited-into-six-lists-in-generatepy-and-a-regex-in-verifypy), [OCP-DEP-02](../areas/deployment.md#ocp-dep-02-sources-are-listed-file-by-file-so-a-new-file-silently-misses-a-target), [OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places), [OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell),
[OCP-SVC-03](../areas/service.md#ocp-svc-03-each-new-enforced-setting-is-a-hand-written-diff-in-four-places), [OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice), [OCP-CFG-01](../areas/app-views-configuration.md#ocp-cfg-01-settings-panes-are-hand-written-rows-and-the-pane-list-exists-three-times), [OCP-ACT-03](../areas/app-views-activity.md#ocp-act-03-the-alerts-shortcuts-are-nine-hand-written-buttons-not-a-table).

**Why it matters for a firewall.** The forgotten place is often the one that protects. Caller authority is the fifth
edit of an RPC and nothing fails if it is missing ([OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell), [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers)). A setting that is not compared in
`updateSettings` saves but does not apply until a restart ([OCP-SVC-03](../areas/service.md#ocp-svc-03-each-new-enforced-setting-is-a-hand-written-diff-in-four-places)). A host service left out of
`completeShutdown` is never stopped ([OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand)). A new file under `filter-platform/` compiles in the package and is absent
from the extension until two strings are edited ([OCP-DEP-02](../areas/deployment.md#ocp-dep-02-sources-are-listed-file-by-file-so-a-new-file-silently-misses-a-target)).

### O3. Defaults and ternaries over app enums let a new case pass

A switch over an enum the app owns ends in `default:`, or a ternary or boolean expression picks by one or two cases.
A new case then takes the fallback branch without a compile error.

- `default: break` at [`PolicyEngine.swift:85`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L85) means a new destination kind passes validation unchecked. `default: break` at
  [`LSRulesExporter.swift:169`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L169) writes a new transport with no protocol. Together with 12 other arms that makes 14 over app-owned
  types in `PolicyCore`.
- `default: false` at [`ApplicationIdentityGuard.swift:197-202`](../../../policy-service/Sources/PolicyService/ApplicationIdentityGuard.swift#L197) makes a new `IdentityIssue` "not suspicious". `default: true` at
  [`DNSTelemetry.swift:133-135`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L133) makes a new `DNSLogOutcome` an error. [`DNSProxyTelemetry.swift:249-253`](../../../filter-platform/DNSProxyTelemetry.swift#L249) counts a new outcome as a resolver success.
- Eight `default:` arms over `RuleSidebarItem` starting at [`RulesView.swift:197`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L197) give a read-only list a "New Rule" button. The
  `MainSelection` arms are at [`MainWindowView.swift:75`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L75) and [`MainWindowView.swift:147`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L147). [`MenuBarView.swift:135-136`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L135) is a ternary chain over
  `OperationMode`.
- [`UserTrafficHistory.swift:67`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L67) gives a seventh `CounterKind` the "(other)" table. [`DoHConnectionPool.swift:184`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L184) and three more sites send every phase that
  is not `.http2` down the HTTP/1.1 path. [`SubscriptionManager.swift:25`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L25) and [`SubscriptionManager.swift:72`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L72) map a third subscription kind to `.ruleGroup`.
  [`UpdateController.swift:97`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L97) is a boolean expression that a third update channel would break.

Findings: [OCP-CORE-01](../areas/policy-core.md#ocp-core-01-14-default-branches-over-app-owned-types-hide-new-cases), [OCP-MDL-02](../areas/app-models.md#ocp-mdl-02-default-and-stringly-outcomes-over-app-vocabularies), [OCP-ACT-01](../areas/app-views-activity.md#ocp-act-01-mode-styling-is-a-ternary-chain-over-an-app-enum), [OCP-ACT-02](../areas/app-views-activity.md#ocp-act-02-one-default-over-an-app-enum-and-one-hand-written-all-cases-list), [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases), [OCP-SVC-02](../areas/service.md#ocp-svc-02-two-default-branches-over-app-enums-hide-new-cases),
[OCP-PLAT-01](../areas/platform.md#ocp-plat-01-two-default-branches-over-app-enums-hide-new-cases), [OCP-MON-01](../areas/monitor.md#ocp-mon-01-default-over-counterkind-at-three-sites), [OCP-RES-02](../areas/resolver.md#ocp-res-02-dohpooledconnectionphase-is-switched-with-default-in-four-places), [OCP-DEP-03](../areas/deployment.md#ocp-dep-03-deactivate-switches-over-activationcomponent-with-a-default), [OCP-DMN-02](../areas/daemon.md#ocp-dmn-02-subscription-kind-and-outcome-vocabularies-are-mapped-by-hand-in-both-directions), [OCP-UPD-01](../areas/updater.md#ocp-upd-01-the-channel-rule-is-a-boolean-expression-inside-select).

**Why it matters for a firewall.** A new `IdentityIssue` lowers an alert from "Suspicious process" to "modified"
([OCP-SVC-02](../areas/service.md#ocp-svc-02-two-default-branches-over-app-enums-hide-new-cases)). A new DNS outcome that is not a resolver success would be counted as one on a resolver card
([OCP-PLAT-01](../areas/platform.md#ocp-plat-01-two-default-branches-over-app-enums-hide-new-cases)). A new sidebar item shows the wrong controls on a list the user cannot edit ([OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases)). These
are the cases where the compiler could have named the place and was told not to.

### O4. Raw strings and integers stand in for enums

A value that the code decides on is a string or an integer, compared inside commands and views. The fallback is
whatever sits in the `default:` or the `else`.

- The CLI compares formats, modes and outcomes as words: `format(args, allowed: ["auto", "model", "lsbackup"], ...)`
  ([`ModelCommands.swift:33-40`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L33)), the `debug` switch ([`OtherCommands.swift:56-79`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L56)), and `r.outcome == "failed"` ([`ManagementCommands.swift:138`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L138)).
- Views compare service words: `t.state == "rollback-detected"` ([`SettingsView.swift:823-824`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L823)), `switch s { case "ok": ... }`
  ([`SettingsView.swift:868`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L868)) and `r.outcome == "failed"` ([`GroupViews.swift:207`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L207)).
- The tour and the DNS tab are `Int` indexes ([`WelcomeTourView.swift:30-43`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L30), [`WelcomeTourView.swift:66-67`](../../../app/Sources/OpenConnectionKit/Views/WelcomeTourView.swift#L66), [`Sections.swift:284-290`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L284)).
- `parseCounts` is a `[String: Int]` with eight keys typed in the updater ([`Updater.swift:141-150`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L141)), re-typed in the app
  ([`Subscriptions.swift:24`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L24)) and in the tests, and forwarded unchanged by the daemon.

Findings: [OCP-CLI-01](../areas/cli.md#ocp-cli-01-formats-modes-dimensions-and-outcomes-are-raw-strings-compared-inside-commands), [OCP-CFG-04](../areas/app-views-configuration.md#ocp-cfg-04-tour-pages-and-the-dns-tab-are-integer-indexes), [OCP-CFG-05](../areas/app-views-configuration.md#ocp-cfg-05-service-strings-are-compared-in-views-instead-of-mapped-at-the-boundary), [OCP-SUB-02](../areas/subscriptions.md#ocp-sub-02-parsecounts-is-an-unregistered-stringly-vocabulary).

**Why it matters for a firewall.** Service states cross XPC as strings, and FR-15 is Open in `rule-status.md`. A
renamed `rollback-detected` shows the raw word and the statistics rollback banner disappears ([OCP-CFG-05](../areas/app-views-configuration.md#ocp-cfg-05-service-strings-are-compared-in-views-instead-of-mapped-at-the-boundary)). In the
CLI the `debug` switch treats any new mode as "set" ([OCP-CLI-01](../areas/cli.md#ocp-cli-01-formats-modes-dimensions-and-outcomes-are-raw-strings-compared-inside-commands)). A renamed `parseCounts` key shows raw in the UI
and no test notices, and the dictionary is a persisted format ([OCP-SUB-02](../areas/subscriptions.md#ocp-sub-02-parsecounts-is-an-unregistered-stringly-vocabulary)). Reordering a tour page silently moves
the `page >= 2` test, which is the cause of [BUG-CFG-01](../areas/app-views-configuration.md#bug-cfg-01-finishing-or-skipping-the-welcome-tour-can-switch-the-operation-mode-to-silent-allow) ([OCP-CFG-04](../areas/app-views-configuration.md#ocp-cfg-04-tour-pages-and-the-dns-tab-are-integer-indexes)).

### O5. Persisted shapes cannot gain a field

A persisted or wire value decodes with a synthesized decoder and has no version key or unknown case. The shape is
closed to extension: the first new field breaks the files that already exist.

- `GeoMetadata` has 13 non-optional stored properties. `GeoState` and `GeoInstallRecord` decode the same way
  ([`GeoLocation.swift:21-45`](../../../geo-lookup/Sources/GeoLookup/GeoLocation.swift#L21), [`GeoDatabase.swift:77-80`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L77), [`GeoDatabaseStore.swift:5-26`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L5), [`GeoDatabaseStore.swift:48-52`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L48)).
- `ResolverProtocol` has no `unknown` case, and `ResolverEndpoint` decodes without its validating initialiser
  ([`Model.swift:8-38`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L8)).

Findings: [OCP-GEO-01](../areas/geo.md#ocp-geo-01-the-metadata-and-state-json-shapes-are-unversioned-parts-of-persisted-data), [OCP-RES-03](../areas/resolver.md#ocp-res-03-resolverprotocol-and-resolverendpoint-are-persisted-shaped-values-with-no-unknown-case-and-a-synthesized-decoder).

**Why it matters for a firewall.** The day someone adds a metadata field, the shipped 51 MiB seed and every installed
database stop opening, the app has no map data until the next monthly download, and the state resets so the updater
thinks nothing is installed ([OCP-GEO-01](../areas/geo.md#ocp-geo-01-the-metadata-and-state-json-shapes-are-unversioned-parts-of-persisted-data)). A decoded endpoint with port 0 or a URL on another host is representable
until the first exchange ([OCP-RES-03](../areas/resolver.md#ocp-res-03-resolverprotocol-and-resolverendpoint-are-persisted-shaped-values-with-no-unknown-case-and-a-synthesized-decoder)). The app has the same hazard in its settings sections, where a field added to
a synthesized section breaks every saved configuration ([OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice), [BUG-MDL-01](../areas/app-models.md#bug-mdl-01-a-configuration-file-that-fails-to-decode-starts-an-empty-store-and-is-then-overwritten)).

### O6. What already works

These are the models for the rewrite rules: tables for data, exhaustive switches for behaviour, ports owned by the
consumer, versioned formats. This pattern groups no findings.

| Extension point | Where | Why it is open |
|---|---|---|
| `CLI.commands` table | [`CLI.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11), [`ArgumentParsing.swift:30-56`](../../../cli/Sources/OpenConnectionCLI/ArgumentParsing.swift#L30) | a command is a spec and a function, and the usage text derives from the specs |
| `dns-log --outcome` help from `allCases` | [`DNSCommands.swift:17`](../../../cli/Sources/OpenConnectionCLI/DNSCommands.swift#L17) | the pattern the other enum-valued options should follow |
| Exhaustive presentation tables | [`Common.swift:4-36`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L4), [`SettingsView.swift:431-506`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L431), [`Formatting.swift:50-81`](../../../cli/Sources/OpenConnectionCLI/Formatting.swift#L50) | a new case fails to compile at the one table |
| Exhaustive lifetime switches | [`LifetimeOptions.swift:20-30`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift#L20), [`PolicyEngine.swift:549-559`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L549) | no `default:` in storage mapping, token requirement or live-ness |
| `ContentFormat` switch without `default:` | [`Updater.swift:126-157`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L126) | a new case is a compile error at the dispatch |
| Closed typed errors | [`Errors.swift:4-24`](../../../app-updater/Sources/OpenConnectionUpdater/Errors.swift#L4) (`UpdateError`), [`Model.swift:5`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L5) (`ResolverError`) | each refusal is a case, and the proxy switches on `ResolverError` exhaustively |
| Ports owned by the consuming package | `GeoDownloading` ([`GeoUpdater.swift:5-7`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L5)), `DoHLink` ([`DoHConnectionPool.swift:21-28`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L21)), platform ports ([`DNSProxyFlows.swift:6-21`](../../../filter-platform/DNSProxyFlows.swift#L6)), `InstallFileOps` ([`Support.swift:92-113`](../../../app-updater/Tests/OpenConnectionUpdaterTests/Support.swift#L92)), daemon seams ([`DaemonRuntime.swift:48-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L48)) | a new transport, source or file operation plugs in without editing the owner |
| Strict versioned formats | [`GeoDatabase.swift:44-76`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L44), [`Snapshot.swift:59-66`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L59), [`EncryptedSettingsStore.swift:9-16`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L9) | the format has a version, and a place to grow |
| Closed wizard state | [`Backup.swift:101-102`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L101) (`BackupController.Page`) | changed through intents, not flags |
| Deep links refuse the unknown | [`DeepLink.swift:40-84`](../../../app/Sources/OpenConnectionKit/Models/DeepLink.swift#L40) | an unknown command becomes `.unsupported` |
| Old-settings decode tests | [`ThirdPassTests.swift:238`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L238), [`FourthPassTests.swift:48`](../../../app/Tests/OpenConnectionKitTests/FourthPassTests.swift#L48) | files from before a field existed still decode |

## 3. Cost of adding the next X

Change hotspots, the Reference App measure of the most-changed files, cannot be measured here because the git history has
only three commits.

Counts come from reading the code at `1464e3b`. A place is an edit the change needs. Each place is one of three kinds:

- **D** the declaration you start from (a case, a field, a new type). You cannot forget it.
- **F** flagged: the compiler stops the build until you edit it (an exhaustive `switch`, a required protocol member, a
  stored property without an initial value).
- **S** silent: nothing fails if you skip it. The build passes, and the behaviour is the fallback of a `default:`, an
  `if` comparison, a literal list, a protocol default body or a hand-kept list. A test that fails when you add an entry
  but would not fail when you forget one counts as silent.

| Next | Places today | F | S | Findings | Target after the fix |
|---|---|---:|---:|---|---|
| A destination kind ([3.1](#31-a-new-destination-kind)) | 23 in 14 files (15 in 9 files when the kind has no `.lsrules` or `.lsbackup` word). The CLI has none. | 10 (6) | 10 (8) | [OCP-CORE-02](../areas/policy-core.md#ocp-core-02-the-endpoint-vocabulary-is-declared-four-times-and-switched-at-14-sites-in-9-files), [OCP-CORE-01](../areas/policy-core.md#ocp-core-01-14-default-branches-over-app-owned-types-hide-new-cases), [OCP-ACT-02](../areas/app-views-activity.md#ocp-act-02-one-default-over-an-app-enum-and-one-hand-written-all-cases-list), [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases) | 1 table row, 1 matching arm, 1 presentation row. All flagged. |
| A blocklist source format ([3.2](#32-a-new-blocklist-source-format)) | 6 in 4 files | 1 | 4 | [OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places), [OCP-SUB-02](../areas/subscriptions.md#ocp-sub-02-parsecounts-is-an-unregistered-stringly-vocabulary) | 1 format descriptor in one list, plus its typed counts. 0 silent. |
| A CLI command ([3.3](#33-a-new-cli-command)) | 3 in 3 files | 0 (1 test) | 1 | [OCP-CLI-02](../areas/cli.md#ocp-cli-02-adding-a-command-touches-three-places-and-a-hard-coded-test-count), [OCP-CLI-01](../areas/cli.md#ocp-cli-01-formats-modes-dimensions-and-outcomes-are-raw-strings-compared-inside-commands) | 1 command type and 1 registration line. No hard-coded count. |
| A sidebar section ([3.4](#34-a-new-sidebar-section)) | 3 in 1 file (7 in 3 files with a link) | 1 (2) | 1 (3) | [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases) | 1 case and 1 presentation value owned by it. 0 silent. |
| An enforced setting ([3.5](#35-a-new-setting-enforced-by-the-service)) | 9 in 5 files | 1 | 6 | [OCP-SVC-03](../areas/service.md#ocp-svc-03-each-new-enforced-setting-is-a-hand-written-diff-in-four-places), [OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice), [OCP-CFG-01](../areas/app-views-configuration.md#ocp-cfg-01-settings-panes-are-hand-written-rows-and-the-pane-list-exists-three-times), [OCP-PLAT-02](../areas/platform.md#ocp-plat-02-each-setting-key-is-written-in-three-places) | 2 in the service (field, effect in `apply(old, new)`), 2 in the app (key row, descriptor row). The key is spelled once. |
| An XPC RPC ([3.6](#36-a-new-xpc-rpc)) | 11 in 9 files | 5 | 3 | [OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell), [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them), [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported) | 1 descriptor row (with authority) and 1 handler. The client call derives from it. 0 silent. |
| An optional daemon service ([3.7](#37-a-new-optional-daemon-service)) | 6 in 2 files (10 in 3 files with storage and status) | 1 | 3 (7) | [OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand) | 1 `HostService` conformance, 1 entry in the ordered list, 1 settings flag. Start and stop derive from the list. |

### 3.1 A new destination kind

A destination kind is the "remote" of a rule: `any`, `host`, `domain`, `ip`, `cidr`, `localNetwork`, `multicast`,
`broadcast`, `bonjour`. This section counts a new case of `DestinationKind` ([`Model.swift:7`](../../../policy-core/Sources/PolicyCore/Model.swift#L7)). A new rule kind such as a
new presentation role is not counted. The findings describe only the endpoint vocabulary.

| Where | Place | Kind |
|---|---|---|
| `PolicyCore` | `DestinationKind` ([`Model.swift:7`](../../../policy-core/Sources/PolicyCore/Model.swift#L7)) | D |
| `PolicyCore` | `PolicyEngine.projection` ([`PolicyEngine.swift:490`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L490)) | F |
| `PolicyCore` | `PolicyEngine.destinationMatches` ([`PolicyEngine.swift:562`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L562)) | F |
| `PolicyCore` | `LSRulesExporter.convert` ([`LSRulesExporter.swift:129`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L129)) | F |
| `PolicyCore` | `LSBackupExporter.convert` ([`LSBackupExporter.swift:171`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L171)) | F |
| `PolicyCore` | `PolicyEngine.init` validation switch, `default: break` at [`PolicyEngine.swift:85`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L85), and the kind list at [`PolicyEngine.swift:105`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L105) | S |
| `PolicyCore` | `blocklistTag` ([`PolicyEngine.swift:459`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L459)) | S |
| `PolicyCore` | the blocklist hit kind ([`PolicyEngine.swift:288`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L288)) and the ranking ([`PolicyEngine.swift:448`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L448)), both read the tag | S |
| `PolicyCore` | `DNSBlockMatcher.init`, three `kind ==` comparisons ([`DNSBlockMatcher.swift:57`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L57), [`DNSBlockMatcher.swift:66`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L66), [`DNSBlockMatcher.swift:73`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L73)) | S |
| App | `DestinationKind.title` ([`Common.swift:22`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L22)) | F |
| App | `RuleSummary.destinationText` ([`RuleSummary.swift:17`](../../../app/Sources/OpenConnectionKit/Models/RuleSummary.swift#L17)) | F |
| App | `DestinationKind.editable`, the hand-written picker list ([`Common.swift:66`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L66)) | S |
| App | `RuleDraft.needsDestinationText` ([`RuleDraft.swift:126`](../../../app/Sources/OpenConnectionKit/Models/RuleDraft.swift#L126)) | S |
| App | `endpointSymbol`, `default:` at [`RulesView.swift:33`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L33) | S |
| App | the kind filter ([`RulesView.swift:95`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L95)) and its four chips ([`RulesView.swift:295`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L295)) | S |
| CLI | none. The CLI only moves whole models and LS documents through `PolicyCore` | 0 |

If the new kind also has an `.lsrules` and `.lsbackup` word, the two LS vocabularies grow. That adds the declarations
`LSRulesRemote` ([`LSRulesDocument.swift:91`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L91)) and `LSBackupRemote` ([`LSBackupDocument.swift:44`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L44)) (D), four flagged switches
(`LSRulesImporter.ordinaryRule` [`LSRulesImporter.swift:167`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L167), `LSRulesRule.jsonValue` [`LSRulesDocument.swift:298`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L298), `LSBackupRule.encode`
[`LSBackupDocument.swift:276`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L276), `LSBackupImporter.map` [`LSBackupImporter.swift:212`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L212)) and two silent string switches that end in an issue instead of a
compile error (`LSRulesParser.remote` [`LSRulesImporter.swift:359`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L359), `LSBackupReader.remote` [`LSBackupReader.swift:370`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L370)). Of the 14 sites that
[OCP-CORE-02](../areas/policy-core.md#ocp-core-02-the-endpoint-vocabulary-is-declared-four-times-and-switched-at-14-sites-in-9-files) counts, 8 are flagged and 6 are silent. A new kind with no vendor word is flagged in the two exporters,
which is the right place to decide that it is not representable.

Findings: [OCP-CORE-02](../areas/policy-core.md#ocp-core-02-the-endpoint-vocabulary-is-declared-four-times-and-switched-at-14-sites-in-9-files) (14 sites in 9 files), [OCP-CORE-01](../areas/policy-core.md#ocp-core-01-14-default-branches-over-app-owned-types-hide-new-cases) (the `default:` arms), [OCP-ACT-02](../areas/app-views-activity.md#ocp-act-02-one-default-over-an-app-enum-and-one-hand-written-all-cases-list) (the picker
list), [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases) (`RulesView.swift:33`). **Target:** one table row per kind (case, `.lsrules` word, `.lsbackup`
word, recovered raw kind, blocklist rank), `CaseIterable` for the editor, one exhaustive matching function, and one
presentation row. All three are flagged and none is silent.

### 3.2 A new blocklist source format

A blocklist source format is a file shape the updater can read: domain or hosts list, `.lsrules`, Adblock, address
list. The parsers live in two packages. `BlocklistParser` is in `PolicyCore` ([`Subscriptions.swift:9`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L9)) and handles domain and
hosts lists. `AdblockListParser` ([`Lists.swift:52`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L52)) and `AddressListParser` ([`Lists.swift:199`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L199)) are in the subscriptions
package. The new parser is new code and is not counted as an edit.

| Where | Place | Kind |
|---|---|---|
| Subscriptions | `ContentFormat` case ([`Content.swift:4`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L4)) | D |
| Subscriptions | the `parse` switch arm ([`Updater.swift:126`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L126)) | F |
| Subscriptions | the sniff order and the `.domainList` fallback ([`Content.swift:28-30`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L28)) | S |
| Subscriptions | the count keys ([`Updater.swift:141-150`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L141)) and the per-arm `config.kind == .blocklist` guard ([`Updater.swift:128`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L128), [`Updater.swift:135`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L135), [`Updater.swift:146`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L146)), which each new arm copies | S |
| App | the label table, with the raw key as fallback ([`Subscriptions.swift:23-26`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L23)) | S |
| App | `RuleStore.importBlocklist` ([`RuleStore.swift:331-333`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L331)), the one-off import, which calls `BlocklistParser.parse` and never sniffs | S |

[OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places) counts the first five places and leaves out the app's import. That import has four callers
([`RulesView.swift:251`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L251), [`GroupViews.swift:216`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L216), [`GroupViews.swift:380`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L380) and [`BuiltInBlocklists.swift:63`](../../../app/Sources/OpenConnectionKit/Models/BuiltInBlocklists.swift#L63)), and none of them reaches a
parser other than `BlocklistParser`. No area document states this, so it is counted here from the code. The daemon
forwards `parseCounts` unchanged ([`SubscriptionManager.swift:75`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L75)) and needs no edit.

Findings: [OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places), [OCP-SUB-02](../areas/subscriptions.md#ocp-sub-02-parsecounts-is-an-unregistered-stringly-vocabulary). **Target:** one descriptor per format (`sniff(head:)`, `parse(data:groupID:)`)
in one registered list that the sniffer and the updater iterate, with the kind guard in one place, and
`enum ParseCount: String, Codable` with an `unknown(raw)` case so the label table is an exhaustive switch.

### 3.3 A new CLI command

| Where | Place | Kind |
|---|---|---|
| CLI | the command's spec and function in a command type | D |
| CLI | its row in `CLI.commands` ([`CLI.swift:11-26`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11)) | S |
| CLI tests | `XCTAssertEqual(CLI.commands.count, vendor.count + 1, ...)` ([`ParsingTests.swift:60`](../../../cli/Tests/OpenConnectionCLITests/ParsingTests.swift#L60)) | test fails, build passes |

Forgetting the row gives "unknown command" at run time and no failure anywhere. Adding the row makes an unrelated test
fail until its count is edited. The help text derives from the specs, so it needs no edit. The global options are a
separate hand-written array ([`CLI.swift:29-38`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L29)). The README has a hand-kept command table (`cli/README.md`, "Command
table") that nothing checks. A command that needs new data from the service also needs a service call, which is 3.6.

Findings: [OCP-CLI-02](../areas/cli.md#ocp-cli-02-adding-a-command-touches-three-places-and-a-hard-coded-test-count), and [OCP-CLI-01](../areas/cli.md#ocp-cli-01-formats-modes-dimensions-and-outcomes-are-raw-strings-compared-inside-commands) for the raw strings inside the commands. **Target:** each command is a
`CLICommand` type with `static var spec` and `static func run`, registered in one array, so a row cannot pair the wrong
spec and function. The count test becomes "the vendor commands are a subset". One registration line stays and is silent,
so a test checks that the help lists every registered command.

### 3.4 A new sidebar section

The main window's sidebar is `MainSelection` ([`MainWindowView.swift:5`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L5)) with three hand-written `Section` blocks.

| Where | Place | Kind |
|---|---|---|
| `MainWindowView` | `MainSelection` case ([`MainWindowView.swift:5`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L5)) | D |
| `MainWindowView` | the `detail` switch ([`MainWindowView.swift:124`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L124)), no `default:` | F |
| `MainWindowView` | the sidebar row and its `.tag` in one of the `Section` blocks ([`MainWindowView.swift:156-183`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L156)) | S |

A section with no row compiles and cannot be reached by clicking. If the section also opens from a launch argument or a
link, four more places are involved. The `start` string switch ([`MainWindowView.swift:43`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L43), `default: initial = .activity`) is
silent. The link needs a `NavigationRequest.Target` case ([`DeepLink.swift:88`](../../../app/Sources/OpenConnectionKit/Models/DeepLink.swift#L88), D), an arm in the target switch
([`MainWindowView.swift:100`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L100), F) and a producer in `AppModel.handle` ([`AppModel.swift:83-90`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L83), S, nothing makes a link produce it). If the new
page belongs inside an existing section, as Subscriptions sits under Blocklists, the two `default:` arms in `go`
([`MainWindowView.swift:75`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L75)) and `sidebarSelection` ([`MainWindowView.swift:147`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L147)) also need an edit and nothing flags them. The new title also needs
a string-catalogue entry, which a test checks ([`ThirdPassTests.swift:281-304`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L281)).

Findings: [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases) (the `MainSelection` arms at 75 and 147), and [OCP-MDL-02](../areas/app-models.md#ocp-mdl-02-default-and-stringly-outcomes-over-app-vocabularies) for the same shape over
`RuleSidebarItem`. No finding states that the sidebar rows are hand-written. **Target:** each case owns one presentation
value (title, symbol, tint, group, view), the sidebar and the detail iterate it, and the two `default:` arms become
exhaustive switches. That follows the fix direction of [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases).

### 3.5 A new setting enforced by the service

The setting travels from the app's `AppSettings` through the encrypted settings blob to `ServiceSettings`, which the
service parses with its own key literals. This section follows a boolean such as `blockAllTraffic`.

| Where | Place | Kind |
|---|---|---|
| Service | stored field in `ServiceSettings` ([`ServiceSettings.swift:35-56`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L35)) | D |
| Service | parse line with a nested and a flat key in `init(json:)` ([`ServiceSettings.swift:58-82`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L58)) | S |
| Service | field and mapping in `TrafficControls` ([`TrafficControls.swift:14-17`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L14)) | S |
| Service | apply at load ([`ConfigurationService.swift:90`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L90)) | S |
| Service | apply on change in `updateSettings` ([`ConfigurationService.swift:278-291`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L278)) | S |
| App | stored property in the settings section ([`AppSettings.swift:87-90`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L87)) | D |
| App | `decodeIfPresent` line ([`AppSettings.swift:95-96`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L95)) | S |
| App | `Keys` case ([`AppSettings.swift:101`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L101)) | F, once the decode line is written |
| App | the settings row ([`SettingsView.swift:162-163`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L162)) | S |

Nothing connects the app's property name to the service's literal key. A typo in the service's parse line leaves the
setting at its default. The enforcement itself (for example in `PolicyCoordinator`) is new logic and is not counted. The
`Alert` section adds an explicit `encode` line (S), and the sections without a custom decoder are described in
[OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice) and [BUG-MDL-01](../areas/app-models.md#bug-mdl-01-a-configuration-file-that-fails-to-decode-starts-an-empty-store-and-is-then-overwritten). A setting that goes to the DNS proxy has a different path through
`DNSProxySettings`, which writes each key in three places ([OCP-PLAT-02](../areas/platform.md#ocp-plat-02-each-setting-key-is-written-in-three-places)).

Findings: [OCP-SVC-03](../areas/service.md#ocp-svc-03-each-new-enforced-setting-is-a-hand-written-diff-in-four-places) (the four service places), [OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice) (the app's model), [OCP-CFG-01](../areas/app-views-configuration.md#ocp-cfg-01-settings-panes-are-hand-written-rows-and-the-pane-list-exists-three-times) (the pane),
[OCP-PLAT-02](../areas/platform.md#ocp-plat-02-each-setting-key-is-written-in-three-places) (the DNS proxy keys). **Target:** `ServiceSettings` is a `Codable` value compared as a whole, with one
`apply(old, new)` that derives the effects and runs at load and at each change. The app declares one `SettingKey<T>` row
(owner, default, version) and one `SettingDescriptor` row. The key is spelled once, and a golden fixture pins the
settings JSON.

### 3.6 A new XPC RPC

A call the app or the CLI makes to the service over the `AgentRPC` interface.

| Where | Place | Kind |
|---|---|---|
| Service | `AgentRPC` requirement ([`AgentIPC.swift:61-160`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L61)) | D |
| Service | request and reply types (for example `SettingsChange`, [`ConfigurationWire.swift:166`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L166)) | D |
| Service | `AgentEndpoint` method ([`AgentIPC.swift:169-509`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L169)) | F |
| Service | the caller-authority check inside that method, for example [`AgentIPC.swift:402`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L402) | S |
| App | `AgentClient` method ([`AgentClient.swift:234-235`](../../../app/Sources/AgentClient/AgentClient.swift#L234) shows two) | S |
| App | `ConfigurationBackend` (or `TrafficSource`) requirement and its `unsupported()` default body ([`Services.swift:307-345`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L307)) | S |
| App tests | `HoldingEndpoint` in `AgentClientTests` ([`AgentClientTests.swift:14`](../../../app/Tests/AgentClientTests/AgentClientTests.swift#L14)) | F |
| CLI | `ServiceAPI` requirement ([`Environment.swift:8-32`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8)) | D |
| CLI | `ClientService` forwarder ([`ClientService.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L11)) | F |
| CLI tests | `FakeService` ([`TestSupport.swift:56`](../../../cli/Tests/OpenConnectionCLITests/TestSupport.swift#L56)) | F |
| CLI tests | the `Minimal` struct ([`ServiceExtrasTests.swift:192`](../../../cli/Tests/OpenConnectionCLITests/ServiceExtrasTests.swift#L192)) | F |

[OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell) counts four places (requirement, endpoint, payload type and client method). The other layers are counted
in [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) (`ServiceAPI`, `ClientService`, `FakeService` and `Minimal`). Together they are 11 places in 9 files.
The authority check is the place that matters most and the compiler never lists it ([SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers)). If the new call
reports data that changes, a `ChangeKind` ([`ChangeNotifications.swift:13`](../../../policy-service/Sources/PolicyService/ChangeNotifications.swift#L13)) and an arm in the refresh ([`RuleStoreRemote.swift:220-225`](../../../app/Sources/OpenConnectionKit/Models/RuleStoreRemote.swift#L220)) are two more
silent places.

The repository already uses two tricks that move places from F to S. The DNS and geo requirements are `@objc optional`
([`AgentIPC.swift:146-159`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L146)), which makes the endpoint and the test endpoint silent. Three `ServiceAPI` requirements have default
bodies that throw ([`Environment.swift:34-38`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L34)), which makes `ClientService` and `Minimal` silent. Used together, none of the five
flagged places is flagged. [BUG-CLI-01](../areas/cli.md#bug-cli-01-dns-log-and-the-geo-summary-always-fail-against-the-real-service) and [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported) are the result: `dns-log` always exits 3.

Findings: [OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell), with [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) and [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported) for the layers around it. **Target:** one
`RPCDescriptor` row (name, payload type, reply type, authority) generates the protocol shell and the dispatch, the
authority is a required field of the row, the client call is generic over the descriptor, and `ServiceAPI` is split into
capability protocols without default bodies. One handler per call remains.

### 3.7 A new optional daemon service

A background service the root daemon builds only when its settings flag allows it, like subscriptions, network
discovery and geo updates.

| Where | Place | Kind |
|---|---|---|
| `DaemonSettings` | the `xEnabled: Bool?` field, init parameter and assignment ([`DaemonSettings.swift:27-90`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L27)) | D |
| `DaemonRuntime.prepare` | the `if settings.xEnabled ?? true { ... }` block ([`DaemonRuntime.swift:183-216`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L183)) | D |
| `DaemonRuntime` | stored property ([`DaemonRuntime.swift:96-106`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L96)), private init parameter and assignment ([`DaemonRuntime.swift:121-130`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L121)), and the `return` ([`DaemonRuntime.swift:219`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L219)) | F |
| `HostEnvironment` | the timer, port or seam for tests ([`DaemonRuntime.swift:48-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L48)) | S |
| `DaemonRuntime.start` | `if let x { await x.start() }` ([`DaemonRuntime.swift:271-273`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L271)) | S |
| `DaemonRuntime.completeShutdown` | `await x?.stop()` ([`DaemonRuntime.swift:313-315`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L313)) | S |

If the service keeps files or shows in the status, four more places are silent: the distinct-locations list in
`DaemonSettings.validate` ([`DaemonSettings.swift:105`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L105)), the storage checks at the top of `prepare` ([`DaemonRuntime.swift:142-148`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L142)), the settings
template written by the installer ([`generate.py:36-39`](../../../deployment/generate.py#L36)), and `HostStatus` with `status()` ([`DaemonRuntime.swift:21-31`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L21),
[`DaemonRuntime.swift:228`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L228)). The stop order matters (schedulers before listeners, then the final checkpoint) and is only a comment
at [`DaemonRuntime.swift:311`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L311).

Findings: [OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand), whose own list names six places although its title says four. **Target:** a small `HostService`
protocol (`start()`, `stop()`), an ordered list built in `prepare`, and `start` and `completeShutdown` that iterate it, so
the order is data. A new service is one conformance, one entry and one settings flag.

**Counts that differ.** Four counts in the area documents are not the whole count in the code. In each case the code
supports the larger number.

- `cli.md` says in its principle table that a new command is "one enum and one row". [OCP-CLI-02](../areas/cli.md#ocp-cli-02-adding-a-command-touches-three-places-and-a-hard-coded-test-count) says three places and
  a hard-coded test count. The code supports the finding: spec, function and row, plus the count test at
  [`ParsingTests.swift:60`](../../../cli/Tests/OpenConnectionCLITests/ParsingTests.swift#L60).
- [OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand) says in its title that a host service is named in four places. Its evidence lists `HostEnvironment`,
  `DaemonSettings`, `prepare`, the stored properties, `start()` and `completeShutdown()`, which is six, and that is what
  the code at `1464e3b` shows.
- [OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places) counts five places for a new list format. The code has a sixth, the app's one-off import (section 3.2).
- [OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell) counts four places for a new RPC and [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) counts the CLI's three. They describe different
  layers of the same change, so section 3.6 adds them.

## 4. Finding index

Every Open/closed ID in the area documents. The ID links to its area document. Pattern codes are the headings of
section 2.

| ID | Severity | Title | Pattern |
|---|---|---|---|
| [OCP-CORE-01](../areas/policy-core.md#ocp-core-01-14-default-branches-over-app-owned-types-hide-new-cases) | Medium | 14 `default:` branches over app-owned types hide new cases | O3 |
| [OCP-CORE-02](../areas/policy-core.md#ocp-core-02-the-endpoint-vocabulary-is-declared-four-times-and-switched-at-14-sites-in-9-files) | Medium | The endpoint vocabulary is declared four times and switched at 14 sites in 9 files | O1 |
| [OCP-CORE-03](../areas/policy-core.md#ocp-core-03-lifetime-semantics-are-written-four-times-and-the-token-bound-list-five-times) | Medium | Lifetime semantics are written four times and the token-bound list five times | O1 |
| [OCP-SVC-01](../areas/service.md#ocp-svc-01-a-new-rpc-edits-four-places-and-re-spells-the-same-shell) | Medium | A new RPC edits four places and re-spells the same shell | O2 |
| [OCP-SVC-02](../areas/service.md#ocp-svc-02-two-default-branches-over-app-enums-hide-new-cases) | Medium | Two `default:` branches over app enums hide new cases | O3 |
| [OCP-SVC-03](../areas/service.md#ocp-svc-03-each-new-enforced-setting-is-a-hand-written-diff-in-four-places) | Low | Each new enforced setting is a hand-written diff in four places | O2 |
| [OCP-PLAT-01](../areas/platform.md#ocp-plat-01-two-default-branches-over-app-enums-hide-new-cases) | Low | Two `default:` branches over app enums hide new cases | O3 |
| [OCP-PLAT-02](../areas/platform.md#ocp-plat-02-each-setting-key-is-written-in-three-places) | Low | Each setting key is written in three places | O1 |
| [OCP-DMN-01](../areas/daemon.md#ocp-dmn-01-every-optional-host-service-is-named-in-four-places-by-hand) | Medium | Every optional host service is named in four places by hand | O2 |
| [OCP-DMN-02](../areas/daemon.md#ocp-dmn-02-subscription-kind-and-outcome-vocabularies-are-mapped-by-hand-in-both-directions) | Low | Subscription kind and outcome vocabularies are mapped by hand in both directions | O3 |
| [OCP-RES-01](../areas/resolver.md#ocp-res-01-a-new-transport-protocol-touches-20-protocol-checks-in-3-files) | Medium | A new transport protocol touches 20 protocol checks in 3 files | O1 |
| [OCP-RES-02](../areas/resolver.md#ocp-res-02-dohpooledconnectionphase-is-switched-with-default-in-four-places) | Low | `DoHPooledConnection.Phase` is switched with `default:` in four places | O3 |
| [OCP-RES-03](../areas/resolver.md#ocp-res-03-resolverprotocol-and-resolverendpoint-are-persisted-shaped-values-with-no-unknown-case-and-a-synthesized-decoder) | Low | `ResolverProtocol` and `ResolverEndpoint` are persisted-shaped values with no unknown case and a synthesized decoder | O5 |
| [OCP-MON-01](../areas/monitor.md#ocp-mon-01-default-over-counterkind-at-three-sites) | Low | `default:` over `CounterKind` at three sites | O3 |
| [OCP-MON-02](../areas/monitor.md#ocp-mon-02-journal-operations-are-added-in-four-places) | Low | Journal operations are added in four places | O1 |
| [OCP-GEO-01](../areas/geo.md#ocp-geo-01-the-metadata-and-state-json-shapes-are-unversioned-parts-of-persisted-data) | Medium | The metadata and state JSON shapes are unversioned parts of persisted data | O5 |
| [OCP-SUB-01](../areas/subscriptions.md#ocp-sub-01-a-new-list-format-needs-edits-in-five-places) | Medium | A new list format needs edits in five places | O2 |
| [OCP-SUB-02](../areas/subscriptions.md#ocp-sub-02-parsecounts-is-an-unregistered-stringly-vocabulary) | Medium | `parseCounts` is an unregistered stringly vocabulary | O4 |
| [OCP-UPD-01](../areas/updater.md#ocp-upd-01-the-channel-rule-is-a-boolean-expression-inside-select) | Low | The channel rule is a boolean expression inside `select` | O3 |
| [OCP-MDL-01](../areas/app-models.md#ocp-mdl-01-every-new-setting-edits-four-places-and-several-tables-are-declared-twice) | Medium | Every new setting edits four places and several tables are declared twice | O2 |
| [OCP-MDL-02](../areas/app-models.md#ocp-mdl-02-default-and-stringly-outcomes-over-app-vocabularies) | Low | `default:` and stringly outcomes over app vocabularies | O3 |
| [OCP-ACT-01](../areas/app-views-activity.md#ocp-act-01-mode-styling-is-a-ternary-chain-over-an-app-enum) | Low | Mode styling is a ternary chain over an app enum | O3 |
| [OCP-ACT-02](../areas/app-views-activity.md#ocp-act-02-one-default-over-an-app-enum-and-one-hand-written-all-cases-list) | Low | One `default:` over an app enum and one hand-written all-cases list | O3 |
| [OCP-ACT-03](../areas/app-views-activity.md#ocp-act-03-the-alerts-shortcuts-are-nine-hand-written-buttons-not-a-table) | Low | The alert's shortcuts are nine hand-written buttons, not a table | O2 |
| [OCP-CFG-01](../areas/app-views-configuration.md#ocp-cfg-01-settings-panes-are-hand-written-rows-and-the-pane-list-exists-three-times) | Medium | Settings panes are hand-written rows, and the pane list exists three times | O2 |
| [OCP-CFG-02](../areas/app-views-configuration.md#ocp-cfg-02-default-over-app-enums-hides-new-sidebar-and-section-cases) | Medium | `default:` over app enums hides new sidebar and section cases | O3 |
| [OCP-CFG-03](../areas/app-views-configuration.md#ocp-cfg-03-the-same-value-lists-and-kind-colours-are-repeated) | Low | The same value lists and kind colours are repeated | O1 |
| [OCP-CFG-04](../areas/app-views-configuration.md#ocp-cfg-04-tour-pages-and-the-dns-tab-are-integer-indexes) | Low | Tour pages and the DNS tab are integer indexes | O4 |
| [OCP-CFG-05](../areas/app-views-configuration.md#ocp-cfg-05-service-strings-are-compared-in-views-instead-of-mapped-at-the-boundary) | Low | Service strings are compared in views instead of mapped at the boundary | O4 |
| [OCP-CLI-01](../areas/cli.md#ocp-cli-01-formats-modes-dimensions-and-outcomes-are-raw-strings-compared-inside-commands) | Medium | Formats, modes, dimensions and outcomes are raw strings compared inside commands | O4 |
| [OCP-CLI-02](../areas/cli.md#ocp-cli-02-adding-a-command-touches-three-places-and-a-hard-coded-test-count) | Low | Adding a command touches three places and a hard-coded test count | O2 |
| [OCP-DEP-01](../areas/deployment.md#ocp-dep-01-a-new-module-or-target-is-edited-into-six-lists-in-generatepy-and-a-regex-in-verifypy) | Medium | A new module or target is edited into six lists in `generate.py` and a regex in `verify.py` | O2 |
| [OCP-DEP-02](../areas/deployment.md#ocp-dep-02-sources-are-listed-file-by-file-so-a-new-file-silently-misses-a-target) | Medium | Sources are listed file by file, so a new file silently misses a target | O2 |
| [OCP-DEP-03](../areas/deployment.md#ocp-dep-03-deactivate-switches-over-activationcomponent-with-a-default) | Low | `deactivate` switches over `ActivationComponent` with a `default:` | O3 |

## 5. Rewrite rules

1. One table per vocabulary. `DestinationKind` has one table whose row carries the `.lsrules` word, the `.lsbackup`
   word, the recovered raw kind, the blocklist rank and the name-or-address class. `PolicyEngine`, `DNSBlockMatcher`,
   the four LS converters, `RuleDraft` and the rule editor read the row. No file restates a kind list such as
   `[.host, .domain, .ip, .cidr]`. Other vocabularies (`OperationMode`, `Action`, `CounterKind`, `HistoryOperation`)
   follow the same shape, with `CaseIterable` for every picker.
   Serves FR-14, FR-04. Answers O1, O3. Related: [CC-CORE-06](../areas/policy-core.md#cc-core-06-the-format-mapping-tables-are-copied-between-the-four-ls-converters).
   Enforced by: contract test `EndpointVocabularyTests` (every `DestinationKind.allCases` element has one row and
   round-trips through both LS formats), and a planned `deployment/check.py` rule that rejects a literal list of two or
   more enum cases followed by `.contains` in `PolicyCore` and app sources.

2. Lifetime semantics have one owner. `LifetimeKind` gets one `LifetimeRule` value (`isLive(at:process:session:boot:)`,
   `removedBy(event)`, `needsToken`). The engine, `DNSBlockMatcher`, `ConfigurationService` and `RuleEditorView` call it
   and keep no token list. The three current answers for a missing token (false, false, true for allows) are pinned
   first, then one is chosen by the owner and the others are deleted.
   Serves FR-04, FR-14. Answers O1.
   Enforced by: characterization test `LifetimeSemanticsTests`, which becomes the contract test after the merge.

3. A protocol is a descriptor, not a set of comparisons. `ResolverProtocol` selects one `ResolverProtocolDescriptor`
   (default port, allowed fields, framing, retransmit rule, DoQ ID rule, how to build the exchange) once, and only that
   table switches on the case. `ResolverEndpoint` and `NetworkExchange` do not compare `kind`.
   Serves FR-13, FR-14. Answers O1.
   Enforced by: the compiler (the exhaustive switch inside the table) and `ResolverProtocolTableTests` over `allCases`.

4. No `default:` in a switch over an app-owned enum. List every case, or put the answer on the enum. A raw value from
   outside is mapped once at the boundary and the line carries a `// boundary:` comment. The 14 `PolicyCore` arms, the 11
   configuration-view arms and the service, platform, resolver, monitor, deployment and daemon arms are the first work.
   Serves FR-13. Answers O3.
   Enforced by: the compiler (an exhaustive switch), and a planned `deployment/check.py` rule that fails on `default:`
   without `// boundary:` on the same line or the line above.

5. A choice by enum case is a property of the enum. Ternary chains and boolean tests over an app enum become an
   exhaustive switch in the enum's own file: `OperationMode.symbol` and `.tint`, `Channel.includes(_:)`,
   `CounterKind.isSingleKey`. `OperationMode` and `Action` become `CaseIterable` so no picker spells the cases.
   Serves FR-13, FR-14. Answers O3. Related: [TST-ACT-03](../areas/app-views-activity.md#tst-act-03-no-presentation-table-or-contrast-tests).
   Enforced by: the compiler and a presentation-table test, `PresentationTableTests`, that iterates `allCases` of each
   enum and asserts a symbol, a tint and a title.

6. Words that cross XPC or a file are enums. Every state, kind, outcome and mode is a Swift enum with a raw value and an
   `unknown(raw)` case, decoded once where the payload is built: `TrafficOutcome`, `SubscriptionOutcome`,
   `TrafficStoreState`, `ParseCount`, `ModelFormat`, `DebugMode`. The app and the CLI never compare a raw word, and help
   text lists `allCases`, as `dns-log --outcome` already does.
   Serves FR-15, FR-05, FR-13, FR-40. Answers O4.
   Enforced by: the compiler (the wire field has the enum type) and contract test `WireVocabularyTests` (each case
   round-trips and an unknown raw decodes to `.unknown`).

7. Pages and tabs are enums. The tour pages, the DNS tab and the settings panes are `CaseIterable` enums. `pageCount`,
   the tab list and the "mode chosen" test derive from them, and `SettingsView.body` iterates `SettingsPane.allCases`.
   Serves FR-05, FR-14, FR-12. Answers O4, O2.
   Enforced by: the compiler and `SettingsPaneTests` (every `SettingsPane.allCases` element has a tab and a height rule).

8. Host services conform to one protocol. Every optional daemon service conforms to `HostService` (`start()`, `stop()`)
   and owns its settings flag. `prepare` builds one ordered array. `start()` iterates it and `completeShutdown()`
   iterates it in reverse, after the schedulers and before the listeners. A service takes its clock, timer and I/O
   through ports owned by its own package, as `GeoDownloading` does.
   Serves FR-16, FR-17, FR-14. Answers O2.
   Enforced by: characterization test `DaemonLifecycleTests.testStopOrderMatchesTheDocumentedOrder` (pins the order the
   comment states today), then the compiler.

9. One descriptor per RPC. Each XPC call is one `RPCDescriptor` (name, payload type, reply type, authority). The
   protocol shell, the dispatch, the `AgentClient` call and the test endpoint derive from it. Authority is a required
   field of the descriptor, so it cannot be left out. Service calls use no `@objc optional` requirement and no protocol
   default body, and `ServiceAPI` is split into capability protocols that each command takes.
   Serves FR-12, FR-14, FR-04, FR-26. Answers O2. Related: [SRP-SVC-06](../areas/service.md#srp-svc-06-who-may-call-what-is-decided-in-four-places-and-the-origin-gate-skips-bare-prompt-answers), [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them).
   Enforced by: the compiler (the descriptor initialiser requires `authority:`) and contract test `RPCAuthorityTests`
   (every descriptor refuses an unauthorised caller over real XPC).

10. Commands are registered types. Each CLI command is a `CLICommand` type with a static `spec` and a static `run`,
    registered in one array that the help and `execute` read. No test counts entries.
    Serves FR-14. Answers O2.
    Enforced by: `ParsingTests.testEveryRegisteredCommandHasHelpAndTheVendorSetIsASubset` (replaces the hard-coded count),
    and review for the registration line.

11. Blocklist formats are descriptors. Each format is a `ListFormatDescriptor` (`sniff(head:)`,
    `parse(data:groupID:) -> ParsedList` with typed counts) in one registered list that the sniffer and the updater
    iterate. The kind guard (`config.kind == .blocklist`) lives in one place. `ParseCount` is an enum.
    Serves FR-14, FR-18, FR-15. Answers O2, O4.
    Enforced by: contract test `ListFormatContractTests` over the registered descriptors (each sample is accepted by its
    own descriptor and by no other) and the compiler (exhaustive `ParseCount` label switch).

12. Settings are one value with one key. The app declares `SettingKey<Value>` rows (owner, default, version) and
    `SettingDescriptor` rows for panes and boolean or enum controls. The service reads its settings as one `Codable`
    `ServiceSettings`, compares old and new as whole values, and derives the effects in one `apply(old, new)` that runs
    at load and at each change. The key is spelled once. The DNS proxy settings are a `Codable` document, not three key
    lists.
    Serves FR-14, FR-23, FR-40. Answers O2, O1.
    Enforced by: golden tests of the settings JSON (`AppSettingsGoldenTests`, `DNSProxySettingsGoldenTests`) and
    contract test `SettingsApplyTests` (every field change reaches its effect, at load and at change).

13. Sidebar sections and shortcuts are descriptors. Each `MainSelection` case owns one presentation value (title, symbol,
    tint, group, view). Each `RuleSidebarItem` owns a `RuleListPresentation`. The alert's shortcuts are an
    `AlertShortcut` table (key, modifiers, intent) that the view and the help text read.
    Serves FR-14, FR-13, FR-12. Answers O2, O3.
    Enforced by: the compiler (exhaustive switches) and `SidebarPresentationTests` (every case has a presentation).

14. Persisted and wire shapes can grow. A new field is optional with a default, and the shape has a version key. A value
    decodes through its validating initialiser (`ResolverEndpoint`) or an `unknown(raw)` case (`ResolverProtocol`). A
    persisted type with a synthesized decoder gets a golden fixture of version 1 before it gets a second field. This
    covers `GeoMetadata`, `GeoState`, `GeoInstallRecord`, `ResolverEndpoint` and the app's settings sections.
    Serves FR-23, FR-40, FR-15. Answers O5.
    Enforced by: golden tests `GeoMetadataGoldenTests`, `ResolverEndpointGoldenTests` and `AppSettingsGoldenTests`.

15. The project generator derives its lists. `deployment/generate.py` declares each module once (name, path,
    dependencies, language mode, SDK links) and derives the four product lists and the copy specs by walking it. Extension
    sources are listed by directory and the generator fails on a file that is neither listed nor excluded.
    Serves FR-14, FR-40. Answers O2.
    Enforced by: a planned `deployment/check.py` rule (every `filter-platform/` and `endpoint-security/` file is compiled into a
    target or excluded by name) and `deployment/verify.py`, whose module regex is generated from the same declaration.

16. Do not split a table by case. A table is a value in its type's own file. Splitting a registry into one file per
    entry, or a switch into one type per case, is fragmentation, and size alone never triggers a split.
    Serves FR-14. Answers O1, O2.
    Enforced by: `deployment/size-report.py` (a size only starts a review recorded in `size-review.md`) and review.
