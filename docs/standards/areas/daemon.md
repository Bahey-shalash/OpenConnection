# Daemon host

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 27 findings below, 9 are closed,
> 18 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#dmn). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `daemon-host/` (`Sources/DaemonHost` 9 files, `Sources/OpenConnectionDaemon/main.swift`, `Package.swift`, `Tests/DaemonHostTests` 6 files).
17 files, 2,708 lines (1,413 source, 1,295 tests).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | `DaemonRuntime` is composition root, listener host, history checkpointer and shutdown sequencer in one actor with 28 stored properties, and `DaemonSettings` is schema, defaults and validation policy in one 34-field struct. |
| O Open/closed | Mixed | Every optional feature is an `if` block in `prepare` and a hand-written line in `start()` and `completeShutdown()`, but the time, network and fetch seams are injectable. |
| L Liskov substitution | Mixed | Five protocols have a real adapter and one or more fakes, and none has a shared contract suite. The Keychain write backend is never run. |
| I Interface segregation | Mixed | `HostEnvironment` bundles 14 optional seams and `DaemonRuntime` exposes 13 collaborators as public `let`s. The per-adapter ports are small (1 to 2 requirements). |
| D Dependency inversion | Mixed | The ports are good, but default arguments build live adapters and clocks in 9 places and the adapters are built in three places (`main`, `prepare`, `start`). |
| Clean code | Weak | 181 lines over 160 characters (the longest line in the repo is `daemon-host/Package.swift:3`, 1,476 characters), a 34-parameter initializer, 10 `try?`, and literals in logic. |
| Tests | Mixed | Deterministic timers and real anonymous XPC give strong end-to-end coverage, but the five test files are named after rounds of work, `main.swift` is untested, and three adapters never run. |

## 1. Summary

- **`DaemonRuntime.prepare` is the composition root, but it is not only wiring.** Of its 88 code lines
  ([`DaemonRuntime.swift:131-222`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131)), roughly half wire objects. The rest
  validate paths on disk, load and check the encrypted store, derive keys, read the history file, create a directory, decide
  which features are on from `?? true` defaults, and assemble the change-state closure
  ([`DaemonRuntime.swift:177-181`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L177)). See section 3.1.
- **`DaemonRuntime` owns four jobs and 28 stored properties.** Composition, listener lifecycle, history checkpointing (with its own
  counter, waiter list and maintenance task) and shutdown sequencing share one actor
  ([`DaemonRuntime.swift:87-327`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L87)). The lifecycle is encoded by
  `stopped`, `finalCheckpointSaved`, `shutdown` and the nil-ness of three listeners, not by one enum
  ([`DaemonRuntime.swift:115-120`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L115)).
- **Adapters are built in three places, and default arguments build more.** `main.swift` builds the Keychain provider and the signal
  waiter ([`main.swift:50`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L50)), `prepare` builds the other adapters, and `start()`
  builds the XPC listeners and `ProcessAncestryClassifier`
  ([`DaemonRuntime.swift:235-244`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L235)). Four `Date()` clock defaults and five
  other live-adapter defaults sit in initializer signatures (DIP-DMN-01).
- **The platform ports exist and are the best part of the design.** `KeychainReadBackend`, `GenerationValueBackend`, `NetworkPathSource`,
  `WiFiNetworkNaming`, `GeoDownloading` (from the geo package) and `HistoryCheckpointWriter` isolate Security, LocalAuthentication, Network,
  CoreWLAN, URLSession and the encrypted store. They sit in the same target as the host logic, so nothing stops logic from importing the
  frameworks (DIP-DMN-03). `FileManager.default` is used directly at 12 sites with no port.
- **The decision code is separate from the I/O in the schedulers.** `SubscriptionScheduler` and `GeoUpdateScheduler` take a clock and a
  `ServiceTimer`, and the tests drive them with a manual timer, so no test waits for real time. The two scheduler loops copy each other
  (CC-DMN-05).
- **Two real defects, both small.** An unreadable subscription store reads as "no subscriptions" and as "Unknown subscription" inside the
  scheduler (BUG-DMN-02). `SubscriptionManager.remove(deleteRules:)` removes the subscription first and can fail on the rule delete without
  announcing the change (BUG-DMN-01).
- **Startup treats two stores differently.** A damaged statistics store does not stop the host, but a history file that cannot be
  decrypted aborts `prepare` ([`DaemonRuntime.swift:187`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L187)) and so aborts the firewall
  policy host (CC-DMN-06).
- **`DaemonSettings` is the worst file in the module for line width.** 24 of its 170 lines are over 160 characters (14 %, the second
  highest of any production file in the repo). It has 34 stored fields, an initializer with 34 parameters, and four dated "Added 27 October
  2026" comments ([`DaemonSettings.swift:7-137`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L7)).
- **Validation rules are written more than once.** The key-token character set appears in three places, the Mach label rule in two, and
  the 32-byte key read in two ([`DaemonSettings.swift:101`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L101),
  [`DaemonSettings.swift:122`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L122),
  [`KeychainKeyProvider.swift:36`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L36)).
- **The shutdown design is careful and tested.** Concurrent `stop()` callers join one task, a failed final checkpoint can be retried, and
  schedulers stop before the listeners drain ([`DaemonRuntime.swift:293-326`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L293)).
  Keep this behaviour when the checkpoint logic moves out.
- **`main.swift` holds untested file I/O.** `persistConfigurationKey` rewrites the settings file (atomic replace, permissions) in the
  executable target, which has no test target ([`main.swift:67-81`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L67)).
- **Test files are named after rounds, not types.** `DaemonFeatureTests`, `HostIntegrationTests`, `GeoAndDNSTests` and `DaemonHostTests`
  each hold several production types' tests, and `GeoAndDNSTests.swift` declares three classes (TST-DMN-01).

## 2. File inventory

