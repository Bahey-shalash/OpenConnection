# Cross-cutting: package graph, shared identifiers, style and tests

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 10 findings below, 5 are closed,
> 5 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#arch). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** what no single module owns: the graph of the 14 Swift packages, identifiers shared between processes and
build scripts, line width, and the shape of the test suites. 329 tracked Swift files, 59,709 lines (217 source files,
112 test files, 1,148 test functions).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | Package boundaries follow processes and concerns well, but `PolicyService` carries both the server and the wire contract every client needs. |
| O Open/closed | Not assessed here | See the area documents. |
| L Liskov substitution | Not assessed here | See the area documents. |
| I Interface segregation | Weak | Five client packages import the whole server library to reach its message types. |
| D Dependency inversion | Mixed | The compiler enforces direction between packages and Core depends on nothing, but the CLI depends on the app package and a deployment check target depends on the UI library. |
| Clean code | Weak | 2,668 lines exceed the 160-character limit; one-line function bodies with several statements are the house style. |
| Tests | Mixed | 1,148 XCTest functions across every package and real-XPC integration tests, but no Swift Testing, file names after work rounds, 51 sleeps and no CI. |

## 1. Summary

- **Boundaries are packages already.** Each process and concern is its own Swift package, so the compiler enforces
  the direction Reference App had to retrofit. `PolicyCore` ([`policy-core/Package.swift`](../../../policy-core/Package.swift)),
  `identity`, `monitor`, `geo` and `updater` depend on nothing in the repository. This is the strongest structural
  property of the code and must be kept (section 5).
- **The wire contract has no package of its own.** XPC message types (`ConfigurationWire`, `ManagementWire`,
  `ProviderFlowEnvelope`, `ProviderReport`) sit in `PolicyService` next to the listeners and actors that serve them
  ([`ProviderIPC.swift:7-73`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L7)). The app (17 files), the
  CLI (10), the filter extension (4), the Endpoint Security extension (6) and the daemon (6) all `import PolicyService`
  (DIP-ARCH-01).
