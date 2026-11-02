# Process identity boundary

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 21 findings below, 8 are closed,
> 13 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#idn). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `process-identity/` (`Package.swift`, C target `Sources/AuditTokenSupport`, Swift target
`Sources/ProcessIdentityBoundary`, `Tests/ProcessIdentityBoundaryTests`); 9 files (3 Swift, 1 C, 1 header and 1 manifest as source, 3 test files), 1,239 lines (717 source, 509 tests, 13 manifest). In code lines without comments and blanks: 560 source
(468 Swift, 92 C and header), 444 tests. `README.md`, `WORKLOG.md`, `Verification/` and the `*.log` files are not counted.

This module decides who a process is, so every finding is read for what it does to that decision.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Weak | The same identity facts are decided in two places with duplicated Security plumbing and different status tables, and `CodeSignatureChecker` is adapter, classifier and two caches in one class. |
| O Open/closed | Good | Nothing app-owned is switched with `default:`. The three `default:` sites map `OSStatus`. |
| L Liskov substitution | Good | Only one injectable seam (`ResponsibleProcess.Environment`). Its live `isAlive` answers a different question than its name. |
| I Interface segregation | Mixed | Audit tokens are bare `Data` with provenance by convention, and most of `ResolvedProcessIdentity` is read by nobody. |
| D Dependency inversion | Weak | Security is behind no port, consumers call static functions, and tests of flow identity need the real Security API. |
| Clean code | Mixed | Fail-closed in the dynamic paths and well-commented limits, but silent `nil` for responsible attribution, `[String: Any]` decoded by key in 25 places and one status mapped to the wrong kind. |
| Tests | Mixed | Real negative tests for stale tokens and replaced files, but they need Security, system files and `swiftc`, and the classification table is untested. |

## 1. Summary