| File | Code lines | Types declared | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Sources/DaemonHost/DaemonRuntime.swift` | 288 | `HistoryCheckpointWriter`, `EncryptedHistoryCheckpointWriter`, `HostStatus`, `ListenerOverride`, `HostEnvironment`, `DaemonRuntime` | Host composition, listener start and stop, history checkpoints, shutdown, status | PolicyService, PolicyCore, ConnectionHistory, TrafficStats, SubscriptionUpdater, GeoLookup, CryptoKit | Split: checkpointer and lifecycle leave the actor, `prepare` stages named |
| `Sources/DaemonHost/DaemonSettings.swift` | 140 | `DaemonHostError`, `DaemonSettings`, `UnusedKeychainBackend`, `LocalStorageBoundary` | Settings schema, defaults, path resolution, validation, file boundary check | PolicyService (`PeerCodePin`), Darwin, FileManager | Split: schema, validator, boundary |
| `Sources/DaemonHost/KeychainKeyProvider.swift` | 85 | `KeyProviderError`, `KeychainReadRequest`, `KeychainReadBackend`, `KeychainKeyProvider`, `RotatableKeychainKeyProvider`, `SecurityKeychainReadBackend`, `HistoryKeyDerivation`, `TrafficKeyDerivation` | Read-only key lookup, Keychain adapter, key derivation | Security, LocalAuthentication, CryptoKit | Mixed: adapter and derivation share a file with the providers |
| `Sources/DaemonHost/GenerationCounters.swift` | 75 | `GenerationValueBackend`, `InMemoryGenerationBackend`, `ProtectedGenerationCounter`, `KeychainGenerationBackend`, `GenerationProtectionFactory` | Anti-rollback counter format, Keychain adapter, factory | Security, LocalAuthentication, CryptoKit, TrafficStats | One concept, adapter to be moved with the other adapters |
| `Sources/DaemonHost/NetworkDiscovery.swift` | 152 | `ObservedPath`, `NetworkPathSource`, `WiFiNetworkNaming`, `NoWiFiNames`, `SystemNetworkPathSource`, `CoreWLANNames`, `NetworkDiscovery`, `ReportCounter` | Ports, two OS adapters, ordered report handling | Network, CoreWLAN, Synchronization, PolicyService | Mixed: ports, adapters and actor in one file |
| `Sources/DaemonHost/SubscriptionScheduler.swift` | 132 | `SubscriptionScheduler` (+`Run`) | Schedule loop, retry of unapplied results, manual update | PolicyService, SubscriptionUpdater | One concept (loop shape duplicated in the geo scheduler) |
| `Sources/DaemonHost/SubscriptionManager.swift` | 65 | `SubscriptionManager` | Host side of the subscription RPCs, wire mapping, phase decision | PolicyService, SubscriptionUpdater | Mixed: mapping and decision inside an RPC adapter |
| `Sources/DaemonHost/GeoSupport.swift` | 152 | `GeoDatabaseProvider`, `URLSessionGeoDownloader`, `DownloadCollector`, `GeoUpdateScheduler` | Database swap, HTTPS download adapter, update schedule | GeoLookup, URLSession, FileManager | Mixed: three concepts in a file named "Support" |
| `Sources/DaemonHost/ConfigurationInitializer.swift` | 19 | `ConfigurationInitializer` | First-run provisioning of the empty configuration | PolicyCore | Good |
| `Sources/OpenConnectionDaemon/main.swift` | 78 | `SignalWaiter`, `OpenConnectionDaemon` | Argument handling, key provider and signal setup, settings file rewrite | DaemonHost, Darwin | Mixed: composition plus file I/O |
| `Package.swift` | 3 | none | Package manifest on three lines | PolicyCore, PolicyService, monitor, subscriptions, geo | Line 3 is 1,476 characters |
| `Tests/DaemonHostTests/DaemonHostTests.swift` | 168 | `DaemonHostTests`, `RecordingKeychain` | Keychain, key derivation, settings, boundary, checkpoint and shutdown tests | DaemonHost | Mixed names, see TST-DMN-01 |
| `Tests/DaemonHostTests/DaemonFeatureTests.swift` | 372 | `FakePathSource`, `Recorder`, `ScriptedLiveness`, `DaemonFeatureTests` | Discovery, subscriptions, process end, statistics rollback, settings keys | DaemonHost, ProcessIdentityBoundary | Mixed names |
| `Tests/DaemonHostTests/HostIntegrationTests.swift` | 283 | `StubProtocol`, `TestClock`, `FixedKeychain`, `HostIntegrationTests` + `waitUntil` | Scheduler, retry, expiry, XPC, settings | DaemonHost | Mixed names, polling helper |
| `Tests/DaemonHostTests/GeoAndDNSTests.swift` | 402 | `GeoFixture`, `DownloadStub`, `FakeDownloader`, `GeoSupportTests`, `GeoSettingsTests`, `GeoAndDNSHostTests`, `Counter` | Geo provider, downloader, scheduler, settings, host and DNS telemetry | DaemonHost, GeoLookup | Three classes in one file |
| `Tests/DaemonHostTests/ConfigurationInitializerTests.swift` | 47 | `ConfigurationInitializerTests` | Initializer | DaemonHost | Good, named for its type |
| `Tests/DaemonHostTests/TestDirectoryCleanup.swift` | 23 | `TestDirectoryCleanup` | Temp folder tracking | Foundation | Identical copies exist in `cli/Tests` and a third place |

## 3. Responsibility maps of the major types

### 3.1 `DaemonRuntime.prepare` ([`DaemonRuntime.swift:131-222`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131), 88 code lines)

| Stage | Lines | Kind | What it does |
|---|---|---|---|
| Validate settings and storage | [133-146](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L133) | I/O and policy | `settings.validate()`, seven `LocalStorageBoundary` checks that read file attributes |
| Load and check the encrypted configuration | [147-151](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L147) | I/O and policy | Reads the store, compares the key identifier, validates, projects the active profile |
| Derive keys | [152-154](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L152) | I/O | Reads the master key from the provider, derives history and traffic keys |
| Build statistics hub | [155-157](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L155) | Wiring | `TrafficStatsHub` with the generation protection |
| Build liveness | [159-161](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L159) | Wiring | Lifecycle tracker plus audit-token fallback |
| Application identity guard | [163-169](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L163) | Policy and I/O | Reads the `?? true` switch, validates a file, loads the requirement store |
| Coordinator and configuration service | [170-176](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L170) | Wiring | Three encrypted stores, coordinator, service, rotation handler |
| Change-state provider | [177-181](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L177) | Logic | A closure that assembles `ChangeState` from three sources |
| Discovery | [182-185](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L182) | Policy and wiring | `?? true` switch, default OS adapters |
| History store | [186-188](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L186) | I/O | `FileManager.default.fileExists`, then a decrypting load |
| Subscriptions | [189-199](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L189) | Policy, I/O, wiring | `?? true` switch, `createDirectory(0o700)`, store, updater, scheduler, manager |
| DNS telemetry | [200-202](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L200) | Wiring | Hub plus a closure reading the setting |
| Geolocation | [203-218](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L203) | Policy, I/O, wiring | Two switches, a directory check, a seed copy, the literal `120` and `6 * 3600` defaults |
| Return | [219-221](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L219) | Wiring | 18-argument private initializer |

**Verdict.** It is the one place where the host graph is built, which is what FR-30 wants. It also carries startup policy (which features
are on, what the defaults are) and file I/O. The stages are already visible as blocks, so the split follows the table: a preflight that
only checks and loads, a pure settings-to-features decision, and a builder that only wires.

### 3.2 `DaemonRuntime` ([`DaemonRuntime.swift:87-327`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L87), 241 lines, 28 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Collaborator holder (public) | [88-112](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L88) | 13 `public nonisolated let`: `policy`, `configuration`, `traffic`, `subscriptions`, `subscriptionUpdater`, `subscriptionManager`, `changes`, `discovery`, `dnsTelemetry`, `geo`, `geoStore`, `geoUpdates`, `lifecycle` | everything built in `prepare` |
| Listener host | [233-254](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L233), [316-318](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L316) | `agentListener`, `providerListener`, `lifecycleListener` | `NSXPCListener`, `AuthenticatedAgentListener`, `AuthenticatedProviderListener`, `AuthenticatedLifecycleListener` |
| Periodic services | [264-273](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L264), [312-315](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L312) | `ticker` | `ServiceTicker`, scheduler, discovery, geo scheduler |
| History checkpointing | [255-263](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L255), [275-291](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L275) | `history`, `historyKey`, `checkpointWriter`, `maintenance`, `activeCheckpoints`, `checkpointWaiters` | `HistoryCheckpointWriter`, `Task.sleep` |
| Shutdown sequencing | [292-326](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L292) | `stopped`, `finalCheckpointSaved`, `shutdown` | all of the above |
| Status | [228-232](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L228) | none | configuration, traffic, geo store |

**Verdict.** The checkpointing group is a complete small type hiding in the actor: it has its own state, its own loop and its own
join protocol, and the tests already exercise it through `flushHistory` and `stop`. **Split:** `HistoryCheckpointer` (history, key, writer,
interval, waiters, `flush()`, `finish()`), a `HostPhase` enum replacing the three flags, and `DaemonRuntime` keeping start, stop and
status. The 13 public collaborators stay only as long as tests need them (ISP-DMN-01).

### 3.3 `DaemonSettings` ([`DaemonSettings.swift:7-137`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L7), 34 stored fields)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Schema (required roles, paths, key names) | [8-19](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L8) | 12 required fields | `Codable` |
| Optional switches and locations | [20-67](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L20) | 22 optional fields | `Codable` |
| Defaults and path resolution | [59-76](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L59) | none | string concatenation of suffixes |
| 34-parameter initializer | [77-94](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L77) | none | tests |
| Validation policy | [95-130](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L95) | none | `PeerCodePin`, `KeychainKeyProvider` |
| Loading with a size cap | [131-136](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L131) | none | `LocalStorageBoundary` |

**Verdict.** The struct is one persisted document, so it stays one type, but the document has four natural groups (identity pins, storage
locations, feature switches, key naming) that read as nested values in the JSON as well. The validation function is a separate
responsibility that changes whenever a field is added, and it repeats rules (CC-DMN-05).

## 4. Findings

### 4.1 Single responsibility

#### SRP-DMN-01 `DaemonRuntime.prepare` wires the host and also validates, reads files and decides feature defaults
- **Severity:** Medium
- **Rules:** FR-01, FR-03, FR-30, FR-41
- **Where:** [`DaemonRuntime.swift:131-222`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131)
- **Evidence:** the same 88-line function contains `try LocalStorageBoundary.validateFile(configURL, required: true)` (line 140),
  `if settings.applicationChangeProtection ?? true` (164), `if FileManager.default.fileExists(atPath: historyURL.path)` (187),
  `try FileManager.default.createDirectory(at: subscriptionsURL, ...)` (191) and `environment.geoStartDelay ?? 120` (214).
- **Why it matters:** the decision "which features run with these settings" cannot be tested without a keychain fake, an encrypted store and a
  temp directory. A default such as the geo start delay exists in `prepare` and again in `GeoUpdateScheduler.init`
  (CC-DMN-05). The directory is created for subscriptions and not for geo or statistics, so the rule is not stated anywhere.
- **Fix direction:** three named stages. A `HostPreflight` that validates and loads (configuration, history, requirements), a pure
  `HostFeatures` value derived from settings (`discovery`, `subscriptions`, `geo`, `geoUpdates`, `identityGuard`), and a builder that only
  wires. `prepare` stays the single entry point and reads like those three lines.

#### SRP-DMN-02 `DaemonRuntime` is listener host, history checkpointer and shutdown sequencer with 28 stored properties
- **Severity:** Medium
- **Rules:** FR-01, FR-02, FR-05
- **Where:** [`DaemonRuntime.swift:87-120`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L87)
- **Evidence:** 28 stored properties (limit 15 without a recorded exception). The phase is spread over
  `private var stopped = false`, `private var finalCheckpointSaved = false`, `private var shutdown: (id: UUID, task: Task<Void, any Error>)?`
  and `providerListener == nil` (lines 115-120, 230, 234).
- **Why it matters:** a state such as "stopped but final checkpoint not yet saved and a retry is allowed" exists only as a combination of
  three fields. A change to checkpointing means editing the actor that also owns the XPC listeners.
- **Fix direction:** extract `HistoryCheckpointer` (history, key, writer, maintenance loop, `flush`, `finish`), express the lifecycle as
  `enum HostPhase { case prepared, running, stopping(id), stopped }`, and let the runtime keep start, stop and status. The concurrent
  stop tests in `DaemonHostTests.swift:130-168` are the characterization tests.

#### SRP-DMN-03 Several files declare unrelated types, and ports, adapters and logic share files
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`DaemonRuntime.swift:10-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L10),
  [`KeychainKeyProvider.swift:7-99`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L7),
  [`NetworkDiscovery.swift:11-188`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L11),
  [`GeoSupport.swift:7-171`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L7)