- **Two upward package edges.** `cli` depends on the `app` package to reach `AgentClient`
  ([`cli/Package.swift:7`](../../../cli/Package.swift#L7)), and `deployment`'s `DNSSettingsConversion` target depends
  on the SwiftUI library `OpenConnectionKit` ([`deployment/Package.swift`](../../../deployment/Package.swift))
  (DIP-ARCH-02).
- **Process identifiers are written in many places.** The agent mach service and the daemon bundle identifier are
  literals in both the app and the CLI, and again in `generate.py`, `verify.py` and the launchd plist
  (CC-ARCH-03).
- **Line width is the main style gap.** 2,668 Swift lines exceed 160 characters and 8,056 exceed 120. Several manifests
  are one line (`daemon-host/Package.swift:3` is 1,476 characters). Line counts therefore understate size by a wide margin
  (CC-ARCH-01).
- **Names carry the project's history.** The rule engine lives in a folder called `clone` whose package is called
  `OpenConnection` and whose product is `PolicyCore` (CC-ARCH-02).
- **Concurrency checking is uneven.** Six packages (`platform`, `platform-es`, `resolver`, `subscriptions`, `updater`,
  `deployment`) build in Swift 5 language mode. They hold 37 of the 75 `@unchecked Sendable` in production code, and
  there the compiler's strict concurrency checks do not run at all (CC-ARCH-04).
- **Tests are broad but not to the standard.** Every test is XCTest. Test files are named after work rounds
  (`ThirdPassTests.swift`, `FourthPassTests.swift`, `FifthPassTests.swift`). 51 test sites sleep or use
  `asyncAfter`. No CI, lint or dead-code scan is checked in (TST-ARCH-01 to TST-ARCH-03).
- **Wall-clock reads are spread out.** 75 `Date()` calls in production sources across 13 packages. Only the service
  has a timer port (`ServiceTimer`, [`ServiceTicker.swift:5`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L5)),
  and there is no shared clock port (DIP-ARCH-03).

## 2. Package graph

Edges are package dependencies at `1464e3b` (from each `Package.swift`).

```mermaid
graph TD
  app[app: OpenConnectionKit, AgentClient, OpenConnectionApp] --> policyservice
  app --> policycore
  app --> processidentity
  app --> trafficstats
  app --> appupdater
  app --> geolookup
  cli --> app
  cli --> policyservice
  cli --> policycore
  cli --> trafficstats
  cli --> processidentity
  daemonhost[daemon-host] --> policyservice
  daemonhost --> policycore
  daemonhost --> trafficstats
  daemonhost --> subscriptionupdater
  daemonhost --> processidentity
  daemonhost --> geolookup
  filterplatform[filter-platform: FilterPlatform] --> policyservice
  filterplatform --> policycore
  filterplatform --> processidentity
  filterplatform --> trafficstats
  filterplatform --> dnsresolver
  endpointsecurity[endpoint-security] --> policyservice
  endpointsecurity --> policycore
  endpointsecurity --> processidentity
  endpointsecurity --> trafficstats
  policyservice[policy-service: PolicyService] --> policycore
  policyservice --> processidentity
  policyservice --> trafficstats
  dnsresolver[dns-resolver] --> policycore
  subscriptionupdater[subscription-updater] --> policycore
  deployment --> app
  deployment --> filterplatform
  deployment --> dnsresolver
  policycore[policy-core: PolicyCore]
  processidentity[process-identity]
  trafficstats[traffic-stats]
  geolookup[geo-lookup]
  appupdater[app-updater]
```

| Folder | Package name | Products | Language mode |
|---|---|---|---|
| `app/` | `OpenConnectionApp` | `AgentClient`, `OpenConnectionKit`, `OpenConnectionApp` | Swift 6 |
| `cli/` | `OpenConnectionCLI` | `openconnection`, `OpenConnectionCLI` | Swift 6 |
| `policy-core/` | `PolicyCore` | `PolicyCore`, `connection-policy` | Swift 6 |
| `daemon-host/` | `DaemonHost` | `DaemonHost`, `openconnection-daemon` | Swift 6 |
| `deployment/` | `OpenConnectionDeploymentChecks` | none | Swift 5 |
| `geo-lookup/` | `GeoLookup` | `GeoLookup`, `geo-build` | Swift 6 |
| `process-identity/` | `ProcessIdentityBoundary` | `ProcessIdentityBoundary` | Swift 6 |
| `traffic-stats/` | `TrafficStats` | `ConnectionHistory`, `TrafficStats` | Swift 6 |
| `filter-platform/` | `FilterPlatform` | `FilterPlatform` | Swift 5 |
| `endpoint-security/` | `EndpointSecurityPlatform` | `EndpointSecurityPlatform` | Swift 5 |
| `dns-resolver/` | `DNSResolver` | `DNSResolver` | Swift 5 |
| `policy-service/` | `PolicyService` | `PolicyService` | Swift 6 |
| `subscription-updater/` | `SubscriptionUpdater` | `SubscriptionUpdater` | Swift 5 |
| `app-updater/` | `OpenConnectionUpdater` | `OpenConnectionUpdater`, `make-appcast` | Swift 5 |

## 3. Production-source counts

Tests excluded. These are the starting points the area documents inspected site by site. `try?` counts each use
(`(?<![A-Za-z])try\?`), so optional type names such as `Entry?` are not counted.

| Pattern | app | service | clone | platform | platform-es | resolver | monitor | geo | daemon | identity | cli | subscriptions | updater | deployment |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `try?` uses (FR-38) | 79 | 36 | 15 | 31 | 3 | 6 | 11 | 23 | 10 | 6 | 8 | 2 | 32 | 3 |
| `Date()` (FR-33) | 21 | 16 | 4 | 10 | 2 | 0 | 5 | 6 | 4 | 2 | 1 | 1 | 1 | 2 |
| `Task {` (FR-39) | 74 | 26 | 0 | 13 | 1 | 5 | 0 | 0 | 7 | 0 | 0 | 0 | 0 | 8 |
| `Task.sleep` (FR-39) | 10 | 1 | 0 | 6 | 1 | 2 | 0 | 0 | 1 | 0 | 1 | 0 | 0 | 2 |
| `@unchecked Sendable` (FR-24) | 7 | 18 | 0 | 18 | 6 | 10 | 2 | 2 | 6 | 1 | 2 | 3 | 0 | 0 |
| `default:` (FR-13) | 34 | 8 | 51 | 15 | 2 | 9 | 22 | 2 | 3 | 3 | 9 | 0 | 1 | 2 |
| `FileManager.default` (FR-32) | 22 | 5 | 4 | 0 | 0 | 0 | 10 | 11 | 12 | 1 | 0 | 6 | 12 | 0 |
| `[String: Any]` (FR-28) | 10 | 10 | 1 | 27 | 0 | 0 | 0 | 0 | 3 | 7 | 1 | 0 | 2 | 0 |
| Lines > 160 chars, with tests (FR-41) | 960 | 421 | 431 | 161 | 16 | 162 | 53 | 49 | 181 | 13 | 149 | 33 | 13 | 26 |

## 4. Findings

### 4.1 Single responsibility and interfaces

#### DIP-ARCH-01 The XPC wire contract lives inside the server library
- **Severity:** Medium
- **Rules:** FR-28, FR-34, FR-26
- **Where:** [`ConfigurationWire.swift:8-147`](../../../policy-service/Sources/PolicyService/ConfigurationWire.swift#L8),
  [`ManagementWire.swift:9-71`](../../../policy-service/Sources/PolicyService/ManagementWire.swift#L9),
  [`ProviderIPC.swift:7-73`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L7),
  [`XPCDecisionBridge.swift:5`](../../../filter-platform/XPCDecisionBridge.swift#L5)
- **Evidence:** `ProviderIPC.swift` declares the public message types `ProviderFlowEnvelope`, `ProviderEvaluation`,
  `ProviderReport` and `ActiveDNSProfileReply` and, in the same file, the server's `actor ProviderSession` (line 73)
  and `AuthenticatedProviderListener` (line 343). To send a flow to the service, the filter extension imports all of
  `PolicyService`. Counted importers: `OpenConnectionKit` 17 files, `AgentClient` 1, `OpenConnectionCLI` 10,
  `FilterPlatform` 4, `EndpointSecurityPlatform` 6, `DaemonHost` 6.
- **Why it matters:** every client links and sees the server's internals, so a server-only change rebuilds and can
  break the system extensions. The schema the processes agree on has no single place where it is versioned, and the
  filter extension, which must stay small and fail closed, carries the whole policy service in its binary.
- **Fix direction:** a `PolicyWire` target (message types, their schema version, error kinds and the service names of
  CC-ARCH-03) that `PolicyService`, `AgentClient`, `FilterPlatform` and `EndpointSecurityPlatform` all import.
  `AgentClient` moves next to it, which also removes DIP-ARCH-02's first edge.

#### DIP-ARCH-02 Two package edges point from tools to the UI package
- **Severity:** Low
- **Rules:** FR-34
- **Where:** [`cli/Package.swift:7-11`](../../../cli/Package.swift#L7), [`deployment/Package.swift`](../../../deployment/Package.swift)
- **Evidence:** `cli` lists `.package(path: "../app")` to get `.product(name: "AgentClient", package: "app")`.
  `DNSSettingsConversion` depends on `.product(name: "OpenConnectionKit", package: "app")` and `@testable import
  FilterPlatform`, because the conversion from the app's DNS settings to `DNSProxySettings` is an extension in
  `deployment/Sources/DNSSettingsConversion.swift` that the Xcode targets compile directly.
- **Why it matters:** the CLI resolves the app package, its updater and its geo dependency, so a change to the app
  package graph can break the command-line tool. A conversion that two processes depend on is tested through the UI
  library instead of the module that owns it. See also [deployment.md](deployment.md).
- **Fix direction:** `AgentClient` in the wire package of DIP-ARCH-01. The DNS settings value and its conversion in a
  module both the app and the filter import, with its test there.

#### DIP-ARCH-03 There is no shared clock port
- **Severity:** Medium
- **Rules:** FR-33
- **Where:** [`ServiceTicker.swift:5`](../../../policy-service/Sources/PolicyService/ServiceTicker.swift#L5); 75 `Date()` in
  production sources (table in section 3)
- **Evidence:** the service defines `public protocol ServiceTimer` for its ticks. No other package defines a clock or
  time port. `PolicyEngine` already takes the time as a parameter (`case daemonSweep(now: Date)`,
  [`PolicyEngine.swift:17`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L17)), but its callers and the other
  modules read `Date()` where they decide (counts in section 3, sites in the area documents).
- **Why it matters:** lifetime rules ("allow until quit", "for one hour") and schedules are security- and
  correctness-relevant, and their tests have to sleep or accept real time (51 sleeping test sites, TST-ARCH-02).
- **Fix direction:** one `Clock` port (wall time and monotonic durations) in a small target of its own that every
  package may import (`identity`, `monitor`, `geo` and `updater` do not depend on `PolicyCore`), a live clock built
  once per process in its composition root, and a `TestClock` in a shared test-support target.

### 4.2 Clean code

#### CC-ARCH-01 2,668 lines exceed the 160-character limit
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** [`daemon-host/Package.swift:3`](../../../daemon-host/Package.swift#L3) (1,476 characters),
  [`policy-service/Package.swift:3`](../../../policy-service/Package.swift#L3) (832),
  [`Services.swift:174`](../../../app/Sources/OpenConnectionKit/Models/Services.swift#L174) (756),
  [`AppModel.swift:43`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L43) (623),
  [`ToolViews.swift:141`](../../../app/Sources/OpenConnectionKit/Views/ToolViews.swift#L141) (526)
- **Evidence:** across all tracked Swift files, 2,668 lines are over 160 characters and 8,056 over 120 (per module in
  section 3). The house style packs several statements onto one line with `;` and writes function bodies on the
  declaration line.
- **Why it matters:** the size report counts lines, so a 400-line file can hold the logic of 800. Diffs of one-line
  bodies show every change as a whole-function change, which hides what a security fix touched. Review and `git blame`
  stop working at statement level.
- **Fix direction:** a formatter with a 160-character limit and one statement per line (`swift-format` with a checked-in
  configuration), applied package by package in its own commits with no behaviour change, before any structural
  work. After it, rerun the size report: the thresholds will then measure what they were meant to.

#### CC-ARCH-02 Folder, package and product names differ for the same module
- **Severity:** Low
- **Rules:** FR-42
- **Where:** [`policy-core/Package.swift`](../../../policy-core/Package.swift), table in section 2
- **Evidence:** the folder `clone` holds the package `OpenConnection` whose product is `PolicyCore`. `service` is
  `OpenConnectionService` with product `PolicyService`, `monitor` is `OpenConnectionMonitor` with products
  `ConnectionHistory` and `TrafficStats`, `identity` is `ProcessIdentityBoundary`. The README's layout table has to
  translate each one.
- **Why it matters:** "clone" is an old working name and does not say what it
  is. One name per concept makes paths, imports and documents agree.
- **Fix direction:** a glossary in `docs/standards/` and folder names that match the main product (`policy-core/`,
  `policy-service/`), done as pure renames when the package split of DIP-ARCH-01 happens anyway.

#### CC-ARCH-03 Service names and bundle identifiers are declared in several places
- **Severity:** Medium
- **Rules:** FR-40, FR-04
- **Where:** [`ServiceConnection.swift:42`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L42),
  [`Environment.swift:66`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L66),
  [`generate.py:34-36`](../../../deployment/generate.py#L34), [`verify.py:25-29`](../../../deployment/verify.py#L25),
  [`DeploymentController.swift:63`](../../../deployment/Sources/DeploymentController.swift#L63)
- **Evidence:**
  ```swift
  serviceName = "local.openconnection.policy.agent"; developerTeam = team; serviceBundleIdentifier = "local.openconnection.daemon"
  ```
  The same two literals appear in the CLI's `Environment.swift:66`. The provider and lifecycle mach services, the
  launchd label and the plist name are repeated between `generate.py`, `verify.py`, `install-local.sh`,
  `uninstall-local.sh` and `DeploymentController.swift` (three separate `"local.openconnection.policy.plist"`).
- **Why it matters:** the agent connection is authenticated by these names together with code-signing requirements. A
  rename that misses one copy fails only at run time on an installed system, and only in the VM.
- **Fix direction:** one Swift declaration (`ServiceNames` in the wire package) that the app, CLI, daemon and
  extensions read, and one JSON file of identifiers that `generate.py` reads and `verify.py` checks the built bundle
  against. A unit test checks that the Swift declaration and the JSON agree.

#### CC-ARCH-04 Six packages build in Swift 5 language mode
- **Severity:** Medium
- **Rules:** FR-24
- **Where:** [`filter-platform/Package.swift`](../../../filter-platform/Package.swift), [`endpoint-security/Package.swift`](../../../endpoint-security/Package.swift),
  [`dns-resolver/Package.swift`](../../../dns-resolver/Package.swift), [`subscription-updater/Package.swift`](../../../subscription-updater/Package.swift),
  [`app-updater/Package.swift`](../../../app-updater/Package.swift), [`deployment/Package.swift`](../../../deployment/Package.swift)
- **Evidence:** `swiftLanguageModes: [.v5]` or `.swiftLanguageMode(.v5)` in each. Together these hold 37 of the 75
  `@unchecked Sendable` in production code.
- **Why it matters:** the system extensions and the DNS transports are the most concurrent code in the repository and
  the ones where a data race is a policy bypass or a crash of the filter. In Swift 5 mode the compiler does not check
  the claims that `@unchecked Sendable` makes, nor the code around them.
- **Fix direction:** move each package to Swift 6 mode one at a time, after its characterization tests exist, and
  collect the remaining `@unchecked Sendable` types into one reviewed primitives file per package (FR-24).

### 4.3 Tests

#### TST-ARCH-01 Every suite is XCTest, and some files are named after work rounds
- **Severity:** Low
- **Rules:** FR-49, FR-11
- **Where:** [`ThirdPassTests.swift:1-10`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L1),
  `FourthPassTests.swift`, `FifthPassTests.swift`, `SpecAlertTests.swift` in `app/Tests/OpenConnectionKitTests/`
- **Evidence:** 112 test files, all `XCTestCase`, 0 `import Testing`. `ThirdPassTests.swift` holds
  `final class DeepLinkTests: XCTestCase` among others: the classes are named after types, the files after the round
  that added them.
- **Why it matters:** a reader looking for the tests of `DeepLink` does not look in `ThirdPassTests.swift`. Swift
  Testing's parameterised tests would shrink the many table-shaped tests (rule matching, parsers) and name each case.
- **Fix direction:** move each class into a file named after its type first (a pure move), then convert package by
  package to Swift Testing with behaviour-sentence names.

#### TST-ARCH-02 51 test sites sleep or wait on wall time
- **Severity:** Medium
- **Rules:** FR-49, FR-39
- **Where:** `platform` 19, `resolver` 13, `app` 7, `service` 7, `platform-es` 2, `geo` 2, `daemon` 1 sites of
  `Task.sleep`, `usleep`, `Thread.sleep` or `asyncAfter` under `Tests/` (details in the area documents)
- **Why it matters:** sleeping tests are slow and flaky under load, and most exist because time is not injected
  (DIP-ARCH-03).
- **Fix direction:** `TestClock` and awaiting the code's own completion, as the clock port lands in each module.

#### TST-ARCH-03 No CI, lint, formatter or dead-code scan is checked in
- **Severity:** Medium
- **Rules:** FR-47, FR-49, checklist item 5
- **Where:** repository root (no `.github/`, no `.swift-format`, no SwiftLint or Periphery configuration)
- **Evidence:** each package has `swift test`, and `deployment/verify.py` checks built bundles, but nothing runs them
  together, and nothing runs the size report.
- **Why it matters:** the rules in this audit that a tool can check (line width, size reviews, import direction,
  `try?` without a reason, unused code) will regress without a gate.
- **Fix direction:** one `deployment/check.py` (or a CI workflow) that runs `swift test` in every package with
  `--scratch-path` outside iCloud, `deployment/size-report.py`, the formatter in lint mode and a dead-code scan.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| One Swift package per process and concern | The compiler enforces dependency direction | section 2 |
| `PolicyCore`, `identity`, `monitor`, `geo` and `updater` depend on nothing in the repository | The domain and the support libraries are testable alone | each `Package.swift` |
| Tests in every package, including real-XPC tests between real listeners | The policy path is exercised end to end without installing anything | `policy-service/Tests/PolicyServiceTests`, `app/Tests/OpenConnectionKitTests/RealServiceTests.swift` |
| Per-module `WORKLOG.md` files | Incident history lives outside the code, as FR-45 asks | `WORKLOG.md`, `deployment/WORKLOG.md` |
| A localisation catalogue with a `tr` helper | User text already has one path (1,088 keys, German) | [`Localization.swift:6`](../../../app/Sources/OpenConnectionKit/Models/Localization.swift#L6), `app/Resources/Localizable.xcstrings` |

## 6. Rule verdicts at repository level

The register with every rule's status across all areas is [rule-status.md](../rule-status.md).

## 7. Proposed fix order

1. Formatter and line width (CC-ARCH-01), per package, behaviour unchanged.
2. Test files renamed after their types (TST-ARCH-01, move only). CI script running every package's tests and the size
   report (TST-ARCH-03).
3. `PolicyWire` target with the message types, error kinds and service names; `AgentClient` moved next to it
   (DIP-ARCH-01, DIP-ARCH-02, CC-ARCH-03).
4. Clock port and `TestClock` (DIP-ARCH-03, TST-ARCH-02), module by module with the area work.
5. Swift 6 mode for the six Swift 5 packages, one at a time (CC-ARCH-04).
6. Renames of folders and packages with the glossary (CC-ARCH-02).