- **Identity comes from the whole audit token, not from a pid.** `SecCodeCopyGuestWithAttributes` receives the full token as
  `kSecGuestAttributeAudit` ([`AuditProcessIdentity.swift:83-84`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L83),
  [`CodeSignatureChecker.swift:326`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L326)). A token with
  the right pid and a wrong pid version is rejected by Security, and a test pins it
  ([`AuditProcessIdentityTests.swift:39`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/AuditProcessIdentityTests.swift#L39)). The
  kernel path fallback uses `proc_pidpath_audittoken`, which binds to pid and pid version
  ([`AuditTokenSupport.c:29`](../../../process-identity/Sources/AuditTokenSupport/AuditTokenSupport.c#L29)). Dynamic validity is checked before
  and after the metadata is read ([`AuditProcessIdentity.swift:89-96`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L89)).
  I found no TOCTOU between a pid and a decision here.
- **The only pid-based steps are in `ResponsibleProcess`, and they are bracketed correctly.** The responsible pid comes from a
  private libsystem call, then the code reads start times, the audit token behind the pid and the start times again, and
  requires both tokens to still name live processes
  ([`ResponsibleProcess.swift:43-61`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L43)). A process that is alive at the
  end was alive throughout, so the pid lookups named one instance. Eight unit tests with an injected `Environment` pin the races.
- **The decision is not made once.** `resolveTrustedAuditToken` and `CodeSignatureChecker.inspect(auditToken:)` each look up the
  code, validate it twice, read the signing information, classify the status and extract the facts. Their status tables differ
  (three codes are `invalid` in one and `unknown` in the other), and only one has the kernel path fallback (SRP-IDN-01, BUG-IDN-02).
  `AuditTokenAppleVerifier` and `AuditDNSProcessResolver` ask again with their own caches (60 s, 30 s, plus the checker's 300 s).
- **`resolveTrustedAuditToken` is 48 code lines doing six jobs** (lookup, validate, read, fall back to the kernel path, classify, and
  assemble English limitations) ([`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80)).
  It is a straight sequence, but half of it is the duplicate of the checker (SRP-IDN-02).
- **Security sits behind no port, so flow identity cannot be tested without it.** Four service call sites and the live `Environment` call the static
  `AuditProcessIdentity.resolveTrustedAuditToken`, and the service's tests dodge the runner's own responsible process with a
  process-global override ([`ResponsibleAttribution.swift:17`](../../../policy-service/Sources/PolicyService/ResponsibleAttribution.swift#L17)).
  The identity tests themselves compile binaries with `swiftc` to get an unsigned or ad hoc process (DIP-IDN-01, TST-IDN-01).
- **Failure handling is fail-closed in the dynamic paths.** `isAppleProgram` answers `false` on any failure
  ([`CodeSignatureChecker.swift:228-235`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L228)), an indeterminate
  requirement is treated as unsatisfied by its consumer, and `TrustedFlowResolver` withholds code and team identifiers when
  metadata was not validated against the running code. Two exceptions: responsible attribution returns a bare `nil` for each of 17
  failure conditions (CC-IDN-02), and an unclassified Security status is reported as an unsigned program (BUG-IDN-01).
- **A flow's team and code identifier are not tied to a signature anchor.** `ResolvedProcessIdentity` carries `teamIdentifier` and
  `codeIdentifier` once dynamic validity holds, without the signature kind, and rules and the block-all exemption match on them
  (SRP-IDN-05). Whether a non-Apple-anchored signature can report a chosen team identifier cannot be settled from code.
- **The instance ID is a string with its codec in two modules.** Identity builds `"audit-token:" + base64`
  ([`AuditProcessIdentity.swift:75`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L75)) and the service parses
  it with the prefix written again in three files (SRP-IDN-04).
- **`[String: Any]` has 7 production sites, all Security's `CFDictionary`.** The `kSecCodeInfo*` keys are read 25 times in two files
  with no typed record in between (CC-IDN-01).
- **Dead surface.** Most of `ResolvedProcessIdentity` (`codeDirectoryHash`, `dynamicCodeStatus`, `resolvedAt`, `limitations`, every
  `signature` field except one) and the path-based checker API have no production reader (ISP-IDN-02).
- **Size and width.** 3 production lines exceed 160 characters (worst: 195 characters at
  [`AuditProcessIdentity.swift:121`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L121)) and 13 across the module.
  No file passes 400 lines, and no type passes 300.

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `AuditProcessIdentity.swift` | 118 | `IdentityResolutionError`, `AuditSubject`, `DynamicSignatureValidity`, `DeveloperTrust`, `SignatureAssessment`, `ResolvedProcessIdentity`, `AuditProcessIdentity` | Parse a token, get the own token, resolve a token through Security, kernel path fallback | `Security`, `AuditTokenSupport` | Result types plus a static resolver that duplicates the checker (SRP-IDN-01, SRP-IDN-02) |
| `CodeSignatureChecker.swift` | 305 | `SignatureKind`, `CodeIdentityFacts`, `StaticCodeFacts`, `CodeSignatureReport`, `RequirementOutcome`, `StaticCheckDepth`, `CodeSignatureChecker` | Dynamic and static inspection, requirement evaluation, Apple check, two bounded TTL caches, status classification | `Security`, `AuditProcessIdentity` | Adapter, classifier and caches in one class (SRP-IDN-03) |
| `ResponsibleProcess.swift` | 45 | `ResponsibleProcess`, `ResponsibleProcess.Environment` | Find the responsible process and prove it is the same instance | `AuditTokenSupport`, `AuditProcessIdentity` | One concept, a port of closures with a live value |
| `AuditTokenSupport.c` | 69 | none | libbsm token accessors, kernel path, self token, private responsible-pid call, token for pid, start time, signing information bridge | `bsm`, `libproc`, `mach` | One concept, thin C shim |
| `AuditTokenSupport.h` | 23 | `OC_AuditTokenSummary` | C declarations | none | Good, nullability annotated |
| `Tests/AuditProcessIdentityTests.swift` | 72 | `AuditProcessIdentityTests` | Self token, malformed tokens, stale version, kernel path | real Security | Good negatives, real dependency |
| `Tests/CodeSignatureCheckerTests.swift` | 277 | `CodeSignatureCheckerTests` | System tools on disk, requirements, caches, built fixtures, replaced file | `swiftc`, system files, child processes | Environment-dependent (TST-IDN-01) |
| `Tests/ResponsibleProcessTests.swift` | 95 | `ResponsibleProcessTests` | Races and failures through an injected `Environment` | none | Best suite in the module |

## 3. Responsibility maps of the major types

### 3.1 `CodeSignatureChecker` ([`CodeSignatureChecker.swift:114-385`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L114), 231 code lines, 12 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Parse and bound requirement text | [`CodeSignatureChecker.swift:160-166`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L160) | none | `SecRequirementCreateWithString` |
| Inspect a running process (lookup, validate before and after, read, static code, assemble report) | [`CodeSignatureChecker.swift:173-203`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L173) | cache | `AuditProcessIdentity.inspectToken`, Security |
| Evaluate a stored requirement against a process | [`CodeSignatureChecker.swift:207-222`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L207) | `outcomes` | Security |
| Decide "is this Apple's" | [`CodeSignatureChecker.swift:228-235`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L228) | none | Security, `anchorApple` |
| Inspect and evaluate a file on disk | [`CodeSignatureChecker.swift:242-267`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L242) | cache | Security |
| Two bounded LRU caches with file stamp and TTL | [`CodeSignatureChecker.swift:269-320`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L269) | `staticEntries`, `outcomes`, `order`, `outcomeOrder`, `counters`, `lock` | `FileManager`, `clock` |
| Security plumbing (guest, dynamic and static information, requirement checks) | [`CodeSignatureChecker.swift:322-348`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L322) | none | Security, `oc_copy_dynamic_signing_information` |
| Classify status and signature kind | [`CodeSignatureChecker.swift:349-366`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L349), [`97-109`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L97) | `anchorApple`, `anchorAppleGeneric` | none |
| Build facts records | [`CodeSignatureChecker.swift:367-384`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L367) | none | none |

**Verdict.** One class owns the Security adapter, the pure classification and a cache. The cache and the plumbing each
deserve their own type (SRP-IDN-03).

### 3.2 `AuditProcessIdentity.resolveTrustedAuditToken` ([`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80), 48 code lines)

| Step | Lines | State | Collaborators |
|---|---|---|---|
| Parse and bound the token | [`AuditProcessIdentity.swift:81`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L81) | none | `inspectToken` |
| Guest lookup by full token | [`AuditProcessIdentity.swift:82-87`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L82) | none | `SecCodeCopyGuestWithAttributes` |
| Validate, read signing information, validate again | [`AuditProcessIdentity.swift:89-96`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L89) | none | `SecCodeCheckValidity`, C bridge |
| Extract path, identifier and kernel path fallback | [`AuditProcessIdentity.swift:97-104`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L97) | none | `kernelExecutablePath` |
| Classify status | [`AuditProcessIdentity.swift:105-113`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L105) | none | none |
| Compose English limitations | [`AuditProcessIdentity.swift:114-122`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L114) | none | none |
| Assemble the result with `Date()` | [`AuditProcessIdentity.swift:123-131`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L123) | none | `Date()` |

**Verdict.** A long, straightforward sequence, but steps 2 to 5 are the same as `CodeSignatureChecker.inspect(auditToken:)`
(SRP-IDN-01) and the limitations text is user-facing prose in a pure result.

### 3.3 `ResponsibleProcess.identity(for:token:environment:)` ([`ResponsibleProcess.swift:43-61`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L43), 19 lines)

| Step | Lines | State | Collaborators |
|---|---|---|---|
| Ask the kernel for the responsible pid and reject self, launchd, none | [`ResponsibleProcess.swift:45`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L45) | none | `Environment.responsiblePID` |
| Bracket with start times, reject a recycled pid | [`ResponsibleProcess.swift:48-49`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L48) | none | `Environment.startMicros` |
| Read the token behind the pid | [`ResponsibleProcess.swift:50-52`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L50) | none | `Environment.auditToken` |
| Re-check starts, responsibility and liveness | [`ResponsibleProcess.swift:55-56`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L55) | none | `Environment` |
| Resolve through Security and compare pid and pid version | [`ResponsibleProcess.swift:58-60`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L58) | none | `Environment.resolve` |

**Verdict.** A pure decision over an injected port, well tested. Its one fault is that every guard returns the same `nil`
(CC-IDN-02).

## 4. Findings

### 4.1 Single responsibility

#### SRP-IDN-01 Two resolvers decide the same identity facts, with different tables
- **Severity:** High
- **Rules:** FR-04, FR-03
- **Where:** [`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80) and
  [`CodeSignatureChecker.swift:173-203`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L173)
- **Evidence:** Both do the following by hand and each in its own words:

  | Step | `resolveTrustedAuditToken` | `CodeSignatureChecker` |
  |---|---|---|
  | Guest lookup by full token | lines 83-84 | line 326 (`guest`) |
  | Dynamic signing information | lines 90-92 | lines 330-335 (`dynamicInformation`) |
  | Validate before and after, `validated` flag | lines 89, 94-96 | lines 176-180 |
  | Status to validity | lines 105-113 (5 codes invalid) | lines 99-108 (8 codes invalid) |
  | Path | Security, then kernel fallback (99-103) | Security only (181) |
  | Facts extraction | lines 97-131 | lines 181-200, 367-372 |

  The service's `TrustedFlowResolver` uses the first, `ApplicationIdentityGuard` uses the second, `PolicyCoordinator` and
  `AuditTokenAppleVerifier` use `isAppleProgram`, and `AuditDNSProcessResolver` and `DNSAttributionService` call the first again.
  A test exists only to show the two agree ([`CodeSignatureCheckerTests.swift:293`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/CodeSignatureCheckerTests.swift#L293)).
- **Why it matters:** "Who is this process, and is its signature intact" is the firewall's most security-relevant fact. Today
  the two answers can differ for the same token (a status mapped `unknown` by one is `invalid` in the other, a path present in one and
  absent in the other), and a fix to one rule is not a fix to the other.
- **Fix direction:** One reader of a running code object (`inspect(token) -> RunningCodeFacts`) behind the port of DIP-IDN-01,
  one status classification, and both public entry points built on it. `ResolvedProcessIdentity` and `CodeSignatureReport` become
  projections of the same facts.

#### SRP-IDN-02 `resolveTrustedAuditToken` mixes lookup, validation, fallback, classification and prose
- **Severity:** Medium
- **Rules:** FR-41, FR-03, FR-10
- **Where:** [`AuditProcessIdentity.swift:80-132`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80)
- **Evidence:** 48 code lines. Half of it calls Security and half composes four to six English sentences:
  ```swift
  var limitations = [
      "Audit-token provenance must be authenticated by the caller; this function cannot authenticate an arbitrary Data value.",
      "Resolution is a point-in-time snapshot. Process credentials or lifetime may change afterward.",
  ```
  (lines 114-122). No production code reads `limitations` (ISP-IDN-02).
- **Why it matters:** The security-critical sequence is buried between string building and result assembly.
- **Fix direction:** After SRP-IDN-01 the function is `facts = inspector.inspect(token)` plus `ResolvedProcessIdentity(facts)`. The
  limits become documentation or typed flags (`pathFromKernel`, `metadataValidated`), not strings.

#### SRP-IDN-03 `CodeSignatureChecker` is adapter, classifier and two caches in one class
- **Severity:** Medium
- **Rules:** FR-02, FR-32, FR-24
- **Where:** [`CodeSignatureChecker.swift:114-385`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L114)
- **Evidence:** 231 code lines, 12 stored properties, eight public members (`inspect` twice, `evaluate` twice, `isAppleProgram`,
  `isWellFormedRequirement`, `cacheStatistics`, `clearCache`) used by three different consumers each needing one or two. Two
  hand-written LRU caches use `order.removeAll { $0 == key }` on every hit, which is O(n) over up to 1,024 entries
  ([`CodeSignatureChecker.swift:306`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L306), `311`, `318`). The class
  is `@unchecked Sendable` with an `NSLock`.
- **Why it matters:** The cache is bounded and has a TTL that matters for security (a cached "satisfied" lives 300 s). It can only
  be tested through the Security API. The service has two more TTL caches for the same token (`AuditTokenAppleVerifier`, 60 s,
  `TrafficControls.swift:35`, and `AuditDNSProcessResolver`, 30 s, `DNSTelemetry.swift:302`).
- **Fix direction:** A generic bounded TTL cache primitive (with the injected clock) in the allow-listed primitives file, used by
  all three. A `CodeSigningInspecting` port with the live Security adapter. A pure `SignatureClassifier`.

#### SRP-IDN-04 The instance ID is a string whose codec lives in two modules
- **Severity:** Medium
- **Rules:** FR-22, FR-40
- **Where:** [`AuditProcessIdentity.swift:75`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L75),
  [`TrafficControls.swift:61-70`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L61),
  [`ProcessLifecycle.swift:73`](../../../policy-service/Sources/PolicyService/ProcessLifecycle.swift#L73),
  [`ProcessLiveness.swift:19`](../../../policy-service/Sources/PolicyService/ProcessLiveness.swift#L19)
- **Evidence:** The literal `"audit-token:"` appears in four production files. Identity builds the string. The service has a second
  builder (`InstanceToken.instanceID`) and three parsers.
  ```swift
  instanceID: "audit-token:" + data.base64EncodedString())
  ```
  `PolicyCore.ProcessIdentity.instanceID` is `String?`.
- **Why it matters:** Identity crosses module and process boundaries as a string that each side re-parses. A change to the encoding
  breaks the Apple check, liveness and lifecycle together, and a malformed string quietly means "not Apple" or "not alive".
- **Fix direction:** A `ProcessInstanceID` value in identity that holds the validated token, with one encode and one decode, and
  that `PolicyCore` carries opaquely. Golden test for the persisted form.

#### SRP-IDN-05 Flow identity carries team and code identifiers without the signature anchor
- **Severity:** Medium
- **Rules:** FR-04, FR-03
- **Where:** [`AuditProcessIdentity.swift:97-131`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L97),
  [`TrustedFlowResolver.swift:66-73`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L66),
  [`ExecutableIdentifyingProperty.swift:33-34`](../../../policy-core/Sources/PolicyCore/ExecutableIdentifyingProperty.swift#L33)
- **Evidence:** `resolveTrustedAuditToken` returns `teamIdentifier` and `codeIdentifier` whenever dynamic validation succeeds.
  `ResolvedProcessIdentity` has no signature kind (`apple`, `developer`, `otherAnchor`, `adHoc`). That lives only in
  `CodeSignatureChecker`. `TrustedFlowResolver.policyIdentity` passes both identifiers on with `signatureTrusted: nil` and
  PolicyCore derives the key `identifier.TEAM/ID` from them. Allow rules ignore trust (`PolicyEngine.swift:334`). The block-all exemption
  matches on team plus code identifier ([`TrafficControls.swift:106-109`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L106)).
- **Why it matters:** If Security reports a chosen team identifier for a valid signature whose chain is not Apple's, a program the
  user signed with a self-made certificate could match a rule written for a real developer's team and identifier. Whether that
  can happen depends on Security's behaviour for non-Apple anchors and cannot be settled from code. It is a risk to test, not
  a traced defect.
- **Fix direction:** Resolve the signature kind in the same single inspection (SRP-IDN-01) and give team identifier to policy only
  for `apple` and `developer`. Add a test that signs a fixture with a self-signed certificate carrying a real team in its OU.

### 4.2 Open/closed

None found. The module has no switch over an app-owned enum with `default:`. The three `default:` sites
([`AuditProcessIdentity.swift:112`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L112),
[`CodeSignatureChecker.swift:106`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L106), `355`) map external
`OSStatus` values to app enums at the boundary, which FR-13 allows. The two copies of that mapping are SRP-IDN-01.

### 4.3 Liskov substitution

#### LSP-IDN-01 The live `isAlive` answers "can the kernel give a path", not "is the process alive"
- **Severity:** Low
- **Rules:** FR-19, FR-37
- **Where:** [`ResponsibleProcess.swift:15-16`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L15), `32`
- **Evidence:**
  ```swift
  isAlive: { AuditProcessIdentity.kernelExecutablePath($0) != nil },
  ```
  The contract comment says "Whether the full token (pid and pid version) still names a live process". The live value
  returns `false` whenever `proc_pidpath_audittoken` fails or the path does not start with `/`
  ([`AuditProcessIdentity.swift:136-142`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L136)), which includes a
  live process the caller may not inspect.
- **Why it matters:** The tests substitute `alive: { _ in true }`, so the fake and the live port differ in the one case
  that decides whether attribution is dropped. No contract test runs both.
- **Fix direction:** A contract test that runs the fake and `Environment.live` against the same cases (own token, a stale
  version, a malformed token) and a name that says what the live check does.

### 4.4 Interface segregation

#### ISP-IDN-01 Audit tokens are bare `Data` and their provenance is a comment
- **Severity:** Medium
- **Rules:** FR-22, FR-23, FR-28
- **Where:** [`AuditProcessIdentity.swift:65`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L65), `78-80`,
  [`TrustedFlowResolver.swift:10-14`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L10)
- **Evidence:** `resolveTrustedAuditToken(_ data: Data)`, `inspectToken(_ data: Data)`, `CodeSignatureChecker.inspect(auditToken: Data)`,
  `AuditFlowInput.sourceAppAuditToken: Data`. The doc comments say "Resolve only OS-provided NE tokens or tokens obtained from
  authenticated Mach/XPC metadata" and "Never accept a token ... from an arbitrary UI message". `AuditFlowInput` documents that
  `Codable` is left out on purpose. The checker also repeats `inspectToken` just to validate the length (`CodeSignatureChecker.swift:174`, `209`).
- **Why it matters:** The type system cannot tell a kernel token from 32 attacker-chosen bytes. The security property
  ("this token was attested") is carried by the reader's memory.
- **Fix direction:** An `AuditToken` value that validates its length at construction and has only named factories for the
  trusted sources (own process, the Network Extension flow, an XPC connection). The resolvers take `AuditToken`.

#### ISP-IDN-02 Most of the result and the path-based API have no production reader
- **Severity:** Low
- **Rules:** FR-47
- **Where:** [`AuditProcessIdentity.swift:24-49`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L24),
  [`CodeSignatureChecker.swift:242-267`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L242)
- **Evidence:** Production code reads `subject`, `executablePath`, `codeIdentifier`, `teamIdentifier` and
  `signature.metadataValidatedAgainstRunningCode` from `ResolvedProcessIdentity`. Nobody reads `codeDirectoryHash`,
  `dynamicCodeStatus`, `resolvedAt`, `limitations`, `signature.validity`, `validationStatus`, `metadataStatus` or
  `developerTrust` (a one-case enum, `DeveloperTrust.notEvaluated`). `inspect(path:)`, `evaluate(requirement:path:)`,
  `StaticCheckDepth.full`, `cacheStatistics` and `clearCache` are used by tests only.
- **Why it matters:** Decisions that nothing consumes look like policy. A reader may assume `validity` gates something. About 60
  lines and half of the cache keys exist for the path API.
- **Fix direction:** Remove what no consumer needs, or give the consumer that needs it a use (for example the app's
  "inspect an application" feature) before keeping it.

### 4.5 Dependency inversion

#### DIP-IDN-01 Security is behind no port and consumers call statics
- **Severity:** High
- **Rules:** FR-32, FR-30, FR-31, FR-19
- **Where:** [`AuditProcessIdentity.swift:80`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L80),
  [`TrustedFlowResolver.swift:44`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L44), `50`,
  [`DNSAttribution.swift:72`](../../../policy-service/Sources/PolicyService/DNSAttribution.swift#L72),
  [`DNSTelemetry.swift:312`](../../../policy-service/Sources/PolicyService/DNSTelemetry.swift#L312),
  [`ResponsibleAttribution.swift:9-17`](../../../policy-service/Sources/PolicyService/ResponsibleAttribution.swift#L9)
- **Evidence:** `AuditProcessIdentity` is an `enum` of static functions that call `SecCodeCopyGuestWithAttributes` and
  friends directly. Four service sites (and the live `Environment`) call `resolveTrustedAuditToken` as a static. `ResponsibleProcess` has a port
  (`Environment`) but the service reaches it through a mutable process-global lookup that tests overwrite
  ```swift
  static let live: Lookup = { (override.get() ?? { ResponsibleProcess.identity(forAuditToken: $0) })($0) }
  static func setLookupForTesting(_ lookup: Lookup?) { override.set(lookup) }
  ```
  `ResolvedProcessIdentity` has no fake, so the service tests feed the test runner's own token through the real Security
  API and disable responsibility to stop Xcode becoming the primary program. The identity tests build unsigned and ad hoc
  programs with `swiftc` to reach the same states.
- **Why it matters:** This is the path that decides the process behind every connection. Tests cannot simulate a flow from an
  invalid, unsigned or other-anchor process, a failed lookup or a process that dies mid-check without compiling and launching
  real binaries. The three outcomes that matter most (invalid, indeterminate, other anchor) have no test (TST-IDN-02).
- **Fix direction:** Two consumer-owned ports: `ProcessIdentityResolving` (`resolve(AuditToken) throws(IdentityResolutionError)
  -> ResolvedProcessIdentity`) and `CodeSigningInspecting` (the Security adapter under SRP-IDN-01). The live adapters are built by
  the composition root and injected into `TrustedFlowResolver`, `ApplicationIdentityGuard` and the DNS resolvers. A fake and a
  contract suite that runs the fake and the live adapter on the own-process token. Remove `setLookupForTesting`.

#### DIP-IDN-02 `Date()` and default arguments build live dependencies
- **Severity:** Medium
- **Rules:** FR-33, FR-30
- **Where:** [`AuditProcessIdentity.swift:131`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L131),
  [`CodeSignatureChecker.swift:147`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L147),
  [`ResponsibleProcess.swift:38`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L38),
  [`TrafficControls.swift:42`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L42),
  [`ApplicationIdentityGuard.swift:40`](../../../policy-service/Sources/PolicyService/ApplicationIdentityGuard.swift#L40)
- **Evidence:** `resolvedAt: Date()` ignores any clock. `CodeSignatureChecker.init` has `clock: ... = { Date() }`, which is the
  live clock and fine, but it is the only injected one. `identity(forAuditToken:environment: = .live)` and the service inits
  (`checker: CodeSignatureChecker = CodeSignatureChecker()`) construct live Security-backed objects by default.
- **Why it matters:** A caller that forgets an argument gets real Security calls and a real clock in a test. `resolvedAt` cannot
  be controlled at all (and nobody reads it, ISP-IDN-02).
- **Fix direction:** Required parameters, built by the composition roots. Drop `resolvedAt` or take the time from the clock.

### 4.6 Clean code

#### CC-IDN-01 Security's `CFDictionary` is decoded by key in 25 places through `[String: Any]`
- **Severity:** Medium
- **Rules:** FR-28, FR-04
- **Where:** [`AuditProcessIdentity.swift:97-127`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L97),
  [`CodeSignatureChecker.swift:330-340`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L330), `358`, `367`
- **Evidence:** Seven `[String: Any]` sites (one in `AuditProcessIdentity`, six in the checker: two return types, two casts, two
  parameters). `kSecCodeInfo*` keys are read 5 times in the first file and 20 times in the second, each with its own `as?` cast and
  default (`?? [:]`, `?? 0`, `?? ""`).
  ```swift
  return (information as? [String: Any] ?? [:], status)
  ```
  A failed cast gives an empty dictionary, so a missing path, identifier or hash is indistinguishable from "Security gave none".
- **Why it matters:** One wrong key or cast changes a security fact silently, and the same extraction is written three times.
- **Fix direction:** Decode once, at the adapter, into a `SigningInformation` struct (path, identifier, team, cdHash, cdHashes,
  flags, status, platform identifier) with optionals that mean "not provided". Nothing above the adapter sees a dictionary.

#### CC-IDN-02 Responsible attribution fails silently and every failure looks the same
- **Severity:** Medium
- **Rules:** FR-37, FR-38
- **Where:** [`ResponsibleProcess.swift:33`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L33), `39`, `45-60`,
  [`TrustedFlowResolver.swift:51-54`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L51)
- **Evidence:** `identity(forAuditToken:)` returns `ResolvedProcessIdentity?`. Five `guard` statements with 17 conditions and a `try?` all return the same `nil`: "this
  is the process itself", "launchd", "no responsible process", "recycled pid", "token not obtainable", "not alive any more", "Security
  could not resolve" and the rest. Three of the `try?` sites (`33`, `39`, `51`) carry no comment. The live `resolve` closure drops the typed error:
  ```swift
  resolve: { try? AuditProcessIdentity.resolveTrustedAuditToken($0) })
  ```
  `TrustedFlowResolver` then keeps the socket owner as the primary program (`TrustedFlowResolver.swift:51-54`).
- **Why it matters:** Rules written for the app a helper runs for ("this app may not connect") are evaluated against the helper only
  whenever responsibility cannot be proven. A responsible app that has exited, or a lookup that fails for permission reasons, looks
  exactly like "no responsible app". The failure is fail-silent, not fail-closed, and no log line says it happened.
- **Fix direction:** Return an outcome (`notApplicable`, `identified(identity)`, `unprovable(reason)`). `TrustedFlowResolver` maps
  `unprovable` to unresolved evidence so that the policy asks instead of silently using the helper, and logs the reason.

#### CC-IDN-03 Literals and a duplicated limit
- **Severity:** Low
- **Rules:** FR-43
- **Where:** [`CodeSignatureChecker.swift:146`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L146), `164`,
  [`AuditProcessIdentity.swift:137`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L137),
  [`CodeRequirements.swift:95`](../../../policy-service/Sources/PolicyService/CodeRequirements.swift#L95)
- **Evidence:** `timeToLive: TimeInterval = 300`, `cacheCapacity: Int = 1024` as parameter defaults, `16 * 1024` as the requirement
  length limit in the checker and again in the service (`record.requirement.utf8.count > 16 * 1024`), `4 * Int(MAXPATHLEN)`. The
  platform flag (`0x0400_0000`, line 237) is named.
- **Why it matters:** The service and the checker must agree on the requirement limit, and they do by two copies of a number.
- **Fix direction:** One `CodeSignaturePolicy` with the named limits and units, used by both.

#### CC-IDN-04 Line width, comments and shipped work files
- **Severity:** Low
- **Rules:** FR-41, FR-45, FR-47
- **Where:** [`AuditProcessIdentity.swift:121`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L121) (195 characters),
  [`CodeSignatureChecker.swift:201`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L201) (172), `164` (167),
  [`CodeSignatureChecker.swift:5-14`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L5)
- **Evidence:** Three production and ten test lines pass 160 characters (13 in all, 48 production lines pass 120).
  Header comments cite a date, a vendor component file and two spec documents. `README.md` gives a build command with an absolute
  path into an old folder (`private research notes`). The local checkout holds `build-first.log`, `test-final.log`,
  `test-run-1.log` and `Verification/` (ignored by git, so not in the repository) next to the tracked `WORKLOG.md`.
- **Why it matters:** Comments describe history instead of the current rule, and the local logs are stale build output beside the sources.
- **Fix direction:** Present-tense comments, keep the README's reasoning, and move logs and the work log out of the package.

#### CC-IDN-05 One error type serves three failure kinds and carries only a number
- **Severity:** Low
- **Rules:** FR-37
- **Where:** [`AuditProcessIdentity.swift:5-10`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L5),
  [`CodeSignatureChecker.swift:245`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L245)
- **Evidence:** `IdentityResolutionError.guestLookupFailed(Int32)` is also thrown when `SecStaticCodeCreateWithPath` fails, which
  is not a guest lookup. Callers turn every error into `nil` with `try?` (`ApplicationIdentityGuard.swift:163`, `164`, `173`).
  `evaluate(requirement:auditToken:)` reports a missing hash or path as `.indeterminate(status: errSecCSInfoPlistFailed)`, a status
  Security did not return.
- **Why it matters:** The status says something false, and callers cannot tell a dead process from a refused lookup.
- **Fix direction:** Distinct cases (`noSuchCode`, `staticCodeUnavailable`, `securityFailed(status)`) and callers that match them.

#### CC-IDN-06 The C shim keeps mutable file state and uses a private symbol
- **Severity:** Low
- **Rules:** FR-31, FR-38
- **Where:** [`AuditTokenSupport.c:43-52`](../../../process-identity/Sources/AuditTokenSupport/AuditTokenSupport.c#L43),
  [`AuditProcessIdentity.swift:70`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L70)
- **Evidence:** `static oc_responsibility_fn oc_responsibility` is set once under `dispatch_once` from
  `dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid")`, a private libsystem symbol. If it disappears, every call
  returns -1 and responsible attribution silently turns off. `inspectToken` ignores the return value of
  `oc_audit_token_summary` (`_ = data.withUnsafeBytes { ... }`), which is safe only because the length was checked on the line before.
- **Why it matters:** A future macOS that drops the symbol disables "app via helper" attribution without any signal.
- **Fix direction:** Report symbol absence once at start-up in the log (CC-IDN-02's `unprovable(reason)` carries it), and check the
  return value.

### 4.7 Tests

#### TST-IDN-01 The identity tests need real Security, system files, `swiftc` and child processes
- **Severity:** Medium
- **Rules:** FR-49, FR-19
- **Where:** [`CodeSignatureCheckerTests.swift:22-60`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/CodeSignatureCheckerTests.swift#L22),
  [`CodeSignatureCheckerTests.swift:88-117`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/CodeSignatureCheckerTests.swift#L88), `137-160`
- **Evidence:** Tests inspect `/usr/bin/true`, `/usr/bin/false` and `/System/Applications/Calculator.app`, assert Apple-specific
  identifiers (`com.apple.true`, `com.apple.calculator`), compile fixtures with `/usr/bin/swiftc`, and launch `/bin/sleep 60` and
  built programs. A missing `swiftc` or a missing child token becomes `XCTSkip` (lines 52, 56, 145), so coverage disappears silently. `testIsAppleProgramIsTrue...` and the cache
  tests depend on the macOS version's system files.
- **Why it matters:** The suite is environment-dependent and slow, and a CI image without Xcode tools passes by skipping the
  tests that matter most.
- **Fix direction:** After DIP-IDN-01, run the decision logic (classification, cache, fail-closed rules) against a fake inspector
  with scripted statuses. Keep a small tagged integration set for the live adapter.

#### TST-IDN-02 Classification and the fail-closed branches are never exercised
- **Severity:** Medium
- **Rules:** FR-49, FR-19
- **Where:** [`CodeSignatureChecker.swift:97-109`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L97), `349-366`
- **Evidence:** The tests assert `kind` of `.apple`, `.adHoc` and `.unsigned` only (`CodeSignatureCheckerTests.swift:91`, `109`, `210`, `223`, `240`). No test
  produces `.developer`, `.otherAnchor` or `.invalid`, an unclassified status, `errSecCSNoSuchCode` or a validity change between
  the two checks. `testOwnProcessAgreesWithTheResolver` branches on what the runner is (`if report.running.kind == .apple`), so it
  asserts different things on different machines. The two status tables of SRP-IDN-01 are not compared anywhere.
- **Why it matters:** These branches decide "valid", "invalid" and "unknown" for the firewall. BUG-IDN-01 sits in one of them
  and no test can see it.
- **Fix direction:** A table-driven test over every `OSStatus` the code names (and one it does not) for validity, kind and
  outcome, written before the two tables are merged.

#### TST-IDN-03 Output noise, fixed layout and conditional assertions
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`AuditProcessIdentityTests.swift:19-24`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/AuditProcessIdentityTests.swift#L19), `64`, `76`,
  [`ResponsibleProcessTests.swift:88-94`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/ResponsibleProcessTests.swift#L88)
- **Evidence:** Four tests `print` results. `testKernelSelfTokenFieldsAndDynamicIdentity` asserts one thing if the runner's signature is valid
  and another if it is not. Line 76 writes a pid version at byte offset 28, a fixed layout, while the comment above says no
  layout is assumed. `testLiveResponsibleLookupOfThisProcessIsValidOrNil` accepts both results by design. All suites use XCTest.
- **Why it matters:** A test that passes whichever way it goes does not pin behaviour.
- **Fix direction:** Replace conditional branches with two tests (one per environment fact, skipped explicitly), and use the
  libbsm-based discovery already in the neighbouring test for the offset.

### 4.8 Defects

#### BUG-IDN-01 An unclassified Security status is reported as an unsigned program
- **Verdict:** Plausible
- **Severity:** Medium
- **Rules:** FR-37
- **Where:** [`CodeSignatureChecker.swift:362`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L362),
  [`ApplicationIdentityGuard.swift:163-170`](../../../policy-service/Sources/PolicyService/ApplicationIdentityGuard.swift#L163)
- **Evidence:**
  ```swift
  guard status == errSecSuccess else { return DynamicSignatureValidity(securityStatus: status) == .invalid ? .invalid : .unsigned }
  ```
  `DynamicSignatureValidity(securityStatus:)` returns `.unknown` for every status it does not list (line 106), and `kind` maps
  everything that is not `.invalid` to `.unsigned`.
- **Trace:** `inspect(auditToken:)` takes the status of `SecCodeCheckValidity` (`:179`). Suppose it is a status outside the lists
  (for example a "code no longer exists" status when the process exits between the guest lookup and the check). `runningValidity` is
  `.unknown`, `kind` is `.unsigned`, and `ApplicationIdentityGuard.subject` then adds `.becameUnsigned`, which its `suspicious`
  list treats as an alarm (`ApplicationIdentityGuard.swift:186`, `197-200`). The check itself also lands in `.unsatisfied`
  (`ApplicationIdentityGuard.swift:163-170` folds a failed inspection and an indeterminate outcome into `unsatisfied = true`). Whether Security returns an
  unlisted status in normal use depends on runtime behaviour.
- **Why it matters:** A short-lived process can be reported as "now unsigned", a false security alert that trains users to ignore the
  real one. It fails closed, but with the wrong reason.
- **Fix direction:** Add an `unknown` case to `SignatureKind` (or report `nil`) for an unclassified status, and let
  `ApplicationIdentityGuard` map it to `couldNotBeChecked`. Pin it with a status-table test (TST-IDN-02).

#### BUG-IDN-02 The two validity classifications disagree for three Security statuses
- **Verdict:** Latent
- **Severity:** Low
- **Rules:** FR-04
- **Where:** [`AuditProcessIdentity.swift:105-113`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L105) and
  [`CodeSignatureChecker.swift:97-109`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L97)
- **Evidence:** `resolveTrustedAuditToken` lists five invalid statuses (`errSecCSSignatureFailed`, `errSecCSBadResource`,
  `errSecCSResourcesInvalid`, `errSecCSReqFailed`, `errSecCSStaticCodeChanged`). `DynamicSignatureValidity(securityStatus:)` adds
  `errSecCSSignatureInvalid`, `errSecCSResourceRulesInvalid` and `errSecCSBadObjectFormat`.
- **Trace:** A process whose validation fails with `errSecCSSignatureInvalid` gets `signature.validity == .unknown` from the first
  and `.invalid` from the second. No production code reads `signature.validity` (checked by search in `service`, `daemon`,
  `platform`, `app`, `cli`), so no outcome differs today.
- **Why it matters:** The first reader of `validity` inherits an answer that depends on which resolver ran.
- **Fix direction:** One classification (SRP-IDN-01).

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Full audit token as the lookup key, no pid fallback | The kernel picks the code by token, so a recycled pid cannot be taken for another program. | [`AuditProcessIdentity.swift:83-87`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L83), [`AuditProcessIdentityTests.swift:39`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/AuditProcessIdentityTests.swift#L39) |
| Validity checked before and after reading metadata, with a `validated` flag | Metadata from a process that changed mid-read never satisfies a signature rule. | [`AuditProcessIdentity.swift:89-96`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L89), [`TrustedFlowResolver.swift:68-71`](../../../policy-service/Sources/PolicyService/TrustedFlowResolver.swift#L68) |
| Kernel path bound to pid and pid version | A path is available when Security cannot read the file, and it cannot name another program. | [`AuditTokenSupport.c:25-31`](../../../process-identity/Sources/AuditTokenSupport/AuditTokenSupport.c#L25), [`AuditProcessIdentityTests.swift:68`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/AuditProcessIdentityTests.swift#L68) |
| `ResponsibleProcess.Environment` as an injected port | Every race (recycled pid, instance change, dead owner, responsibility change) is a deterministic unit test. | [`ResponsibleProcess.swift:9-34`](../../../process-identity/Sources/ProcessIdentityBoundary/ResponsibleProcess.swift#L9), [`ResponsibleProcessTests.swift:19-81`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/ResponsibleProcessTests.swift#L19) |
| `isAppleProgram` answers `false` on every failure | An unknown or modified program is never taken for Apple's. | [`CodeSignatureChecker.swift:224-235`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L224) |
| Dynamic validity is never cached, static facts are keyed by path, hash and file stamp, with TTL | Two processes from one file can differ, and an outcome expires with the file or the clock. | [`CodeSignatureChecker.swift:111-113`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L111), [`CodeSignatureChecker.swift:279-293`](../../../process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift#L279) |
| Validity separate from trust (`developerTrust`, `signatureTrusted: nil`) | The module says what it does not decide, and PolicyCore turns unknown trust into a question. | [`AuditProcessIdentity.swift:30-31`](../../../process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift#L30), [`PolicyEngine.swift:343`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L343) |
| Consumer-owned `ApplePlatformVerifying` protocol in the service | The right pattern: the consumer defines the port and the checker is one implementation. | [`TrafficControls.swift:28-30`](../../../policy-service/Sources/PolicyService/TrafficControls.swift#L28) |
| Replaced-file test states the safety property | The old process is never reported with the new file's identity, whatever the OS answers. | [`CodeSignatureCheckerTests.swift:267-291`](../../../process-identity/Tests/ProcessIdentityBoundaryTests/CodeSignatureCheckerTests.swift#L267) |
| Small C shim, not exposed as a product | Only `ProcessIdentityBoundary` is a library product, so the C functions stay private to the package. | [`Package.swift:8-11`](../../../process-identity/Package.swift#L8) |
| README states provenance, snapshot and trust limits | A reader learns what the module does not prove. | [`README.md`](../../../process-identity/README.md) |

## 6. Rule verdicts for this area

| Rule | Status | One-line evidence |
|---|---|---|
| FR-01 | Supported | No aggregate. |
| FR-02 | Partial | `CodeSignatureChecker` has 12 stored properties and four jobs (SRP-IDN-03). |
| FR-03 | Partial | `ResponsibleProcess` decides over a port. `resolveTrustedAuditToken` mixes Security calls, decisions and text (SRP-IDN-02). |
| FR-04 | Open | Two resolvers and two status tables (SRP-IDN-01, BUG-IDN-02). The instance ID codec exists in four files (SRP-IDN-04). |
| FR-05 | N/A | No multi-state flows. |
| FR-06 | Supported | No derived state. |
| FR-07 | Supported | Results are returned as values. |
| FR-08 | N/A | No views. |
| FR-09 | Supported | No getter writes state. `cacheStatistics` reads under a lock. |
| FR-10 | Partial | English `limitations` strings in a result and alert texts in the `SignatureKind` comment (SRP-IDN-02). |
| FR-11 | Supported | One file per concept. The result types share a file with their resolver. |
| FR-12 | N/A | No screens. |
| FR-13 | Supported | The three `default:` sites map `OSStatus` at the boundary. |
| FR-14 | Partial | The status list is written twice (SRP-IDN-01). |
| FR-15 | N/A | No JavaScript. |
| FR-16 | N/A | No sources. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No components. |
| FR-19 | Open | No fake and no contract suite for the resolver, the checker or `Environment.live` (DIP-IDN-01, LSP-IDN-01). |
| FR-20 | Supported | Failed reads are errors or `nil`, never an empty identity. No destructive calls. |
| FR-21 | Supported | No protocols with defaults. |
| FR-22 | Partial | Audit tokens and the instance ID are `Data` and `String` (ISP-IDN-01, SRP-IDN-04). |
| FR-23 | Partial | `AuditSubject`, `CodeIdentityFacts` and the other result types are `Codable` with no validating `init(from:)` and no golden test. |
| FR-24 | Partial | One `@unchecked Sendable` (the checker, behind an `NSLock`). It should sit in the primitives file (SRP-IDN-03). |
| FR-25 | N/A | No views. |
| FR-26 | Partial | `CodeSignatureChecker` offers eight public members to three consumers. |
| FR-27 | N/A | No observable services. |
| FR-28 | Partial | `[String: Any]` at 7 internal sites (CC-IDN-01). No other module sees one. The C module is not a product. |
| FR-29 | N/A | No provider records. |
| FR-30 | Partial | Default arguments build live objects (DIP-IDN-02). `Environment.live` is a static value. |
| FR-31 | Partial | `static let live` (immutable closures) and one `static var` computed property. The C shim holds one `static` pointer (CC-IDN-06). The mutable global is in the service (DIP-IDN-01). |
| FR-32 | Open | Security is called directly from the resolver and the checker (DIP-IDN-01). |
| FR-33 | Partial | The checker takes a clock. `resolvedAt: Date()` and the default `{ Date() }` do not (DIP-IDN-02). |
| FR-34 | Supported | Depends on nothing but Apple frameworks. |
| FR-35 | N/A | Not a provider. |
| FR-36 | Supported | No sample or preview mode. |
| FR-37 | Partial | Typed `IdentityResolutionError`, but one error for three failures and a bare `nil` for 17 conditions (CC-IDN-02, CC-IDN-05, BUG-IDN-01). |
| FR-38 | Partial | Six `try?`, three in `ResponsibleProcess` and two in the checker without a comment, one on `FileManager` (CC-IDN-02). |
| FR-39 | N/A | No tasks or sleeps. |
| FR-40 | Partial | The `audit-token:` prefix is declared in four files (SRP-IDN-04). |
| FR-41 | Partial | `resolveTrustedAuditToken` 48 lines, 3 production lines over 160 characters. |
| FR-42 | Partial | `guestLookupFailed` for a static lookup, `isAlive` for "path available" (CC-IDN-05, LSP-IDN-01). |
| FR-43 | Partial | `300`, `1024`, `16 * 1024` as literals and a duplicate limit (CC-IDN-03). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Header comments cite dates, vendor files and specs (CC-IDN-04). |
| FR-46 | N/A | No user-facing text (the `limitations` strings are diagnostic, SRP-IDN-02). |
| FR-47 | Partial | Unused result fields and test-only path API (ISP-IDN-02). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Open | XCTest, environment-dependent, classification untested, conditional assertions (section 4.7). |

## 7. Proposed fix order for this area

1. **Characterization first** (TST-IDN-02, BUG-IDN-01, BUG-IDN-02, TST-IDN-03). Write the table-driven status test over every
   named `OSStatus` and one unnamed one for validity, kind and outcome against today's code. Pin BUG-IDN-01 and BUG-IDN-02
   with `withKnownIssue`. Replace the conditional assertions with explicit environment tests. Add a test that signs a fixture with a
   self-signed certificate carrying a real team in its OU, to settle SRP-IDN-05 one way or the other.
2. **One classification** (BUG-IDN-02, part of SRP-IDN-01). Move `DynamicSignatureValidity(securityStatus:)` to the only
   mapping, use it from `resolveTrustedAuditToken`, and give an unclassified status its own kind (BUG-IDN-01).
3. **Decode Security's dictionary once** (CC-IDN-01). A typed `SigningInformation` built in one adapter function, used by both
   resolvers.
4. **Introduce the inspector port and collapse the duplicate** (SRP-IDN-01, SRP-IDN-02, SRP-IDN-03, DIP-IDN-01). The live
   adapter holds the Security calls, `resolveTrustedAuditToken` and `CodeSignatureChecker.inspect(auditToken:)` become projections
   of one inspection, and the cache moves to a shared TTL primitive with the injected clock. Pass the signature kind through
   (SRP-IDN-05).
5. **Make the consumers inject it** (DIP-IDN-01, DIP-IDN-02, TST-IDN-01). `ProcessIdentityResolving` and the fake in the
   service, required parameters instead of defaults, remove `setLookupForTesting`, and shrink the live tests to a tagged
   integration set. This step is mostly in the service module.
6. **Typed token and instance ID** (ISP-IDN-01, SRP-IDN-04). `AuditToken` and `ProcessInstanceID` with named factories and
   one codec, with a golden test for the string form.
7. **Responsible attribution outcome** (CC-IDN-02, LSP-IDN-01, CC-IDN-06). Return `notApplicable`, `identified` or
   `unprovable(reason)`, log the reason once, and let the service ask when it cannot prove the responsible app. Add the
   fake and live contract test for `isAlive`.
8. **Remove what nobody reads and tidy** (ISP-IDN-02, CC-IDN-03, CC-IDN-04, CC-IDN-05). Drop unused result fields and the
   path API or give them a consumer, name the limits once, split `IdentityResolutionError`, move the logs and the work log out
   of the package.

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `process-identity/Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift` | `AuditProcessIdentity.resolveTrustedAuditToken` (line 80) | 48 | split planned | Lookup, validation, signing information and classification move into the shared inspector that `CodeSignatureChecker.inspect(auditToken:)` also uses, leaving a short assembly step (SRP-IDN-01, SRP-IDN-02). |
| `process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift` | `CodeSignatureChecker` type (lines 114-385) | 231 | split planned | Below the type threshold, but it holds the Security adapter, the classifier and two caches, which change for different reasons: adapter, classifier and a shared TTL cache by responsibility (SRP-IDN-03). |
| `process-identity/Sources/ProcessIdentityBoundary/CodeSignatureChecker.swift` | file | 305 | one concept | Below the file threshold. The public result types and the checker describe one subject (code signature facts), and the split above removes the cache and the plumbing without a size motive. |