- **Evidence:** `DaemonRuntime.swift` declares 6 types, `KeychainKeyProvider.swift` 8 (including two HKDF derivations and the Security adapter),
  `NetworkDiscovery.swift` 8 (ports, `NWPathMonitor` adapter, CoreWLAN adapter, actor, counter), `GeoSupport.swift` 4 under a name ("Support")
  that describes nothing.
- **Why it matters:** the Security, CoreWLAN and Network imports sit in files whose logic could use them. `GeoSupport.swift` changes for three
  different reasons (database swap, HTTPS download, schedule).
- **Fix direction:** one file per concept. `HostEnvironment`, `HostStatus`, `ListenerOverride` in `HostEnvironment.swift`. Adapters
  (`SecurityKeychainReadBackend`, `KeychainGenerationBackend`, `SystemNetworkPathSource`, `CoreWLANNames`, `URLSessionGeoDownloader`,
  `DownloadCollector`) in an adapters folder. Key derivation in `KeyDerivation.swift`.

#### SRP-DMN-04 `DaemonSettings` holds schema, defaults and validation policy, with 34 fields and a 34-parameter initializer
- **Severity:** Medium
- **Rules:** FR-02, FR-40, FR-41
- **Where:** [`DaemonSettings.swift:7-130`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L7)
- **Evidence:** `public init(providerTeam: String, ..., geoSeedPath: String? = nil)` at lines 77-83 has 34 parameters. `validate()` (36 lines)
  holds 16 guard clauses, several with 10 conditions on one line (line 101 is 378 characters).
- **Why it matters:** adding a setting edits the stored fields, the initializer, the `resolved*` defaults, `validate` and the README. The
  Mach-service label rule is validated in two places with copied conditions, so a tightening in one is easy to miss
  (CC-DMN-05).
- **Fix direction:** group into nested values that match the JSON (`Pins`, `Locations`, `Features`, `KeyNames`) and give each group a
  `validate()`. Pin the JSON shape with a golden settings file before moving anything. Keep decoding old files unchanged.

#### SRP-DMN-05 `SubscriptionManager` decides the subscription phase and maps wire strings by hand
- **Severity:** Low
- **Rules:** FR-04, FR-13, FR-15
- **Where:** [`SubscriptionManager.swift:51-76`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L51)
- **Evidence:** `let phase: SubscriptionPhaseWire = !config.active ? .disabled : state.consecutiveFailures > 0 ? .failing : state.lastSuccess == nil ? .neverUpdated : .upToDate`
  (line 71). The outcome becomes `"updated"`, `"notModified"`, `"failed"` or `"skipped"` in a `String` field (lines 54-60), and the CLI compares
  `r.outcome == "failed"` ([`ManagementCommands.swift:138`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L138)).
- **Why it matters:** the rule that decides what a subscription's health is lives in an RPC adapter in the daemon, so the app and the CLI
  cannot reuse it, and the wire vocabulary has no type.
