# Liskov substitution

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

**What the principle means for this firewall.** Every implementation of a port behaves the way its callers rely on.
OpenConnection is built from small ports so that the root daemon, the policy service, the DNS proxy, the updater and the
app can run in tests without the kernel, the Keychain, the network or the system extension manager. That only works if
the fake that a test substitutes keeps the contract of the adapter that production runs. When it does not, a test
passes against behaviour the real adapter does not have, and the gap sits at the edges that matter for security:
a failed read, a refused update, a missing key, a cancelled query, a path that cannot be read. This document also covers
default bodies in protocol extensions, which let an adapter compile without a requirement, and decoded values that mean
something other than their type says.

This document merges the 16 LSP findings of the area documents and adds no finding of its own. Every ID links to the
area document that states it. Related findings filed under other prefixes appear as "see also" only and are not part of
the index. The code was read at `1464e3b` with `git show 1464e3b:<path>`.

## 1. Verdict by area

| Area | Verdict | Worst offender | One-line reason |
|---|---|---|---|
| [Policy core](../areas/policy-core.md) (CORE) | Mixed | [LSP-CORE-01](../areas/policy-core.md#lsp-core-01-the-model-structs-decode-into-states-the-engine-later-rejects) | `Rule`, `Policy` and `Destination` decode into states the engine rejects, and `VendorValueLimits` is tested but never called. |
| [Service](../areas/service.md) (SVC) | Mixed | [LSP-SVC-01](../areas/service.md#lsp-svc-01-optional-rpcs-and-extension-defaults-change-behaviour-silently) | Optional RPCs and a default `attribution` change behaviour silently, and an unknown DNS outcome decodes as `dropped`. |
| [Daemon](../areas/daemon.md) (DMN) | Mixed | [LSP-DMN-01](../areas/daemon.md#lsp-dmn-01-five-ports-have-fakes-and-no-shared-contract-suite-and-one-adapter-is-never-run) | Five ports have a real adapter and fakes, no shared suite, and the Keychain write backend never runs. |
| [Identity](../areas/identity.md) (IDN) | Good | [LSP-IDN-01](../areas/identity.md#lsp-idn-01-the-live-isalive-answers-can-the-kernel-give-a-path-not-is-the-process-alive) | One seam, but the live `isAlive` answers a different question than its name. |
| [Resolver](../areas/resolver.md) (RES) | Mixed | [LSP-RES-01](../areas/resolver.md#lsp-res-01-httpsdnstransport-is-a-partial-conformer-and-no-contract-suite-runs-across-transports) | `HTTPSDNSTransport` rejects every endpoint but DoH, and cancellation has two representations. |
| [Monitor](../areas/monitor.md) (MON) | Mixed | [LSP-MON-01](../areas/monitor.md#lsp-mon-01-generationcounterstore-has-five-conformers-and-no-shared-contract-suite) | `GenerationCounterStore` guards anti-rollback and its conformers never run the same cases. |
| [Geo](../areas/geo.md) (GEO) | Good | [LSP-GEO-01](../areas/geo.md#lsp-geo-01-the-geodownloading-contract-is-a-comment-and-has-no-shared-suite) | One-requirement port, contract written as a comment and not run against every conformer. |
| [Updater](../areas/updater.md) (UPD) | Mixed | [LSP-UPD-01](../areas/updater.md#lsp-upd-01-the-two-preferencesstore-conformers-disagree-on-failure-and-load-cannot-fail) | `PreferencesStore.load()` cannot fail, so an unreadable file becomes a fresh start. |
| [App models](../areas/app-models.md) (MDL) | Mixed | [LSP-MDL-01](../areas/app-models.md#lsp-mdl-01-protocol-extensions-give-observable-defaults-to-requirements) | Four ports carry default bodies with observable effects, and the load failure of `ConfigurationPersisting` is never tested. |
| [App views: configuration](../areas/app-views-configuration.md) (CFG) | Good | [LSP-CFG-01](../areas/app-views-configuration.md#lsp-cfg-01-two-identities-come-from-hashvalue-or-a-built-string) | No protocols here. Two view identities come from `hashValue` or a built string. |
| [CLI](../areas/cli.md) (CLI) | **Weak** | [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported) | Three `ServiceAPI` defaults throw "not supported", so the production `ClientService` inherits them (BUG-CLI-01). |

Four area documents record no LSP finding: platform, subscriptions, deployment and app views: activity. Their area
documents say "None found" after checking the conformers. Platform has 8 protocols with fakes and no suite, which its
documents file as a test finding ([TST-PLAT-04](../areas/platform.md#tst-plat-04-no-contract-suite-for-protocols-with-several-conformers)). The
cross-cutting document has no LSP finding either.

**Overall: Mixed.** 16 findings: 0 High, 6 Medium, 10 Low.

## 2. Systemic patterns

### L1. Ports with several conformers have no shared contract suite

**What it is here.** A port is declared in one package. A real adapter, one or more fakes and sometimes an in-memory
store implement it. Each conformer is tested alone, and the contract lives in a comment. No test runs the same cases
against all of them, so a fake can drift without a failing test (rule FR-19, section 3 lists all 53 ports).

- `NetworkPathSource` documents that the handler runs "once at start and then on every change". `SystemNetworkPathSource.start` does that, `FakePathSource.start` stores the handler and reports nothing
  ([`NetworkDiscovery.swift:24-33`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L24), `DaemonFeatureTests.swift:17`). `KeychainGenerationBackend` says it is not exercised by the tests.
- `GeoDownloading` states three duties in a comment: refuse redirects away from the allowed host, throw `GeoError.notFound` on 404, stop at `maximumBytes`
  ([`GeoUpdater.swift:3-7`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L3)). The real adapter is tested in the daemon package. Two private fakes in two packages never run those cases
  ([`GeoSupport.swift:33`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L33)).
- `GenerationCounterStore` has four conformers at this commit: `FileGenerationCounter`, `InMemoryGenerationCounter`, the daemon's `ProtectedGenerationCounter` and a test double
  ([`Generation.swift:12-69`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L12), [`GenerationCounters.swift:33`](../../../daemon-host/Sources/DaemonHost/GenerationCounters.swift#L33)).
  The anti-rollback guarantee needs every one to behave the same at the edges.
- `DNSExchangeTransport` is implemented by `NetworkDNSTransport` and `HTTPSDNSTransport`. The second throws `invalidEndpoint` for every UDP endpoint, and the protocol does not say which
  endpoints a conformer must serve ([`Model.swift:59-61`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L59), [`HTTPSTransport.swift:46`](../../../dns-resolver/Sources/DNSResolver/HTTPSTransport.swift#L46)).
- `ResponsibleProcess.Environment.isAlive` has the contract "whether the full token still names a live process". The live value returns `false` whenever the kernel cannot give a path, and the tests
  substitute `alive: { _ in true }` ([`ResponsibleProcess.swift:15-16`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L15)).
- `InstallFileOps` has `DefaultInstallFileOps`, `FailingOps` and `FlakyOps`. Nothing pins that a `move` onto an existing path fails, and the installer's fallback depends on it
  ([`Installer.swift:5-23`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L5)).

**Findings.** [LSP-DMN-01](../areas/daemon.md#lsp-dmn-01-five-ports-have-fakes-and-no-shared-contract-suite-and-one-adapter-is-never-run),
[LSP-GEO-01](../areas/geo.md#lsp-geo-01-the-geodownloading-contract-is-a-comment-and-has-no-shared-suite),
[LSP-MON-01](../areas/monitor.md#lsp-mon-01-generationcounterstore-has-five-conformers-and-no-shared-contract-suite),
[LSP-RES-01](../areas/resolver.md#lsp-res-01-httpsdnstransport-is-a-partial-conformer-and-no-contract-suite-runs-across-transports),
[LSP-UPD-02](../areas/updater.md#lsp-upd-02-installfileops-has-three-conformers-and-no-contract-suite),
[LSP-IDN-01](../areas/identity.md#lsp-idn-01-the-live-isalive-answers-can-the-kernel-give-a-path-not-is-the-process-alive).

**Why it matters for a firewall.** The fakes carry the tests of the daemon, the service and the updater. A fake that
keeps a contract the real adapter breaks hides exactly the cases that decide a security outcome: whether attribution
is dropped for a live process, whether a rolled-back statistics store is detected, whether a download from the wrong
host is refused.

**See also.** [TST-MDL-05](../areas/app-models.md#tst-mdl-05-fakes-live-in-test-files-and-there-are-no-contract-suites), [TST-RES-02](../areas/resolver.md#tst-res-02-no-contract-suite-across-transports-and-catch--accepts-any-error),
[TST-PLAT-04](../areas/platform.md#tst-plat-04-no-contract-suite-for-protocols-with-several-conformers), [DIP-PLAT-04](../areas/platform.md#dip-plat-04-a-test-double-ships-in-the-endpoint-security-extension-es)
(`FakeProcessLifecycleSource` ships in the Endpoint Security extension), [TST-DEP-03](../areas/deployment.md#tst-dep-03-the-conversion-is-tested-in-a-different-compile-context-than-it-ships-in).
Claims of `@unchecked Sendable` sit on many conformers (`SystemNetworkPathSource`, `GeoDatabaseProvider`, `InMemoryGenerationBackend`, the test fakes). The audit files them under
[DIP-MDL-04](../areas/app-models.md#dip-mdl-04-process-wide-mutable-state-and-environment-switches), [ISP-GEO-01](../areas/geo.md#isp-geo-01-a-few-public-members-exist-only-for-tests-and-unchecked-sendable-is-probably-not-needed),
[SRP-IDN-03](../areas/identity.md#srp-idn-03-codesignaturechecker-is-adapter-classifier-and-two-caches-in-one-class) and [CC-ARCH-04](../areas/cross-cutting.md#cc-arch-04-six-packages-build-in-swift-5-language-mode).
The claim is a substitution promise too: the conformer says it is safe to share, and no suite checks it.

### L2. Requirement defaults that silently do or refuse

**What it is here.** A protocol extension gives a requirement with an observable effect an empty or refusing body. An
adapter that forgets the requirement still compiles, and the omission cannot be seen.

- `ServiceAPI` has three default bodies that throw `CLIError.unsupported`. `ClientService` omits all three, so `dns-log` and the geo summary always fail against a service that supports them
  ([`Environment.swift:34-38`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L34)). This is how BUG-CLI-01 shipped.
- `PromptSource`, `ConfigurationBackend`, `TrafficSource` and `SystemExtensionActivating` carry defaults. A default `respond(...rule:)` returns an empty `PromptOutcome` and drops the rule, a default
  `cancel` reports the request as cancelled, and `ConfigurationBackend` has 18 default bodies that throw "does not offer this"
  ([`Services.swift:229-240`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L229), [`Services.swift:335-355`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L335),
  [`Geo.swift:119-121`](../../../app/Sources/OpenConnectionKit/Models/Geo.swift#L119), [`Services.swift:60-62`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L60)).
- `AgentRPC` has five `@objc optional` requirements, and `GeoLocationProviding` gives `attribution` the default `nil`. A fake without `dnsMetrics` gets no reply and no error, and a provider that forgets
  `attribution` drops the text that the data licence requires ([`AgentIPC.swift:146-159`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L146), [`TrafficGeo.swift:42-45`](../../../policy-service/Sources/PolicyService/TrafficGeo.swift#L42)).

**Findings.** [LSP-MDL-01](../areas/app-models.md#lsp-mdl-01-protocol-extensions-give-observable-defaults-to-requirements),
[LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported),
[LSP-SVC-01](../areas/service.md#lsp-svc-01-optional-rpcs-and-extension-defaults-change-behaviour-silently).

**Why it matters for a firewall.** A rule the user answered is stored or it is lost, and the user is told which. A
default `PromptOutcome()` says nothing was stored and nothing went wrong. A CLI that says "not supported" about a
service that supports the call sends an operator to the wrong conclusion about what the daemon can do.

**See also.** [BUG-CLI-01](../areas/cli.md#bug-cli-01-dns-log-and-the-geo-summary-always-fail-against-the-real-service) (the defect this pattern caused),
[TST-CLI-02](../areas/cli.md#tst-cli-02-the-only-test-about-the-missing-dns-calls-pins-the-defaults-and-no-test-calls-clientservice-for-them) (the only test pins the defaults).

### L3. A port cannot express failure, so the double succeeds where production fails

**What it is here.** The requirement's signature has no way to say "unreadable" or "cancelled", or the caller turns the
throw into an empty value. The in-memory double never fails, so every test sees the happy path.

- `PreferencesStore.load()` and `save(_:)` do not throw. `FilePreferencesStore.load` returns `UpdatePreferences()` on any error and `save` ignores every error. All controller tests use
  `InMemoryPreferencesStore` ([`Preferences.swift:25-52`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L25)).
- `ConfigurationPersisting.load()` throws for a bad file, but the only consumer calls `try? persistence.load()`. Only `InMemoryPersistence` is tested, and no test exercises the throw
  ([`RuleStore.swift:56-80`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L56)).
- A cancelled task throws `CancellationError`, while a cancelled `NWConnection` state yields `ResolverError.cancelled`. A caller that handles one logs a cancelled query as a failure
  ([`NetworkTransport.swift:91`](../../../dns-resolver/Sources/DNSResolver/NetworkTransport.swift#L91), `99`).

**Findings.** [LSP-UPD-01](../areas/updater.md#lsp-upd-01-the-two-preferencesstore-conformers-disagree-on-failure-and-load-cannot-fail),
[LSP-MDL-02](../areas/app-models.md#lsp-mdl-02-substituting-inmemorypersistence-hides-load-failures),
[LSP-RES-02](../areas/resolver.md#lsp-res-02-cancellation-has-two-representations).

**Why it matters for a firewall.** A failed read that becomes a fresh start is how replay protection and the user's
configuration are lost. The updater forgets the newest accepted date, and the app starts an empty store and overwrites
the file. The tests cannot see either, because the double cannot fail.

**See also.** [BUG-UPD-03](../areas/updater.md#bug-upd-03-replay-protection-is-lost-when-the-preferences-file-is-unreadable-or-cannot-be-written),
[CC-MDL-04](../areas/app-models.md#cc-mdl-04-reads-that-fail-become-empty-and-are-then-written-back), [BUG-MDL-01](../areas/app-models.md#bug-mdl-01-a-configuration-file-that-fails-to-decode-starts-an-empty-store-and-is-then-overwritten).
The policy core store is the counter-example: it throws on a failed read and never overwrites an unreadable file (rule FR-20, `rule-status.md`).

### L4. Decoded or derived values mean something other than their type says

**What it is here.** A value type admits states that its consumer rejects, decodes an unknown case as a known one, or
derives its identity from something that does not stay put. Substituting a decoded value for a constructed one changes
behaviour.

- `Destination` has `value` and `values`, both optional and settable. The engine rejects both-set and neither-set only in `PolicyEngine.init`. `Rule`, `Policy` and `Destination` use synthesized `Codable`, and
  `Configuration.validate()` is a separate call that only the store makes. The CLI reads policy JSON with a plain `JSONDecoder`
  ([`Model.swift:90-96`](../../../policy-core/Sources/PolicyCore/Model.swift#L90), [`Model.swift:108-146`](../../../policy-core/Sources/PolicyCore/Model.swift#L108), [`LSRulesCLI.swift:128-133`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L128)).
- `DNSLogOutcome` decodes with `?? .dropped`, so a future outcome counts as an error. The doc comment on `blocked` says older readers cannot decode it, and the initializer is written so that they can
  ([`DNSTelemetry.swift:130-139`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L130)).
- `ImportKind` uses `hashValue` as its `id`, which changes between launches. `RulesView` builds an editor identity from a rule id plus a floating-point time rendered as a string
  ([`RulesView.swift:149`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L149), [`RulesView.swift:517`](../../../app/Sources/OpenConnectionKit/Views/RulesView.swift#L517)).

**Findings.** [LSP-CORE-01](../areas/policy-core.md#lsp-core-01-the-model-structs-decode-into-states-the-engine-later-rejects),
[LSP-SVC-02](../areas/service.md#lsp-svc-02-an-unknown-dns-outcome-decodes-as-a-real-one),
[LSP-CFG-01](../areas/app-views-configuration.md#lsp-cfg-01-two-identities-come-from-hashvalue-or-a-built-string).

**Why it matters for a firewall.** A policy that decodes fine and fails at engine construction can sit in a file or
a tool until a flow arrives. An unknown outcome shown as `dropped` makes a healthy new outcome look like an attack or
an outage on the DNS dashboard.

**See also.** [CC-SVC-07](../areas/service.md#cc-svc-07-closed-vocabularies-cross-the-wire-as-strings) (closed vocabularies cross the wire as strings), [CC-MDL-05](../areas/app-models.md#cc-mdl-05-errors-are-text-and-codes-are-substrings).

### L5. A tested copy stands in for the production code

**What it is here.** Helpers exist, tests exercise them, and production reimplements the same rule in its own switch.
The test substitutes the copy for the real path.

- `VendorValueLimits.direction(vendorValue:)`, `protocolNumber(vendorValue:)`, `isVendorInternalPriority` and `userFacingPriorityRange` have no production caller. `LSBackupReader` re-implements
  direction (`0 incoming, 1 outgoing, 2 both`) and priority (`0...4`). `testRows5And16And17ImportLimits` tests the unused copy
  ([`VendorValueLimits.swift:9-26`](../../../policy-core/Sources/PolicyCore/VendorValueLimits.swift#L9), [`LSBackupReader.swift:270-286`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L270),
  [`ParityTests.swift:507-516`](../../../policy-core/Tests/PolicyCoreTests/ParityTests.swift#L507)).

**Findings.** [LSP-CORE-02](../areas/policy-core.md#lsp-core-02-vendorvaluelimits-holds-helpers-that-tests-exercise-and-production-never-calls).

**Why it matters for a firewall.** The import limits decide what a foreign backup may inject into the rule set. A
passing test about a helper that the reader never calls protects nothing.

**See also.** The same shape appears where two implementations decide one security question. `DNSBlockMatcher` makes a second, priority-blind block decision beside `PolicyEngine`, and it can
block a name that the engine allows ([BUG-CORE-02](../areas/policy-core.md#bug-core-02-dnsblockmatcher-blocks-a-name-the-engine-allows-when-a-higher-priority-allow-any-rule-exists)).
No test compares the two ([TST-CORE-01](../areas/policy-core.md#tst-core-01-no-test-compares-dnsblockmatcher-with-policyengine)). Lifetime rules are written four times with three rules for a missing token
([OCP-CORE-03](../areas/policy-core.md#ocp-core-03-lifetime-semantics-are-written-four-times-and-the-token-bound-list-five-times)), and the matcher reaches into engine internals
([ISP-CORE-01](../areas/policy-core.md#isp-core-01-dnsblockmatcher-reaches-into-the-internals-of-policyengine)). Neither is an LSP row, because the matcher does not conform to a protocol.

### L6. What already works

These practices are named in the area documents (section 4.3 and section 5) and must be kept.

- **Ports owned by the consumer.** The DNS proxy declares `DNSUpstream`, `DNSFlowIO`, `DNSObservationSink`, `DNSBlockChecking`, `DNSTelemetrySink`, `ProcessLifecycleSender` and `ProcessLifecycleSource` in the module that uses them.
  The platform document checked each against its conformers and found no divergence, including "`close` idempotent, completes a pending `read`". `ApplePlatformVerifying` is the same pattern in the service.
- **Fakes that keep the semantics.** `DoHLink` and `DoHLinkFactory` have a scripted network that tests the pool for retry, GOAWAY and idle behaviour. `InstallFileOps` has failing fakes for each step of the installer.
  `ServiceTimer` has `ManualTimer`, and tests drive every schedule without waiting.
- **Narrow, stated contracts.** `GenerationCounterStore` is one method pair with its limits written out. `ProcessLivenessChecking` says only a definite `false` cancels a prompt.
  `ResponsibleProcess.Environment` turns every race (recycled pid, instance change, dead owner) into a deterministic test.
- **Typed errors that callers switch on.** `ResolverError`, `UpdateError`, `KeyProviderError` and `ConfigurationStoreError` are `Equatable` enums, not strings.
- **Failed reads that stay failures.** `PolicyCore`'s `EncryptedConfigurationStore` throws and never overwrites an unreadable file.
- **Four areas with nothing to report.** Platform, subscriptions, deployment and app views: activity have no LSP finding. Subscriptions has one conformer per port, so FR-19 is N/A there until a second one exists.

## 3. Protocols with more than one implementation

The table lists every protocol in the repository that has two or more conformers at `1464e3b`, counting the production
adapter, production stand-ins (in-memory stores, "unavailable" stubs, demo sources), and fakes in test targets. It
was built by reading each declaration and every type that names the protocol in its inheritance clause. **53 protocols qualify
and none has a contract suite** (rule FR-19 is Open in [rule-status.md](../rule-status.md)). Conformers marked (test) live in test targets,
(prod) in shipped code. A "Contract" cell states what a suite must pin. Where the protocol file already states it, the cell restates it. Otherwise the cell is the minimum the callers rely on.

Notes on the count:

- The name `SubscriptionFetching` is declared twice, in [`Services.swift:298`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L298) and in [`Fetcher.swift:16`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L16). Each has one conformer, so neither is in the table.
- `XPCDNSObservationSink` conforms to four platform protocols (`DNSObservationSink`, `DNSTelemetrySink`, `DNSBlockChecking`, `DNSActiveProfileSource`) through extensions. Each protocol needs its own suite row.
- `ResponsibleProcess.Environment` in the identity package is a struct of closures, not a protocol. It has the same problem ([LSP-IDN-01](../areas/identity.md#lsp-idn-01-the-live-isalive-answers-can-the-kernel-give-a-path-not-is-the-process-alive)) and needs a suite for `live` against `scripted`.
- A conformer found only by its inheritance clause on the same line may be missed if the clause continues on the next line. The count is a floor.

| Area | Protocol | Conformers | Suite | Contract the suite must state |
|---|---|---|---|---|
| CORE | [`ConfigurationKeyProvider`](../../../policy-core/Sources/PolicyCore/EncryptedConfigurationStore.swift#L5) | `KeychainKeyProvider`, `RotatableKeychainKeyProvider` (prod), 6 test keys (`TestKeys`, `FixedKeys` x2, `NoKeys`, `TwoKeys`, `StaticKeys`) | none | The same identifier gives the same key until rotated. An unknown identifier throws a typed error. A key of the wrong length throws `invalidKeyLength`. Nothing prompts. |
| SVC | [`ActiveProfileProviding`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L40) | `ConfigurationService` (prod), `FakeProfiles` (test) | none | Answers the state held now and cannot throw. |
| SVC | [`AgentChangeReceiver`](../../../policy-service/Sources/PolicyService/ChangeNotifications.swift#L38) (`@objc`) | `ChangeReceiver` (prod, app), `Recorder`, `PushRecorder`, `ChangeRecorder` (test) | none | `serviceDidChange` takes `ChangeNotification` JSON. A receiver that subscribed to DNS implements `dnsDidUpdate`. |
| SVC | [`AgentRPC`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L61) (`@objc`) | `AgentEndpoint` (prod), `HoldingEndpoint` (test) | none | Each call replies exactly once. Failures come back in the string slot as `ServiceReplyError` wire codes. A missing optional method gives a typed reply, not silence ([LSP-SVC-01](../areas/service.md#lsp-svc-01-optional-rpcs-and-extension-defaults-change-behaviour-silently)). |
| SVC | [`ApplePlatformVerifying`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L28) | `AuditTokenAppleVerifier` (prod), `ScriptedApple` (test) | none | An id that is not a full audit token, or a process that ended, is not Apple's. |
| SVC | [`ClientOriginClassifying`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L105) | `FixedClientOrigin`, `ProcessAncestryClassifier` (prod) | none | Every pid, including an ended one, gets one `ClientOrigin`. State which. |
| SVC | [`DNSProcessResolving`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L297) | `AuditDNSProcessResolver` (prod), `FakeProcesses` (test) | none | A token that is not `auditTokenByteCount` bytes answers `nil`. |
| SVC | [`DNSQueryIdentityResolving`](../../../policy-service/Sources/PolicyService/DNSBlocking.swift#L45) | `TrustedDNSQueryIdentityResolver` (prod), `FakeIdentities` (test) | none | An unattributable token answers `nil`. A helper is attributed to its responsible application, as filter flows are. |
| SVC | [`DecisionObserver`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L37) | `TrafficStatsHub` (prod), `EventRecorder`, `DecisionRecorder` (test) | none | Returns without blocking and never calls back into the coordinator. |
| SVC | [`GeoLocationProviding`](../../../policy-service/Sources/PolicyService/TrafficGeo.swift#L35) | `GeoDatabaseProvider` (prod, daemon), `FakeGeo` (test) | none | `nil` when there is no database or no range. `attribution` and `attributionURL` are present whenever the licence applies (no default body). |
| SVC | [`ProcessAncestryProviding`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L132) | `KernelProcessAncestry` (prod), `ScriptedAncestry`, `Counting` (test) | none | Nearest parent first, at most 8 levels, ends at pid 1 when reached, `nil` when no chain can be established. |
| SVC | [`ProcessLivenessChecking`](../../../policy-service/Sources/PolicyService/ProcessLiveness.swift#L7) | `AuditTokenLiveness`, `LifecycleBackedLiveness` (prod), 3 scripted (test: 2 `ScriptedLiveness`, `Alive`) | none | `true` while the instance exists, `false` once ended, `nil` when unusable or unknown. Only a definite `false` cancels a prompt. |
| SVC | [`ServiceTimer`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L5) | `SystemServiceTimer` (prod), 2 `ManualTimer` (test) | none | Returns when the deadline is reached on the service clock. Returns early, by throwing `CancellationError` or returning, when cancelled. |
| SVC | [`SubscriptionManaging`](../../../policy-service/Sources/PolicyService/ManagementSeams.swift#L9) | `SubscriptionManager` (prod, daemon), `FakeSubscriptions` (test) | none | Failures are `ServiceReplyError`, or `PolicyError` for invalid input. |
| PLAT | [`DNSActiveProfileSource`](../../../filter-platform/DNSProxyRouting.swift#L119) | `XPCDNSObservationSink` (prod), `Script` (test) | none | `nil` when no profile is active. Throws when unavailable, and the watcher keeps the last known profile. |
| PLAT | [`DNSBlockChecking`](../../../filter-platform/DNSProxyCore.swift#L327) | `XPCDNSObservationSink` (prod), `FakeBlockChecker` (test) | none | One result per query, in order. A missing entry counts as `.unavailable`, which resolves normally. |
| PLAT | [`DNSDatagramIO`](../../../filter-platform/DNSProxyFlows.swift#L12) | `NEUDPFlowIO` (prod), `FakeDatagramFlow` (test) | none | `close` is idempotent and makes a pending `read` complete, normally by throwing. |
| PLAT | [`DNSStreamIO`](../../../filter-platform/DNSProxyFlows.swift#L17) | `NETCPFlowIO` (prod), `FakeStreamFlow` (test) | none | The same as `DNSDatagramIO`, and an empty `read` means the client finished sending. |
| PLAT | [`DNSObservationSink`](../../../filter-platform/DNSProxyCore.swift#L46) | `XPCDNSObservationSink` (prod), `RecordingSink` (test) | none | Returns promptly, honours cancellation, and returns whether the observation was accepted. |
| PLAT | [`DNSTelemetryRecording`](../../../filter-platform/DNSProxyTelemetry.swift#L50) | `DNSTelemetryCollector` (prod), 2 `EventLog` (test) | none | Every `queryBegan` is matched by one `queryEnded`, whatever the outcome. |
| PLAT | [`DNSTelemetrySink`](../../../filter-platform/DNSProxyTelemetry.swift#L277) | `XPCDNSObservationSink` (prod), `FakeSink` (test) | none | `nil` means the service could not be reached. Nothing is retried or queued beyond the collector's bounds. |
| PLAT | [`DNSUpstream`](../../../filter-platform/DNSProxyCore.swift#L18) | `ResolverUpstream`, `DNSRoutedUpstream` (prod), 5 test upstreams | none | The response carries the query's transaction ID and question, or the call throws. |
| ES | [`ProcessLifecycleSender`](../../../endpoint-security/ProcessLifecycleRelay.swift#L5) | `XPCLifecycleSender` (prod), `RecordingSender` (test) | none | `true` only when the service accepted the batch. |
| ES | [`ProcessLifecycleSource`](../../../endpoint-security/ProcessLifecycleSource.swift#L21) | `ESProcessLifecycleSource` (prod, never run), `FakeProcessLifecycleSource` (ships in the extension) | none | `start` twice throws `alreadyStarted`. The handler returns quickly. `stop` is idempotent. |
| DMN | [`GenerationValueBackend`](../../../daemon-host/Sources/DaemonHost/GenerationCounters.swift#L18) | `KeychainGenerationBackend` (prod, never run), `InMemoryGenerationBackend` | none | `read` is `nil` when empty, returns the last write, and a failing write throws. |
| DMN | [`HistoryCheckpointWriter`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L11) | `EncryptedHistoryCheckpointWriter` (prod), `HeldCheckpointWriter`, `RetryingCheckpointWriter` (test) | none | A failed save throws and leaves the previous checkpoint readable. |
| DMN | [`KeychainReadBackend`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L14) | `SecurityKeychainReadBackend`, `UnusedKeychainBackend` (prod), `RecordingKeychain`, `FixedKeychain` (test) | none | A missing item throws `missingItem`, a refusal throws `accessDenied`, and `denyInteraction` is honoured. |
| DMN | [`NetworkPathSource`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L24) | `SystemNetworkPathSource` (prod), `FakePathSource` (test) | none | The handler runs once at `start` and then on every change. `start` again replaces it. `cancel` stops reports ([LSP-DMN-01](../areas/daemon.md#lsp-dmn-01-five-ports-have-fakes-and-no-shared-contract-suite-and-one-adapter-is-never-run)). |
| DMN | [`WiFiNetworkNaming`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L30) | `CoreWLANNames`, `NoWiFiNames` (prod), `FakeWiFi` (test) | none | The name of that interface, or the first Wi-Fi interface for `nil`, and `nil` when unavailable. |
| GEO | [`GeoDownloading`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L5) | `URLSessionGeoDownloader` (prod, daemon), 2 `FakeDownloader` (test) | none | Refuses redirects away from `GeoSource.allowedDownloadHost`, throws `GeoError.notFound` on 404, stops at `maximumBytes` ([LSP-GEO-01](../areas/geo.md#lsp-geo-01-the-geodownloading-contract-is-a-comment-and-has-no-shared-suite)). |
| MON | [`GenerationCounterStore`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L12) | `FileGenerationCounter`, `InMemoryGenerationCounter`, `ProtectedGenerationCounter` (prod), `Flaky` (test) | none | `load` is `nil` before the first store, the last write wins, a failing store surfaces as a throw ([LSP-MON-01](../areas/monitor.md#lsp-mon-01-generationcounterstore-has-five-conformers-and-no-shared-contract-suite)). |
| RES | [`DNSExchangeTransport`](../../../dns-resolver/Sources/DNSResolver/Model.swift#L59) | `NetworkDNSTransport`, `HTTPSDNSTransport` (prod), `ScriptedTransport` (test) | none | Declares which `ResolverEndpoint` kinds it serves, and throws one stated error for the others. Same errors for timeout and cancellation. The original query ID is restored ([LSP-RES-01](../areas/resolver.md#lsp-res-01-httpsdnstransport-is-a-partial-conformer-and-no-contract-suite-runs-across-transports)). |
| RES | [`DoHLink`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L21) | `NWDoHLink` (prod), `ScriptedLink` (test) | none | Callbacks arrive on the given queue, never from inside `send` or `close`. A failed link carries `ResolverError.transport` unless cancelled. |
| RES | [`DoHLinkFactory`](../../../dns-resolver/Sources/DNSResolver/DoHConnectionPool.swift#L26) | `NWDoHLinkFactory` (prod), `ScriptedNetwork` (test) | none | Each call makes a new, unstarted link, and throws for an endpoint it cannot serve. |
| RES | [`DoHWireSession`](../../../dns-resolver/Sources/DNSResolver/HTTPWire.swift#L32) | `HTTP2DoHSession`, `HTTP1DoHSession` (prod) | none | Both apply `DoHResponseValidation`: 2xx only, no redirects, exact DNS media type, at most 65535 bytes. |
| UPD | [`BundleVerifier`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L24) | `SecurityBundleVerifier` (prod), `FakeVerifier`, `CountingVerifier` (test) | none | Refuses with `codeSignatureInvalid` or `teamIDMismatch`, and never returns on a mismatch. |
| UPD | [`InstallFileOps`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L5) | `DefaultInstallFileOps` (prod), `FailingOps`, `FlakyOps` (test) | none | `move` onto an existing path fails. `swap` of missing paths throws. Unsupported `swap` throws a distinguishable error ([LSP-UPD-02](../areas/updater.md#lsp-upd-02-installfileops-has-three-conformers-and-no-contract-suite)). |
| UPD | [`PreferencesStore`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L25) | `FilePreferencesStore`, `InMemoryPreferencesStore` (prod) | none | Unreadable input and a failed write are signalled to the controller, not hidden ([LSP-UPD-01](../areas/updater.md#lsp-upd-01-the-two-preferencesstore-conformers-disagree-on-failure-and-load-cannot-fail)). |
| UPD | [`Unarchiver`](../../../app-updater/Sources/OpenConnectionUpdater/Unarchive.swift#L3) | `DittoUnarchiver` (prod), `FakeUnarchiver` (test) | none | Unpacks into the empty destination and throws on a bad archive. |
| MDL | [`AdminAuthorizing`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L8) | `SystemAdminAuthorizer`, `FixedAuthorizer` (prod), `CountingAuthorizer` (test) | none | Answers `false` on refusal or failure and does not throw. |
| MDL | [`BackupVaulting`](../../../app/Sources/OpenConnectionKit/Models/Backup.swift#L45) | `DirectoryBackupVault` (prod), `MemoryVault` (test) | none | Keeps the newest eight copies and lists them in one stated order. |
| MDL | [`ConfigurationBackend`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L307) | `AgentClient` (prod), `FakeBackend` (test) | none | Optional features answer a typed "unavailable", not a default throw ([LSP-MDL-01](../areas/app-models.md#lsp-mdl-01-protocol-extensions-give-observable-defaults-to-requirements)). |
| MDL | [`ConfigurationPersisting`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L56) | `InMemoryPersistence`, `JSONFilePersistence` (prod) | none | `load` is `nil` for no file and throws for an unreadable one. `save` throws on failure ([LSP-MDL-02](../areas/app-models.md#lsp-mdl-02-substituting-inmemorypersistence-hides-load-failures)). |
| MDL | [`DNSSource`](../../../app/Sources/OpenConnectionKit/Models/DNS.swift#L7) | `AgentClient`, `DemoDNSSource` (prod), `FakeDNS` (test) | none | `unsubscribe` after `subscribe` stops pushes. `setUpdateHandler(nil)` clears the handler. |
| MDL | [`HistorySource`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L273) | `AgentClient`, `StoreHistorySource` (prod) | none | Snapshots are scoped to the viewing owner. `hide` of an unknown flow has one stated result. |
| MDL | [`HotKeyRegistering`](../../../app/Sources/OpenConnectionKit/Models/HotKeys.swift#L60) | `CarbonHotKeys` (prod), `FakeRegistrar` (test) | none | `register` returns `false` when the system refuses. `unregister` is idempotent. |
| MDL | [`PromptSource`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L210) | `AgentClient`, `SimulatedPromptSource`, `RoutingPromptSource` (prod), 4 test sources | none | Answering with a rule either stores it or reports `ruleStored == false`. `storesRules` is true only when the source stores. `cancel` reports only requests it cancelled. |
| MDL | [`SoftwareUpdating`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L48) | `UnconfiguredUpdater`, `PackageUpdater` (prod), `FakeUpdater` (test) | none | `check`, `install` and `rollback` throw a typed error when `configurationProblem` is set. `skip` and `clearSkipped` are reflected by `skippedVersions`. |
| MDL | [`SystemExtensionActivating`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L47) | `NotYetRequestedActivator`, `StubSystemExtensionActivator`, `DeploymentActivator` (prod), 2 test activators | none | `state(of:)` reflects the last `activate` or `deactivate`. `refreshState` is a requirement, not an empty default. `uninstallAll` returns a status line. |
| MDL | [`TrafficSource`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L366) | `AgentClient`, `DemoTrafficSource` (prod), `FakeTraffic`, `Plain` (test) | none | A source without locations answers a typed "unavailable" for `geoSummary`, not a default throw. `hide` returns the count it hid. |
| MDL | [`UserNotifying`](../../../app/Sources/OpenConnectionKit/Models/Notifier.swift#L12) | `SystemNotifier`, `RecordingNotifier` (prod) | none | `post` honours the category switch. `playSound` of an unknown name does nothing and does not throw. |
| CLI | [`ServiceAPI`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8) | `ClientService` (prod), `FakeService`, `Minimal` (test) | none | Every requirement is implemented by the production adapter. No default body. The real-service test calls each ([LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported)). |
| CLI | [`TextSink`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L40) | `HandleSink` (prod), `BufferSink` (test helper in prod target) | none | Writes arrive in call order from any thread and `write` does not throw. |

Three things the table shows.

1. **Production stand-ins are conformers too.** `RecordingNotifier`, `StubSystemExtensionActivator`, `SimulatedPromptSource`, `InMemoryGenerationBackend`, `FixedAuthorizer`
   and `FakeProcessLifecycleSource` ship in production targets. They need the same suite as the adapters they stand in for.
2. **The widest ports are the least pinned.** `PromptSource` has 7 conformers and `SystemExtensionActivating` has 5. `PromptSource` carries the user's answer to a connection prompt.
3. **Area documents under-count the app.** The code shows 12 app protocols with two or more conformers (`AdminAuthorizing`, `BackupVaulting`, `ConfigurationBackend`, `ConfigurationPersisting`, `DNSSource`,
   `HistorySource`, `HotKeyRegistering`, `PromptSource`, `SoftwareUpdating`, `SystemExtensionActivating`, `TrafficSource`, `UserNotifying`). `rule-status.md` (FR-19) says 7, and
   [TST-MDL-05](../areas/app-models.md#tst-mdl-05-fakes-live-in-test-files-and-there-are-no-contract-suites) says `PromptSource` has four implementations. The code supports 12 and 7. The rule-status wording understates, and its conclusion (no suite) holds.

## 4. Finding index

| ID | Severity | Title | Pattern |
|---|---|---|---|
| [LSP-CORE-01](../areas/policy-core.md#lsp-core-01-the-model-structs-decode-into-states-the-engine-later-rejects) | Medium | The model structs decode into states the engine later rejects | L4 |
| [LSP-CORE-02](../areas/policy-core.md#lsp-core-02-vendorvaluelimits-holds-helpers-that-tests-exercise-and-production-never-calls) | Medium | `VendorValueLimits` holds helpers that tests exercise and production never calls | L5 |
| [LSP-SVC-01](../areas/service.md#lsp-svc-01-optional-rpcs-and-extension-defaults-change-behaviour-silently) | Low | Optional RPCs and extension defaults change behaviour silently | L2 |
| [LSP-SVC-02](../areas/service.md#lsp-svc-02-an-unknown-dns-outcome-decodes-as-a-real-one) | Low | An unknown DNS outcome decodes as a real one | L4 |
| [LSP-DMN-01](../areas/daemon.md#lsp-dmn-01-five-ports-have-fakes-and-no-shared-contract-suite-and-one-adapter-is-never-run) | Low | Five ports have fakes and no shared contract suite, and one adapter is never run | L1 |
| [LSP-IDN-01](../areas/identity.md#lsp-idn-01-the-live-isalive-answers-can-the-kernel-give-a-path-not-is-the-process-alive) | Low | The live `isAlive` answers "can the kernel give a path", not "is the process alive" | L1 |
| [LSP-RES-01](../areas/resolver.md#lsp-res-01-httpsdnstransport-is-a-partial-conformer-and-no-contract-suite-runs-across-transports) | Medium | `HTTPSDNSTransport` is a partial conformer and no contract suite runs across transports | L1 |
| [LSP-RES-02](../areas/resolver.md#lsp-res-02-cancellation-has-two-representations) | Low | Cancellation has two representations | L3 |
| [LSP-MON-01](../areas/monitor.md#lsp-mon-01-generationcounterstore-has-five-conformers-and-no-shared-contract-suite) | Low | `GenerationCounterStore` has five conformers and no shared contract suite | L1 |
| [LSP-GEO-01](../areas/geo.md#lsp-geo-01-the-geodownloading-contract-is-a-comment-and-has-no-shared-suite) | Low | The `GeoDownloading` contract is a comment and has no shared suite | L1 |
| [LSP-UPD-01](../areas/updater.md#lsp-upd-01-the-two-preferencesstore-conformers-disagree-on-failure-and-load-cannot-fail) | Medium | The two `PreferencesStore` conformers disagree on failure, and `load()` cannot fail | L3 |
| [LSP-UPD-02](../areas/updater.md#lsp-upd-02-installfileops-has-three-conformers-and-no-contract-suite) | Low | `InstallFileOps` has three conformers and no contract suite | L1 |
| [LSP-MDL-01](../areas/app-models.md#lsp-mdl-01-protocol-extensions-give-observable-defaults-to-requirements) | Medium | Protocol extensions give observable defaults to requirements | L2 |
| [LSP-MDL-02](../areas/app-models.md#lsp-mdl-02-substituting-inmemorypersistence-hides-load-failures) | Low | Substituting `InMemoryPersistence` hides load failures | L3 |
| [LSP-CFG-01](../areas/app-views-configuration.md#lsp-cfg-01-two-identities-come-from-hashvalue-or-a-built-string) | Low | Two identities come from `hashValue` or a built string | L4 |
| [LSP-CLI-01](../areas/cli.md#lsp-cli-01-serviceapi-defaults-make-the-production-service-silently-not-supported) | Medium | `ServiceAPI` defaults make the production service silently "not supported" | L2 |

16 findings: 0 High, 6 Medium, 10 Low. One disagreement: the title of LSP-MON-01 says five conformers, its body lists four, and the code at `1464e3b` has four
(`FileGenerationCounter`, `InMemoryGenerationCounter`, `ProtectedGenerationCounter`, `Flaky`). The code supports four.

## 5. Rewrite rules

1. **One contract suite per port with two or more conformers.** Each package that declares such a port holds a `<Port>ContractTests` file with one parameterised suite. It takes a factory for each conformer, the production adapter included, and adding a conformer includes registering it. Adapters that need the OS (Keychain, Endpoint Security, `NWConnection`) run in a signed integration check, and the rest run on the test host. Serves FR-19. Answers L1, L3.
   Enforced by: the contract tests, and a rule in the planned `deployment/check.py` that lists every protocol with two or more conformers and fails when its suite file is missing.
2. **Name the contract in the protocol's types, not in a comment.** Supported endpoint kinds (`DNSExchangeTransport`), the failure of a read (`PreferencesStore.load() throws`) and the answers for unknown input (`isAlive` returns `Bool?`) are part of the signature. A comment may explain, and it may not be the only place a duty is stated. Serves FR-19, FR-20, FR-37. Answers L1, L3.
   Enforced by: the compiler, and the contract suite of rule 1, which asserts each stated duty.
3. **No default body for a requirement with an observable effect.** A write, a reply, a cancel, a refusal, a flush and an attribution text never get a body in `extension <Protocol>`. Bodies that only forward to another requirement are allowed. Serves FR-21. Answers L2.
   Enforced by: a lint in `deployment/check.py` that flags `{}`, `{ nil }`, `{ [] }`, `{ false }` and `throw` bodies in protocol extensions, with a reviewed allow-list.
4. **An optional capability is its own protocol, or a typed reply.** `ConfigurationBackend` splits into `SubscriptionManaging`-style capability protocols that the app tests by conformance. `ServiceAPI` drops its three defaults. An older service answers a typed `.unavailable`, never silence. Use `@objc optional` only for wire versioning, and the client states what it does when the method is missing. Serves FR-21, FR-15. Answers L2.
   Enforced by: the compiler, and `RealServiceTests` cases that call every `ServiceAPI` requirement through `ClientService` (TST-CLI-02).
5. **Every production adapter implements every requirement itself.** A new requirement on a port makes each adapter fail to compile until it forwards the call. Serves FR-19, FR-21. Answers L2.
   Enforced by: the compiler, once rule 3 removes the defaults, and the real-service tests.
6. **A port that reads can fail, and the caller decides what a failure means.** `load` throws, `save` throws, and the controller names its policy for "unreadable" (fail the check, keep the newest date, move the file aside). No caller uses `try?` on a port read without a comment naming the fallback. The in-memory double supports an injected failure. Serves FR-20. Answers L3.
   Enforced by: a characterization test per controller (updater, `RuleStore`) that makes the double fail, and the contract case "unreadable input throws".
7. **One cancellation outcome at the transport boundary.** Every `DNSExchangeTransport` and `DoHLink` maps task cancellation and connection cancellation to the same value, and `ResolverError` does not carry a second one. Serves FR-37. Answers L3.
   Enforced by: the transport contract suite, with one cancellation case per conformer.
8. **Decoding goes through validation, and unknown stays unknown.** `Rule`, `Policy` and `Destination` validate in one initializer that `init(from:)` also uses, or a `ValidatedPolicy` wrapper is the only type the engine accepts. Destination payloads are typed (`.domains([String])`). Wire enums such as `DNSLogOutcome` carry `unknown(String)` and never fall back to a real case. Serves FR-22, FR-23, FR-13, FR-15. Answers L4.
   Enforced by: golden round-trip tests per persisted format (`decode(encode(x)) == x` over fixtures from each shipped version), and a decode test per wire enum with an unknown raw value.
9. **Identity is stable and derived from the model.** No `hashValue` as an `id`. No identity built from a float rendered into a string. A view that must reset on change takes an explicit integer revision from the store. Serves FR-22. Answers L4.
   Enforced by: a lint in `deployment/check.py` for `hashValue` in an `id` and for `timeIntervalSince1970` in string interpolation near `.id(`, and review.
10. **Tests go through the production entry point.** A helper that production never calls is deleted or called. A test of an import limit runs `LSBackup.decode`, not `VendorValueLimits`. Two implementations that decide one security question get a parity test, for example `DNSBlockMatcher` against `PolicyEngine` over generated policies. Serves FR-04, FR-47, FR-49. Answers L5.
    Enforced by: the dead-code scan in `deployment/check.py`, and the parity test named in TST-CORE-01.
11. **Fakes live in one test-support target per package and never ship.** Each port has one fake. `FakeProcessLifecycleSource` leaves the Endpoint Security extension, and `RecordingNotifier`, `StubSystemExtensionActivator` and `SimulatedPromptSource` either move to a demo target or register in their port's contract suite. Serves FR-19, FR-47. Answers L1.
    Enforced by: the package boundary (a `…TestSupport` target that only test targets depend on), and the contract registration of rule 1.
12. **A shared-state claim on a conformer is audited.** `@unchecked Sendable` on an adapter or a fake appears only in one reviewed primitives file per package, built on `Mutex` or on immutable data, or the conformer becomes an actor. Serves FR-24. Answers L1 (section 3).
    Enforced by: a check in `deployment/check.py` against an allow-list, and review.
