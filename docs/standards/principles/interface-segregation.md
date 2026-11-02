# Interface segregation

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

**What the principle means for this firewall.** A caller depends only on the calls it makes. OpenConnection has many
kinds of caller: SwiftUI views, the `openconnection` CLI, two system extensions, the root daemon and the policy service.
They meet through XPC protocols and through ports inside the app. When one protocol serves every caller, a fake must
implement every call, a role check moves into every method, and a change for one caller rebuilds and re-tests the
others. The audit finds the wide surfaces in four places. The service has `AgentRPC` with 41 requirements and
`ProviderRPC` with 11. The app has `ConfigurationBackend` with 24 and `PromptSource` with 10, and it passes the whole
`AppModel` to 61 views (17 + 44). The CLI has `ServiceAPI` with 20. Every client also links the whole server module to
reach its message types. Below that level the rule engine, monitor, geo and identity packages have small interfaces,
and the service already gives each role its own listener.

This document merges the 25 ISP findings of the area documents and adds no finding of its own. Every ID links to the
area document that states it. Related findings filed under other prefixes appear as "see also" only and are not part
of the index. Counts of requirements and members come from the code at `1464e3b` (`git show 1464e3b:<path>`), and where a
count differs from an area document this document says so.

## 1. Verdict by area

| Area | Verdict | Worst offender | One-line reason |
|---|---|---|---|
| [Policy core](../areas/policy-core.md) (CORE) | Mixed | [ISP-CORE-01](../areas/policy-core.md#isp-core-01-dnsblockmatcher-reaches-into-the-internals-of-policyengine) | `DNSBlockMatcher` reads the engine's `options`, `policy` and a static matcher, and copies its filters. Eight public members have no production consumer. |
| [Service](../areas/service.md) (SVC) | **Weak** | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members) | `AgentRPC` has 41 requirements, `PolicyCoordinator` 28 public members, and every client links the server module to reach the wire types. |
| [Platform](../areas/platform.md) (PLAT) | Mixed | [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) | The filter and DNS ports are small, but the filter bridge and the DNS sinks share the 11-requirement `ProviderRPC`. |
| [Daemon](../areas/daemon.md) (DMN) | Mixed | [ISP-DMN-01](../areas/daemon.md#isp-dmn-01-hostenvironment-has-14-optional-seams-and-daemonruntime-exposes-13-collaborators-publicly) | `HostEnvironment` bundles 14 optional seams and `DaemonRuntime` exposes 13 collaborators. The per-adapter ports have 1 to 2 requirements. |
| [Identity](../areas/identity.md) (IDN) | Mixed | [ISP-IDN-01](../areas/identity.md#isp-idn-01-audit-tokens-are-bare-data-and-their-provenance-is-a-comment) | Audit tokens are bare `Data`, and most of `ResolvedProcessIdentity` is read by nobody. |
| [Resolver](../areas/resolver.md) (RES) | Mixed | [ISP-RES-01](../areas/resolver.md#isp-res-01-resolverendpoint-is-one-struct-for-five-protocols) | Ports are small, but `ResolverEndpoint` is one struct for five protocols and test-only members ship. |
| [Monitor](../areas/monitor.md) (MON) | Good | [ISP-MON-01](../areas/monitor.md#isp-mon-01-the-public-surface-carries-dead-and-test-only-members) | Protocols have one or two requirements. A few test-only and dead members are public. |
| [Geo](../areas/geo.md) (GEO) | Good | [ISP-GEO-01](../areas/geo.md#isp-geo-01-a-few-public-members-exist-only-for-tests-and-unchecked-sendable-is-probably-not-needed) | Small surface. A few members are public for tests only. |
| [Subscriptions](../areas/subscriptions.md) (SUB) | Mixed | [ISP-SUB-01](../areas/subscriptions.md#isp-sub-01-the-updater-actor-has-nine-public-methods-for-three-consumers-and-the-daemon-reads-the-store-behind-it) | One actor serves three consumers with nine public declarations, and the daemon also reads the store behind it. |
| [Updater](../areas/updater.md) (UPD) | Mixed | [ISP-UPD-01](../areas/updater.md#isp-upd-01-updatecontroller-exposes-its-store-and-a-test-only-install-target) | `BundleVerifier`, `Unarchiver` and `InstallFileOps` are small. `UpdateController` exposes its store and a test-only install target. |
| [App models](../areas/app-models.md) (MDL) | **Weak** | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) | `ConfigurationBackend` has 24 requirements and `PromptSource` 10. Models are wired after `init` through more than 30 public mutable closures and properties. |
| [App views: activity](../areas/app-views-activity.md) (ACT) | **Weak** | [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it) | 17 views take the whole `AppModel`, and navigation to rules is a notification with a string payload. |
| [App views: configuration](../areas/app-views-configuration.md) (CFG) | **Weak** | [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) | 44 views take the whole `AppModel`, and the panes reach through it with 105 `store.settings.x.y` chains. `RuleEditorView` is the good example. |
| [CLI](../areas/cli.md) (CLI) | **Weak** | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) | `ServiceAPI` has 20 requirements, and every command receives all of them although it uses 0 to 4. |
| [Deployment](../areas/deployment.md) (DEP) | Mixed | [ISP-DEP-01](../areas/deployment.md#isp-dep-01-the-activator-reaches-through-the-controllers-published-state-and-settable-members) | The activator reaches into the controller's published steps and two settable members. |
| [Cross-cutting](../areas/cross-cutting.md) (ARCH) | **Weak** | [DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library) | No ISP finding of its own. Five client targets import the whole server library to reach its message types. The finding is filed under DIP and indexed in [dependency-inversion.md](dependency-inversion.md). |

All 15 area documents have ISP findings. The cross-cutting verdict is quoted from its table, and its finding appears
here because the wire package is the answer to [ISP-SVC-01](../areas/service.md#isp-svc-01-one-module-is-both-the-server-and-the-contract-every-client-links) as well.

**Overall: Mixed.** 25 findings: 0 High, 16 Medium, 9 Low. The weak spots are the app (models and both view groups),
the service contract and the CLI, which are the places where one object or one protocol is the whole surface. Five
areas are weak, eight are mixed and two are good. The packages below the service (policy core, monitor, geo, identity, updater)
mostly have small ports, and their findings are about public surface and one reach-through.

**Where the area documents disagree.**
- [platform.md](../areas/platform.md) says "all three XPC clients talk through the 11-requirement `ProviderRPC`". The code
  at `1464e3b` has two. The filter bridge and the DNS proxy sinks use `ProviderRPC`. The Endpoint Security extension
  uses `LifecycleRPC`, a separate protocol with two requirements (`ready`, `report`) served by its own listener
  ([`ProcessLifecycle.swift:154`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L154)).
  [service.md](../areas/service.md) section 5 says this correctly. The body of [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) names two roles, and so does
  this document.
- [service.md](../areas/service.md) says `PolicyCoordinator` has "about 30" public members. A count of the public
  declarations gives 28.
- [ISP-SVC-01](../areas/service.md#isp-svc-01-one-module-is-both-the-server-and-the-contract-every-client-links) calls the wire target `PolicyServiceWire`. [DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library) and [fix-waves.md](../fix-waves.md) call it
  `PolicyWire`. This document uses `PolicyWire`.
- [ISP-SUB-01](../areas/subscriptions.md#isp-sub-01-the-updater-actor-has-nine-public-methods-for-three-consumers-and-the-daemon-reads-the-store-behind-it) says the updater has "nine public methods". `SubscriptionUpdater` has eight methods and the initializer.
- [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) and [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) agree with the code: 24, 10 and 20 requirements. Counted requirements include the ones with
  default bodies in a protocol extension.

## 2. Systemic patterns

### I1. Views and composition take the whole `AppModel`

**What it is here.** `AppModel` is the app's one wiring site. It has 45 public declarations (18 `let` collaborators,
14 `var` and computed properties, 12 functions and the initializer) and 28 stored properties
([`AppModel.swift:8-232`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L8)). Views declare
`@Bindable var model: AppModel`, 62 times. 61 of those are views, and the 62nd is the scene composition.

- The 17 activity views read 21 distinct members of `AppModel` between them. 10 of the 17 read three or fewer.
  `MenuBarContent` reads 12 ([`MenuBarView.swift:106`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L106)).
  `GeoMapView` needs a marker model, a location fix and a unit flag, and sees rules, alerts and the service
  ([`GeoMapView.swift:93`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L93)).
- The 44 configuration views read 28 distinct members. 34 of the 44 read three or fewer, 19 read one or none, and 12
  read only `store`. `BackupWizardView` reads only `model.backup`
  ([`BackupViews.swift:12`](../../../app/Sources/OpenConnectionKit/Views/BackupViews.swift#L12)). `DNSPage` and `StatusPage`
  read nothing themselves and pass `model` to their children
  ([`Sections.swift:282`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L282), [`:342`](../../../app/Sources/OpenConnectionKit/Views/Sections.swift#L342)).
- Panes reach through the model. The settings panes write `$store.settings.controlCenter.menuBarStyle` style chains 105
  times in `SettingsView.swift`, and the activity views read `model.store.settings` 21 times.
- The composition reaches through it as well. The entry point passes `{ model.store.settings.dns }` and a closure that
  writes `model.store.settings.dnsProxy` and calls `pushSettingsNow()`, so the root holds a compare and a write
  ([`main.swift:14-17`](../../../app/Sources/OpenConnectionApp/main.swift#L14), [`Scenes.swift:23-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23)).

**Findings.** [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it), [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it), [ISP-MDL-03](../areas/app-models.md#isp-mdl-03-the-composition-reaches-through-appmodel).

**Why it matters for a firewall.** The view layer is where a user changes the firewall's rules, modes and security
settings. A view that holds `AppModel` can reach `store` (rules and settings), `activation` (which installs the system
extensions) and `service` (the connection to the root service), whether or not it needs them. No view can be previewed or
tested without building the whole model, which constructs 17 collaborators ([SRP-MDL-01](../areas/app-models.md#srp-mdl-01-appmodel-is-the-application-wide-aggregate-and-the-only-wiring-site)). Any member added to the model
becomes visible to 61 views.

**See also.** [SRP-ACT-05](../areas/app-views-activity.md#srp-act-05-views-run-application-startup-and-window-lifecycle) (views start the app), [SRP-CFG-09](../areas/app-views-configuration.md#srp-cfg-09-22-call-sites-remember-a-follow-up-simulationrefresh-and-about-ten-omit-it) (33 `simulation.refresh()` calls remembered by hand),
[DIP-MDL-01](../areas/app-models.md#dip-mdl-01-there-is-no-composition-root) (no composition root).

### I2. One protocol serves every caller

**What it is here.** A single protocol or type is the whole surface for callers whose needs differ. Section 3.1 counts
the slice each caller uses.

- `AgentRPC` has 41 requirements, 36 required and 5 `@objc optional`
  ([`AgentIPC.swift:61-160`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L61)). One `AgentEndpoint` implements all
  of them. The largest slice any caller uses is 23 (`RuleStore`). `trafficTop` is called only by the CLI. `PolicyCoordinator` has 28 public
  declarations, and `ProviderSession` uses 7 of them
  ([`PolicyCoordinator.swift:87-456`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L87)).
- `ProviderRPC` has 11 requirements ([`ProviderIPC.swift:38`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L38)).
  The filter bridge uses 5 (`ready`, `evaluate`, `poll`, `report`, `retire`) and the DNS sinks use 7 (`ready` and six DNS calls).
  Both build `NSXPCInterface(with: ProviderRPC.self)` for the whole protocol
  ([`XPCDecisionBridge.swift:81`](../../../filter-platform/XPCDecisionBridge.swift#L81), [`DNSProxyProvider.swift:353`](../../../filter-platform/DNSProxyProvider.swift#L353)).
- `ConfigurationBackend` has 24 requirements ([`Services.swift:307-334`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L307)).
  One holder, `RuleStore`, uses them across six features, and 18 of them have default bodies in an extension.
  `PromptSource` has 10 ([`Services.swift:210-228`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L210)).
  `AlertCoordinator` calls 7. `respond(to:action:)`, `respond(to:action:rule:)` and `resolvesIdentityChange` have no coordinator
  caller. Only the forwarding `RoutingPromptSource` and four test fakes implement them.
- `ServiceAPI` has 20 requirements ([`Environment.swift:8-32`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8)).
  The 15 commands use 0 to 4 each, and `trafficGeoSummary` is used by none. Adding a call edits `ServiceAPI`,
  `ClientService`, `FakeService` and the `Minimal` struct in
  [`ServiceExtrasTests.swift:192-209`](../../../cli/Tests/OpenConnectionCLITests/ServiceExtrasTests.swift#L192).

**Findings.** [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients), [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them).

**Why it matters for a firewall.** The role of the caller is a trust boundary. The agent role needs a pinned
connection for reads and a configured writer for writes, and the provider role must never reach agent calls. With one
protocol per surface, the daemon checks the role inside each method and cannot express the difference in the interface.
A filter extension that must stay small and fail closed holds a handle with `observeDNS` and `sendDNSMetrics` on it. A
fake for any caller must implement the whole protocol. The coordinator also exposes `retire(flowID:)` publicly although
its comment says not to expose it to UI clients ([`PolicyCoordinator.swift:401-402`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L401)).

**See also.** [LSP-SVC-01](../areas/service.md#lsp-svc-01-optional-rpcs-and-extension-defaults-change-behaviour-silently), [LSP-MDL-01](../areas/app-models.md#lsp-mdl-01-protocol-extensions-give-observable-defaults-to-requirements) and [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported) (the optional requirements and default bodies that these wide
protocols carry, covered in [liskov-substitution.md](liskov-substitution.md)), [BUG-CLI-01](../areas/cli.md#bug-cli-01-dns-log-and-the-geo-summary-always-fail-against-the-real-service) (the defect that a default body
on `ServiceAPI` produced).

### I3. The wire contract is not a module

**What it is here.** `PolicyService` is one library product. It holds `AgentRPC`, `ProviderRPC`, `LifecycleRPC`, the
message types and also the coordinator, the encrypted stores, the traffic hub, the identity guard and the listeners.

- 106 of its 171 top-level public types are wire types: the `Codable` messages, the four `@objc` protocols,
  `ServiceReplyError` and the `ConfigurationWire` coders. They sit in 16 of its 24 files, several of them next to the
  actors that serve them. `ProviderIPC.swift` declares `ProviderFlowEnvelope` and, in the same file, `actor ProviderSession` and
  `AuthenticatedProviderListener` ([`ProviderIPC.swift:7-73`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L7)).
- Six targets import it: `OpenConnectionKit` (17 files), `AgentClient` (1), `OpenConnectionCLI` (10), `FilterPlatform` (4),
  `EndpointSecurityPlatform` (6) and `DaemonHost` (6). The filter extension references 19 wire types, and the Endpoint
  Security extension references 4 (section 3.5). Only the daemon references a server type such as `PolicyCoordinator`,
  `ConfigurationService` or `TrafficStatsHub`.
- Besides the wire types, the clients use `PeerCodePin` (all five), `Log` (the filter platform) and, in the CLI,
  `ServiceSettings` and `ProcessAncestryClassifier`.

**Findings.** [ISP-SVC-01](../areas/service.md#isp-svc-01-one-module-is-both-the-server-and-the-contract-every-client-links).

**Why it matters for a firewall.** The unprivileged app and the two system extensions link root-service code they must
never run. A server-only change rebuilds every client and can break the extensions. The schema that the processes agree on
has no single place where it is versioned or tested on its own.

**See also.** [DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library) (the same
edge seen as a dependency direction, indexed in [dependency-inversion.md](dependency-inversion.md)),
[DIP-ARCH-02](../areas/cross-cutting.md#dip-arch-02-two-package-edges-point-from-tools-to-the-ui-package), [CC-ARCH-03](../areas/cross-cutting.md#cc-arch-03-service-names-and-bundle-identifiers-are-declared-in-several-places) (service names written in many places).

### I4. Wide constructors and environments

**What it is here.** Objects are built from a long list of collaborators, most of them optional, or from a bag whose
members each command uses only a few of.

- `AuthenticatedProviderListener.init` has 13 parameters, `AuthenticatedAgentListener.init` 11, `AgentEndpoint.init` 11,
  `PolicyCoordinator.init` 11, `ProviderSession.init` 11 and `ConfigurationService.init` 10. Most are optional, so that an
  endpoint answers `unavailable` when one is missing
  ([`AgentIPC.swift:185-186`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L185), [`:535-538`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L535),
  [`ProviderIPC.swift:363-366`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L363), [`ConfigurationService.swift:75-77`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L75)).
- `CLIEnvironment` has 14 stored properties and an initializer with 11 parameters. `restrictions` needs `clientOrigin` and
  `log` needs `now`, `timeZone` and `sleep` ([`Environment.swift:71-98`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L71)).
- `HostEnvironment.init` takes 15 parameters and 14 of its seams are optional. `DaemonRuntime` marks 13 properties
  `public nonisolated let` for "in-process composition and tests". Callers reach through `runtime.configuration`,
  `runtime.traffic` and `runtime.geoStore!`
  ([`DaemonRuntime.swift:48-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L48), [`:88-112`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L88),
  [`GeoAndDNSTests.swift:326`](../../../daemon-host/Tests/DaemonHostTests/GeoAndDNSTests.swift#L326)).

**Findings.** [ISP-SVC-03](../areas/service.md#isp-svc-03-constructors-take-10-to-13-optional-collaborators), [ISP-CLI-02](../areas/cli.md#isp-cli-02-clienvironment-is-a-bag-of-14-members-for-commands-that-use-two-to-four), [ISP-DMN-01](../areas/daemon.md#isp-dmn-01-hostenvironment-has-14-optional-seams-and-daemonruntime-exposes-13-collaborators-publicly).

**Why it matters for a firewall.** A production endpoint can start with half its collaborators and answer `unavailable`
at run time instead of failing to build. Nothing says which collaborator is mandatory for which role. The runtime acts as
a service locator, so every internal rename in the daemon is a public API change.

**See also.** [SRP-DMN-04](../areas/daemon.md#srp-dmn-04-daemonsettings-holds-schema-defaults-and-validation-policy-with-34-fields-and-a-34-parameter-initializer) (initializers with up to 34 parameters), [DIP-SVC-01](../areas/service.md#dip-svc-01-default-arguments-build-io-dependencies-and-no-code-in-this-module-builds-the-graph) (default arguments that build I/O).

### I5. Callers reach through what a producer publishes or leaves settable, or are wired late

**What it is here.** The consumer touches the producer's internals, or the producer is configured after `init` through
public mutable members. The narrow interface the consumer needs does not exist.

- `AlertCoordinator` has 12 public closures and collaborators that `AppModel.wire` must assign, `MonitorModel` has 9,
  and `ServiceConnection`, `Simulation`, `TemporaryVerdicts`, `DNSDashboardModel` and `UpdateModel` have more. Each default
  looks plausible, such as `markNewRulesUnapproved = { false }`
  ([`AlertCoordinator.swift:242-258`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L242), [`MonitorModel.swift:246-282`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L246)).
- The activator installs `controller.onProxySettings`, assigns `controller.dnsProxySettings` and reads four `…Step`
  members. The settings are written by two owners, so the JSON is published twice
  ([`DeploymentActivator.swift:25`](../../../deployment/Sources/DeploymentActivator.swift#L25), [`:44-46`](../../../deployment/Sources/DeploymentActivator.swift#L44),
  [`:62-65`](../../../deployment/Sources/DeploymentActivator.swift#L62)).
- `UpdateController` exposes `public let store`, and `install(_:over:)` and `rollbackToPrevious(over:)` accept any target
  path that only tests pass ([`UpdateController.swift:52-53`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L52), [`:150`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L150), [`:159`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L159)).
- `SubscriptionManager` takes both `updater` and `store` and calls `store.load()` four times. The updater actor has nine
  public declarations for three consumers ([`Updater.swift:30-109`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L30),
  [`SubscriptionManager.swift:16`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L16)).
- `DNSBlockMatcher` reads `engine.options.trailingDot` and `engine.policy`, calls the internal `effectiveDestinationNames` and the
  static `PolicyEngine.patternMatches`, and copies the enabled and presentation filters of `evaluate`
  ([`DNSBlockMatcher.swift:51-59`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L51), [`PolicyEngine.swift:527-535`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L527)).

**Findings.** [ISP-MDL-02](../areas/app-models.md#isp-mdl-02-models-are-wired-after-init-through-public-mutable-closures), [ISP-DEP-01](../areas/deployment.md#isp-dep-01-the-activator-reaches-through-the-controllers-published-state-and-settable-members), [ISP-UPD-01](../areas/updater.md#isp-upd-01-updatecontroller-exposes-its-store-and-a-test-only-install-target), [ISP-SUB-01](../areas/subscriptions.md#isp-sub-01-the-updater-actor-has-nine-public-methods-for-three-consumers-and-the-daemon-reads-the-store-behind-it), [ISP-CORE-01](../areas/policy-core.md#isp-core-01-dnsblockmatcher-reaches-into-the-internals-of-policyengine).

**Why it matters for a firewall.** A wire that someone forgets fails silently in the permissive direction. An unwired
`authoring` means an answered alert saves no rule and still says "Allowed", and the default `markNewRulesUnapproved = { false }`
approves rules that the setting says to hold back. A matching rule copied into the DNS proxy path reaches the proxy only if
someone remembers the second copy. An install path that accepts any target is wider than the product needs.

**See also.** [BUG-CORE-02](../areas/policy-core.md#bug-core-02-dnsblockmatcher-blocks-a-name-the-engine-allows-when-a-higher-priority-allow-any-rule-exists) (the DNS block decision made twice, one copy ignoring priority), [SRP-UPD-02](../areas/updater.md#srp-upd-02-updatepreferences-mixes-user-settings-with-replay-protection-state-and-two-owners-write-the-file) (update
preferences with two writers), [SRP-CORE-01](../areas/policy-core.md#srp-core-01-policyengine-holds-seven-reasons-to-change) (the matcher that both types should take).

### I6. Values and channels are looser than the exchange they carry

**What it is here.** The type or the channel admits more than the exchange means, and the rule that narrows it lives in a
comment, a guard or the reader's memory.

- Audit tokens are bare `Data` in `resolveTrustedAuditToken(_:)`, `inspectToken(_:)`,
  `CodeSignatureChecker.inspect(auditToken:)` and `AuditFlowInput.sourceAppAuditToken`. The doc comments say to accept only
  OS-provided tokens, and the type cannot tell a kernel token from 32 attacker-chosen bytes
  ([`AuditProcessIdentity.swift:65`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L65), [`TrustedFlowResolver.swift:10-14`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L10)).
- `ResolverEndpoint` has seven stored fields for five protocols, and nine `guard` statements in the initializer reject the
  invalid combinations at run time ([`Model.swift:9-47`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L9)).
- Navigation to rules is `NotificationCenter.default.post(name: .openConnectionShowRules, object: row.title)` followed by
  `openWindow(id: "main")`, posted from five sites and received once
  ([`MonitorView.swift:229`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L229), [`MenuBarView.swift:293`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L293),
  [`AlertViews.swift:107`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L107), [`MainWindowView.swift:113`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L113)).
  The model already has `NavigationRequest` and `ruleSearchRequest`.
- Errors travel through shared fields: `@Binding var error: String?` in four inspectors
  ([`GroupViews.swift:25`](../../../app/Sources/OpenConnectionKit/Views/GroupViews.swift#L25)), `model.notice` and `sim.notice`
  ([`RulesView.swift:252`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L252), [`ToolViews.swift:185`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L185)).

**Findings.** [ISP-IDN-01](../areas/identity.md#isp-idn-01-audit-tokens-are-bare-data-and-their-provenance-is-a-comment), [ISP-RES-01](../areas/resolver.md#isp-res-01-resolverendpoint-is-one-struct-for-five-protocols), [ISP-ACT-02](../areas/app-views-activity.md#isp-act-02-navigation-to-rules-is-a-notification-with-a-string-payload), [ISP-CFG-02](../areas/app-views-configuration.md#isp-cfg-02-errors-and-outcomes-travel-through-shared-mutable-fields).

**Why it matters for a firewall.** "This token was attested" is the property that all caller authority rests on, and
today it is carried by the reader's memory. An endpoint type that allows invalid combinations has nine runtime guards to
maintain. The notification route drops the navigation request when the main window is closed ([BUG-ACT-04](../areas/app-views-activity.md#bug-act-04-show-rules-is-lost-when-the-main-window-is-not-open)), and two
notices written in a row overwrite each other.

**See also.** [SRP-IDN-01](../areas/identity.md#srp-idn-01-two-resolvers-decide-the-same-identity-facts-with-different-tables) (identity facts decided in two resolvers), [DIP-IDN-01](../areas/identity.md#dip-idn-01-security-is-behind-no-port-and-consumers-call-statics) (Security called through statics).

### I7. Public surface that nobody consumes

**What it is here.** Members are `public` for tests or are dead. Each is surface that a later consumer can start to depend
on, and each looks like policy.

- Resolver: no production caller uses `exchangeWithEvidence`, `DNSExchangeEvidence` or `DNSWireExchange`. `closeConnections()` has 0
  production uses and 30 test uses. Four test initializers on the transports and `HTTP2FrameBuffer.bufferedByteCount` have no
  production use ([`Model.swift:48-58`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L48), [`HTTPSTransport.swift:20-38`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L20)).
- Identity: nobody reads `codeDirectoryHash`, `dynamicCodeStatus`, `resolvedAt`, `limitations`, `signature.validity` or
  `developerTrust` (a one-case enum). `inspect(path:)`, `evaluate(requirement:path:)`, `cacheStatistics` and `clearCache` are
  used by tests only ([`AuditProcessIdentity.swift:24-49`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L24),
  [`CodeSignatureChecker.swift:242-267`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L242)).
- Monitor: `CurrentRuleProjection` and `ComparedConnection` are used only by `ConnectionHistoryTests`, and `InMemoryGenerationCounter`
  is a public fake ([`Model.swift:112-126`](../../../traffic-stats/Sources/ConnectionHistory/Model.swift#L112), [`Generation.swift:19-25`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L19)).
- Core and geo: `LSBackupKeys` is public "for tests and tools" ([`LSBackupDocument.swift:204`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L204)),
  and `GeoDatabaseBuilder` is public although only a daemon test uses it
  ([`GeoDatabaseBuilder.swift:57`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L57)). `GeoState` has `public var` fields, and
  `@unchecked Sendable` on `GeoDatabase` and `GeoDatabaseStore` is probably not needed (to confirm by compiling).

**Findings.** [ISP-RES-02](../areas/resolver.md#isp-res-02-test-only-and-evidence-members-ship-in-production), [ISP-IDN-02](../areas/identity.md#isp-idn-02-most-of-the-result-and-the-path-based-api-have-no-production-reader), [ISP-MON-01](../areas/monitor.md#isp-mon-01-the-public-surface-carries-dead-and-test-only-members), [ISP-CORE-02](../areas/policy-core.md#isp-core-02-public-surface-exists-for-tests-and-tools), [ISP-GEO-01](../areas/geo.md#isp-geo-01-a-few-public-members-exist-only-for-tests-and-unchecked-sendable-is-probably-not-needed).

**Why it matters for a firewall.** Decisions that nothing consumes look like policy, and a reader may assume `validity`
gates something. Public API is a promise to the dependent packages, and the test initializers on the transports are the
entry to the test-anchor trust branch ([DIP-RES-03](../areas/resolver.md#dip-res-03-the-production-trust-check-contains-a-test-anchor-branch)). `@unchecked` stops the compiler from checking the day a mutable field
is added.

**See also.** [CC-CORE-09](../areas/policy-core.md#cc-core-09-dead-and-test-only-code-ships) (the dead-code count behind [ISP-CORE-02](../areas/policy-core.md#isp-core-02-public-surface-exists-for-tests-and-tools)), [CC-MDL-10](../areas/app-models.md#cc-mdl-10-dead-and-unused-code).

### I8. What already works

No finding belongs to this pattern. These are the places where the audit found the principle met, and they are the
shape the rewrite copies.

- **The service gives each role its own listener and interface.** `LifecycleRPC` has two requirements, so the Endpoint
  Security extension can only report lifecycle, and a forged exit event cannot reach the agent surface
  ([`AgentIPC.swift:558-573`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L558), [`ProviderIPC.swift:385-399`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L385),
  [`ProcessLifecycle.swift:1-14`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L1)). The split of `AgentRPC` and
  `ProviderRPC` extends this design.
- **Consumer-owned ports with one to two requirements.** The daemon has ports for the Keychain, generation counter, network
  path, Wi-Fi name, downloader and checkpoint writer ([`NetworkDiscovery.swift:24-33`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L24),
  [`KeychainKeyProvider.swift:14`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L14)). The platform has small ports for every I/O edge
  ([`DNSProxyFlows.swift:6-21`](../../../filter-platform/DNSProxyFlows.swift#L6)). The service owns `ApplePlatformVerifying`
  ([`TrafficControls.swift:28-30`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L28)). Geo owns `GeoDownloading`
  ([`GeoUpdater.swift:5-7`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L5)) and monitor owns the anti-rollback counter port
  ([`Generation.swift:12-16`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L12)).
- **Five packages depend on nothing in the repository.** `PolicyCore`, `identity`, `monitor`, `geo` and `updater` are testable
  alone, so their interfaces are small by construction (cross-cutting section 1).
- **Some app ports are already at the limit.** `HistorySource` has 2 requirements, `TrafficSource` 5 and `DNSSource` 5.
  `RuleEditorView` takes a `RuleStore` and edits a `RuleDraft`, which is the narrow-dependency shape the other 61 views lack
  ([`RuleEditorView.swift:58-82`](../../../app/Sources/OpenConnectionKit/Views/RuleEditorView.swift#L58)).

## 3. Proposed capability set

The area documents propose capability protocols under several names. This section merges them into one set. Counts come
from the code at `1464e3b`. A requirement is a `func`, `var` or `init` in a protocol body, including `@objc optional` ones and ones that have a
default body in an extension. The split follows the callers, never the size: requirements that one caller uses together stay together.

### 3.1 The wide surfaces today

| Surface | Requirements | Callers | Largest slice one caller uses |
|---|---:|---|---|
| `AgentRPC` | 41 (36 required, 5 `@objc optional`) | `AgentClient`, for `AlertCoordinator`, `RuleStore`, `MonitorModel`, `DNSDashboardModel` and the CLI | 23 (`RuleStore`). Alerts use 6, the monitor 7, DNS 4, the CLI 16. |
| `ProviderRPC` | 11 | the filter bridge and the DNS proxy sinks | 7 (DNS, with `ready`). The filter bridge uses 5. |
| `LifecycleRPC` | 2 | the Endpoint Security sender | 2. This is the model. |
| `ConfigurationBackend` | 24 (6 without a default, 18 with a default body) | `RuleStore` | 24, for six features |
| `PromptSource` | 10 (2 without a default, 8 with) | `AlertCoordinator` | 7 |
| `ServiceAPI` | 20 (3 with a throwing default) | 15 CLI commands | 4 (`restore-model`) |
| `PolicyCoordinator` public declarations | 28 | `AgentEndpoint`, `ProviderSession`, the daemon | 7 (`ProviderSession`) |
| `AppModel` public declarations | 45 | 61 views and the scene composition | 12 (`MenuBarContent`), 10 (`MainWindowView`) |

### 3.2 What each view group reads from `AppModel`

Distinct top-level members of `AppModel` read by the types in each group, counted from the code. A member passed on whole
(`model: model`) is not counted as a read.

| View group | Types | Members read (distinct) | Most read by one type |
|---|---:|---:|---:|
| Alerts (`AlertViews.swift`) | 6 | 6 | 4 |
| Menu bar | 2 | 14 | 12 |
| Monitor, destinations, map, DNS | 6 | 8 | 5 |
| Dashboard | 1 | 6 | 6 |
| Hot key rows | 2 | 3 | 3 |
| **Activity total** | **17** | **21** | **12** |
| Settings panes and sheets | 18 | 17 | 7 |
| Sections and pages | 8 | 10 | 6 |
| Rule groups and profiles | 7 | 7 | 4 |
| Subscriptions | 3 | 2 | 2 |
| Tools | 3 | 4 | 2 |
| Backup | 2 | 1 | 1 |
| Main window, rules, welcome tour | 3 | 10, 5 and 2 | 10 |
| **Configuration total** | **44** | **28** | **10** |

The two groups share 18 members, so together they read 31 of the 44 public members (45 declarations without the
initializer). The 13 members that no view reads include `router`, `notifier`, `ruleActions` and `dnsTester`. The scene
composition reads 7, among them four start-up functions.

### 3.3 The capability set

| Capability | Requirements (names) | Replaces | Read by | Findings |
|---|---|---|---|---|
| **Wire protocols, agent role (replace `AgentRPC`, 41 = 6 + 6 + 2 + 5 + 6 + 2 + 2 + 3 + 4 + 5)** | | | | |
| `PromptRPC` | `prompts`, `respond`, `respondWithRule`, `cancelPrompt`, `cancelTerminatedPrompts`, `resolveIdentityChange` (6) | 6 of `AgentRPC` | `AlertCoordinator` through `RoutingPromptSource`, and the alert views. No CLI command. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `ConfigurationRPC` | `configurationRevisions`, `configuration`, `updateConfiguration`, `settings`, `updateSettings`, `ruleUsage` (6) | 6 of `AgentRPC` | `RuleStore` (`RuleStoreRemote.swift`). CLI: `export-model`, `restore-model`, `list-preferences`, `read-preference`, `write-preference`, `restrictions`, `rulegroup`, `profile`, `recrypt-config`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `ProfileRPC` | `activeProfile`, `setActiveProfile` (2) | 2 of `AgentRPC` | `RuleStore`. CLI: `profile`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `SubscriptionRPC` | `subscriptions`, `addSubscription`, `removeSubscription`, `setSubscriptionActive`, `updateSubscription` (5) | 5 of `AgentRPC` | `RuleStore` (`Subscriptions.swift`) and the subscription views. CLI: `update-rule-groups`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `TrafficRPC` | `trafficTop`, `trafficSeries`, `trafficConnections`, `trafficOverview`, `trafficGeoSummary`, `hideConnections` (6) | 6 of `AgentRPC`, 1 of them `@objc optional` | `MonitorModel` through `TrafficSource`, the map models (`Geo.swift`). CLI: `log-traffic`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members) |
| `HistoryRPC` | `history`, `hide` (2) | 2 of `AgentRPC` | `MonitorModel` through `HistorySource`. CLI: `log`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members) |
| `ChangeRPC` | `subscribeToChanges`, `unsubscribeFromChanges` (2) | 2 of `AgentRPC` | `RuleStore`, which exports the `AgentChangeReceiver` | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members) |
| `StatusRPC` | `networkStatus`, `filterVerification`, `trafficStatus` (3) | 3 of `AgentRPC` | `RuleStore`, shown by `NetworkStatusSection` and `FilterVerificationSection` in the settings | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `DNSRPC` | `dnsMetrics`, `dnsLog`, `subscribeToDNS`, `unsubscribeFromDNS` (4) | 4 of `AgentRPC`, all `@objc optional` | `DNSDashboardModel` through `DNSSource`. CLI: `dns-log`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `AdminRPC` | `codeRequirements`, `removeCodeRequirement`, `recryptConfiguration`, `logCategories`, `setLogCategory` (5) | 5 of `AgentRPC` | `RuleStore`, shown by `CodeRequirementsSection` and `EncryptionAndLoggingSection`. CLI: `recrypt-config`, `debug-categories`. | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members), [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| **Wire protocols, provider roles (replace `ProviderRPC`, 11 = 1 + 4 + 6)** | | | | |
| `ReadyRPC` | `ready` (1) | `ready` in `ProviderRPC` and in `LifecycleRPC` | all three extension clients (filter bridge, DNS sinks, Endpoint Security sender) before any payload | [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) |
| `FilterDecisionRPC` (extends `ReadyRPC`) | `report`, `evaluate`, `poll`, `retire` (4 + `ready`) | 5 of `ProviderRPC` | `XPCDecisionBridge` in the filter extension | [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) |
| `DNSProxyRPC` (extends `ReadyRPC`) | `observeDNS`, `activeDNSProfile`, `sendDNSMetrics`, `sendDNSLogEntries`, `dnsProxySettings`, `dnsBlockDecisions` (6 + `ready`) | 7 of `ProviderRPC` | the attribution sink, profile source, telemetry sink, block checker and settings loader in `DNSProxyProvider.swift` | [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) |
| `LifecycleRPC` (kept, extends `ReadyRPC`) | `report` (1 + `ready`) | none. It is already narrow. | `XPCLifecycleSender` in the Endpoint Security extension | [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) |
| `FlowAdmission` (a view of `PolicyCoordinator` for providers) | `evaluateProvider`, `providerDecision`, `retireProvider`, `dnsBlockDecision`, `activeProfileProvider`, `currentTime`, `identityGuard` (7) | the 7 of 28 public declarations that `ProviderSession` uses | `ProviderSession` | [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members) |
| **App ports (replace `ConfigurationBackend`, 24 = 6 + 2 + 5 + 3 + 5 + 3)** | | | | |
| `ConfigurationOperations` | `revisions`, `snapshot`, `apply`, `settingsSnapshot`, `pushSettings`, `ruleUsage` (6) | 6 of `ConfigurationBackend` | `RuleStore` | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `ProfileService` | `activeProfile`, `setActiveProfile` (2) | 2 of `ConfigurationBackend` | `RuleStore` | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `SubscriptionService` | `subscriptions`, `addSubscription`, `removeSubscription`, `setSubscriptionActive`, `updateSubscription` (5) | 5 of `ConfigurationBackend` | `RuleStore` (`Subscriptions.swift`) | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `DiagnosticsService` | `networkStatus`, `filterVerification`, `trafficStatus` (3) | 3 of `ConfigurationBackend` | `RuleStore`, settings status sections | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `ServiceAdministration` | `codeRequirements`, `removeCodeRequirement`, `recryptConfiguration`, `logCategories`, `setLogCategory` (5) | 5 of `ConfigurationBackend` | `RuleStore`, settings security and logging sections | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `ChangeStream` | `subscribeToChanges`, `unsubscribeFromChanges`, `setChangeHandler` (3) | 3 of `ConfigurationBackend` | `RuleStore` | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports), [ISP-MDL-02](../areas/app-models.md#isp-mdl-02-models-are-wired-after-init-through-public-mutable-closures) |
| **App ports (replace `PromptSource`, 10 → 7)** | | | | |
| `PromptQueue` | `fetchRequests`, `respond(to:action:rule:rememberIdentity:)`, `storesRules` (3) | 5 of `PromptSource`, as the three `respond` overloads become one | `AlertCoordinator` | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `PromptCancellation` | `cancelsViaService`, `cancel`, `cancelAllEnded` (3) | 3 of `PromptSource` | `AlertCoordinator` | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| `IdentityChangeResolution` | `resolveIdentityChange` (1) | 2 of `PromptSource`. `resolvesIdentityChange` is `request.identityChange != nil` in `AgentClient` and needs no requirement. | `AlertCoordinator` | [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) |
| **CLI (replace `ServiceAPI`, 20 = 6 + 1 + 4 + 2 + 2 + 2 + 2 + 1)** | | | | |
| `ConfigurationEditing` | `revisions`, `configuration`, `updateConfiguration`, `settings`, `updateSettings`, `recryptConfiguration` (6) | 6 of `ServiceAPI` | `export-model`, `restore-model`, `list-preferences`, `read-preference`, `write-preference`, `restrictions`, `rulegroup`, `profile`, `recrypt-config` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `ProfileSelecting` | `activeProfile`, `setActiveProfile` (2) | 2 of `ServiceAPI` | `profile` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `SubscriptionUpdating` | `subscriptions`, `updateSubscription` (2) | 2 of `ServiceAPI` | `update-rule-groups` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `HistoryReading` | `history` (1) | 1 of `ServiceAPI` | `log` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `TrafficReading` | `trafficConnections`, `trafficTop`, `trafficOverview`, `trafficGeoSummary` (4) | 4 of `ServiceAPI` | `log-traffic`. No command calls `trafficGeoSummary` today. | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `LogCategoryEditing` | `logCategories`, `setLogCategory` (2) | 2 of `ServiceAPI` | `debug-categories` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `DNSReading` | `dnsMetrics`, `dnsLog` (2) | 2 of `ServiceAPI`, both with throwing defaults | `dns-log` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| `CallerIdentity` | `principal` (1) | 1 of `ServiceAPI` | `export-model`, `restrictions` | [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) |
| **Construction bags** | | | | |
| `ServiceDependencies` (required members, one test builder) | the 10 to 13 collaborators of the six service initializers, grouped by role | optional parameters that answer `unavailable` | `AuthenticatedAgentListener`, `AuthenticatedProviderListener`, `AgentEndpoint`, `ProviderSession`, `PolicyCoordinator`, `ConfigurationService` | [ISP-SVC-03](../areas/service.md#isp-svc-03-constructors-take-10-to-13-optional-collaborators) |
| `Output`, `Files`, `Clock`, `Identity` | `stdout`, `stderr` / `readFile`, `writeFile`, `readStandardInput` / `now`, `sleep`, `timeZone` / `currentUserID`, `userIDForName`, `clientOrigin`, `installedService` | 12 of the 14 stored properties of `CLIEnvironment`. `connect` and `environment` stay. | each CLI command takes the groups it uses | [ISP-CLI-02](../areas/cli.md#isp-cli-02-clienvironment-is-a-bag-of-14-members-for-commands-that-use-two-to-four) |
| `TimeSeams`, `NetworkSeams`, `GeoSeams` | `clock`, `timer`, `subscriptionTimer` / `fetcher`, `networkSource`, `wifiNames` / `geoDownloader`, `geoTimer`, `geoStartDelay`, `geoCheckInterval`, `geoPolicy` | 11 of the 15 stored properties of `HostEnvironment`. The other 4 (`liveness`, `originClassifier`, `generationCounter`, `persistConfigurationKey`) stay. | `DaemonRuntime`, daemon tests | [ISP-DMN-01](../areas/daemon.md#isp-dmn-01-hostenvironment-has-14-optional-seams-and-daemonruntime-exposes-13-collaborators-publicly) |
| **Narrow views of a producer** | | | | |
| `RuleMatcher` (owned by [SRP-CORE-01](../areas/policy-core.md#srp-core-01-policyengine-holds-seven-reasons-to-change)) | "is this rule enabled for this flow", "which names does this rule match" | `DNSBlockMatcher` reading `engine.options`, `engine.policy`, `effectiveDestinationNames` and a static matcher | `PolicyEngine`, `DNSBlockMatcher` | [ISP-CORE-01](../areas/policy-core.md#isp-core-01-dnsblockmatcher-reaches-into-the-internals-of-policyengine) |
| `SubscriptionCatalog`, `SubscriptionSchedule`, `SubscriptionRunner` | `add`, `remove`, `setActive` and a read of the records / `dueIDs`, `nextWake` / `update` | 6 of the 8 methods of the updater actor, plus the 4 `store.load()` calls in the daemon. `statuses()` and `updateDue(policy:)` have no production caller and are deleted or move to tests. | `SubscriptionManager`, `SubscriptionScheduler` | [ISP-SUB-01](../areas/subscriptions.md#isp-sub-01-the-updater-actor-has-nine-public-methods-for-three-consumers-and-the-daemon-reads-the-store-behind-it) |
| `DNSProxySettingsPublisher` and `configureDNSProxy(_:)` (one intent that stores and publishes once) | one capability value, built in the root | `controller.onProxySettings`, the settable `dnsProxySettings`, the four public `…Step` members, and the closure in `main.swift` | `DeploymentActivator`, `main.swift` | [ISP-DEP-01](../areas/deployment.md#isp-dep-01-the-activator-reaches-through-the-controllers-published-state-and-settable-members), [ISP-MDL-03](../areas/app-models.md#isp-mdl-03-the-composition-reaches-through-appmodel) |
| `UpdateController` with its install target as a constructor argument | `install`, `rollbackToPrevious` with no target parameter | `public let store` and the `over:` parameters | the app's update model | [ISP-UPD-01](../areas/updater.md#isp-upd-01-updatecontroller-exposes-its-store-and-a-test-only-install-target) |
| **Typed values** | | | | |
| `AuditToken` | validates its length at construction, with named factories for the trusted sources (own process, Network Extension flow, XPC connection) | bare `Data` in the resolvers and in `AuditFlowInput` | `TrustedFlowResolver`, `AuditProcessIdentity`, `CodeSignatureChecker` | [ISP-IDN-01](../areas/identity.md#isp-idn-01-audit-tokens-are-bare-data-and-their-provenance-is-a-comment) |
| `ResolverEndpoint` as an enum | `udp(host, port)`, `tls(host, port, serverName, pin)`, `https(url, pin, bootstrap)` | one struct with seven fields and nine guards | the resolver transports | [ISP-RES-01](../areas/resolver.md#isp-res-01-resolverendpoint-is-one-struct-for-five-protocols) |
| `NavigationRequest` with a rules case that carries the search text | one case, written to the model before the window opens | `.openConnectionShowRules` with a string payload | `MonitorView`, `MenuBarView`, `AlertViews` (writers), `MainWindowView` (reader) | [ISP-ACT-02](../areas/app-views-activity.md#isp-act-02-navigation-to-rules-is-a-notification-with-a-string-payload) |
| Typed results from model methods, one presenter | `Result` values, no shared `error` binding or `notice` | `@Binding var error`, `model.notice`, `sim.notice` | `GroupViews`, `RulesView`, `ToolViews`, `SettingsView` | [ISP-CFG-02](../areas/app-views-configuration.md#isp-cfg-02-errors-and-outcomes-travel-through-shared-mutable-fields) |
| **Contract module** | | | | |
| `PolicyWire` (target) | see section 3.5 | the wire half of `PolicyService` | `OpenConnectionKit`, `AgentClient`, `OpenConnectionCLI`, `FilterPlatform`, `EndpointSecurityPlatform`, `PolicyService`, `DaemonHost` | [ISP-SVC-01](../areas/service.md#isp-svc-01-one-module-is-both-the-server-and-the-contract-every-client-links), [DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library) |
| **View-facing models and values (replace `AppModel` in 61 views)** | | | | |
| `SettingsStore` (a binding to the sections of `AppSettings`) | `settings` read and write, one binding per section (control center, alerts, notifications, DNS, monitor, security) | `model.store.settings` and `$store.settings.x.y` chains: 21 in the activity views, 105 in `SettingsView.swift` | the 12 configuration views that read only `store`, and most other views | [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it), [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it) |
| `RuleStore`, passed directly (the `RuleEditorView(store:)` shape) | `rules`, `groups`, `profiles`, `activeProfileID`, `editingLocked`, `isRemote`, and the group, rule and subscription intents | `model.store.<member>` for rules, groups and subscriptions. `store` is read by 13 activity and 36 configuration views. | rules, groups, profiles and subscription pages | [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it), [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it) |
| `ProtectionControl` | `filterEnabled`, `operationMode`, `blockAllTraffic`, and their intents | 3 members of `AppModel` | `GlobalControls`, `ProtectionCommands`, `BlockAllBanner`, `GeneralPane`, `WelcomeTourView`, `RulesContentView`, `MenuBarLabel`, `MenuBarContent` (2 + 6 views) | [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it), [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) |
| `ProfileController`, passed directly | `profiles`, `active`, `activeProfileName`, `activateProfile` | 3 members of `AppModel` | alert, menu bar, settings and group views (3 + 6 views) | [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it), [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) |
| `WindowNavigation` (action values) | `openWindow(_:)`, `openSettings(_:)`, `navigate(_ request: NavigationRequest)` | `windowOpener`, `settingsOpener`, `settingsPane`, `navigation`, `ruleSearchRequest`, `pendingSubscriptionURL` and `handle(_:)` (7 members) | 5 activity and 7 configuration views | [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it), [ISP-ACT-02](../areas/app-views-activity.md#isp-act-02-navigation-to-rules-is-a-notification-with-a-string-payload), [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) |
| `AlertCoordinator`, `MonitorModel`, `DestinationsScreenModel`, `DNSDashboardModel`, `ActivationModel`, `BackupController`, `UpdateModel`, `HotKeyCoordinator`, `TemporaryVerdicts`, passed directly | the members the screen already reads from each | `alerts` (7 + 1 views), `monitor` (8 + 2), `destinations` (1 + 2), `dns` with `runDNSTest` and `dnsTestResult` (2 + 1), `activation` and `service` (2 + 7), `backup` (2), `updates` with `checkForUpdates` (1), `hotKeys` with `applyHotKeys` (3), `verdicts` (2) | the screen that shows each | [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it), [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) |
| Sample mode out of the views | none. The store's intents refresh the sample workspace themselves ([SRP-CFG-09](../areas/app-views-configuration.md#srp-cfg-09-22-call-sites-remember-a-follow-up-simulationrefresh-and-about-ten-omit-it)). | `model.simulation` (3 activity and 9 configuration views) | none | [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it), [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) |
| `ListFetching`, held by the subscription controller | `fetch(url:)` (1) | `model.fetcher` read by `BlocklistInspector` and `NewBlocklistSheet` | the subscription controller, not the view ([SRP-CFG-03](../areas/app-views-configuration.md#srp-cfg-03-blocklist-add-and-update-are-orchestrated-twice-inside-views-including-the-download)) | [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) |
| Scene composition moved to a root | `installActivatorFactory`, `connectToInstalledService`, `installBuiltInBlocklistsOnce`, `startBackgroundTasks` | 4 of the 7 members that `OpenConnectionScenes` reads | the launch, not a view ([DIP-MDL-01](../areas/app-models.md#dip-mdl-01-there-is-no-composition-root)) | [ISP-MDL-03](../areas/app-models.md#isp-mdl-03-the-composition-reaches-through-appmodel) |

Other app ports stay as they are: `HistorySource` (2), `TrafficSource` (5), `DNSSource` (5) and `SystemExtensionActivating` (6)
are within the limit. `SoftwareUpdating` has 8 requirements, so rule 1 asks for a recorded reason or a split.

### 3.4 Do the splits add up

| Today | Requirements | After | Check |
|---|---:|---|---|
| `AgentRPC` | 41 | ten capability protocols of 2 to 6 | 6 + 6 + 2 + 5 + 6 + 2 + 2 + 3 + 4 + 5 = 41 |
| `ProviderRPC` | 11 | `ReadyRPC` 1, `FilterDecisionRPC` 4, `DNSProxyRPC` 6 | 1 + 4 + 6 = 11 |
| `ConfigurationBackend` | 24 | six ports of 2 to 6 | 6 + 2 + 5 + 3 + 5 + 3 = 24 |
| `PromptSource` | 10 | three ports of 1 to 3, three requirements retired | 3 + 3 + 1 = 7 |
| `ServiceAPI` | 20 | eight capabilities of 1 to 6 | 6 + 1 + 4 + 2 + 2 + 2 + 2 + 1 = 20 |

The agent capabilities and the app ports are two views of the same split. The wire protocols are what the service
implements and what `NSXPCInterface` is built from. The app ports are what a model holds. `AgentClient` implements the
wire protocols once and conforms to each app port with a thin forward, as it does today. The `@objc optional` markers
disappear because `DNSRPC` and `TrafficRPC` have no optional requirement of their own. A service that lacks a capability
answers a typed `unavailable` ([LSP-SVC-01](../areas/service.md#lsp-svc-01-optional-rpcs-and-extension-defaults-change-behaviour-silently)).

### 3.5 The wire package

`PolicyWire` is the target that [ISP-SVC-01](../areas/service.md#isp-svc-01-one-module-is-both-the-server-and-the-contract-every-client-links) and [DIP-ARCH-01](../areas/cross-cutting.md#dip-arch-01-the-xpc-wire-contract-lives-inside-the-server-library) ask for. It holds what the processes agree on and nothing
that serves it.

| In `PolicyWire` | Stays in `PolicyService` |
|---|---|
| The capability protocols of section 3.3 (`PromptRPC` through `AdminRPC`, `ReadyRPC`, `FilterDecisionRPC`, `DNSProxyRPC`, `LifecycleRPC`) and `AgentChangeReceiver` | `AgentEndpoint`, `ProviderSession`, `LifecycleEndpoint` and the three `Authenticated…Listener` classes |
| The `Codable` message types: `ConfigurationRevisions`, `ConfigurationChange`, `SettingsSnapshot`, the traffic and DNS queries and replies, `ProviderFlowEnvelope`, `ProviderReport`, `ProcessLifecycleBatch`, `CodeRequirementRecord`, `ActiveProfileState` and the rest of the 106 wire types | `PolicyCoordinator`, `ConfigurationService`, `TrafficStatsHub`, `ApplicationIdentityGuard`, the encrypted stores, `ServiceChangeHub`, `DNSTelemetryHub` |
| `ServiceReplyError`, the `ConfigurationWire` coders and a schema version | `TrafficControls`, `ServiceTicker` and the other server state |
| `PeerCodePin` (used by all five clients) and the service names in one `ServiceNames` declaration ([CC-ARCH-03](../areas/cross-cutting.md#cc-arch-03-service-names-and-bundle-identifiers-are-declared-in-several-places)) | `AuditDNSProcessResolver`, `TrustedFlowResolver` and the other identity-aware resolvers |

What each target needs today, counted by matching the 171 top-level public type names of `PolicyService` in the non-test files
that import it:

| Target | Files importing `PolicyService` | Wire types referenced | Other `PolicyService` symbols referenced |
|---|---:|---:|---|
| `OpenConnectionKit` | 17 | 51 | `PeerCodePin` |
| `AgentClient` | 1 | 57 | `PeerCodePin` |
| `OpenConnectionCLI` | 10 | 30 | `PeerCodePin`, `ProcessAncestryClassifier`, `ServiceSettings` |
| `FilterPlatform` | 4 | 19 | `PeerCodePin`, `Log` |
| `EndpointSecurityPlatform` | 6 | 4 | `PeerCodePin` |
| `DaemonHost` | 6 | 13 | 26, among them `PolicyCoordinator`, `ConfigurationService`, `TrafficStatsHub` and the listeners |

After the move, the five client targets import `PolicyWire` and not `PolicyService`, which is the exit condition of the
wire wave in [fix-waves.md](../fix-waves.md). `AgentClient` moves next to `PolicyWire`. The daemon imports both. The CLI
and the filter extension still need a home for `ProcessAncestryClassifier`, `ServiceSettings` and `Log`, and that choice
belongs to the owner of the service split ([ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members)).

The ports that hide platform APIs (`SecretStore`-style adapters, the clock, files, Security and HTTP) belong to dependency
inversion and are listed in [dependency-inversion.md](dependency-inversion.md).

## 4. Finding index

Every ISP finding in the 15 area documents, with its pattern.

25 findings: 0 High, 16 Medium, 9 Low.

| ID | Severity | Title | Pattern |
|---|---|---|---|
| [ISP-CORE-01](../areas/policy-core.md#isp-core-01-dnsblockmatcher-reaches-into-the-internals-of-policyengine) | Medium | `DNSBlockMatcher` reaches into the internals of `PolicyEngine` | I5 |
| [ISP-CORE-02](../areas/policy-core.md#isp-core-02-public-surface-exists-for-tests-and-tools) | Low | Public surface exists for tests and tools | I7 |
| [ISP-SVC-01](../areas/service.md#isp-svc-01-one-module-is-both-the-server-and-the-contract-every-client-links) | Medium | One module is both the server and the contract every client links | I3 |
| [ISP-SVC-02](../areas/service.md#isp-svc-02-agentrpc-has-41-requirements-and-policycoordinator-about-30-public-members) | Medium | `AgentRPC` has 41 requirements and `PolicyCoordinator` about 30 public members | I2 |
| [ISP-SVC-03](../areas/service.md#isp-svc-03-constructors-take-10-to-13-optional-collaborators) | Medium | Constructors take 10 to 13 optional collaborators | I4 |
| [ISP-PLAT-01](../areas/platform.md#isp-plat-01-one-providerrpc-with-11-requirements-serves-three-different-clients) | Medium | One `ProviderRPC` with 11 requirements serves three different clients | I2 |
| [ISP-DMN-01](../areas/daemon.md#isp-dmn-01-hostenvironment-has-14-optional-seams-and-daemonruntime-exposes-13-collaborators-publicly) | Low | `HostEnvironment` has 14 optional seams and `DaemonRuntime` exposes 13 collaborators publicly | I4 |
| [ISP-IDN-01](../areas/identity.md#isp-idn-01-audit-tokens-are-bare-data-and-their-provenance-is-a-comment) | Medium | Audit tokens are bare `Data` and their provenance is a comment | I6 |
| [ISP-IDN-02](../areas/identity.md#isp-idn-02-most-of-the-result-and-the-path-based-api-have-no-production-reader) | Low | Most of the result and the path-based API have no production reader | I7 |
| [ISP-RES-01](../areas/resolver.md#isp-res-01-resolverendpoint-is-one-struct-for-five-protocols) | Medium | `ResolverEndpoint` is one struct for five protocols | I6 |
| [ISP-RES-02](../areas/resolver.md#isp-res-02-test-only-and-evidence-members-ship-in-production) | Medium | Test-only and evidence members ship in production | I7 |
| [ISP-MON-01](../areas/monitor.md#isp-mon-01-the-public-surface-carries-dead-and-test-only-members) | Low | The public surface carries dead and test-only members | I7 |
| [ISP-GEO-01](../areas/geo.md#isp-geo-01-a-few-public-members-exist-only-for-tests-and-unchecked-sendable-is-probably-not-needed) | Low | A few public members exist only for tests, and `@unchecked Sendable` is probably not needed | I7 |
| [ISP-SUB-01](../areas/subscriptions.md#isp-sub-01-the-updater-actor-has-nine-public-methods-for-three-consumers-and-the-daemon-reads-the-store-behind-it) | Medium | The updater actor has nine public methods for three consumers, and the daemon reads the store behind it | I5 |
| [ISP-UPD-01](../areas/updater.md#isp-upd-01-updatecontroller-exposes-its-store-and-a-test-only-install-target) | Low | `UpdateController` exposes its store and a test-only install target | I5 |
| [ISP-MDL-01](../areas/app-models.md#isp-mdl-01-two-fat-ports) | Medium | Two fat ports | I2 |
| [ISP-MDL-02](../areas/app-models.md#isp-mdl-02-models-are-wired-after-init-through-public-mutable-closures) | Medium | Models are wired after `init` through public mutable closures | I5 |
| [ISP-MDL-03](../areas/app-models.md#isp-mdl-03-the-composition-reaches-through-appmodel) | Low | The composition reaches through `AppModel` | I1 |
| [ISP-ACT-01](../areas/app-views-activity.md#isp-act-01-17-views-take-the-whole-appmodel-and-reach-through-it) | Medium | 17 views take the whole `AppModel` and reach through it | I1 |
| [ISP-ACT-02](../areas/app-views-activity.md#isp-act-02-navigation-to-rules-is-a-notification-with-a-string-payload) | Medium | Navigation to rules is a notification with a string payload | I6 |
| [ISP-CFG-01](../areas/app-views-configuration.md#isp-cfg-01-44-views-take-the-whole-appmodel-and-the-panes-reach-through-it) | Medium | 44 views take the whole `AppModel` and the panes reach through it | I1 |
| [ISP-CFG-02](../areas/app-views-configuration.md#isp-cfg-02-errors-and-outcomes-travel-through-shared-mutable-fields) | Low | Errors and outcomes travel through shared mutable fields | I6 |
| [ISP-CLI-01](../areas/cli.md#isp-cli-01-serviceapi-has-20-requirements-and-every-command-gets-all-of-them) | Medium | `ServiceAPI` has 20 requirements and every command gets all of them | I2 |
| [ISP-CLI-02](../areas/cli.md#isp-cli-02-clienvironment-is-a-bag-of-14-members-for-commands-that-use-two-to-four) | Low | `CLIEnvironment` is a bag of 14 members for commands that use two to four | I4 |
| [ISP-DEP-01](../areas/deployment.md#isp-dep-01-the-activator-reaches-through-the-controllers-published-state-and-settable-members) | Medium | The activator reaches through the controller's published state and settable members | I5 |

## 5. Rewrite rules

1. **One capability protocol per group of callers, at most 7 requirements.** `AgentRPC` becomes the ten protocols of section 3.3, `ProviderRPC` becomes `ReadyRPC`, `FilterDecisionRPC` and `DNSProxyRPC`, `ConfigurationBackend` becomes six app ports, `PromptSource` becomes three, and `ServiceAPI` becomes eight. The split follows who calls, never the size. Requirements that one caller uses together stay together, so a request and the call that cancels it share a protocol. A protocol with more than 7 requirements carries a recorded reason in a list that review owns. Serves FR-26. Answers I2.
   Enforced by: a rule in the planned `deployment/check.py` that counts requirements per protocol (including `@objc optional` ones) against a recorded allow-list.
2. **One interface per role, built from that role's protocol only.** Each extension builds `NSXPCInterface(with:)` from its own protocol (`FilterDecisionRPC`, `DNSProxyRPC`, `LifecycleRPC`), the listener exports only that role's object, and `ReadyRPC` is the shared handshake. The five `@objc optional` requirements become required members of `DNSRPC` and `TrafficRPC`. A service that lacks a capability answers a typed `unavailable`. Serves FR-26, FR-04. Answers I2.
   Enforced by: a role-interface test over the real code-pinned XPC harness (`ServiceHarness` in `policy-service/Tests`, a proposed `ProviderRoleInterfaceTests`) that proves a filter connection cannot call `observeDNS` and a DNS connection cannot call `evaluate`, and the compiler.
3. **The wire contract is its own target.** `PolicyWire` holds the capability protocols, the `Codable` messages, `ServiceReplyError`, the coders, the schema version, `PeerCodePin` and the service names, and holds no actor, store or listener. `AgentClient`, the CLI, `FilterPlatform` and `EndpointSecurityPlatform` import `PolicyWire` and never `PolicyService`. Serves FR-34, FR-28, FR-26. Answers I3.
   Enforced by: the SwiftPM target graph (client manifests do not list `PolicyService`), and a golden test per wire message in `PolicyWire` (a proposed `WireGoldenTests`) that pins the encoded bytes and the schema version.
4. **Views take the model they use or a capability value, never `AppModel`.** No view, view model, component or function signature names the application root outside the composition code. A view that only navigates or opens a window receives an action value (`WindowNavigation`). The 61 views of section 3.2 each take the entries of section 3.3 that they read. Serves FR-25, FR-26. Answers I1.
   Enforced by: a lint in `deployment/check.py` that rejects `AppModel` in any declaration under `Views/` and `Models/` except the composition file, and a test that builds each view with fakes and no `AppModel`.
5. **No member chain through another object.** Views bind to a section of `SettingsStore` and do not write `model.store.settings.controlCenter.x`. Feature models are passed themselves, never reached as `model.monitor.here` from a screen that needs only a fix. Serves FR-25. Answers I1.
   Enforced by: a lint in `deployment/check.py` that rejects chains of three or more members that start at `model.` or `store.` in `Views/`, with a short reviewed allow-list.
6. **Constructors take what they need and refuse to build without it.** A collaborator that the role requires is a non-optional parameter, grouped in a value (`ServiceDependencies`, `TimeSeams`, `NetworkSeams`, `GeoSeams`, `Output`, `Files`, `Clock`, `Identity`). "Missing" is never a run-time `unavailable` for a production role. A model never takes public mutable closures that a `wire()` call fills in after `init`. Serves FR-26, FR-41, FR-30, FR-06. Answers I4, I5.
   Enforced by: the compiler (non-optional parameters), a rule in `deployment/check.py` that flags initializers over 6 parameters and `public var` closure properties on `@Observable` classes, and a characterization test that builds each model with its inputs and answers one alert.
7. **A producer exposes intents, never settable members.** Observable services expose `private(set)` state and one intent per change, and an intent that changes saved or published data stores and publishes once (`configureDNSProxy(_:)`). The updater's install target is a constructor argument, and its store is not public. Consumers hold the narrow view they need (`RuleMatcher`, `SubscriptionCatalog`, `SubscriptionSchedule`, `SubscriptionRunner`) and do not read the producer's internals. Serves FR-27, FR-04, FR-25. Answers I5.
   Enforced by: a lint in `deployment/check.py` for `public var` on `@Observable` controllers, a characterization test that asserts the DNS proxy settings are published once, and a parity test of `DNSBlockMatcher` against `PolicyEngine` over generated policies ([TST-CORE-01](../areas/policy-core.md#tst-core-01-no-test-compares-dnsblockmatcher-with-policyengine)).
8. **A value type carries the property that its consumers rely on.** `AuditToken` validates its length at construction and has named factories for the trusted sources, and the resolvers take `AuditToken`. `ResolverEndpoint` is an enum with one case per protocol. Navigation is a `NavigationRequest` case, never a notification with a string payload. A model method returns a typed result, and one presenter turns it into alert text. Serves FR-22, FR-23, FR-05, FR-07. Answers I6.
   Enforced by: the compiler, unit tests for `AuditToken` (wrong length refused, no public initializer from raw `Data`), a golden decode test for `ResolverEndpoint` over each shipped form, and a lint that rejects `NotificationCenter.default.post(name:` in `Views/` and `@Binding var error` outside a presenter.
9. **Public means used.** `public` is for production consumers. Test access uses `package` or `@testable` from a real test target, test fakes live in a test-support target and never ship, and a member that nothing reads is deleted or given a reader. Serves FR-28, FR-47, FR-36. Answers I7.
   Enforced by: a report in `deployment/check.py` of `public` symbols and protocol requirements with zero non-test references, run in the planned CI, and the package boundary of a test-support target that only test targets depend on.
10. **Optional capabilities are separate protocols.** A requirement that some conformer implements only to throw "unused", or that only a default body uses, marks a protocol to split by client. The default bodies of `ConfigurationBackend`, `PromptSource` and `ServiceAPI` disappear with the split. Serves FR-21, FR-26. Answers I2.
    Enforced by: the compiler once the defaults are gone, the real-service tests that call every capability through `ClientService` ([TST-CLI-02](../areas/cli.md#tst-cli-02-the-only-test-about-the-missing-dns-calls-pins-the-defaults-and-no-test-calls-clientservice-for-them)), and the requirement-count rule of rule 1.
11. **Split by responsibility, and record the exceptions.** A capability that is cohesive stays whole even above 7 requirements, with its reason recorded next to the allow-list. A split that only reduces a count and leaves one caller using several protocols for one task is rejected. Size only triggers a review in [size-review.md](../size-review.md). Serves FR-26, FR-11. Answers I2, I4.
    Enforced by: review, and `deployment/size-report.py` for the size trigger. Nothing automatic can judge cohesion.