- **Fix direction:** `SubscriptionState.phase` in the subscriptions package (a pure, tested property), and a `SubscriptionOutcomeWire` enum
  with raw values and an `unknown` case shared by the daemon, app and CLI.

#### SRP-DMN-06 `main.swift` rewrites the settings file and nothing tests it
- **Severity:** Medium
- **Rules:** FR-03, FR-28, FR-49
- **Where:** [`main.swift:65-81`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L65)
- **Evidence:** `persistConfigurationKey` parses the file into `[String: Any]`, sets two keys, writes a temporary file, sets permissions,
  validates by decoding `DaemonSettings`, and replaces the original. The executable target has no test target, and `grep persistConfigurationKey daemon-host/Tests` finds no match.
- **Why it matters:** this runs after a successful key rotation. If it fails the service rolls the rotation back, and if it succeeds with
  wrong content the next start cannot open the stores. It is the one write to the daemon's own trust configuration and it has no test.
- **Fix direction:** move it into `DaemonHost` as a `SettingsFileWriter` (a pure `rotated(settings:to:) -> Data` plus a small atomic-replace
  executor), cover it with a temp-directory test for content, mode and failure cleanup, and leave `main` as argument handling.

### 4.2 Open/closed

#### OCP-DMN-01 Every optional host service is named in four places by hand
- **Severity:** Medium
- **Rules:** FR-14, FR-16, FR-17
- **Where:** [`DaemonRuntime.swift:182-218`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L182),
  [`DaemonRuntime.swift:271-273`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L271),
  [`DaemonRuntime.swift:312-315`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L312)
- **Evidence:** `if let subscriptions { await subscriptions.start() }`, `if let discovery { await discovery.start() }`,
  `if let geoUpdates { await geoUpdates.start() }` (start), and the same three with `stop()` in `completeShutdown`. `status()` names `geoStore`.
- **Why it matters:** the next background service (for example a blocklist refresher) touches `HostEnvironment`, `DaemonSettings`, `prepare`,
  the stored properties, `start()` and `completeShutdown()`. The stop order matters (schedulers before listeners) and is only a comment.
- **Fix direction:** a small `HostService` protocol (`start()`, `stop()`) and an ordered list built in `prepare`. `start` and `completeShutdown`
  iterate it, so the order is data.

#### OCP-DMN-02 Subscription kind and outcome vocabularies are mapped by hand in both directions
- **Severity:** Low
- **Rules:** FR-13, FR-15
- **Where:** [`SubscriptionManager.swift:25`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L25),
  [`SubscriptionManager.swift:72`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L72)
- **Evidence:** `descriptor.kind == .blocklist ? .blocklist : .ruleGroup` and the reverse `config.kind == .blocklist ? .blocklist : .ruleGroup`.
  A third kind would silently map to `.ruleGroup` in both.
- **Why it matters:** a new kind needs two edits that the compiler does not point at.
- **Fix direction:** one `init` on each side that switches exhaustively over both enums, or one shared enum.

### 4.3 Liskov substitution

