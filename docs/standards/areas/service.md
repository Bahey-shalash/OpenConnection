# Policy service

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 51 findings below, 23 are closed,
> 28 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#svc). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `policy-service/Package.swift`, `policy-service/Sources/PolicyService/` (24 files), `policy-service/Tests/PolicyServiceTests/` (24 files).
49 files, 9,302 lines (5,202 source with 4,069 code lines, 4,097 tests with 3,632 code lines, 3 in the manifest). The folder
also holds `README.md`, `WORKLOG.md`, 9 `test-*.txt` files and a `Verification/` folder of run logs. They are not code and
were not audited (see CC-SVC-13).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Weak | `PolicyCoordinator`, `ConfigurationService`, `AgentEndpoint` and `ProviderSession` each carry 6 to 10 jobs and 20 or 21 stored properties, and the final connection verdict is assembled in four places. |
| O Open/closed | Mixed | Adding an RPC edits four places and two `default:` branches over app enums hide new cases, but the configuration switches have no `default:` and the wire enums are closed. |
| L Liskov substitution | Mixed | Protocols are small and fakes keep semantics, but `nil` actor means "no authorization", optional RPCs and extension defaults change behaviour silently, and an unknown DNS outcome decodes as `dropped`. |
| I Interface segregation | Weak | `AgentRPC` has 41 requirements, `PolicyCoordinator` about 30 public members, and every client (app, CLI, filter, ES) links the whole server module to reach the wire types. |
| D Dependency inversion | Mixed | Clock, timer, liveness, Apple check, ancestry, resolvers and geo are ports, but 8 initializers build I/O defaults, `ServiceLog.shared` and a static lookup override are globals, and the clock default `{ Date() }` appears 11 times. |
| Clean code | Mixed | Trust boundaries are careful and well commented, but 187 source lines pass 160 characters, 35 `try?` (9 hide real failures), 18 undocumented `@unchecked Sendable`, 25 unowned tasks and 10 `[String: Any]` reads. |
| Tests | Mixed | 4,097 lines pin security behaviour over real XPC with injected clocks, but all XCTest, real kernel and `swiftc` dependencies, global test hooks, sleeps and assertions on message text. |

## 1. Summary

- **The connection verdict is not decided in one place.** `PolicyEngine` matches rules once, but `PolicyCoordinator` wraps it
  with block-all, own-traffic, Apple-program and pending-limit overlays, and re-applies different subsets of them in
  `setControls`, `replacePolicy(.reevaluate)` and `resolveIdentityPrompt`
  ([`PolicyCoordinator.swift:168`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L168),
  [`:228`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L228),
  [`:423`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L423),
  [`:371`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L371)). See SRP-SVC-02 and BUG-SVC-02.
- **Peer validation is sound but written three times, and "who may call what" is decided in four places.** Each of the three
  listeners (agent, provider, lifecycle) pins the code requirement and re-checks user and audit session on every call
  ([`AgentIPC.swift:473`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L473),
  [`ProviderIPC.swift:268`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L268),
  [`ProcessLifecycle.swift:167`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L167)). The authority of a call
  is then decided in the endpoint, in `ConfigurationService`, in the coordinator and in the connection origin check
  (SRP-SVC-06, DIP-SVC-04).
- **The default makes every pinned user an administrator.** With no `configurationWriterUserIDs` the endpoint computes
  `isAdministrator` as `true`, and a `nil` `ConfigurationActor` skips authorization completely
  ([`AgentIPC.swift:194`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L194),
  [`ConfigurationService.swift:171`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L171)). The daemon default
  is `nil` (SRP-SVC-07).
- **XPC schemas are typed `Codable` values, but the settings blob is not.** Nearly all of the 41 agent and 11 provider calls
  carry typed JSON payloads (only the four legacy agent calls and `poll` and `retire` pass plain strings). The app's opaque settings object is read with 10 `[String: Any]` sites and hand-written key paths, with two spellings
  per key ([`ServiceSettings.swift:58-83`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L58), CC-SVC-03).
- **`@unchecked Sendable` appears 18 times.** Every one has a lock or only immutable state, and none has a written
  justification. `DNSTelemetryHub.rejectedRecords` is read without the lock
  ([`DNSTelemetry.swift:346`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L346), CC-SVC-04, BUG-SVC-05).
- **The clock is injected but defaulted 11 times.** Every long-lived type takes a `ServiceClock`, yet the default argument is
  `{ Date() }` at 11 sites, four more parameters default to `Date()`, `DNSAttributionService` is never given the service clock
  in production, and the flow timestamp that decides `untilDate` rules comes from the filter
  ([`ProviderIPC.swift:161`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L161), DIP-SVC-03, BUG-SVC-03).