#### LSP-DMN-01 Five ports have fakes and no shared contract suite, and one adapter is never run
- **Severity:** Low
- **Rules:** FR-19
- **Where:** [`NetworkDiscovery.swift:24-33`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L24),
  [`GenerationCounters.swift:18-21`](../../../daemon-host/Sources/DaemonHost/GenerationCounters.swift#L18),
  [`KeychainKeyProvider.swift:14-16`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L14)
- **Evidence:** `NetworkPathSource` documents that the handler is called "once at start and then on every change". `SystemNetworkPathSource.start` creates a new monitor,
  which reports at once, while `FakePathSource.start` only stores the handler and reports nothing (`DaemonFeatureTests.swift:17`). `KeychainGenerationBackend` says "Not exercised by the tests".
  `GenerationValueBackend` has a Keychain adapter, `InMemoryGenerationBackend` and no suite that runs both.
- **Why it matters:** the fakes carry the daemon's tests. If a fake drifts from the documented contract, the tests keep passing against
  behaviour the real adapter does not have.
- **Fix direction:** one parameterised contract test per port (`start`/`cancel` ordering for `NetworkPathSource`, read-after-write and
  nil-when-empty for `GenerationValueBackend`), run against fake and in-memory implementations on the test host and against the Keychain
  adapter in a signed integration check.

### 4.4 Interface segregation

#### ISP-DMN-01 `HostEnvironment` has 14 optional seams and `DaemonRuntime` exposes 13 collaborators publicly
- **Severity:** Low
- **Rules:** FR-25, FR-26, FR-28
- **Where:** [`DaemonRuntime.swift:48-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L48),
  [`DaemonRuntime.swift:88-112`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L88)
- **Evidence:** `HostEnvironment.init` takes 15 parameters, all defaulted. `DaemonRuntime` marks 13 properties `public nonisolated let` with the
  comment "for in-process composition and tests". The module has 224 `public` declarations and one of five test files uses `@testable`.
- **Why it matters:** callers reach through `runtime.configuration`, `runtime.traffic` and `runtime.geoStore!`
  ([`GeoAndDNSTests.swift:326`](../../../daemon-host/Tests/DaemonHostTests/GeoAndDNSTests.swift#L326)), so the runtime acts as a service locator and
  every internal rename is a public API change.
- **Fix direction:** group the seams (`TimeSeams`, `NetworkSeams`, `GeoSeams`) and make the runtime hand out only what the in-process
  consumers use. Use `@testable` or `package` for the rest.

### 4.5 Dependency inversion

#### DIP-DMN-01 Default arguments build live adapters and the wall clock in nine places
- **Severity:** Medium
- **Rules:** FR-30, FR-33
- **Where:** [`DaemonRuntime.swift:74`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L74),
  [`DaemonRuntime.swift:131-132`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131),
  [`NetworkDiscovery.swift:110`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L110),
  [`GeoSupport.swift:122`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L122),
  [`SubscriptionScheduler.swift:47`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L47),
  [`KeychainKeyProvider.swift:25`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L25),
  [`KeychainKeyProvider.swift:47`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L47)
- **Evidence:** `clock: @escaping ServiceClock = { Date() }` (four initializers), `wifi: any WiFiNetworkNaming = CoreWLANNames()`,
  `backend: any KeychainReadBackend = SecurityKeychainReadBackend()` (twice), `checkpointWriter: any HistoryCheckpointWriter = EncryptedHistoryCheckpointWriter()`,
  `environment: HostEnvironment = HostEnvironment()`. `SystemServiceTimer(clock:)` is built inside two initializers.
- **Why it matters:** a caller that forgets an argument gets the real Keychain, CoreWLAN or wall clock without a compile error. These are exactly
  the defaults a test must remember to override.
- **Fix direction:** remove the defaults on every inner type. Only `HostEnvironment.live()` (one function in one file) picks live adapters, and
  `prepare` takes a fully built `HostEnvironment` whose fields are non-optional.

#### DIP-DMN-02 Adapters are built in three places: `main`, `prepare` and `start`
- **Severity:** Medium
- **Rules:** FR-30
- **Where:** [`main.swift:48-58`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L48),
  [`DaemonRuntime.swift:161`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L161),
  [`DaemonRuntime.swift:184`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L184),
  [`DaemonRuntime.swift:235-244`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L235)
- **Evidence:** `main` builds `RotatableKeychainKeyProvider` and `SignalWaiter`. `prepare` builds `AuditTokenLiveness()`,
  `SystemNetworkPathSource()`, `CoreWLANNames()`, `HTTPSFetcher()`, `URLSessionGeoDownloader()` through `??`. `start()` builds
  `NSXPCListener(machServiceName:)` and `ProcessAncestryClassifier()`.
- **Why it matters:** there is no single list of what the daemon touches in the OS. The listeners are the most security-sensitive adapter and
  the only one built after `prepare`, outside the function that is read as "the" composition root.
- **Fix direction:** build the listener sources in the same stage as the other adapters (`HostEnvironment` gets `listeners: ListenerSources`,
  where `ListenerOverride` becomes the test value of it), so `start()` only activates.

#### DIP-DMN-03 Platform code shares a target with host logic, and `FileManager` has no port
- **Severity:** Medium
- **Rules:** FR-32
- **Where:** [`daemon-host/Package.swift:3`](../../../daemon-host/Package.swift#L3) (linker settings `Security`, `LocalAuthentication`, `Network`, `CoreWLAN`),
  [`DaemonSettings.swift:142-170`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L142),
  [`DaemonRuntime.swift:187-191`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L187)
- **Evidence:** four platform frameworks are imported by files of the one `DaemonHost` target. `FileManager.default` appears 12 times
  (`DaemonRuntime` 2, `DaemonSettings` 2, `GeoSupport` 4, `main` 4) and `LocalStorageBoundary` is a static enum calling it.
  `import LocalAuthentication` serves one line (`context.interactionNotAllowed = true`) in two files.
- **Why it matters:** the storage boundary is a security check ("regular, owner/root controlled, not group/world writable") that is only testable
  with a real directory and `chmod`. The tests do that, which is why they set `0o777` and `0o666` on real temp folders.
- **Fix direction:** an adapters folder (or `DaemonPlatform` target) holding the Keychain, Network, CoreWLAN, URLSession and file-system adapters,
  and a small `FileSystem` port (`attributes(at:)`, `exists(at:)`, `createDirectory(at:mode:)`, `replace(_:with:)`) so the boundary check
  becomes a pure function over attributes that a table test can drive.

#### DIP-DMN-04 Logging goes through a process global, and one failure bypasses it
- **Severity:** Low
- **Rules:** FR-31
- **Where:** [`DaemonRuntime.swift:247`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L247),
  [`DaemonRuntime.swift:261`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L261)
- **Evidence:** 8 calls to `Log.notice/info/error`, which forward to `ServiceLog.shared`. The periodic checkpoint failure is written with
  `FileHandle.standardError.write(Data("OpenConnection: encrypted history checkpoint failed; archive was not replaced.\n".utf8))`, with no error detail and not
  in the service log that agents can read.
- **Why it matters:** the one failure that means "history is not being saved" is invisible to the log categories and tests.
- **Fix direction:** inject a logger value into the host pieces and log the checkpoint failure with its error kind. (`ServiceLog.shared` itself is
  a service-module finding.)

### 4.6 Clean code

#### CC-DMN-01 181 lines are over 160 characters, and the worst ratio in the repo is in this module
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** `awk 'length>160'` over the module. Production 89 lines (the 3-line `Package.swift` counts 1), tests 92.
- **Evidence:** the longest line in the repository is [`daemon-host/Package.swift:3`](../../../daemon-host/Package.swift#L3) at 1,476 characters.
  Worst source lines: `DaemonSettings.swift:101` (378), `:93` (350), `:77` (345), `:108` (313), `main.swift:42` (286), `DaemonSettings.swift:104` (277),
  `:106` (271), `DaemonRuntime.swift:171` (265), `NetworkDiscovery.swift:160` (262), `DaemonRuntime.swift:214` (241). Per file:
  `DaemonSettings.swift` 24 of 170 lines (14.1 %, second highest production ratio in the repo), `SubscriptionManager.swift` 10 of 77 (13.0 %),
  `DaemonRuntime.swift` 30 of 327 (9.2 %), `KeychainKeyProvider.swift` 6 of 99.
- **Why it matters:** several of these lines hold three or four statements, so a review of `DaemonRuntime.swift:171` reads one line that builds
  the block-all exemptions for the firewall's own agent and provider (a security-relevant list).
- **Fix direction:** mechanical wrapping first (no behaviour change), then the structural fixes in SRP-DMN-01 and SRP-DMN-04 remove the need.
  Add the 160 check to CI for this module.

#### CC-DMN-02 Long functions and parameter lists
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** [`DaemonRuntime.swift:131`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L131),
  [`DaemonRuntime.swift:233`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L233),
  [`DaemonSettings.swift:77`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L77),
  [`DaemonSettings.swift:95`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L95)
- **Evidence:** `prepare` 88 code lines. `start` 42 lines (listeners, lifecycle role, maintenance task, ticker, three service starts).
  `DaemonSettings.init` 34 parameters, `DaemonRuntime.init` 18, `HostEnvironment.init` 15, `AuthenticatedAgentListener(...)` call with 11 arguments. `validate()` 36 lines.
- **Why it matters:** see SRP-DMN-01 and SRP-DMN-04. `start` mixes three levels (listener activation, a loop body, service starts).
- **Fix direction:** as in the SRP findings. `start` becomes `listeners.activate()`, `checkpointer.start()`, `services.start()`.

#### CC-DMN-03 `try?` swallows eight errors without a comment
- **Severity:** Medium
- **Rules:** FR-38, FR-20
- **Where:** [`SubscriptionScheduler.swift:71`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L71),
  [`:97`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L97),
  [`:129`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L129),
  [`:163`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L163),
  [`GeoSupport.swift:57`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L57),
  [`:87`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L87),
  [`:90`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L90),
  [`main.swift:80`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L80)
- **Evidence:** 10 `try?` in production. Two (`SubscriptionScheduler.swift:76`, `GeoSupport.swift:140`) are cancellable sleeps followed by a cancellation check, which the
  rule allows. The other eight have no same-line reason. `let due = (try? await updater.dueIDs()) ?? []` turns a failed store read into an
  empty due list, `compactMap { try? ConfigurationWire.encoder.encode($0) }` drops a rule from a comparison when it cannot be encoded, and
  `GeoSupport.swift:87` turns a failed size read into size 0, which then passes the size check.
- **Why it matters:** a failed read is never an empty result (FR-20). The size case is a (very small) fail-open on a size guard.
- **Fix direction:** `do/catch` with a log line for store reads and the size read. For cleanup removals add `// harmless: the file may not exist`.

#### CC-DMN-04 Literal durations, caps and sizes sit in logic
- **Severity:** Low
- **Rules:** FR-43, FR-40
- **Where:** [`DaemonRuntime.swift:214`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L214),
  [`DaemonRuntime.swift:255`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L255),
  [`GeoSupport.swift:36-37`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L36),
  [`SubscriptionScheduler.swift:48`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L48),
  [`DaemonSettings.swift:128-134`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L128)
- **Evidence:** `?? 120`, `?? 6 * 3600`, `* 1_000_000_000`, `requestTimeout = 60`, `totalTimeout = 1_800`, `maximumIdle: TimeInterval = 3600`,
  `minimumGap: TimeInterval = 5`, `history.count > 200`, `size <= 65_536`, `1...3600`, `1...60`, `utf8.count <= 128`, `0o700`.
- **Why it matters:** the geo defaults are declared twice with different spellings. Nothing says the units or who owns the policy.
- **Fix direction:** a `HostPolicy` value with `Duration` fields (`geoStartDelay`, `geoCheckInterval`, `schedulerMaximumIdle`, `settingsFileLimit`),
  used by `prepare` and the initializers.

#### CC-DMN-05 Rules and shapes are copied
- **Severity:** Medium
- **Rules:** FR-04
- **Where:** [`DaemonSettings.swift:101`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L101) and [`:122`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L122),
  [`KeychainKeyProvider.swift:29-34`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L29) and [`:51-56`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L51),
  [`SubscriptionScheduler.swift:55-87`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L55) and [`GeoSupport.swift:129-153`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L129)
- **Evidence:** the Mach label rule (`local.openconnection.` prefix, 128 bytes, ASCII set, no `..`, no trailing dot) is written twice and the
  ASCII token set a third time in `validToken` with a different allowed set (`_` allowed there, not in the label rule). The 32-byte key read is in
  `KeychainKeyProvider.key` and `RotatableKeychainKeyProvider.key`. Both schedulers hold the same `loop`/`sleeper`/`stop()` shape and the same
  comment "The sleeper is not a child task". `HistoryKeyDerivation` and `TrafficKeyDerivation` differ by one salt string. The `LAContext` set-up is in two files.
- **Why it matters:** the Mach label rule gates which service names the daemon accepts. Two copies drift. The scheduler stop race
  was fixed once (`testStopRightAfterStartReturnsWithoutWaitingOutTheDelay`) and has to be fixed again in the other copy.
- **Fix direction:** `MachServiceLabel.init(validating:)` and `KeyToken` as small validated value types, one `KeyDerivation(domain:)`, and one
  `ScheduledLoop` primitive (`start`, `stop`, `wake`, injected timer) that both schedulers use.

#### CC-DMN-06 Startup and retry behaviours that need a decision
- **Severity:** Medium
- **Rules:** FR-20, FR-37, FR-39
- **Where:** [`DaemonRuntime.swift:186-188`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L186),
  [`SubscriptionScheduler.swift:72`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L72),
  [`GeoSupport.swift:95-99`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L95)
- **Evidence:** (a) `history = try ConnectionHistoryStore.loadEncrypted(...)` throws out of `prepare`, so a history file that fails to decrypt
  stops the whole policy host. The statistics hub handles the same situation by reporting `HostStatus.statistics` and running on
  ([`DaemonRuntime.swift:155`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L155)). (b) `if !unapplied.isEmpty { target = min(target, now.addingTimeInterval(minimumGap > 0 ? minimumGap : 1)) }`
  retries a result that cannot be applied every 5 seconds forever, logging an error each time. (c) A cancelled geo download surfaces as
  `.downloadFailed("network error -999")`, because `didCompleteWithError` maps every `URLError`, including cancellation, to a failure.
- **Why it matters:** (a) a damaged non-essential archive can keep the firewall's policy host from starting, which is a decision someone
  should make on purpose. (b) a persistent validation failure produces a log line every 5 s and a configuration write attempt each time. (c) shutdown can record a
  failed update attempt.
- **Fix direction:** (a) move the file aside, start with an empty history and report it in `HostStatus`, as for statistics. (b) exponential
  back-off with a cap on the unapplied retry. (c) map `URLError.cancelled` to a cancellation result that the updater does not count.

#### CC-DMN-07 Comments carry dates and the same phrase repeats, and some names say little
- **Severity:** Low
- **Rules:** FR-45, FR-42
- **Where:** [`DaemonSettings.swift:20`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L20), [`:41`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L41),
  [`:55`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L55), [`:60`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L60),
  [`DaemonRuntime.swift:193-195`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L193)
- **Evidence:** "Optional locations and switches added 27 October 2026", "Added 28 October 2026" (twice) and "Added 27 October 2026" in `DaemonSettings`.
  "Original design." ends the doc comment of five types. `let made = ...` and `let made2 = ...` name an updater and a scheduler.
- **Why it matters:** history belongs in commit messages. `made` and `made2` hide which object is which in the block that wires subscriptions.
- **Fix direction:** delete the dates and the repeated phrase, name the locals `updater` and `scheduler`.

#### CC-DMN-08 Members that only tests use ship in production
- **Severity:** Low
- **Rules:** FR-47, FR-36
- **Where:** [`GenerationCounters.swift:23`](../../../daemon-host/Sources/DaemonHost/GenerationCounters.swift#L23),
  [`NetworkDiscovery.swift:34`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L34),
  [`GeoSupport.swift:35`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L35),
  [`DaemonRuntime.swift:225-227`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L225)
- **Evidence:** `InMemoryGenerationBackend` and `NoWiFiNames` are used only by tests. `URLSessionGeoDownloader.protocolClasses` ("Tests inject URLProtocol stubs here")
  and `ListenerOverride` ("Production never passes this") are test hooks in production types. `effectivePolicy` is a one-line pass-through that the
  tests call. `SubscriptionScheduler.history`, `.passes`, `NetworkDiscovery.reported`, `.failures`, `GeoUpdateScheduler.checks`,
  `.lastOutcome` and the three `isRunning` properties are read only by tests.
- **Why it matters:** each is surface that has to be kept compatible and that suggests behaviour the product does not have.
- **Fix direction:** move the fakes and counters to a test-support target, keep the seams as protocol parameters.

### 4.7 Tests

#### TST-DMN-01 Test files are named after rounds of work, and one file holds three classes
- **Severity:** Low
- **Rules:** FR-11, FR-49
- **Where:** [`DaemonFeatureTests.swift`](../../../daemon-host/Tests/DaemonHostTests/DaemonFeatureTests.swift),
  [`HostIntegrationTests.swift`](../../../daemon-host/Tests/DaemonHostTests/HostIntegrationTests.swift),
  [`GeoAndDNSTests.swift:83`](../../../daemon-host/Tests/DaemonHostTests/GeoAndDNSTests.swift#L83)
- **Evidence:** `DaemonFeatureTests` covers discovery, subscriptions, liveness, statistics rollback and settings. `GeoAndDNSTests.swift` declares
  `GeoSupportTests`, `GeoSettingsTests` and `GeoAndDNSHostTests`. All use XCTest, none uses Swift Testing. Test classes are `@unchecked Sendable`.
- **Why it matters:** a reader cannot find the tests of `SubscriptionScheduler` or `LocalStorageBoundary` by name.
- **Fix direction:** `DaemonRuntimeTests`, `DaemonSettingsTests`, `LocalStorageBoundaryTests`, `NetworkDiscoveryTests`, `SubscriptionSchedulerTests`,
  `SubscriptionManagerTests`, `GeoUpdateSchedulerTests`, `URLSessionGeoDownloaderTests`, `KeychainKeyProviderTests`. Move to Swift Testing as each file is touched.

#### TST-DMN-02 No test reaches `main.swift`, `CoreWLANNames`, `SecurityKeychainReadBackend` or `KeychainGenerationBackend`
- **Severity:** Medium
- **Rules:** FR-49, FR-19
- **Where:** [`main.swift:39-84`](../../../daemon-host/Sources/OpenConnectionDaemon/main.swift#L39)
- **Evidence:** `persistConfigurationKey`, `SignalWaiter` and the argument handling run in an executable with no test target. The three platform adapters are
  documented as unexercised.
- **Why it matters:** these are the code paths that run on an operator's machine on first start and on key rotation.
- **Fix direction:** see SRP-DMN-06 for the file rewrite. Test argument parsing as a pure function. Keep the adapters thin and cover them in a signed
  integration check.

#### TST-DMN-03 One helper polls, and one test touches the real network monitor
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`HostIntegrationTests.swift:60-64`](../../../daemon-host/Tests/DaemonHostTests/HostIntegrationTests.swift#L60),
  [`DaemonFeatureTests.swift:176-187`](../../../daemon-host/Tests/DaemonHostTests/DaemonFeatureTests.swift#L176)
- **Evidence:** `waitUntil` loops on `try? await Task.sleep(nanoseconds: 2_000_000)` and is used about 30 times, each time waiting for a
  `ManualTimer` to report `sleeping == 1`. `testPathObservationConvertsToTheSnapshotTheProfileLogicUses` starts `SystemNetworkPathSource` and waits up to 5 s for a path report.
- **Why it matters:** the first is bounded and deterministic enough in practice, but it is a sleep loop in a test. The second needs the machine to have a network stack.
- **Fix direction:** have the manual timer expose an async `waitForSleeper()` built on a continuation, and move the real-monitor check to an integration suite.

### 4.8 Defects

#### BUG-DMN-01 `SubscriptionManager.remove(deleteRules: true)` removes the subscription first and can fail without announcing it
- **Verdict:** Plausible (needs a failing or conflicting rule delete)
- **Severity:** Low
- **Where:** [`SubscriptionManager.swift:33-42`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L33)
- **Trace:** `try await updater.remove(id: id)` runs first. The group delete then reads `currentConfiguration()` twice and calls
  `configuration.apply(... expectedRevision: current.revision ...)`. Between the read and the apply the actor can interleave, for example with a network
  change that saves the configuration, so the apply can throw a revision conflict. The error leaves the function before `scheduler.poke()` and
  `changes?.publish(.subscriptions)`.
- **Outcome:** the subscription is gone from the store, its rules stay in the configuration, the caller sees an error, and subscribed agents are not told the list changed.
- **Fix direction:** delete the rules first (or in one operation with the removal), publish the change in a `defer`-like path, and read the
  configuration once.

#### BUG-DMN-02 A failing subscription store reads as "no subscriptions" and "Unknown subscription" inside the scheduler
- **Verdict:** Confirmed
- **Severity:** Low
- **Where:** [`SubscriptionScheduler.swift:97`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L97),
  [`SubscriptionScheduler.swift:129`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L129)
- **Trace:** `store.load()` throws (unreadable or corrupt file). `runDue` does `(try? await updater.dueIDs()) ?? []`, so no subscription is due and nothing is
  logged. `perform` does `((try? store.load()) ?? []).first(where:)`, so `updateNow` returns `Run(... outcome: .failed("Unknown subscription"))`.
  `SubscriptionManager.update` calls `store.load()` with `try` first, so over RPC the caller gets the real error, but the scheduled path stays silent.
- **Outcome:** blocklists stop updating with no log line and no status while the store is unreadable. The only symptom is rules going stale.
- **Fix direction:** `do/catch` in `runDue` that logs and records a failed pass, and a typed `.storeUnreadable` outcome in `perform`.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Injected clock, timer and fetcher for every schedule | Tests drive time with a manual timer, so no test waits for a wall-clock delay | `HostEnvironment` ([`DaemonRuntime.swift:48-84`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L48)), `ManualTimer` in the tests |
| Ports for Keychain, generation counter, network path, Wi-Fi name, downloader, checkpoint writer | The OS is behind 1 to 2 requirement protocols that fakes implement | [`KeychainKeyProvider.swift:14`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L14), [`NetworkDiscovery.swift:24-33`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L24), [`DaemonRuntime.swift:11`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L11) |
| Read-only, exact-match Keychain access with interaction disabled and synchronizable off | Narrow, fail-closed key access with a test that records the requests | [`KeychainKeyProvider.swift:59-83`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L59), `testExactReadOnlyNamespaceAndFailClosedKeyErrors` |
| `LocalStorageBoundary` rejects symlinks, group or world writable files and foreign owners | A system daemon must not trust its files blindly | [`DaemonSettings.swift:142-170`](../../../daemon-host/Sources/DaemonHost/DaemonSettings.swift#L142), `testSymlinkAndWritableStorageRejected` |
| Concurrent `stop()` joins one shutdown task, and a failed final checkpoint can be retried | Orderly shutdown that is tested for exactly-once final write | [`DaemonRuntime.swift:292-326`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L292), `testConcurrentStopWaitsForPriorCheckpointAndWritesFinalExactlyOnce` |
| `ConfigurationInitializer` never replaces an existing configuration | Provisioning cannot destroy data | [`ConfigurationInitializer.swift:23`](../../../daemon-host/Sources/DaemonHost/ConfigurationInitializer.swift#L23) |
| `SubscriptionScheduler` keeps fetched rules that could not be applied and retries without downloading again | A validation failure does not waste a fetch or lose the rules | [`SubscriptionScheduler.swift:149-160`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L149), `testUpdateThatCannotBeSavedIsKeptAndRetriedWithoutDownloadingAgain` |
| `NetworkDiscovery` uses one ordered stream instead of a task per report | Reports cannot reorder | [`NetworkDiscovery.swift:99-130`](../../../daemon-host/Sources/DaemonHost/NetworkDiscovery.swift#L99) |
| `DownloadCollector` refuses redirects, non-200 and oversize at header and at byte level | The geo download host is the only remote this role contacts | [`GeoSupport.swift:61-105`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L61), `testDownloaderStoresAFileAndRefusesEverythingElse` |
| Domain-separated HKDF keys for history and statistics | One master key, separate uses | [`KeychainKeyProvider.swift:85-99`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L85), `testTrafficKeyIsSeparateFromHistoryAndConfigurationKeys` |
| Real anonymous-XPC integration tests of the whole host | They run the production `prepare` and `start` path | `HostIntegrationTests.testConfigurationOverRealXPCThroughTheHostAndWriterList` |

## 6. Rule verdicts for this area

| FR | Status | Evidence |
|---|---|---|
| FR-01 | Open | `DaemonRuntime` holds history, listeners, schedulers and shutdown state (28 properties) |
| FR-02 | Open | 28 stored properties in `DaemonRuntime`, 34 fields in `DaemonSettings`, no recorded exception |
| FR-03 | Partial | Schedulers separate clock and effects, but `prepare` mixes decisions, I/O and wiring |
| FR-04 | Partial | Mach label rule twice, token set three times, key read twice, `120`/`6*3600` twice, subscription phase decided in an adapter |
| FR-05 | Open | Host lifecycle is `stopped`, `finalCheckpointSaved`, `shutdown` and listener nil-ness |
| FR-06 | Supported | `status()` is computed on demand, no follow-up calls |
| FR-07 | Supported | Results are return values (`Run`, `GeoUpdateOutcome`) |
| FR-09 | Supported | Getters (`resolved*`, `hasDatabase`, `query`) do not write or do I/O |
| FR-11 | Partial | Files with 6 and 8 types, `GeoSupport.swift` with three concepts, tests named after rounds |
| FR-13 | Supported | The three `default:` branches are over `OSStatus`, `NWEndpoint.Host` and `@unknown default` |
| FR-14 | Partial | Host services are listed by name in `prepare`, `start` and `completeShutdown` |
| FR-15 | Partial | Subscription outcome is a `String` on the wire, kinds mapped by hand |
| FR-16 | Open | No registry: schedulers and discovery are started and stopped one by one |
| FR-17 | Open | `completeShutdown` names every service |
| FR-19 | Open | No contract suites for `NetworkPathSource`, `GenerationValueBackend`, `KeychainReadBackend`, `GeoDownloading` |
| FR-20 | Partial | Fail-closed storage boundary and no overwrite of an unreadable file, but `try?` turns store failures into empty results |
| FR-21 | Supported | No protocol extension bodies |
| FR-23 | Partial | Optional fields keep old settings files loading and the counter has a magic and version, but no golden files |
| FR-24 | Open | 6 `@unchecked Sendable`: `ListenerOverride`, `SignalWaiter`, `InMemoryGenerationBackend`, `SystemNetworkPathSource`, `GeoDatabaseProvider`, `DownloadCollector` |
| FR-26 | Supported | Ports have 1 to 2 requirements |
| FR-27 | Supported | Actors expose `private(set)` state |
| FR-28 | Partial | `[String: Any]` in `main.swift:69` and two Keychain queries, 224 `public` declarations, one `@testable` import |
| FR-30 | Partial | `prepare` is the main root, but `main` and `start()` build adapters and 9 defaults build live ones |
| FR-31 | Partial | No `static let shared` here, but 8 calls to the `Log` global |
| FR-32 | Partial | Ports exist, adapters share the target, 12 direct `FileManager.default` uses |
| FR-33 | Partial | Clock injected everywhere, but 4 `{ Date() }` defaults and a real `Task.sleep` in the maintenance loop |
| FR-34 | Supported | The daemon sits on top and imports only downward |
| FR-35 | Partial | Geo download is behind `GeoDownloading`, no shared response policy with the subscription fetcher |
| FR-36 | Partial | No sample flags, but test hooks live in `ListenerOverride` and `URLSessionGeoDownloader` |
| FR-37 | Partial | `KeyProviderError` and `GeoError` are typed, `DaemonHostError` and `Run.applyError` carry strings |
| FR-38 | Open | 8 of 10 `try?` have no reason comment |
| FR-39 | Partial | 7 `Task {`, one unowned (`DaemonRuntime.swift:252`), `inFlight` tasks are not cancelled in `stop()`, the maintenance loop does not use the injected timer |
| FR-40 | Partial | File suffixes resolved in one place, literals for label prefix and limits repeated |
| FR-41 | Open | 181 lines over 160, `prepare` 88 lines, initializers with 34, 18 and 15 parameters |
| FR-42 | Partial | `made` and `made2`, otherwise names are clear |
| FR-43 | Open | `120`, `6 * 3600`, `200`, `65_536`, `3600`, `5`, `1_800` in logic |
| FR-45 | Partial | Four dated comments and a repeated "Original design." |
| FR-46 | Partial | `Startup rejected: \(error)` prints the raw error |
| FR-47 | Partial | `InMemoryGenerationBackend`, `NoWiFiNames`, test counters and hooks ship |
| FR-49 | Partial | Strong deterministic integration tests, but XCTest, round-named files, one polling helper, `main.swift` untested |
| FR-08, FR-10, FR-12, FR-18, FR-22, FR-25, FR-29, FR-44, FR-48 | N/A | No views, Core presentation, destinations, widgets or scripts in this module |

## 7. Proposed fix order for this area

1. **Characterization tests first** (TST-DMN-02, SRP-DMN-06). Add a golden `DaemonSettings` JSON test (old and new fields) and a test for the
   settings-file rewrite. Move `persistConfigurationKey` into `DaemonHost` as `SettingsFileWriter` behind those tests.
2. **Mechanical line wrapping** in `DaemonSettings.swift`, `DaemonRuntime.swift`, `main.swift`, `Package.swift` and the tests, no behaviour change (CC-DMN-01).
   Add the 160-character check to CI for `daemon-host/`.
3. **Fix the two defects with regression tests** (BUG-DMN-02, BUG-DMN-01) and replace the other `try?` with `do/catch` or a reason comment (CC-DMN-03).
4. **Remove default arguments that build I/O or the clock** and add one `HostEnvironment.live()` (DIP-DMN-01, DIP-DMN-02). Move the listener sources into
   `HostEnvironment` so `start()` only activates. Make the fields non-optional.
5. **Extract `HistoryCheckpointer` and `HostPhase`** from `DaemonRuntime` (SRP-DMN-02), guarded by the concurrent-stop tests. Log the checkpoint failure
   through the injected logger (DIP-DMN-04) and decide the damaged-history policy (CC-DMN-06 a).
6. **Name the stages of `prepare`** (`HostPreflight`, `HostFeatures`, builder) and add `HostPolicy` for the literals (SRP-DMN-01, CC-DMN-04, CC-DMN-02).
7. **Introduce `HostService` and one `ScheduledLoop`** for both schedulers (OCP-DMN-01, CC-DMN-05), and add unapplied-retry back-off (CC-DMN-06 b, c).
8. **Group `DaemonSettings`** into nested values with per-group validation and shared `MachServiceLabel` and `KeyToken` types (SRP-DMN-04, CC-DMN-05).
9. **Move subscription phase and outcome out of the RPC adapter** with a shared typed outcome (SRP-DMN-05, OCP-DMN-02).
10. **Adapters folder and `FileSystem` port**, then contract suites per port (DIP-DMN-03, LSP-DMN-01, SRP-DMN-03).
11. **Rename and split the test files** by production type, move to Swift Testing, remove the polling helper, and move test-only members to a
    test-support target (TST-DMN-01, TST-DMN-03, CC-DMN-08, CC-DMN-07).

## Appendix: size review

Only items over a threshold appear in the size report. All other files in the module are under 400 code lines and all types under 300.

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `Sources/DaemonHost/DaemonRuntime.swift` | `DaemonRuntime.prepare` (line 131) | 88 | split planned | Three stages (preflight, feature decision, wiring) become named steps, see SRP-DMN-01. It stays the one composition entry point. |
| `Tests/DaemonHostTests/DaemonFeatureTests.swift` | `testSubscriptionManagementThroughTheHostWithRealScheduler` (line 190) | 48 | one concept | One end-to-end scenario whose ordered steps (add, update, retry, remove) are the assertion. Shared set-up can move to a fixture. |
| `Tests/DaemonHostTests/DaemonFeatureTests.swift` | `testNetworkChangesSwitchTheProfileAndAreSavedAndPushedToAgents` (line 113) | 41 | one concept | One scenario from a path report to a pushed agent change. |
| `Tests/DaemonHostTests/GeoAndDNSTests.swift` | `GeoSupportTests.testSchedulerChecksAfterTheStartDelayInstallsAndNotifies` (line 136) | 41 | one concept | One scheduler timeline driven by a manual timer. |