- **`try?` is used 35 times** (the lead's count of 43 includes 8 type names that end in `Entry?`). Nine hide a failure that
  matters, including the settings load and the re-encryption rollback
  ([`ConfigurationService.swift:87`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L87),
  [`:510-512`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L510), CC-SVC-02, BUG-SVC-01).
- **Persisted formats are versioned, wire formats are not.** The three encrypted stores carry a format name, a version and a
  revision in authenticated metadata ([`EncryptedSettingsStore.swift:9-16`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L9)).
  The RPC payloads carry no version, three date encodings are in use, `schema == 1` is hard-coded twice and there is no golden
  test (CC-SVC-06).
- **One `static let shared` and one static mutable hook.** `ServiceLog.shared` serves 30 call sites through `Log`, and
  `ResponsibleAttribution.setLookupForTesting` mutates a process-wide override that 8 test classes reset in `setUp`
  (DIP-SVC-02, TST-SVC-02).
- **One module is both server and contract.** The app, CLI, filter and ES packages depend on `PolicyService` to get `AgentRPC`,
  `ProviderRPC` and the payload types, so each links the coordinator, the encrypted stores and the traffic hub
  ([`app/Package.swift:8`](../../../app/Package.swift#L8), ISP-SVC-01).
- **Failed reads mostly throw, with four exceptions.** Stores throw and `CodeRequirementStore` stops the load on a damaged file,
  but an invalid stored range resets every enforced setting, `fileExists == false` means "no file yet", and a few lookups map a
  failure to "unknown" (CC-SVC-09).
- **Tests are strong on behaviour and weak on form.** 12 files drive a real code-pinned XPC pair through `ServiceHarness`, but
  every test class is XCTest, five files sleep or poll, and the shared harness takes 20 parameters (TST-SVC-01 to TST-SVC-06).

## 2. File inventory

Source files (code lines exclude comments and blanks).

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `AgentIPC.swift` | 483 | `PeerPinError`, `PeerCodePin`, `ListenerOperationGate`, `AgentRPC`, `ConnectionBox`, `AgentEndpoint`, `AuthenticatedAgentListener` | Code pin, shutdown gate, the 41-method agent contract, per-connection endpoint with inline authorization, listener | Security, `ConnectionHistory`, coordinator, configuration service, traffic hub, DNS hub | Split: pin and gate, contract, endpoint, listener |
| `ApplicationIdentityGuard.swift` | 178 | `ApplicationIdentityGuard` | Check stored code requirements per flow, remember, accept, disable | `CodeRequirementStore`, `CodeSignatureChecker` | Keep. One concept |
| `ChangeNotifications.swift` | 100 | `ChangeKind`, `ChangeState`, `ChangeNotification`, `AgentChangeReceiver`, `ServiceChangeHub` | Coalesced change push with a sequence and `flush` | `ConfigurationWire` | Keep. One concept |
| `CodeRequirements.swift` | 150 | `ExecutableKey`, `CodeRequirementRecord`, `CodeRequirementStore`, `Identity*`, `IdentityChange*` | Requirement store and the wire types a prompt shows | `EncryptedSettingsStore` | Mixed: store and wire types differ |
| `ConfigurationService.swift` | 474 | `ConfigurationProjection`, `BootIdentity`, `ConfigurationActor`, `ConfigurationService` | Configuration, settings, profile and network state, prompt rules, identity change, key rotation | Coordinator, three stores, traffic hub, guard | Split by responsibility |
| `ConfigurationWire.swift` | 231 | `ConfigurationWire`, `ServiceReplyError`, `PromptReply`, `Configuration*`, `Settings*`, `Traffic*`, `Hide*`, `Recrypt*` | Wire types for configuration, settings, monitor, re-encryption and the error code mapping | `PolicyCore` | Mixed: several wire families in one file |
| `DNSAttribution.swift` | 65 | `DNSObservationEnvelope`, `DNSNameSelection`, `DNSAttributionService` | Turn a DNS exchange into hostnames for a process | `DNSHostnameCache`, `AuditProcessIdentity` | Keep. Clock needs injection |
| `DNSBlocking.swift` | 54 | `DNSBlock*`, `DNSQueryIdentity`, `TrustedDNSQueryIdentityResolver` | Wire format and identity lookup for DNS block queries | `TrustedFlowResolver` | Keep |
| `DNSTelemetry.swift` | 361 | about 20 wire types, `AuditDNSProcessResolver`, `DNSTelemetryHub` | Metrics and log wire schema, process resolver, bounded ring, push | `ProcessIdentityBoundary` | Split: wire schema, resolver, hub |
| `EncryptedSettingsStore.swift` | 71 | `EncryptedSettingsStore` | AES-GCM versioned file with revision | CryptoKit, `FileManager` | Keep. Not behind a port |
| `ManagementWire.swift` | 134 | `PromptCancel*`, `Subscription*`, `SubscriptionManaging`, `FilterMismatch*`, `FilterVerifier` | Wire types plus the behaviour class `FilterVerifier` | `ServiceChangeHub` | Mixed: behaviour in a wire file |
| `PolicyCoordinator.swift` | 358 | `ServiceError`, `DecisionSource`, `DecisionEvent`, `Prompt`, `ServiceDecision`, `Evaluation`, `PolicyCoordinator` | Flow admission, prompt book, overlays, leases, liveness, policy swap | `PolicyEngine`, `DNSBlockMatcher`, hubs | Split: decision pipeline out |
| `ProcessLifecycle.swift` | 163 | `ProcessLifecycleEvent`, `ProcessLifecycleTracker`, `LifecycleBackedLiveness`, `LifecycleRPC`, `LifecycleEndpoint`, `AuthenticatedLifecycleListener` | ES lifecycle wire, tracker, third listener | `AuditProcessIdentity` | Mixed: tracker and listener |
| `ProcessLiveness.swift` | 19 | `ProcessLivenessChecking`, `AuditTokenLiveness` | Port and live check | Security | Keep |
| `ProfileState.swift` | 61 | `ActiveProfileState`, `NetworkSnapshot`, `NetworkStatus`, `ServiceState` | Profile and network wire and saved state | `PolicyCore` | Keep |
| `ProviderIPC.swift` | 360 | `ProviderFlowEnvelope`, `ProviderRPC`, `ProviderSession`, `ProviderEndpoint`, `AuthenticatedProviderListener` | Provider contract, session logic, endpoint, second listener | Coordinator, history, traffic, DNS | Split: session, endpoint, listener |
| `ResponsibleAttribution.swift` | 20 | `ResponsibleAttribution` | Promote the responsible app, static test override | `ResponsibleProcess` | Replace the static hook |
| `ServiceLog.swift` | 84 | `LogCategory`, `LogLevel`, `LogRedaction`, `ServiceLog`, `Log` | Categories, levels, redaction, global logger | `os` | Mixed: global singleton |
| `ServiceSettings.swift` | 99 | `ServiceSettings`, `ClientOrigin`, `FixedClientOrigin`, `ProcessAncestryClassifier` | Settings parse, origin type, origin classifier | `PolicyEngine`, `proc_pidinfo` | Split: settings, origin |
| `ServiceTicker.swift` | 54 | `ServiceTimer`, `SystemServiceTimer`, `ServiceTicker` | Injectable timer and the expiry loop | none | Keep. One concept |
| `TrafficControls.swift` | 116 | `TrafficControls`, `AuditTokenAppleVerifier`, `InstanceToken`, `BlockAllExemptions`, `KernelProcessAncestry` | Five unrelated concepts | `CodeSignatureChecker`, `proc_pidinfo` | Split by concept |
| `TrafficGeo.swift` | 94 | `TrafficLocation`, `GeoLocationProviding`, `LocalAddress`, `TrafficGeo*`, `TrafficStatsHub` extension | Geo wire, local address test, geo helper | Darwin | Mixed |
| `TrafficStatsHub.swift` | 268 | `TrafficStatsHub`, `TrafficStoreStatus` | Record decisions and traffic, integrity, per-user queries, geo summary | `TrafficStats` | Keep with the geo summary moved out |
| `TrustedFlowResolver.swift` | 72 | `AuditFlowInput`, `ResolvedFlow`, `TrustedFlowResolver` | Audit tokens to a `Flow` | `AuditProcessIdentity` | Keep |

Test files.

| File | Code lines | Tests | What it pins | Verdict |
|---|---|---|---|---|
| `AgentIPCTests.swift` | 89 | 5 | Pin validation, wrong-pin rejection, prompt ownership | Keep, rename by type |
| `ApplicationChangeTests.swift` | 220 | 7 | `ApplicationIdentityGuard` through real programs | Keep, split the 77-line test |
| `CancelAndPushTests.swift` | 166 | 5 | Prompt cancel and change push | Rename: two types |
| `ConfigurationRPCTests.swift` | 245 | 8 | Configuration read, write, revisions, authorization | Keep |
| `DNSAttributionTests.swift` | 113 | 5 | `DNSAttributionService` | Keep |
| `DNSBlockingTests.swift` | 164 | 11 | DNS block decisions | Keep |
| `DNSPacketFixture.swift` | 22 | 0 | Packet builder | Keep |
| `DNSTelemetryTests.swift` | 252 | 9 | `DNSTelemetryHub` and push | Keep, remove sleep |
| `PolicyCoordinatorTests.swift` | 79 | 6 | Coordinator state machine with explicit `now` | Keep, extend (TST-SVC-06) |
| `ProfileAndSubscriptionTests.swift` | 198 | 8 | Profiles, network switch, subscriptions | Rename: three concepts |
| `ProfileGroupExceptionTests.swift` | 28 | 2 | A blocklist group switched off for one profile | Rename after the type |
| `ProgramFixture.swift` | 59 | 0 | Builds and runs real programs with `swiftc` | Replace (TST-SVC-02) |
| `ProviderIPCTests.swift` | 104 | 1 | Provider identity, ownership and agent answer | Split the 67-line test |
| `RecryptLogLifecycleTests.swift` | 295 | 12 | Re-encryption, log, ES lifecycle | Split into three files |
| `ResponsibleAttributionTests.swift` | 92 | 6 | Responsible app promotion | Keep |
| `ServiceLifecycleTests.swift` | 54 | 3 | Gate, provider close, listener stop | Keep |
| `ServiceTestSupport.swift` | 236 | 0 | Harness, clock, timer, fakes | Split, reduce parameters |
| `SettingsEnforcementTests.swift` | 281 | 11 | Settings applied by the service | Keep |
| `TestDirectoryCleanup.swift` | 18 | 0 | `atexit` cleanup of `/private/tmp` folders | Replace |
| `TrafficAndSchedulerTests.swift` | 301 | 10 | Statistics hub and ticker | Rename: two types |
| `TrafficControlsTests.swift` | 393 | 24 | Apple allowance, block all, ancestry | Split by production type |
| `TrafficGeoTests.swift` | 132 | 5 | Geo summary | Keep |
| `TrafficViaTests.swift` | 58 | 3 | Helper "via" rows | Keep |
| `TrustedFlowResolverTests.swift` | 33 | 2 | `TrustedFlowResolver` | Keep |

## 3. Responsibility maps of the major types

### 3.1 `PolicyCoordinator` ([`PolicyCoordinator.swift:87-456`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L87), 302 code lines, 21 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Flow admission and the immutable flow record | [`147-194`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L147) | `records`, `maximumFlows`, `stopped` | `PolicyEngine`, `JSONEncoder`, `DecisionObserver` |
| Decision overlays: block all, own traffic, Apple programs | [`238-259`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L238) | `controls`, `blockAllExemptions`, `appleVerifier` | `TrafficControls`, `BlockAllExemptions`, `ApplePlatformVerifying` |
| Prompt book: create, answer, expire, list | [`261-275`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L261), [`333-399`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L333) | `pending`, `deadlines`, `maximumPending`, `askDuration` | `ServiceChangeHub`, `ancestryProvider` |
| Ended-process detection and cancel | [`277-331`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L277) | `endedProcessPrompts` | `ProcessLivenessChecking` |
| Provider connection leases | [`196-210`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L196), [`402-410`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L402) | `providerOwners` | `ApplicationIdentityGuard` |
| Identity change resolution for a prompt | [`357-383`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L357) | none | `ApplicationIdentityGuard.Assessment` |
| Policy swap and prompt re-evaluation | [`412-435`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L412) | `engine`, `dnsBlocker` | `DNSBlockMatcher` |
| Controls push from configuration | [`217-236`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L217) | `controls` | `ConfigurationService` |
| DNS block decision, active profile seam | [`137-139`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L137), [`212-215`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L212) | `profileProvider` | `ActiveProfileProviding` |
| Announce: observer, change hub, log | threaded through 8 methods | `observer`, `changes` | `TrafficStatsHub`, `Log` |

**Verdict.** The actor is the right owner for flows and prompts, because they are one aggregate, so the prompt book, the
records and the leases stay together. The decision overlays and the re-evaluation rules are pure and move out as a
value type the actor calls (SRP-SVC-01, SRP-SVC-02).

### 3.2 `ConfigurationService` ([`ConfigurationService.swift:49-583`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L49), 443 code lines, 20 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Serialization lock for changes | [`112-117`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L112) | `busy`, `waiters` | none |
| Load three stores at start and project | [`75-105`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L75) | all | `EncryptedConfigurationStore`, `EncryptedSettingsStore` |
| Reads and snapshots | [`119-148`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L119) | `configuration`, `revision`, `settingsData` | none |
| Authorization matrix | [`150-195`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L150) | `serviceSettings` | `ConfigurationActor` |
| Configuration change, group replace | [`199-257`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L199), [`549-582`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L549) | `configuration`, `revision`, `activeProfileID` | coordinator, traffic hub |
| Enforced settings and their push | [`259-293`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L259) | `serviceSettings`, `settingsData`, `settingsRevision` | `FilterVerifier`, coordinator |
| Active profile and network state | [`295-369`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L295) | `state`, `stateRevision`, `stateDirty` | `stateStore` |
| Prompt reply with a rule | [`371-425`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L371) | none | coordinator, guard |
| Application change protection | [`427-475`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L427) | none | `ApplicationIdentityGuard` |
| Re-encryption of four stores | [`477-526`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L477) | `keyIdentifier`, `keyRotationHandler` | all stores |
| Save and projection helpers | [`528-547`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L528) | none | `ConfigurationProjection` |

**Verdict.** Ten jobs behind one lock. The lock is a real need (one writer for the revision), so the facade and the lock
stay, and the jobs move to collaborators it calls (SRP-SVC-03).

### 3.3 `AgentEndpoint` ([`AgentIPC.swift:169-510`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L169), 331 code lines)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Message binding, shutdown gate, payload bound, reply mapping | [`197-209`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L197), [`473-476`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L473) | `operations` | `NSXPCConnection` |
| Authorization decisions inline | [`192-194`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L192), [`271-275`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L271), [`281`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L281), [`400-404`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L400), [`430-434`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L430) | `writers`, `origin` | `ConfigurationService` |
| Legacy RPC with plain strings: history, hide, prompts, respond | [`477-509`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L477) | none | history store, coordinator |
| Configuration, settings, profile, identity, re-encryption RPC | [`228-257`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L228), [`345-358`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L345), [`376-399`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L376) | none | `ConfigurationService` |
| Traffic and geo RPC | [`258-293`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L258), [`373-375`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L373), [`466-472`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L466) | none | `TrafficStatsHub` |
| Prompt cancel | [`294-305`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L294) | none | coordinator |
| Subscription management RPC | [`306-344`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L306) | none | `SubscriptionManaging` |
| Change and DNS push subscriptions | [`360-372`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L360), [`420-465`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L420) | `subscriptionID`, `dnsSubscriptionID`, `connectionBox` | `ServiceChangeHub`, `DNSTelemetryHub` |
| Log verbosity RPC | [`400-419`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L400) | none | `ServiceLog.shared` |

**Verdict.** A thin adapter in intent, 41 methods in fact. The binding and decoding shell (`run`) is good and stays. The
method bodies group by capability, and the authority checks move to one table (SRP-SVC-04, SRP-SVC-06).

### 3.4 `ProviderSession` ([`ProviderIPC.swift:73-262`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L73), 21 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| In-flight operation count and orderly close | [`92-100`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L92), [`252-261`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L252) | `closed`, `fullyClosed`, `activeOperations`, two waiter lists | none |
| Flow admission: resolve, DNS names, boot id, guard, evaluate | [`155-195`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L155) | `admitted`, `resolvedFlows` | `TrustedFlowResolver`, `DNSAttributionService`, coordinator |
| Poll and retire | [`196-208`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L196) | `admitted`, `reported`, `cumulative` | coordinator |
| Report accounting and verification | [`209-251`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L209) | `reported`, `cumulative` | history, traffic hub, `FilterVerifier` |
| DNS block decisions | [`108-126`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L108) | none | `DNSQueryIdentityResolving`, coordinator |
| DNS telemetry, attribution, profile and settings pass-through | [`127-154`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L127) | none | `DNSTelemetryHub`, `DNSAttributionService` |

**Verdict.** Admission and report accounting are the core and belong together as the flow session. The DNS calls do not
use the flow state and move to a DNS-role handler (SRP-SVC-05).

## 4. Findings

### 4.1 Single responsibility

#### SRP-SVC-01 `PolicyCoordinator` is admission, prompt book, overlays, leases, liveness and policy swap in one actor
- **Severity:** Medium
- **Rules:** FR-01, FR-02, FR-26
- **Where:** [`PolicyCoordinator.swift:87-114`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L87), [`:116-129`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L116)
- **Evidence:** 21 stored properties (limit 15), an initializer with 11 parameters, about 30 public members, 10 methods that
  take a `now: Date? = nil` parameter next to the injected clock, and announcements (5 observer calls, 5 change-hub publishes,
  8 log calls) threaded through the state methods.
- **Why it matters:** every security-relevant path (answering a prompt, applying block-all, swapping a policy) runs through
  this one actor, so a change in prompt expiry risks the overlay code and the reverse. The tests need a real audit token to
  reach most of it.
- **Fix direction:** keep the actor as owner of flows, prompts and leases. Move the decision overlays and the re-evaluation
  rules to a pure value type (SRP-SVC-02), the ended-process bookkeeping to its own small type, and drop the `now:` parameters in
  favour of the injected clock.

#### SRP-SVC-02 The final connection verdict is assembled in four places with four different subsets of the rules
- **Severity:** High
- **Rules:** FR-03, FR-04
- **Where:** [`PolicyCoordinator.swift:159-191`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L159), [`:221-235`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L221), [`:412-431`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L412), [`:360-383`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L360)
- **Evidence:**
  ```swift
  if let allowed = ownAllowance(decision, flow: flow) ?? appleAllowance(decision, flow: flow, identityChange: identityChange) {
  if let allowed = appleAllowance(decision, flow: prompt.flow, identityChange: prompt.identityChange) {
  let decision = engine.evaluate(flow)
  ```
  The first line is in `evaluate` (line 168), the second in `replacePolicy` (line 423) and the third in `resolveIdentityPrompt`
  (line 371).

  | Site | Block all | Own traffic | Apple programs | Pending limit |
  |---|---|---|---|---|
  | `evaluate` | yes | yes | yes | yes |
  | `setControls` | yes | no | yes | no |
  | `replacePolicy(.reevaluate)` | no | no | yes | no |
  | `resolveIdentityPrompt` | no | no | no | no |
- **Why it matters:** the same flow can get a different verdict depending on which event reaches it first (BUG-SVC-02). A new
  overlay must be added to four places or it silently applies in some of them. The rules are small and pure, which makes the
  duplication easy to remove and cheap to test.
- **Fix direction:** one pure `ConnectionDecisionPipeline` value (engine result, controls, exemptions and verifier answers in,
  a decision or a prompt plan out). The four sites call it and only differ in what they do with the result.

#### SRP-SVC-03 `ConfigurationService` holds ten jobs and the authorization matrix behind one lock
- **Severity:** Medium
- **Rules:** FR-01, FR-02, FR-11
- **Where:** [`ConfigurationService.swift:49-583`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L49)
- **Evidence:** 443 code lines, 20 stored properties (limit 15), the map in section 3.2, an initializer that loads three stores
  and calls the coordinator three times ([`:75-105`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L75)), and three
  extra types in the same file (`ConfigurationProjection`, `BootIdentity`, `ConfigurationActor`).
- **Why it matters:** re-encryption, network switching and rule editing share one file and one mutex, so a change to key
  rotation is reviewed next to the code that edits rules. The profile projection
  ([`:15`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L15), `rules.filter { $0.profileID == nil || $0.profileID == activeProfileID }`)
  is a policy rule that lives outside `PolicyCore`.
- **Fix direction:** keep `ConfigurationService` as the one writer and lock. Move the authorization matrix to a pure
  `ConfigurationAuthority`, settings enforcement and its diff to `EnforcedSettingsStore`, profile and network state to
  `ActiveProfileTracker`, key rotation to `StoreRekeyer`, and the profile projection to `PolicyCore`.

#### SRP-SVC-04 `AgentEndpoint` implements 41 RPCs and decides authority inside them
- **Severity:** Medium
- **Rules:** FR-02, FR-26, FR-04
- **Where:** [`AgentIPC.swift:169-510`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L169)
- **Evidence:** 331 code lines, 35 `run(reply)` bodies that repeat the same decode, call, encode shape, and 4 legacy methods
  that bypass `run` and reply with free-text strings (`"Response rejected"`, `"History read failed"`).
- **Why it matters:** the endpoint is the place where a peer's authority is established, and it is also the place that grows
  with every feature. A reviewer cannot see the authority of all calls on one screen.
- **Fix direction:** keep the binding shell. Group the bodies into capability handlers (configuration, prompts, traffic,
  subscriptions, DNS, administration) that receive an `Authority` value, and let the legacy four use the same wire errors.

#### SRP-SVC-05 `ProviderSession` mixes flow admission, report accounting and DNS pass-through
- **Severity:** Medium
- **Rules:** FR-02, FR-26
- **Where:** [`ProviderIPC.swift:73-262`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L73)
- **Evidence:** 21 stored properties, an initializer with 11 parameters, `evaluate` (41 lines) and `report` (43 lines) beside
  six DNS methods that touch none of `admitted`, `resolvedFlows`, `reported` or `cumulative`.
- **Why it matters:** the DNS proxy and the filter are different peers with different trust, but they share one session type
  and one operation counter, so a DNS fault delays the filter session close.
- **Fix direction:** `ProviderFlowSession` keeps admission, poll, retire and report. A `ProviderDNSHandler` takes the DNS
  calls. Both use one shared operation gate (DIP-SVC-04).

#### SRP-SVC-06 Who may call what is decided in four places, and the origin gate skips bare prompt answers
- **Severity:** High
- **Rules:** FR-04, FR-03
- **Where:** [`AgentIPC.swift:271-275`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L271), [`:280-282`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L280), [`:400-404`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L400), [`:430-434`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L430), [`ConfigurationService.swift:150-195`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L150), [`:378-383`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L378)
- **Evidence:**
  ```swift
  if query.includeOtherUsers == true, actor.isAdministrator, let configurationService { others = !(await configurationService.enforcedSettings().hideConnectionsFromOtherUsers) }
  guard requested == true, actor.isAdministrator, let configurationService else { return false }
  return !(await configurationService.enforcedSettings().hideConnectionsFromOtherUsers)
  guard var rule = reply.rule else {
  ```
  The first line is in `trafficConnections` (line 273), the next two in `mayShowOthers` (lines 432 and 433) and the last in
  `ConfigurationService.respond` (line 378).
- **Why it matters:** authority lives in the listener pin (who connects), the endpoint (administrator, other users' rows), the
  service (rule matrix, origin) and the coordinator (principal owns the prompt). The "other users" rule is written twice in the
  endpoint, and `ruleUsage` gives an administrator the merged view without checking the hide setting that the connection list
  respects. A bare prompt answer and a prompt cancel return before `authorizeOrigin`, so the setting "Allow access via Terminal"
  does not cover them. The comment says a bare answer needs nothing, which is a policy choice that should be written once, in
  a table, and tested.
- **Fix direction:** one `RequestAuthority` table that names, for every RPC, the minimum authority (pinned user, writer,
  administrator, origin-checked) and one `Authorizer` that answers it. The endpoint asks the table and the services stop
  re-deriving the answer.

#### SRP-SVC-07 The administrator default is fail-open
- **Severity:** High
- **Rules:** FR-04, FR-30
- **Where:** [`AgentIPC.swift:194`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L194), [`ConfigurationService.swift:36-37`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L36), [`:170-171`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L170)
- **Evidence:**
  ```swift
  private var actor: ConfigurationActor { ConfigurationActor(userID: principal.userID, isAdministrator: writers?.contains(principal.userID) ?? true, origin: origin) }
  private func authorize(_ operations: [ConfigurationOperation], as actor: ConfigurationActor?) throws {
      guard let actor else { return }
  ```
  `DaemonSettings.configurationWriterUserIDs` defaults to `nil` ("nil = any pinned agent connection",
  [`DaemonSettings.swift:28`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L28)) and the runtime passes it through
  ([`DaemonRuntime.swift:243`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L243)).
- **Why it matters:** on a Mac with a second account, that user running the pinned app is an administrator of the system
  firewall. They can edit global rules, replace the whole configuration, change profiles and mode, set log levels, accept a
  modified application and re-encrypt the stores. Seven public service methods default `as actor:` to `nil`, which means "no
  checks", so a future caller that forgets the argument gets full authority.
- **Fix direction:** make the writer list required, and derive the default from the console owner or the `admin` group, not
  from "everyone". Make the internal caller an explicit `.internal` authority value instead of `nil`. This needs the owner's
  decision because it changes installed behaviour (see DMN).

#### SRP-SVC-08 Six files hold several unrelated concepts
- **Severity:** Medium
- **Rules:** FR-11
- **Where:** [`TrafficControls.swift`](../../../policy-service/Sources/PolicyService/TrafficControls.swift), [`ManagementWire.swift`](../../../policy-service/Sources/PolicyService/ManagementWire.swift), [`ServiceSettings.swift`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift), [`DNSTelemetry.swift`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift), [`AgentIPC.swift`](../../../policy-service/Sources/PolicyService/AgentIPC.swift), [`CodeRequirements.swift`](../../../policy-service/Sources/PolicyService/CodeRequirements.swift)
- **Evidence:**

  | File | Concepts that change for different reasons |
  |---|---|
  | `TrafficControls.swift` | the two switches, the Apple check, audit token decoding, block-all exemptions, process ancestry |
  | `ManagementWire.swift` | prompt cancel wire, subscription wire and port, filter mismatch wire, the `FilterVerifier` class |
  | `ServiceSettings.swift` | enforced settings parse, `ClientOrigin`, the origin classifier with its path tables |
  | `DNSTelemetry.swift` | about 20 wire types, the process resolver, the log ring and push hub |
  | `AgentIPC.swift` | code pin, shutdown gate, the contract, the endpoint, the listener |
  | `CodeRequirements.swift` | the store and the wire types a prompt shows |
- **Why it matters:** none of them is named after one thing, and the owner of `TrafficControls` cannot be found from its name.
  A reader looking for how Apple programs are recognised opens a file about "traffic controls".
- **Fix direction:** one file per concept as listed: `ApplePlatformVerifier`, `BlockAllExemptions`, `ProcessAncestry`,
  `FilterVerifier`, `ClientOriginClassifier`, `DNSLogHub`, `PeerCodePin`, `ListenerOperationGate` and so on. Wire types stay
  grouped by RPC family in one wire file each.

#### SRP-SVC-09 `TrafficStatsHub` also aggregates the world-map summary
- **Severity:** Low
- **Rules:** FR-02, FR-11
- **Where:** [`TrafficStatsHub.swift:253-294`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L253), [`TrafficGeo.swift:111-122`](../../../policy-service/Sources/PolicyService/TrafficGeo.swift#L111)
- **Evidence:** `geoSummary` pages through `connections(...)` up to 20,000 rows and groups them by country or place, with
  the grouping helper in an extension in another file.
- **Why it matters:** recording, integrity and per-user scoping are one concept (the statistics store front). The geo grouping
  is a pure function of rows and does not need the store.
- **Fix direction:** move the grouping to a pure `GeoSummaryBuilder` over `[TrafficConnectionRow]` and keep the paging in the hub.

### 4.2 Open/closed

#### OCP-SVC-01 A new RPC edits four places and re-spells the same shell
- **Severity:** Medium
- **Rules:** FR-12, FR-14
- **Where:** [`AgentIPC.swift:61-160`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L61), [`:228-509`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L228)
- **Evidence:** a call needs a protocol requirement, an endpoint method, a payload type in a wire file and a client method in
  the app, and each body repeats `try ConfigurationWire.encoder.encode(try await requireConfiguration()...)`
  ([`:236`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L236)). Optional requirements are added with `@objc optional` so
  old conformers keep compiling ([`:146-159`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L146)).
- **Why it matters:** the authority of the new call is a fifth edit, and nothing fails if it is forgotten (SRP-SVC-06).
- **Fix direction:** a typed request descriptor (`name`, payload type, reply type, authority) in one table that generates the
  protocol shell and the dispatch. Keep `@objc` as the transport only.

#### OCP-SVC-02 Two `default:` branches over app enums hide new cases
- **Severity:** Medium
- **Rules:** FR-13
- **Where:** [`ApplicationIdentityGuard.swift:197-202`](../../../policy-service/Sources/PolicyService/ApplicationIdentityGuard.swift#L197), [`DNSTelemetry.swift:133-135`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L133)
- **Evidence:**
  ```swift
  case .becameUnsigned, .becameAdHoc, .signatureInvalid, .leftAppleSigning, .teamChanged, .identifierChanged, .couldNotBeChecked: true
  default: false
  ```
  and `switch self { case .answered, .truncated, .blocked: false; default: true }`.
- **Why it matters:** a new `IdentityIssue` is "not suspicious" by default, which downgrades the alert severity from
  "Suspicious process" to "modified" without a compile error. A new `DNSLogOutcome` is an error by default.
- **Fix direction:** list every case. The compiler then forces a decision for each new one.

#### OCP-SVC-03 Each new enforced setting is a hand-written diff in four places
- **Severity:** Low
- **Rules:** FR-14, FR-28
- **Where:** [`ServiceSettings.swift:35-83`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L35), [`TrafficControls.swift:17`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L17), [`ConfigurationService.swift:278-291`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L278)
- **Evidence:** a setting needs a stored field, a parse line with a nested and a flat key, a mapping into `TrafficControls`
  or the coordinator, and a field comparison in `updateSettings` to decide what to re-apply.
- **Why it matters:** the comparison in `updateSettings` is the part that is easy to forget, and then a setting saves but does
  not apply until a restart.
- **Fix direction:** make `ServiceSettings` a `Codable` value and compare the value as a whole, with one `apply(old, new)`
  that derives the effects.

### 4.3 Liskov substitution

#### LSP-SVC-01 Optional RPCs and extension defaults change behaviour silently
- **Severity:** Low
- **Rules:** FR-21
- **Where:** [`AgentIPC.swift:146-159`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L146), [`TrafficGeo.swift:42-45`](../../../policy-service/Sources/PolicyService/TrafficGeo.swift#L42)
- **Evidence:** five `@objc optional` requirements (`dnsMetrics`, `dnsLog`, `subscribeToDNS`, `unsubscribeFromDNS`,
  `trafficGeoSummary`) and `var attribution: String? { nil }` as a default body of `GeoLocationProviding`.
- **Why it matters:** a client that calls `proxy.dnsMetrics?(...)` against a fake without the method gets no reply and no
  error. A geo provider that forgets `attribution` drops the attribution text that the data licence requires, with no warning.
- **Fix direction:** separate protocols for optional capabilities and make `attribution` a requirement of a `LicensedGeoProvider`.

#### LSP-SVC-02 An unknown DNS outcome decodes as a real one
- **Severity:** Low
- **Rules:** FR-13, FR-15
- **Where:** [`DNSTelemetry.swift:130-139`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L130)
- **Evidence:**
  ```swift
  case blocked
  self = DNSLogOutcome(rawValue: raw) ?? .dropped
  ```
  The doc comment on `blocked` ends with "Older readers cannot decode this raw value" (line 131), and the initializer at line 137
  is written so that they can.
- **Why it matters:** the doc comment and the initializer disagree. The initializer turns any future outcome into `dropped`,
  which counts as an error, so a dashboard shows a healthy new outcome as a failure.
- **Fix direction:** `case unknown(String)` and one presentation table. Remove the contradicting comment.

### 4.4 Interface segregation

#### ISP-SVC-01 One module is both the server and the contract every client links
- **Severity:** Medium
- **Rules:** FR-34, FR-28
- **Where:** [`policy-service/Package.swift`](../../../policy-service/Package.swift), [`app/Package.swift:8`](../../../app/Package.swift#L8), [`cli/Package.swift:11`](../../../cli/Package.swift#L11), [`filter-platform/Package.swift:8`](../../../filter-platform/Package.swift#L8), [`endpoint-security/Package.swift:12`](../../../endpoint-security/Package.swift#L12)
- **Evidence:** the package has one library product, `PolicyService`. The app (`AgentClient`), the CLI, the filter platform and
  the ES platform all depend on it. It holds `AgentRPC`, `ProviderRPC`, the payload types and also the coordinator, the
  encrypted stores, the traffic hub, the identity guard and the listeners.
- **Why it matters:** the unprivileged app and the system extensions link root-service code they must never run, and the wire
  schema cannot be tested or versioned on its own. Any change to server internals rebuilds every client.
- **Fix direction:** a `PolicyServiceWire` target (RPC protocols, payload types, `ServiceReplyError`, `ConfigurationWire`)
  that clients import, and `PolicyService` for the implementation. This crosses area boundaries (APP, CLI, PLAT).

#### ISP-SVC-02 `AgentRPC` has 41 requirements and `PolicyCoordinator` about 30 public members
- **Severity:** Medium
- **Rules:** FR-26
- **Where:** [`AgentIPC.swift:61-160`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L61), [`PolicyCoordinator.swift:87-456`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L87)
- **Evidence:** `AgentRPC` has 36 required and 5 optional methods, `ProviderRPC` has 11. `ProviderSession` needs 7 coordinator
  members (`evaluateProvider`, `providerDecision`, `retireProvider`, `dnsBlockDecision`, `activeProfileProvider`,
  `currentTime`, `identityGuard`) and sees all of them.
- **Why it matters:** a fake of the contract must implement 41 methods, and a reader cannot tell which calls a given client
  uses. The coordinator exposes `retire(flowID:)` publicly even though the comment says not to expose it to UI clients
  ([`:401-402`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L401)).
- **Fix direction:** capability protocols of at most 7 requirements (`PromptRPC`, `ConfigurationRPC`, `TrafficRPC`,
  `SubscriptionRPC`, `DNSRPC`, `AdminRPC`) and a `FlowAdmission` view of the coordinator for providers.

#### ISP-SVC-03 Constructors take 10 to 13 optional collaborators
- **Severity:** Medium
- **Rules:** FR-26, FR-41
- **Where:** [`AgentIPC.swift:185-186`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L185), [`:535-538`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L535), [`ProviderIPC.swift:363-366`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L363), [`ConfigurationService.swift:75-77`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L75)
- **Evidence:** `AuthenticatedProviderListener.init` has 13 parameters, `AuthenticatedAgentListener.init` 11, `AgentEndpoint.init`
  11, `PolicyCoordinator.init` 11, `ProviderSession.init` 11, `ConfigurationService.init` 10. Most are optional
  (`history: ...? = nil`, `traffic: ...? = nil`) so that an endpoint answers `unavailable` when one is missing.
- **Why it matters:** a production endpoint can be wired with half its collaborators and still start. The limit is 6.
- **Fix direction:** a `ServiceDependencies` value with required members for production and a test builder, so "missing" is a
  compile-time fact and not a runtime `unavailable`.

### 4.5 Dependency inversion

#### DIP-SVC-01 Default arguments build I/O dependencies, and no code in this module builds the graph
- **Severity:** Medium
- **Rules:** FR-30
- **Where:** [`PolicyCoordinator.swift:116-120`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L116), [`ProviderIPC.swift:101-103`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L101), [`:363-366`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L363), [`AgentIPC.swift:537`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L537), [`TrafficControls.swift:144-145`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L144)
- **Evidence:**
  ```swift
  liveness: any ProcessLivenessChecking = AuditTokenLiveness(), changes: ServiceChangeHub? = nil,
  identityGuard: ApplicationIdentityGuard? = nil, appleVerifier: any ApplePlatformVerifying = AuditTokenAppleVerifier(),
  traffic: TrafficStatsHub? = nil, bootID: String? = BootIdentity.current(), verifier: FilterVerifier? = nil,
  ```
  The first two lines are `PolicyCoordinator.init` (lines 118 and 119) and the third is `AuthenticatedProviderListener.init`
  (line 364).
  Eight initializers default an I/O dependency (`AuditTokenLiveness`, `AuditTokenAppleVerifier`, `KernelProcessAncestry`,
  `AuditDNSProcessResolver`, `TrustedDNSQueryIdentityResolver`, `ProcessAncestryClassifier`, `CodeSignatureChecker`,
  `BootIdentity.current()`).
- **Why it matters:** a test that forgets one argument runs real SecCode, kernel and sysctl calls, and production silently
  picks the default if the root forgets to inject it (`DaemonRuntime` does not pass `dns:`, so `makeDefault()` runs).
- **Fix direction:** no defaults for I/O. The root (`DaemonRuntime.prepare`) builds each adapter and passes it, and the test
  builder supplies fakes.

#### DIP-SVC-02 A process-wide logger and a static lookup override are globals
- **Severity:** Medium
- **Rules:** FR-31, FR-36
- **Where:** [`ServiceLog.swift:47`](../../../policy-service/Sources/PolicyService/ServiceLog.swift#L47), [`:106-111`](../../../policy-service/Sources/PolicyService/ServiceLog.swift#L106), [`ResponsibleAttribution.swift:8-17`](../../../policy-service/Sources/PolicyService/ResponsibleAttribution.swift#L8)
- **Evidence:**
  ```swift
  public static let shared = ServiceLog()
  private static let override = LockedLookup()
  static func setLookupForTesting(_ lookup: Lookup?) { override.set(lookup) }
  ```
  30 `Log.` call sites in 9 files reach `ServiceLog.shared`, and `TrustedFlowResolver.resolve` reads
  `ResponsibleAttribution.live` ([`TrustedFlowResolver.swift:39`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L39)).
- **Why it matters:** two tests that read the logger (`RecryptLogLifecycleTests.swift:112`, `:155`) and eight test classes that
  set the lookup share one mutable global, so parallel test execution can interfere, and a test hook ships in production.
- **Fix direction:** a `ServiceLogging` port injected at the root, and a `ResponsibleProcessLookup` port passed to the resolver.
  Delete `setLookupForTesting`.

#### DIP-SVC-03 The injected clock is defaulted 11 times and not passed to the DNS attribution service
- **Severity:** Medium
- **Rules:** FR-33
- **Where:** [`PolicyCoordinator.swift:117`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L117), [`ServiceTicker.swift:14`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L14), [`:35`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L35), [`:41`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L41), [`TrafficStatsHub.swift:68`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L68), [`DNSAttribution.swift:66`](../../../policy-service/Sources/PolicyService/DNSAttribution.swift#L66), [`:82`](../../../policy-service/Sources/PolicyService/DNSAttribution.swift#L82), [`ProviderIPC.swift:17`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L17), [`:167`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L167), [`TrustedFlowResolver.swift:22`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L22)
- **Evidence:** `clock: ... = { Date() }` is the default at 11 places (`PolicyCoordinator`, `ApplicationIdentityGuard`, both
  resolvers, `DNSTelemetryHub`, `ProcessLifecycleTracker`, `ServiceTicker.init` and `ServiceTicker.expiry`, `SystemServiceTimer`,
  `TrafficStatsHub`, `AuditTokenAppleVerifier`). Four more parameters default to `Date()`: `DNSAttributionService.record(_:now:)`,
  `verifiedHostnames(...now:)`, `ProviderFlowEnvelope.init` and `AuditFlowInput.init`. `ProviderSession.evaluate` calls
  `dns.verifiedHostnames(forAddress:processInstanceID:userID:)` without `now`, and `observeDNS` calls `dns.record(envelope)`
  without it, so in production the attribution cache runs on the wall clock and not on the `ServiceClock` the rest of the
  service uses.
- **Why it matters:** two clocks in one service can disagree after a clock change, and the attribution lifetime is not under the
  service's control. The tests pass `now:` explicitly (`DNSAttributionTests.swift:43`), which works but is a test-only seam. The
  flow time that rules see is not the service's either (BUG-SVC-03).
- **Fix direction:** one `ServiceClock` value injected at the root and required everywhere. `DNSAttributionService` takes it in
  `init`. The 10 `now:` parameters of `PolicyCoordinator` go away.

#### DIP-SVC-04 The XPC listener, the peer binding and the drain gate are written three times
- **Severity:** Medium
- **Rules:** FR-04, FR-32
- **Where:** [`AgentIPC.swift:514-574`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L514), [`ProviderIPC.swift:343-400`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L343), [`ProcessLifecycle.swift:182-212`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L182), [`AgentIPC.swift:473-476`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L473), [`ProviderIPC.swift:268-271`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L268), [`ProcessLifecycle.swift:167-170`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L167)
- **Evidence:** the three listeners repeat the lock, the `stopping` flag, the `connections` map, `activate`, `invalidate`,
  `shouldAcceptNewConnection`, `setCodeSigningRequirement`, `interruptionHandler` and `invalidationHandler`. The binding check
  `current.effectiveUserIdentifier == principal.userID && "audit-session:..." == principal.sessionID` appears in two copies and
  a third with an `Int32` session. A drain primitive exists as `ListenerOperationGate` and again as
  `activeOperations` and two waiter lists in `ProviderSession` ([`ProviderIPC.swift:92-100`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L92)).
- **Why it matters:** this is the code that decides which process may talk to a root service. A fix to one copy (for example a
  new check on the audit token) is easy to miss in the others. Only the agent listener has a wrong-pin test.
- **Fix direction:** one `PinnedXPCListener<Role>` that owns the lock, the connection map, the pin, the binding check and the
  gate, with the role supplying the exported interface and the endpoint. Add one wrong-pin test per role.

#### DIP-SVC-05 Concrete collaborators and platform calls sit inside the logic types
- **Severity:** Low
- **Rules:** FR-32
- **Where:** [`ConfigurationService.swift:50-56`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L50), [`EncryptedSettingsStore.swift:33-36`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L33), [`ConfigurationService.swift:26-33`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L26), [`TrafficStatsHub.swift:70`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L70)
- **Evidence:** `ConfigurationService` holds the concrete `PolicyCoordinator`, `EncryptedConfigurationStore`,
  `EncryptedSettingsStore`, `TrafficStatsHub` and `ApplicationIdentityGuard`. `EncryptedSettingsStore` calls
  `FileManager.default` four times, `BootIdentity.current()` calls `sysctl`, and `TrafficStatsHub.init` creates a directory.
  Only the `ActiveProfileProviding` seam is a protocol.
- **Why it matters:** the tests build the real stack on disk under `/private/tmp`. That works but cannot inject a read or
  write failure, which is why the failure paths in CC-SVC-02 have no tests.
- **Fix direction:** a small `EncryptedFile` port (`load`, `save`, `rekey`) with a file adapter and an in-memory fake that
  can fail on demand.

### 4.6 Clean code

#### CC-SVC-01 Lines run to 268 characters and several statements share a line
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`PolicyCoordinator.swift:379`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L379) (268), [`TrustedFlowResolver.swift:22`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L22) (247), [`ProviderIPC.swift:17`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L17) (246), [`ConfigurationService.swift:511`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L511) (246), [`ProviderIPC.swift:386`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L386) (237), [`AgentIPC.swift:18`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L18) (232)
- **Evidence:** 187 source lines are over 160 characters (666 over 120) and 233 test lines are over 160. By file:
  `DNSTelemetry.swift` 32, `ConfigurationService.swift` 27, `PolicyCoordinator.swift` 21, `AgentIPC.swift` 19,
  `TrafficStatsHub.swift` 18, `ProviderIPC.swift` 18.
- **Why it matters:** line 379 builds a `Prompt` with eight arguments on one line, which hides which field is copied from the
  old prompt. Diffs of these lines are unreadable in review.
- **Fix direction:** one argument per line for calls over 120 characters and one statement per line.

#### CC-SVC-02 `try?` hides nine failures that matter and none of the 35 has a reason
- **Severity:** Medium
- **Rules:** FR-38, FR-20
- **Where:** [`ConfigurationService.swift:87`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L87), [`:290`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L290), [`:510-512`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L510), [`CodeRequirements.swift:116`](../../../policy-service/Sources/PolicyService/CodeRequirements.swift#L116), [`AgentIPC.swift:290`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L290), [`:486-487`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L486)
- **Evidence:** 35 real sites (the 8 further matches are the type names `Entry?` and `makeEntry`). None has a same-line comment.

  | Group | Sites | Reading |
  |---|---|---|
  | Reject an untrusted payload and reply `false` or an error | `ProviderIPC` 274, 314, 322, 330, 337, `ProcessLifecycle` 173 | Fails closed. Needs the comment only |
  | Identity or lookup that becomes "unknown" | `ProcessLifecycle` 68, `TrafficControls` 68 and 98, `ProcessLiveness` 21, `TrustedFlowResolver` 52, `DNSTelemetry` 312, `DNSBlocking` 62, `DNSAttribution` 83 and 84, `ApplicationIdentityGuard` 163, 164, 173 | Fails safe by design. Needs the comment only |
  | Encode a push that cannot realistically fail | `ChangeNotifications` 129, `DNSTelemetry` 496 | Harmless. Needs the comment |
  | Settings shape check | `ConfigurationService` 84 and 268, `ServiceSettings` 59 | Two reject, one defaults (BUG-SVC-01) |
  | Hides a failure that matters | `ConfigurationService` 87, 290, 510, 511, 512, `CodeRequirements` 116, `AgentIPC` 290, 486, 487 | See below |
  | Other | `ConfigurationService` 92 (rethrown), `DNSAttribution` 61 and 75 | Low |
- **Why it matters:** line 87 turns an invalid stored settings object into defaults with no log (BUG-SVC-01). Line 290 drops
  the error of a profile re-evaluation after a settings change. Lines 510 to 512 and `CodeRequirements.swift:116` are the
  rollback writes of a re-encryption: if one fails, the files and the key record can disagree and nothing is logged for that
  store. The three `hide` sites report "not hidden" without a log line.
- **Fix direction:** `do/catch` with a log line on the nine. A one-line comment on the rest. A single `try?`-free rollback that
  records which store failed to roll back.

#### CC-SVC-03 The app's settings are parsed with ten untyped reads and two spellings per key
- **Severity:** Medium
- **Rules:** FR-28, FR-40
- **Where:** [`ServiceSettings.swift:58-83`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L58), [`ConfigurationService.swift:84`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L84), [`:268`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L268)
- **Evidence:**
  ```swift
  guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return }
  let inner = root["settings"] as? [String: Any]
  let security = inner?["security"] as? [String: Any]
  (nested?[key] as? Bool) ?? (root[flat] as? Bool) ?? fallback
  ```
  Ten `[String: Any]` sites. Each setting has a nested key and a "vendor flat" fallback key, and `dnsBlocking` has three.
- **Why it matters:** the service enforces `blockAllTraffic`, `allowTerminalAccess` and `hideConnectionsFromOtherUsers` from key
  paths it copies by hand from the app's `SettingsEnvelope`. A renamed key in the app, or a value of the wrong type, silently
  becomes the default with no error.
- **Fix direction:** a `Codable` `EnforcedSettings` type shared with the app through the wire module, with a schema version
  and a golden test. The opaque rest of the blob stays `Data`.

#### CC-SVC-04 All 18 `@unchecked Sendable` lack a written justification and one has a race
- **Severity:** Medium
- **Rules:** FR-24
- **Where:** [`AgentIPC.swift:38`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L38), [`:163`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L163), [`:169`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L169), [`:514`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L514), [`ChangeNotifications.swift:48`](../../../policy-service/Sources/PolicyService/ChangeNotifications.swift#L48), [`DNSTelemetry.swift:302`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L302), [`:325`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L325)
- **Evidence:** the 18 classes by guard:

  | Guard | Types |
  |---|---|
  | `NSLock` over every mutable field | `ListenerOperationGate`, `ServiceChangeHub`, `FilterVerifier`, `ServiceLog`, `AuditDNSProcessResolver`, `TrustedDNSQueryIdentityResolver`, `ProcessLifecycleTracker`, `AuthenticatedAgentListener`, `AuthenticatedProviderListener`, `AuthenticatedLifecycleListener`, `Queue`, `LockedLookup`, `AuditTokenAppleVerifier` |
  | Immutable state plus a lock for the subscription ids | `AgentEndpoint` |
  | Immutable state only | `ProviderEndpoint`, `LifecycleEndpoint` |
  | One `weak var`, no lock | `ConnectionBox` |
  | Lock, with one unguarded read | `DNSTelemetryHub` (`rejectedRecords`, BUG-SVC-05) |

  None carries a comment that says why the conformance is safe.
- **Why it matters:** the claim "this is safe" lives only in the reader's head. The one unguarded read is exactly the kind of
  slip the written justification exists to catch.
- **Fix direction:** one allow-listed primitives file with `LockedState<Value>` (and the weak holder), and each remaining class
  uses it. Remove the `rejectedRecords` property, which only a test reads.

#### CC-SVC-05 Twenty-five tasks have no owner
- **Severity:** Medium
- **Rules:** FR-39
- **Where:** [`AgentIPC.swift:201`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L201), [`:479-502`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L479), [`:551`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L551), [`:570`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L570), [`ProviderIPC.swift:275-338`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L275), [`:378`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L378), [`:396`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L396), [`TrafficStatsHub.swift:123-138`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L123), [`PolicyCoordinator.swift:409`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L409)
- **Evidence:** 26 `Task {` sites, of which only the ticker's loop is owned. The rest are per-request or per-event
  fire-and-forget tasks. `TrafficStatsHub` starts one `Task { await self.pump() }` for every decision, report and rule match.
  `retire(flowID:)` starts `Task { await identityGuard.forget(flowID: flowID) }` from inside the actor. `ApplicationIdentityGuard`
  uses `Task.detached` twice.
- **Why it matters:** the request tasks are bounded by the operation gate and the session counter, which is a real owner for
  shutdown. The hub tasks and the guard `forget` are not, so a shutdown can finish while they still run, and a `forget` can run
  after the flow is admitted again. There is no `Task.sleep` polling in production, which is good.
- **Fix direction:** one pump task owned by the hub, started once and woken by the queue. Make `retire` await the guard. Give
  the request tasks a named owner (the gate) in one helper.

#### CC-SVC-06 Wire formats carry no version and three date encodings are in use
- **Severity:** Medium
- **Rules:** FR-23, FR-40
- **Where:** [`ConfigurationWire.swift:8-14`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L8), [`AgentIPC.swift:479`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L479), [`PolicyCoordinator.swift:152`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L152), [`ConfigurationService.swift:92`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L92), [`CodeRequirements.swift:60`](../../../policy-service/Sources/PolicyService/CodeRequirements.swift#L60)
- **Evidence:** `ConfigurationWire` uses ISO 8601. The legacy calls (`history`, `prompts`, `respond`) and the provider calls use a
  plain `JSONEncoder()`, which writes dates as seconds since 2001
  ([`AgentIPC.swift:496`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L496), [`ProviderIPC.swift:283`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L283)).
  The flow fingerprint uses `.millisecondsSince1970`. The state and requirement documents check `schema == 1` against a literal in
  two places, and a newer schema makes service start throw. No golden test pins any of the stores or payloads.
- **Why it matters:** one `Prompt` is encoded with two date formats depending on the route, and `Flow` is fingerprinted with a
  third. A client decoding with the wrong coder gets a wrong date or fails. A downgrade after a schema bump stops the service.
- **Fix direction:** one wire coder for all calls, a `version` field on each request family, a named `SchemaVersion` constant
  per store, and golden files for the three stores and each payload family.

#### CC-SVC-07 Closed vocabularies cross the wire as strings
- **Severity:** Low
- **Rules:** FR-15
- **Where:** [`ConfigurationWire.swift:221`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L221), [`:242`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L242), [`TrafficStatsHub.swift:340`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L340), [`ManagementWire.swift:85`](../../../policy-service/Sources/PolicyService/ManagementWire.swift#L85), [`ProfileState.swift:41`](../../../policy-service/Sources/PolicyService/ProfileState.swift#L41), [`ServiceSettings.swift:44`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L44)
- **Evidence:** `outcome: String // "allowed" | "denied"`, `TrafficStoreStatus.state` ("ok", "rollback-detected",
  "unavailable"), `SubscriptionUpdateResult.outcome` ("updated", "notModified", "failed", "skipped"), `interfaceKind` ("wifi",
  "wired", ...), `unknownNetwork` ("ask", "deactivate", "nothing", "activate"), and in the DNS wire `dnsProtocol`, `channel`,
  `route` and `resolverTransport`. `TrafficStatsHub.Integrity` is a typed enum that is flattened to a string at the edge, and
  `connections(...)` parses `"allowed"` and `"denied"` by string switch with a `default:` that throws
  ([`:232-237`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L232)).
- **Why it matters:** the app and the proxy spell these by hand, and a typo compiles.
- **Fix direction:** enums with an `unknown(String)` case in the wire module.

#### CC-SVC-08 English text and error strings travel as data
- **Severity:** Medium
- **Rules:** FR-10, FR-37, FR-46
- **Where:** [`TrafficControls.swift:19-22`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L19), [`PolicyCoordinator.swift:352`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L352), [`ConfigurationWire.swift:58-79`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L58), [`AgentIPC.swift:478-507`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L478)
- **Evidence:** `ServiceDecision.reason` is English text (`"Apple program allowed by setting"`, `"Prompt deadline expired"`,
  `"Authenticated user response"`) that is stored in history and shown by the monitor, and tests assert on it. `ServiceError.invalidConfiguration(String)`
  is documented as "safe to show to the user". `ServiceReplyError.wire(for:)` maps every unknown error to
  `storageFailure` (`default:` at [`:77`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L77)). The legacy calls
  reply with free strings.
- **Why it matters:** a translated app cannot localise a reason that is already a sentence, and a bug in an unrelated area is
  reported to the client as "storage failure". The legacy replies cannot be told apart by a client.
- **Fix direction:** a `DecisionReason` enum with associated values and one presentation table in the app. A typed
  `ServiceFailure` with a code and a debug detail that goes only to the log.

#### CC-SVC-09 Unreadable data becomes defaults or "nothing" in four places
- **Severity:** Medium
- **Rules:** FR-20
- **Where:** [`ConfigurationService.swift:83-88`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L83), [`EncryptedSettingsStore.swift:33`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L33), [`ServiceSettings.swift:59`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L59), [`DNSAttribution.swift:83-84`](../../../policy-service/Sources/PolicyService/DNSAttribution.swift#L83)
- **Evidence:** the settings load keeps the defaults when the saved object fails `validateRanges` (BUG-SVC-01).
  `EncryptedSettingsStore.load` returns `nil` ("no file yet") whenever `fileExists(atPath:)` is false, so a failed stat is
  read as a missing file, and the next save with `expectedRevision: nil` would create a fresh revision 1 over it. `ServiceSettings(json:)` returns defaults for a non-object.
  `verifiedHostnames` returns `nil` ("no names") when the cache read throws, which makes host rules not match.
- **Why it matters:** the good cases are worth stating: the three stores throw on a damaged envelope, `CodeRequirementStore`
  stops the load on a malformed record, and `TrafficStatsHub.requireStore` throws. The four above are the exceptions, and the
  first one is enforced behaviour.
- **Fix direction:** an unreadable store is an error that stops start-up (already the case for most) or moves the file aside.
  Distinguish "missing" from "unreadable" with `FileManager` error codes.

#### CC-SVC-10 Literal sizes, limits and durations are repeated in logic
- **Severity:** Low
- **Rules:** FR-43
- **Where:** [`TrafficStatsHub.swift:204`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L204), [`:256`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L256), [`TrafficGeo.swift:72`](../../../policy-service/Sources/PolicyService/TrafficGeo.swift#L72), [`ProviderIPC.swift:158`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L158), [`AgentIPC.swift:286`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L286)
- **Evidence:** `2_592_000` (30 days) appears twice in `TrafficStatsHub` and again in doc comments, `10_000` is a flow, hide,
  operation or admission cap in six files, `65_536` is the payload bound at four sites in `ProviderIPC` (with `262_144` and
  `524_288` for the others), and `1000` and `1_000_000` are query bounds. Lifetimes of 30, 60 and 120 seconds and a 512 entry
  cap are in initializer defaults.
- **Why it matters:** the same limit differs by one edit between the endpoint and the hub.
- **Fix direction:** a `ServiceLimits` value with units, used by both.

#### CC-SVC-11 Comments carry dates, vendor notes and history
- **Severity:** Low
- **Rules:** FR-45
- **Where:** [`AgentIPC.swift:67`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L67), [`:96`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L96), [`:130`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L130), [`ChangeNotifications.swift:3`](../../../policy-service/Sources/PolicyService/ChangeNotifications.swift#L3), [`ServiceSettings.swift:7-9`](../../../policy-service/Sources/PolicyService/ServiceSettings.swift#L7)
- **Evidence:** 17 comment lines date a change ("Added 27 October 2026", "(28 October 2026)"), 21 lines mention the vendor or
  "clone", and file headers cite research documents by relative path. 805 of 5,202 source lines are comments.
- **Why it matters:** the comments describe how the code was built and not the rule it enforces, so they age on the first
  refactor. The rule text (for example the settings semantics in `ServiceSettings.swift`) is valuable and should stay.
- **Fix direction:** keep the rule sentences, move the dates and provenance to commit messages.

#### CC-SVC-12 Test-only and misleading members ship in production
- **Severity:** Medium
- **Rules:** FR-36, FR-47
- **Where:** [`TrafficStatsHub.swift:322-327`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L322), [`ResponsibleAttribution.swift:17`](../../../policy-service/Sources/PolicyService/ResponsibleAttribution.swift#L17), [`ServiceLog.swift:64`](../../../policy-service/Sources/PolicyService/ServiceLog.swift#L64), [`AgentIPC.swift:23-28`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L23), [`DNSTelemetry.swift:482`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L482)
- **Evidence:**
  ```swift
  /// Test and diagnostic access: the whole history, all users.
  public func history(userID: UInt32) async throws -> TrafficHistory? {
  ```
  The `userID` argument is unused and the method returns the history of every user. The other members are `setLookupForTesting`,
  `ServiceLog.setSink`, `PeerCodePin.codeDirectoryHash` ("useful for self-contained development transport tests") and
  `DNSTelemetryHub.clear()`. The test helper `waitUntil` ([`ServiceTestSupport.swift:53`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L53)) has no caller.
- **Why it matters:** `TrafficStatsHub` is the type that enforces per-user separation, and it has a public method named after one
  user that returns everyone's data. A future caller passing a user ID would leak.
- **Fix direction:** move the test members behind `package` access or into the test support target, and delete `history(userID:)`
  or make it return an explicit `AllUsersHistory` for diagnostics.

#### CC-SVC-13 Run logs and notes sit in the package folder
- **Severity:** Low
- **Rules:** FR-47
- **Where:** `service/test-*.txt` (9 tracked files), `policy-service/WORKLOG.md`; `policy-service/Verification/*.log` (5 files) is ignored by git
- **Evidence:** about 140 KB of captured test output and a work log next to `Package.swift`.
- **Why it matters:** they go stale at the next run and are mistaken for current results.
- **Fix direction:** keep what is evidence in a release notes folder outside the package, delete the rest.

#### CC-SVC-14 Two functions pass 40 lines and several initializers pass 6 parameters
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`ConfigurationService.swift:376-425`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L376), [`PolicyCoordinator.swift:147-194`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L147), [`DNSTelemetry.swift:56`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L56)
- **Evidence:** `respond` is 48 code lines and `evaluate` 46. `DNSResolverMetrics.init` has 18 parameters,
  `DNSSummaryMetrics.init` 19 and `DNSLogRecord.init` 17, all written out by hand. `PolicyCoordinator.finish` has 8.
- **Why it matters:** `respond` mixes lifetime token binding (a pure step) with storing the rule, and `evaluate` mixes the
  decision with records and logs. The memberwise initializers are noise that the compiler generates for free.
- **Fix direction:** extract the lifetime binding (`respond`, lines 388 to 402) and the decision (`evaluate`, SRP-SVC-02). Drop
  the hand-written memberwise initializers where defaults are not needed.

### 4.7 Tests

#### TST-SVC-01 Every test class is XCTest and several files bundle unrelated types
- **Severity:** Medium
- **Rules:** FR-49, FR-11
- **Where:** [`RecryptLogLifecycleTests.swift`](../../../policy-service/Tests/PolicyServiceTests/RecryptLogLifecycleTests.swift), [`TrafficAndSchedulerTests.swift`](../../../policy-service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift), [`CancelAndPushTests.swift`](../../../policy-service/Tests/PolicyServiceTests/CancelAndPushTests.swift), [`ProfileAndSubscriptionTests.swift`](../../../policy-service/Tests/PolicyServiceTests/ProfileAndSubscriptionTests.swift)
- **Evidence:** 20 `XCTestCase` classes and no Swift Testing suite. `RecryptLogLifecycleTests` (12 tests) covers re-encryption,
  the logger and the ES lifecycle. `TrafficAndSchedulerTests` covers the statistics hub and the ticker. `ApplicationChangeTests`
  tests `ApplicationIdentityGuard`, and `TrafficControlsTests` (24 tests, 368 type lines) covers three production types. No file
  is named after an audit round, which is good.
- **Why it matters:** a change to the logger opens a file about key rotation, and the name does not say what is covered.
- **Fix direction:** one suite per production type (`ConfigurationServiceRekeyTests`, `ServiceLogTests`,
  `ProcessLifecycleTrackerTests`, `BlockAllExemptionsTests`, `ApplePlatformVerifierTests`, `ServiceTickerTests`), migrated to
  Swift Testing in that order.

#### TST-SVC-02 Tests depend on the real kernel, `swiftc`, fixed folders and a global hook
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** [`ProgramFixture.swift:36-45`](../../../policy-service/Tests/PolicyServiceTests/ProgramFixture.swift#L36), [`ServiceTestSupport.swift:59-64`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L59), [`TestDirectoryCleanup.swift:8-9`](../../../policy-service/Tests/PolicyServiceTests/TestDirectoryCleanup.swift#L8), [`AgentIPCTests.swift:15`](../../../policy-service/Tests/PolicyServiceTests/AgentIPCTests.swift#L15)
- **Evidence:**
  ```swift
  nonisolated(unsafe) private static var folders: [URL] = []
  override class func setUp() { super.setUp(); ResponsibleAttribution.setLookupForTesting { _ in nil } }
  ```
  `ProgramFixture` compiles C-like Swift programs with `/usr/bin/swiftc` and starts them as child processes (`sleep(120)`).
  `makeTestDirectory` writes to a fixed `/private/tmp/service-config-tests-<uuid>` and cleans up at process exit with `atexit`.
  Eight test classes set and reset the same static lookup. `ServiceHarness.make` builds a real `AuditTokenLiveness`,
  `AuditDNSProcessResolver` and `TrustedDNSQueryIdentityResolver` unless the test overrides them.
- **Why it matters:** the tests exercise real code paths, which is valuable, but they skip with `XCTSkip` when `swiftc` is
  missing, and they cannot run in parallel while the lookup is global. A failure leaves folders until the process exits.
- **Fix direction:** keep a small set of tagged integration tests for real XPC and real code signing, and run everything else on
  fakes injected through the new builder. Use `FileManager.temporaryDirectory` and a per-test cleanup.

#### TST-SVC-03 Time is real in five places and negative assertions use sleeps
- **Severity:** Medium
- **Rules:** FR-49, FR-33
- **Where:** [`CancelAndPushTests.swift:172`](../../../policy-service/Tests/PolicyServiceTests/CancelAndPushTests.swift#L172), [`DNSTelemetryTests.swift:268`](../../../policy-service/Tests/PolicyServiceTests/DNSTelemetryTests.swift#L268), [`TrafficAndSchedulerTests.swift:300-307`](../../../policy-service/Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift#L300), [`ServiceTestSupport.swift:48`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L48), [`ProgramFixture.swift:67`](../../../policy-service/Tests/PolicyServiceTests/ProgramFixture.swift#L67)
- **Evidence:** two tests wait 100 ms with `Task.sleep` and then assert that nothing arrived. The `SystemServiceTimer` test measures
  real elapsed time (`>= 0.1`). `ManualTimer.waitForSleepers` and `ProgramFixture.stop` poll with `Task.sleep` and `usleep`.
  `Date()` appears at 25 sites in the tests.
- **Why it matters:** a negative assertion after a fixed sleep passes on a slow machine for the wrong reason. The injected
  clock and `ManualTimer` already exist, so most of these are avoidable.
- **Fix direction:** await the code's own completion (`hub.flush()` already exists) and assert the absence on a fake clock.
  Keep one real-time test for `SystemServiceTimer`.

#### TST-SVC-04 Tests assert on message text
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`TrafficControlsTests.swift:74-95`](../../../policy-service/Tests/PolicyServiceTests/TrafficControlsTests.swift#L74), [`CancelAndPushTests.swift:38`](../../../policy-service/Tests/PolicyServiceTests/CancelAndPushTests.swift#L38)
- **Evidence:** `XCTAssertEqual(result?.reason, "Apple program allowed by setting")` and the equivalent for "Cancelled: the
  process ended" and "No matching rule; operation mode applies".
- **Why it matters:** the tests pin wording, so a copy edit breaks them (CC-SVC-08).
- **Fix direction:** assert the typed `DecisionReason` once it exists.

#### TST-SVC-05 Doubles are duplicated and the harness takes 20 parameters
- **Severity:** Low
- **Rules:** FR-49, FR-41
- **Where:** [`ServiceTestSupport.swift:66-79`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L66), [`ProviderIPCTests.swift:10-22`](../../../policy-service/Tests/PolicyServiceTests/ProviderIPCTests.swift#L10), [`ServiceTestSupport.swift:100-105`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L100)
- **Evidence:** `OneShot` in the harness and `ReplyOnce` in `ProviderIPCTests` are the same reply gate, and
  `ProviderIPCTests` redefines the agent and provider call helpers and builds its own listeners. Four more doubles live in
  single test files (`ScriptedApple` and `ScriptedAncestry` in `TrafficControlsTests.swift`, `FakeProcesses` in
  `DNSTelemetryTests.swift`, `FakeIdentities` in `DNSBlockingTests.swift`). `ServiceHarness.make` has 20 parameters and 45 code
  lines.
- **Why it matters:** a second double for one port blocks review. A 20-parameter factory hides what a test depends on.
- **Fix direction:** one reply gate in the support target and a `HarnessOptions` value.

#### TST-SVC-06 The security-relevant paths have thin direct tests
- **Severity:** Medium
- **Rules:** FR-49, FR-19
- **Where:** [`PolicyCoordinatorTests.swift`](../../../policy-service/Tests/PolicyServiceTests/PolicyCoordinatorTests.swift), [`AgentIPCTests.swift:78`](../../../policy-service/Tests/PolicyServiceTests/AgentIPCTests.swift#L78), [`ConfigurationRPCTests.swift:207`](../../../policy-service/Tests/PolicyServiceTests/ConfigurationRPCTests.swift#L207)
- **Evidence:** `PolicyCoordinatorTests` has 6 tests in 79 lines and passes `now:` explicitly. The overlay combinations
  (block all with exemptions, own traffic, Apple programs, re-evaluation, identity resolution) are tested through the full XPC
  harness. There is no test that the default `writers: nil` makes every user an administrator, wrong-pin rejection is tested
  for the agent listener only (`AgentIPCTests.swift:78`, `ConfigurationRPCTests.swift:250`), nothing tests `messageIsBound` returning false, no golden file for any store, and no contract
  suite for the 8 protocols that have a real and a fake conformer (`ProcessLivenessChecking`, `ApplePlatformVerifying`,
  `ProcessAncestryProviding`, `DNSProcessResolving`, `DNSQueryIdentityResolving`, `ClientOriginClassifying`, `ServiceTimer`,
  `SubscriptionManaging`).
- **Why it matters:** the decision pipeline is the most important logic in the product and is only reachable through code
  signing and XPC. A regression in one overlay shows up as a slow, indirect failure.
- **Fix direction:** characterization tests for `evaluate`, `setControls`, `replacePolicy(.reevaluate)` and
  `resolveIdentityPrompt` on the coordinator with a fake verifier and a fake clock, before SRP-SVC-02 moves anything. Pin
  BUG-SVC-02 with an expected-failure test.

### 4.8 Defects

#### BUG-SVC-01 An invalid additional range in the saved settings resets every enforced setting to its default
- **Verdict:** Plausible
- **Severity:** Medium
- **Rules:** FR-20, FR-38
- **Where:** [`ConfigurationService.swift:83-88`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L83)
- **Trace:** at start `serviceSettings` is `ServiceSettings()` and `settingsData` is the saved blob. When
  `ServiceSettings(json:)` yields a range list that `validateRanges` rejects, the line
  `if (try? parsed.validateRanges()) != nil { serviceSettings = parsed }` is skipped, so `blockAllTraffic`,
  `allowTerminalAccess`, `hideConnectionsFromOtherUsers`, `automaticProfileSwitching` and the rest stay at their defaults.
  `settings()` still returns the saved blob, so the app shows block-all on while the coordinator receives `blockAllTraffic == false`
  from `setControls(TrafficControls(serviceSettings))` ([`:90`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L90)). No line is logged.
- **Reach:** `updateSettings` validates before it saves, so the stored blob is only invalid after hand editing or after a
  later release tightens the range grammar of `PolicyEngine`. I could not settle from code whether either has happened.
- **Fix direction:** keep the valid fields, drop only the bad range, log the drop, and expose it in a status. Add a
  regression test with a stored blob that has one bad range and `blockAllTraffic: true`.

#### BUG-SVC-02 Re-evaluation paths apply fewer overlays than a new admission
- **Verdict:** Confirmed
- **Severity:** Low
- **Rules:** FR-04
- **Where:** [`PolicyCoordinator.swift:419-431`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L419), [`:360-383`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L360)
- **Trace:** `evaluate` calls `ownAllowance` and `appleAllowance`. `replacePolicy(.reevaluate)` calls only `appleAllowance`,
  so a pending prompt of OpenConnection's own process stays pending after the rule that asked about it is removed, while a new
  flow of the same process would be allowed as own traffic. `resolveIdentityPrompt` calls `engine.evaluate(flow)` and neither
  allowance, so with "Allow Apple programs" on, an Apple program whose stored requirement was unsatisfied and is now accepted
  still asks, where a fresh admission would allow it.
- **Reach:** needs a rule that asks for an own process, or an Apple program with an unsatisfied stored requirement. Both are
  rare, and the user only sees an extra prompt, never a wrong allow.
- **Fix direction:** SRP-SVC-02. Until then, a characterization test that pins each case.

#### BUG-SVC-03 `untilDate` rules are judged against the filter's timestamp
- **Verdict:** Plausible
- **Severity:** Medium
- **Rules:** FR-33, FR-04
- **Where:** [`ProviderIPC.swift:159-161`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L159), [`PolicyEngine.swift:554`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L554), [`XPCDecisionBridge.swift:264`](../../../filter-platform/XPCDecisionBridge.swift#L264)
- **Trace:** `XPCDecisionBridge` sends `observedAt: flow.observedAt`. `ProviderSession.evaluate` passes it as
  `timestamp: envelope.observedAt` into `TrustedFlowResolver`, which stores it in `Flow.timestamp`. The engine decides
  `.untilDate` with `flow.timestamp <= $0`. The service has its own `clock`, and its comments say time is "never a provider
  claim" for DNS attribution and statistics, but the rule lifetime uses the claim. No skew check exists in `evaluate`.
- **Reach:** a filter with a stale or wrong clock, or a compromised filter, keeps an expired date-limited allow rule alive.
  The filter is code-pinned and normally sets the time itself, so reach is limited.
- **Fix direction:** stamp `Flow.timestamp` from the service clock in `ProviderSession.evaluate` and keep `observedAt` only as a
  measurement for reports.

#### BUG-SVC-04 The map labels addresses "Local Network" that the rule engine does not treat as local
- **Verdict:** Confirmed
- **Severity:** Low
- **Rules:** FR-04
- **Where:** [`TrafficGeo.swift:48-67`](../../../policy-service/Sources/PolicyService/TrafficGeo.swift#L48), [`IPAddress.swift:34-40`](../../../policy-core/Sources/PolicyCore/IPAddress.swift#L34), [`PolicyEngine.swift:579`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L579)
- **Trace:** `LocalAddress.isLocal("100.64.0.1")` is true (`o1 == 100 && (64...127).contains(o2)`), and so are all of
  `0/8`, `127/8`, every address from `224.0.0.0` up, `fc00::/7` and all of `ff00::/8`. The engine's `isBuiltInLocalNetwork` covers
  `224.0.0.0/24`, `10/8`, `172.16/12`, `192.168/16`, link-local, `fd00::/8` and four IPv6 multicast scopes. A connection to a
  Tailscale address shows as "Local Network" on the map and in the connection rows, but a "Local Network" rule does not match it.
- **Reach:** display only. No traffic decision uses `LocalAddress`.
- **Fix direction:** one address classifier in `PolicyCore` (public) that both the engine and the monitor use, which also
  replaces `TrustedFlowResolver.canonicalAddress` and `BlockAllExemptions.isLoopback`.

#### BUG-SVC-05 `rejectedRecords` is read without the lock
- **Verdict:** Latent
- **Severity:** Low
- **Rules:** FR-24
- **Where:** [`DNSTelemetry.swift:346`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L346), [`:393`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L393)
- **Trace:** `ingest` increments the counter inside `lock.withLock`. The `public private(set) var` getter has no lock. The only
  reader is `DNSTelemetryTests.swift:101`, so no production code reaches it.
- **Fix direction:** delete the property or read it under the lock (CC-SVC-04).

#### BUG-SVC-06 A failed hide drops the whole pending batch
- **Verdict:** Plausible
- **Severity:** Low
- **Rules:** FR-20, FR-38
- **Where:** [`TrafficStatsHub.swift:155-161`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L155)
- **Trace:** in `settle()` a throw from `store.hide` for one user increments `droppedJobs` and the loop moves on, and
  `pendingHides.removeAll()` then clears every user's pending ids, including the user whose call failed. That user's
  "hide from monitor" rule is not applied to those connections and nothing is retried or logged.
- **Reach:** needs a storage error in the statistics store.
- **Fix direction:** keep the ids whose call failed and log the failure.

#### BUG-SVC-07 A failed permission change after a save leaves the in-memory settings revision stale
- **Verdict:** Latent
- **Severity:** Low
- **Rules:** FR-20
- **Where:** [`EncryptedSettingsStore.swift:59-61`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L59), [`ConfigurationService.swift:271-275`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L271)
- **Trace:** `save` writes the file atomically (revision N+1), then calls `setAttributes(0o600)`, which can throw. The error
  reaches `updateSettings`, where `settingsRevision = try await settingsStore.save(...)` is not assigned, so memory keeps N
  while disk has N+1. Every later `updateSettings` then throws `revisionConflict`, and `revisions()` reports N, so a client
  cannot recover until restart. The configuration store in `PolicyCore` has the same shape and was not read.
- **Reach:** needs `chmod` to fail on a file the service just wrote, which is not seen in normal use.
- **Fix direction:** set permissions on the temporary file before the atomic move, or reload the revision after a failed save.

#### BUG-SVC-08 A stopped coordinator turns a stored rule into "not stored"
- **Verdict:** Latent
- **Severity:** Low
- **Rules:** FR-20
- **Where:** [`ConfigurationService.swift:416-424`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L416)
- **Trace:** inside the `do` block `save(candidate)` succeeds and `configuration` and `revision` advance. If
  `coordinator.replacePolicy` then throws `ServiceError.stopped`, the `catch` returns `ruleStored: false` with `ruleError`. The
  rule is on disk and in memory, and the reply says it is not.
- **Reach:** only while the service shuts down during a rule reply.
- **Fix direction:** return `ruleStored: true` once the save succeeded and report the apply failure separately.

#### BUG-SVC-09 Two concurrent `subscribeToChanges` calls leave a subscription that is never removed
- **Verdict:** Plausible
- **Severity:** Low
- **Rules:** FR-39
- **Where:** [`AgentIPC.swift:360-372`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L360), [`:446-461`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L446)
- **Trace:** each call runs in its own unstructured `Task` through `run`. Both tasks call `unsubscribe()` (nothing to remove),
  both subscribe, and the second `subscriptionLock.withLock { subscriptionID = id }` overwrites the first id. The first
  subscription stays in the hub until the connection invalidates and delivers every notification twice. `subscribeToDNS` has
  the same shape.
- **Reach:** needs a client that calls subscribe twice without waiting for the reply.
- **Fix direction:** serialize subscribe and unsubscribe per endpoint, or replace the id under the lock and unsubscribe the old one.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Separate listeners and interfaces for agent, provider and lifecycle roles | A forged exit event or a filter call cannot reach the agent surface, and the ES extension can only report lifecycle | [`AgentIPC.swift:558-573`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L558), [`ProviderIPC.swift:385-399`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L385), [`ProcessLifecycle.swift:1-14`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L1) |
| Code pin plus per-message user and audit session binding | Two independent checks on the same peer, and a wrong-code peer never reaches the exported object | [`AgentIPC.swift:566`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L566), [`:473-476`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L473), `AgentIPCTests.swift:78` |
| The service never takes a path, UID, session or time from a client | Identity comes from audit tokens, hostnames from its own DNS cache, boot id from the service | [`TrustedFlowResolver.swift:36-64`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L36), [`ProviderIPC.swift:164-170`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L164), [`DNSAttribution.swift:5-10`](../../../policy-service/Sources/PolicyService/DNSAttribution.swift#L5) |
| Immutable flow record and provider leases | A reused flow id cannot change identity or destination, and a second connection cannot take over a flow | [`PolicyCoordinator.swift:152-157`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L152), [`:196-210`](../../../policy-service/Sources/PolicyService/PolicyCoordinator.swift#L196), `PolicyCoordinatorTests.swift` |
| Identity guard fails safe | A process that cannot be inspected counts as unsatisfied, so the worst result is an extra prompt | [`ApplicationIdentityGuard.swift:5-12`](../../../policy-service/Sources/PolicyService/ApplicationIdentityGuard.swift#L5), [`:157-171`](../../../policy-service/Sources/PolicyService/ApplicationIdentityGuard.swift#L157) |
| A damaged requirement store stops the load | Dropping a record would silently disable a check | [`CodeRequirements.swift:61-66`](../../../policy-service/Sources/PolicyService/CodeRequirements.swift#L61) |
| Versioned encrypted envelope with authenticated metadata and a revision | Format, version, key id and revision are bound into the seal, and a stale revision is rejected | [`EncryptedSettingsStore.swift:9-16`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L9), [`:47-62`](../../../policy-service/Sources/PolicyService/EncryptedSettingsStore.swift#L47) |
| Validate, save, then apply, under one lock with optimistic revisions | Memory and disk cannot disagree on a normal failure, and two writers cannot interleave | [`ConfigurationService.swift:112-117`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L112), [`:202-219`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L202) |
| `ServiceClock`, `ServiceTimer` and `ManualTimer` | Time-driven code is testable without real waiting | [`ServiceTicker.swift:3-23`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L3), [`ServiceTestSupport.swift:25-51`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L25) |
| `ServiceChangeHub` coalescing with a sequence and `flush` | Notifications are hints that can be lost, and a client can detect a gap | [`ChangeNotifications.swift:1-11`](../../../policy-service/Sources/PolicyService/ChangeNotifications.swift#L1), [`:92-96`](../../../policy-service/Sources/PolicyService/ChangeNotifications.swift#L92) |
| Per-user separation and the safe default for other users' data | `.user(uid)` scope on every query and `othersHidden` defaults to hidden | [`TrafficStatsHub.swift:6-12`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L6), [`DNSTelemetry.swift:344`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L344), [`:442-446`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L442) |
| Statistics integrity does not stop the firewall | A rolled-back store records nothing and reports, and the filter keeps deciding | [`TrafficStatsHub.swift:76-92`](../../../policy-service/Sources/PolicyService/TrafficStatsHub.swift#L76) |
| Logging policy with redaction and private detail | Message text is public and anything that identifies a person goes in `detail` | [`ServiceLog.swift:4-13`](../../../policy-service/Sources/PolicyService/ServiceLog.swift#L4), [`:37-43`](../../../policy-service/Sources/PolicyService/ServiceLog.swift#L37) |
| `ListenerOperationGate` and `ProviderSession.close` drain on shutdown | Admitted work finishes before history is saved | [`AgentIPC.swift:37-59`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L37), `ServiceLifecycleTests.swift:9` |
| `ServiceHarness` over real code-pinned XPC | Tests prove the real wire, pin and binding behaviour end to end | [`ServiceTestSupport.swift:81-217`](../../../policy-service/Tests/PolicyServiceTests/ServiceTestSupport.swift#L81) |

## 6. Rule verdicts for this area

| Rule | Verdict | Evidence |
|---|---|---|
| FR-01 | Partial | No app-wide aggregate, but `ConfigurationService` and `PolicyCoordinator` each own several features (3.1, 3.2) |
| FR-02 | Open | 21, 20 and 21 stored properties in `PolicyCoordinator`, `ConfigurationService`, `ProviderSession` |
| FR-03 | Partial | Overlays are small pure functions, but the pipeline is inside the actor and repeated (SRP-SVC-02) |
| FR-04 | Open | Verdict assembled in four places, authority in four, three address parsers, two local-network definitions |
| FR-05 | Partial | `Evaluation` and `DecisionSource` are enums, but prompt state is spread over `records`, `pending`, `deadlines`, `endedProcessPrompts` |
| FR-06 | Partial | Every query must `await settle()` first (7 sites), `setControls` must be pushed after construction, two-phase wiring in `init` |
| FR-07 | Supported | Outcomes are return values, with `stateDirty` and `droppedJobs` as deliberate status counters |
| FR-08 | N/A | No views |
| FR-09 | Partial | Getters are pure, but `DNSTelemetryHub.query` writes `lastLogRequest` by design (keep-alive) |
| FR-10 | Open | English `ServiceDecision.reason` and "safe to show" error messages (CC-SVC-08) |
| FR-11 | Partial | Six multi-concept files (SRP-SVC-08), tests grouped by feature (TST-SVC-01) |
| FR-12 | N/A | No screens. RPC extension is OCP-SVC-01 |
| FR-13 | Partial | Two `default:` over app enums (OCP-SVC-02), one unknown value mapped to a real case |
| FR-14 | Partial | Each wire type and code is declared once, but RPC and authority are in several lists |
| FR-15 | Open | Closed vocabularies as strings (CC-SVC-07) |
| FR-16 | N/A | No refreshable sources |
| FR-17 | N/A | No cross-cutting opt-in duties |
| FR-18 | N/A | No reusable components of that kind |
| FR-19 | Open | 8 protocols with a fake and a real conformer and no contract suite (TST-SVC-06) |
| FR-20 | Partial | Stores throw and a bad requirement store stops start, but four reads fall back to defaults (CC-SVC-09) |
| FR-21 | Partial | `GeoLocationProviding` default body and 5 `@objc optional` RPCs (LSP-SVC-01) |
| FR-22 | N/A | No identifiable value types with custom equality |
| FR-23 | Open | Versioned stores, but unversioned payloads, three date encodings, no goldens (CC-SVC-06) |
| FR-24 | Open | 18 `@unchecked Sendable` outside one primitives file, none justified (CC-SVC-04) |
| FR-25 | N/A | No views |
| FR-26 | Open | `AgentRPC` 41, `ProviderRPC` 11, `PolicyCoordinator` about 30 members (ISP-SVC-02) |
| FR-27 | Supported | `ConfigurationService` intents persist before they apply |
| FR-28 | Partial | Typed payloads, but 10 `[String: Any]` reads for the settings blob and string errors across XPC |
| FR-29 | Supported | `TrustedFlowResolver` takes a typed `AuditFlowInput` |
| FR-30 | Open | 8 initializers default an I/O dependency, no root in this module (DIP-SVC-01) |
| FR-31 | Open | `ServiceLog.shared` and the static override (DIP-SVC-02) |
| FR-32 | Partial | Many ports exist, but listeners, files, sysctl and `SecRequirement` are used directly (DIP-SVC-04, DIP-SVC-05) |
| FR-33 | Partial | `ServiceClock` everywhere, defaulted 11 times, four more `Date()` defaults, DNS attribution on the wall clock (DIP-SVC-03) |
| FR-34 | Partial | Direction is correct, but server and wire are one module that all clients link (ISP-SVC-01) |
| FR-35 | Partial | `SubscriptionManaging` and `GeoLocationProviding` are ports, XPC protocols live in the server module |
| FR-36 | Partial | No sample mode, but test hooks ship in production (CC-SVC-12) |
| FR-37 | Partial | Many typed errors, but a `String` slot on the wire and an unknown-to-storage mapping (CC-SVC-08) |
| FR-38 | Open | 35 `try?`, none with a reason, 9 hide failures (CC-SVC-02) |
| FR-39 | Partial | No polling sleeps in production, but 25 unowned tasks (CC-SVC-05) |
| FR-40 | Partial | Store formats are declared once, settings key paths and mach names are duplicated with the app |
| FR-41 | Open | 187 lines over 160, 2 functions over 40, initializers of 10 to 19 parameters (CC-SVC-01, CC-SVC-14) |
| FR-42 | Partial | Names are consistent, but `AgentEndpoint.actor` shadows a keyword and `TrafficControls` names five things |
| FR-43 | Open | Repeated literal limits (CC-SVC-10) |
| FR-44 | N/A | No views |
| FR-45 | Partial | Rule comments are good, 17 dated and 21 vendor mentions (CC-SVC-11) |
| FR-46 | Open | User-facing English decided in the service (CC-SVC-08) |
| FR-47 | Partial | Dead test helper, test-only members, stray logs (CC-SVC-12, CC-SVC-13) |
| FR-48 | N/A | No page scripts |
| FR-49 | Open | All XCTest, real kernel and `swiftc`, sleeps in 5 files, assertions on text (TST-SVC-01 to TST-SVC-04) |

## 7. Proposed fix order for this area

1. **Characterization tests for the coordinator** (TST-SVC-06). Add direct tests for `evaluate`, `setControls`,
   `replacePolicy(.reevaluate)`, `resolveIdentityPrompt` and the administrator default, with a fake Apple verifier and a fake
   clock. Pin BUG-SVC-02 and BUG-SVC-03 as expected failures. No production change.
2. **Delete dead and test-only code** (CC-SVC-12, CC-SVC-13). Remove `history(userID:)`, `waitUntil`, `DNSTelemetryHub.rejectedRecords`
   and the stray logs, and move the test hooks behind `package` access. Closes BUG-SVC-05.
3. **Fix the silent failures with regression tests** (CC-SVC-02, CC-SVC-09). BUG-SVC-01 (keep valid settings, log the drop),
   BUG-SVC-06, BUG-SVC-07, BUG-SVC-08 and the three `hide` `try?` sites. One `do/catch` with a log per site.
4. **Decide the administrator default with the owner** (SRP-SVC-07), then make the writer list required and replace the `nil`
   actor with an explicit `.internal` authority. Coordinate with the daemon area.
5. **Extract `ConnectionDecisionPipeline`** (SRP-SVC-02, SRP-SVC-01, CC-SVC-14). Pure value, four call sites, tests from step 1
   now pass. Closes BUG-SVC-02.
6. **Stamp the flow time from the service clock** (BUG-SVC-03, DIP-SVC-03). Inject one `ServiceClock` at the root and remove
   the `{ Date() }` defaults and the `now:` parameters.
7. **One `RequestAuthority` table and `Authorizer`** (SRP-SVC-06, SRP-SVC-04, OCP-SVC-01). The endpoint asks the table and the
   services stop re-deriving the answer. Add the missing tests for origin on bare answers.
8. **One `PinnedXPCListener<Role>` and one drain gate** (DIP-SVC-04, SRP-SVC-05). Add a wrong-pin test per role.
9. **Typed settings and golden formats** (CC-SVC-03, CC-SVC-06, OCP-SVC-03, CC-SVC-07). A `Codable` `EnforcedSettings` with a
   version, one wire coder, goldens for the three stores and each payload family, enums for the string vocabularies.
10. **Split `ConfigurationService` by responsibility** (SRP-SVC-03) behind the same facade, and regroup the six multi-concept
    files (SRP-SVC-08, SRP-SVC-09). Mechanical after the tests above exist.
11. **Replace the globals** (DIP-SVC-02, DIP-SVC-01, ISP-SVC-03). A `ServiceLogging` port, a responsible-process port and a
    `ServiceDependencies` value built by the root with no I/O defaults.
12. **Split the module** (ISP-SVC-01, ISP-SVC-02). A `PolicyServiceWire` target for the protocols and payloads, which the app,
    CLI and platform packages import. Do this with the APP, CLI and PLAT owners.
13. **One address classifier in `PolicyCore`** (BUG-SVC-04), replacing the three parsers in this module.
14. **Concurrency hygiene** (CC-SVC-04, CC-SVC-05, BUG-SVC-09). One primitives file for locked state, an owned pump task, serialized
    subscribe.
15. **Tests to Swift Testing by production type, without sleeps** (TST-SVC-01 to TST-SVC-05), keeping a tagged integration set
    for real XPC and real code signing.
16. **Typed decision reasons and wire errors** (CC-SVC-08, LSP-SVC-02, OCP-SVC-02). Needs a coordinated change with the app's
    presentation tables.
17. **Line width and small-style pass** (CC-SVC-01, CC-SVC-10, CC-SVC-11, LSP-SVC-01, DIP-SVC-05). Last, because earlier steps
    move most of the long lines.

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `Sources/PolicyService/AgentIPC.swift` | file | 483 | split planned | Holds the code pin and gate, the 41-method contract, the endpoint and the listener, which change for different reasons. They go to `PinnedXPCListener`, the contract in the wire module, the endpoint and its capability handlers |
| `Sources/PolicyService/ConfigurationService.swift` | file | 474 | split planned | Contains `ConfigurationProjection` (moves to `PolicyCore`), `BootIdentity` and `ConfigurationActor` (own files) and the service, which is split by SRP-SVC-03 |
| `Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService` | 443 | split planned | Ten jobs behind one lock. The facade and lock stay and the authorization matrix, settings enforcement, profile and network state, and key rotation move out |
| `Sources/PolicyService/AgentIPC.swift` | `AgentEndpoint` | 331 | split planned | The binding shell stays. The 35 bodies group into capability handlers that take an `Authority` value |
| `Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator` | 302 | split planned | Flows, prompts and leases are one aggregate and stay in the actor. The decision pipeline and the ended-process bookkeeping move out as pure and small types |
| `Sources/PolicyService/ConfigurationService.swift` | `ConfigurationService.respond` (line 376) | 48 | split planned | The lifetime token binding at lines 388 to 402 is a pure step that is extracted. The store and answer sequence stays whole |
| `Sources/PolicyService/PolicyCoordinator.swift` | `PolicyCoordinator.evaluate` (line 147) | 46 | split planned | The decision part becomes the pipeline call (SRP-SVC-02). Recording, observer and log stay as the short sequence |
| `Tests/PolicyServiceTests/TrafficControlsTests.swift` | `TrafficControlsTests` | 368 | split planned | Covers the Apple verifier, block-all exemptions and process ancestry, three production types. One suite each |
| `Tests/PolicyServiceTests/ApplicationChangeTests.swift` | `testRuleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt` (line 30) | 77 | split planned | One scenario that asserts three behaviours (store, rebuild, prompt). Three tests over a shared fixture |
| `Tests/PolicyServiceTests/ProviderIPCTests.swift` | `testRealProviderIdentityAgentResponseAndConnectionOwnership` (line 38) | 67 | split planned | Asserts identity, agent answer and ownership in one body. Three tests |
| `Tests/PolicyServiceTests/CancelAndPushTests.swift` | `testChangesArePushedToTheSubscribedConnectionAndCoalesced` (line 107) | 64 | split planned | Push, coalescing and unsubscribe are separate behaviours |
| `Tests/PolicyServiceTests/DNSTelemetryTests.swift` | `testProviderToAgentOverRealXPCWithPushAndQueries` (line 197) | 59 | split planned | Push and query are separate behaviours and the sleep goes with the split |
| `Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `testProviderReportsAndDecisionsReachStatisticsOverRealXPC` (line 198) | 59 | one concept | One end-to-end flow (report in, statistics out) that is the point of the test. Keep as the single integration test for it |
| `Tests/PolicyServiceTests/ProfileAndSubscriptionTests.swift` | `testNetworkChangesSwitchTheProfileAndAreSavedAndAnnounced` (line 96) | 48 | split planned | Switch, save and announce are three assertions on three effects |
| `Tests/PolicyServiceTests/ServiceTestSupport.swift` | `ServiceHarness.make` (line 100) | 45 | one concept | It assembles one harness. The 20 parameters become a `HarnessOptions` value (TST-SVC-05) |
| `Tests/PolicyServiceTests/SettingsEnforcementTests.swift` | `testFilterVerificationFlagsMismatchesBetweenReportsAndDecisions` (line 225) | 45 | one concept | One verifier scenario with three mismatch kinds in a table. Becomes a parameterised test |
| `Tests/PolicyServiceTests/TrafficAndSchedulerTests.swift` | `testDecisionsAndReportsFeedPerUserStatisticsOnTheServiceClock` (line 27) | 43 | one concept | One clock-driven statistics scenario |
| `Tests/PolicyServiceTests/ConfigurationRPCTests.swift` | `testConfigurationReadWriteRevisionsAndValidation` (line 127) | 41 | split planned | Read, write, revision and validation are four behaviours |
| `Tests/PolicyServiceTests/TrafficControlsTests.swift` | `testBlockAllExemptions` (line 274) | 41 | one concept | A table of exemption cases for one function. Becomes a parameterised test |
