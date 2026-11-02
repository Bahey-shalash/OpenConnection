# Rule engine: `PolicyCore` and `PolicyCLI`

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 41 findings below, 19 are closed,
> 22 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#core). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `policy-core/Package.swift`, `policy-core/Sources/PolicyCore/` (29 files), `policy-core/Sources/PolicyCLI/main.swift`, `policy-core/InteroperabilitySources/`
(reference HTML and a fetch script, not Swift), `policy-core/Examples/` (2 files), `policy-core/Tests/PolicyCoreTests/` (18 files plus `Fixtures/precedence-selection-cases.json`).
48 Swift files plus `Package.swift`, 8,522 lines (5,482 source, 3,040 tests).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | `PolicyEngine` is the one place that decides a flow, but one 489-line type holds seven reasons to change (validation, lifetime events, applicability, ranking, blocklist resolution, presentation matchers, decision assembly), and the four `.lsrules` and `.lsbackup` mappers each do 7 to 8 stages in one function. |
| O Open/closed | Weak | 14 `default:` branches sit over app-owned types (`DestinationKind`, `Transport`, `LSRulesRemote`, `JSONValue`), the endpoint vocabulary is declared four times and switched at 14 sites in 9 files, and lifetime semantics are written four times. |
| L Liskov substitution | Mixed | Few protocols. The model structs (`Rule`, `Destination`, `Policy`) decode into states the engine later rejects, and `VendorValueLimits` holds tested helpers that the reader never calls. |
| I Interface segregation | Mixed | `DNSBlockMatcher` reaches into `PolicyEngine` internals (`options`, `policy`, `effectiveDestinationNames`, a static matcher) because no narrow matching capability exists. |
| D Dependency inversion | Mixed | `PolicyCore` depends on nothing above it and has no globals, no tasks and no `@unchecked Sendable`, but it reads the wall clock through 4 default arguments, writes files through `FileManager` in the store and the CLI, and the key provider is the only injected port. |
| Clean code | Weak | 431 lines over 160 characters (the longest is 420), 17 functions over 40 lines, English UI text in Core that reaches the alert window, rule IDs hashed from the `Codable` layout of `Rule`, 16 uncommented `try?`, and the package is called `clone`, `OpenConnection`, `Core` and `PolicyCore` in four places. |
| Tests | Mixed | 181 hermetic tests with injected time, hand-written spec fixtures and vendor documentation examples, but all XCTest, no engine-versus-DNS-matcher parity test, no golden for the store envelope or generated rule IDs, and `ParityTests` pins six types under a round name. |

## 1. Summary

- **`PolicyEngine` is several concepts behind one public entry point.** The type is 489 code lines with 9 stored
  properties. It validates policies, indexes them, applies lifetime events, tracks consumed once-rules, matches rules,
  ranks candidates, resolves blocklists, matches presentation rules and assembles the `Decision`. See
  [section 3.1](#31-policyengine-policyengineswift28-590-489-code-lines-9-stored-properties) and [SRP-CORE-01](#srp-core-01-policyengine-holds-seven-reasons-to-change).
- **Precedence is decided once inside the engine, but not once in the module.** Ordinary-rule ranking goes only through
  `possibleOrderings` and `PrecedenceRuleComparator` ([`PolicyEngine.swift:471-485`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L471)).
  `DNSBlockMatcher` makes a second, priority-blind block decision, and one trace shows it blocking a name that the engine
  allows ([BUG-CORE-02](#bug-core-02-dnsblockmatcher-blocks-a-name-the-engine-allows-when-a-higher-priority-allow-any-rule-exists)).
- **A subscription refresh is quadratic.** `RuleImporter.merge` JSON-encodes every rule of the group once per incoming
  rule, and the root subscription updater calls it for every refresh
  ([BUG-CORE-01](#bug-core-01-ruleimportermerge-is-quadratic-in-list-size)).
- **The `.lsrules` exporter turns monitor-only rules into Allow rules.** It never looks at `Rule.presentation` or
  `Rule.bpfTarget` ([BUG-CORE-03](#bug-core-03-lsrulesexporter-writes-hide-notify-and-sound-rules-as-ordinary-allow-rules)).
- **The two LS formats share syntax helpers but copy every mapping table.** Transport and protocol number are converted at 8 sites,
  the remote wire words at 4, destination kind at 4 conversion switches, and the process pattern to text in two near-identical
  20-line functions ([CC-CORE-06](#cc-core-06-the-format-mapping-tables-are-copied-between-the-four-ls-converters)).
  Each format has one reader/writer pair, so the structure per format is right.
- **51 `default:` branches:** 5 are dictionary subscripts, 32 are over raw external values at a decoding boundary, and 14 are over app-owned
  types and would hide a new case ([OCP-CORE-01](#ocp-core-01-14-default-branches-over-app-owned-types-hide-new-cases)).
- **UI text lives in Core.** `Decision.reason` and `limitations` carry English sentences with evidence tags such as "(spec row 21, T4)", and
  the alert window shows the first limitation ([CC-CORE-04](#cc-core-04-english-text-in-core-reaches-the-alert-window)).
- **Time is injected almost everywhere.** `DNSHostnameCache`, the importers and the lifetime events all take `now`.
  Four default arguments `= Date()` remain, including `Flow.timestamp` and `DNSBlockMatcher.decision`
  ([DIP-CORE-01](#dip-core-01-four-date-defaults-let-a-caller-evaluate-lifetimes-on-wall-time)).
- **The package name is wrong for what it holds.** Folder `clone`, manifest `OpenConnection`, product `PolicyCore`, and `Core` in
  `deployment/generate.py`. Eight manifests depend on it by path ([CC-CORE-11](#cc-core-11-one-package-four-names-and-a-stale-readme)).
- **Dead code ships:** `PolicyEngine.apply(_:)` and `nextExpiry` have no production caller (expiry is cleaned up by the app model),
  negative DNS caching has no production reader, and 8 other members are used only by tests ([CC-CORE-09](#cc-core-09-dead-and-test-only-code-ships)).
- **What is good is substantial:** a pure recovered comparator, a bounded DNS parser, a strict JSON reader, a loss-report design,
  an authenticated store that never overwrites unreadable data, and zero global state ([section 5](#5-what-is-good-and-must-be-kept)).

## 2. File inventory

Code lines exclude blanks and comment-only lines.

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Model.swift` | 173 | 24 types: `Direction`, `Transport`, `Action`, `LifetimeKind`, `ProcessIdentity`, `Flow`, `IdentityPattern`, `Destination`, `PortRange`, `Lifetime`, `Rule`, `RuleGroup`, `Policy`, `Decision` and more | Persisted configuration values, engine input and engine output in one file | none | Mixed. One concept (the rule vocabulary) but three audiences (stored config, input, result). `Rule` has 24 stored properties. |
| `PolicyEngine.swift` | 505 | `PolicyError`, `LifetimeEvent`, `PolicyEngine` | Validation, indexing, lifetime events, matching, ranking, blocklists, presentation, decision assembly | `Model`, `Recovered*`, `HostnameNormalizer`, `IPAddress*`, `ExecutableIdentifyingProperty` | Weak. Several concepts. Also holds the module-wide error type. |
| `Configuration.swift` | 75 | `Profile`, `NetworkContext`, `NetworkMatch`, `Configuration` | Profile selection, profile-to-policy projection, configuration validation | `PolicyEngine` | Good. One concept. |
| `EncryptedConfigurationStore.swift` | 70 | `ConfigurationKeyProvider`, `EncryptedConfigurationStore`, envelope types | AEAD envelope, revision check, atomic file write | `CryptoKit`, `FileManager` | Good with one flaw: file system called directly. |
| `DNSBlockMatcher.swift` | 107 | `DNSBlockMatcher`, `DNSBlockDecision` | DNS-level block decision from a policy | `PolicyEngine` internals | Mixed. Second decision site. |
| `DNSHostnameCache.swift` | 232 | `DNSHostnameCache` actor and 9 value types | Query correlation, CNAME walk, positive and negative cache, capacity | `DNSWire`, `IPAddress`, `CryptoKit` | Mixed. One actor, but `observeResponse` interprets and stores. |
| `DNSWire.swift` | 159 | `DNSName`, `DNSMessage`, `DNSWireParser`, `DNSReader` | Bounded DNS packet parser | `Darwin` | Good. One concept. |
| `HostnameNormalizer.swift` | 87 | `HostnameNormalizer`, `Punycode` | ACE hostnames | none | Good. |
| `IPAddress.swift`, `IPAddressSet.swift`, `DestinationValues.swift` | 38, 52, 4 | `IPAddress`, `IPAddressSet` | Address parsing, membership, cardinality | `Darwin` | Good, but see CC-CORE-07 for copies of the same parsing. |
| `ExecutableIdentifyingProperty.swift`, `StablePathKey.swift` | 39, 22 | two enums | Process key syntax and ranks | none | Good. |
| `PrecedenceRuleComparator.swift`, `PrecedenceEndpointComparator.swift` | 57, 69 | comparator enums, `PrecedenceBlocklistGateway` | Pure ordering of recovered fields | none | Good. The pure core of precedence. |
| `LifetimeOptions.swift` | 124 | extensions on `LifetimeKind`, `LifetimeDuration`, `LifetimeOption` | Vendor stored values, preset durations, a UI menu model with English titles | `Model` | Mixed. Storage mapping and a menu model share a file. |
| `VendorValueLimits.swift` | 24 | `VendorValueLimits` | Import limits | `Model` | Mixed. Half of it is unused by production (LSP-CORE-02). |
| `Subscriptions.swift` | 71 | `BlocklistParser`, `RuleImporter`, `RuleImportStrategy` | Plain-list parsing, URL validation, rule ID derivation, rule merge | `PolicyEngine`, `CryptoKit` | Weak. Two concepts, wrong file name, quadratic merge. |
| `StrictJSON.swift` | 222 | `JSONValue`, `StrictJSON` | Strict JSON reader, deterministic writer | `LSRulesError` | Good. One concept. Throws a format-specific error. |
| `LSRulesDocument.swift` | 248 | `LSRulesDocument`, `LSRulesRule`, reports, `LSRulesSyntax` | Typed `.lsrules` document, shared syntax helpers, JSON writer | `Darwin`, `IPAddressSet` | Mixed. Three concepts in one file (document types, syntax parsers, JSON writer). |
| `LSRulesImporter.swift` | 352 | `LSRulesImporter`, `LSRulesParser` | Strict parse, map to rules, merge | `PolicyEngine`, `StrictJSON` | Mixed. Parser and mapper are two types, correctly, in one file. |
| `LSRulesExporter.swift` | 187 | `LSRulesExporter` | Rules to document, short-form folding | `PolicyEngine` | Mixed. BUG-CORE-03 and BUG-CORE-04. |
| `LSRulesCLI.swift` | 127 | `LSRulesCLI` | Argument parsing, file I/O, report text, usage | `FileManager` | Weak. A CLI inside the library. |
| `LSRulesProtocolTable.swift` | 145 | `LSRulesProtocolTable` | `/etc/protocols` names | none | Good. Data. |
| `LSBackup.swift` | 181 | `LSBackup`, findings, report, options, results | Public API and result types of the codec | all `LSBackup*` | Good. One concept. |
| `LSBackupDocument.swift` | 334 | `LSBackupRule` (38 properties), group, profile, trigger, user, document, `OpaqueJSON`, encoders | Typed document and its JSON writer | `StrictJSON` | Mixed. Document and writer together. Mirrors the vendor schema, so the property count is the schema's. |
| `LSBackupReader.swift` | 349 | `LSBackupReader` | Tolerant decode of the document | `StrictJSON`, `LSRulesSyntax` | Good. One concept, long by key count. |
| `LSBackupImporter.swift` | 325 | `LSBackupImporter` | Document to `Configuration` | `PolicyEngine`, `LSRulesImporter` | Weak. `run` and `map` each do 8 stages. |
| `LSBackupExporter.swift` | 211 | `LSBackupExporter` | `Configuration` to document | `PolicyEngine` | Mixed. `convert` is 107 lines and copies `LSRulesExporter`. |
| `PolicyCLI/main.swift` | 24 | none | Synthetic flow evaluator, forwards `lsrules` | `PolicyCore` | Good. Thin. |
| `Package.swift` | 7 | none | Package manifest | none | Low: one line over 160 characters. |

Tests: 18 files, 181 test functions. `ParityTests.swift` (505 code lines, 36 tests) is the largest. See section 4.7.

## 3. Responsibility maps of the major types

### 3.1 `PolicyEngine` ([`PolicyEngine.swift:28-590`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L28), 489 code lines, 9 stored properties)

Stored state: `policy`, `options`, `consumedOnceRules`, `onceDecisions` (mutable) and `addressSets`, `aceValues`,
`additionalLocalNetwork`, `additionalBroadcast`, `disabledEntries` (indexes built once in `init`).

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Policy validation and index building | [`59-152`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L59) | writes the five indexes | `IPAddressSet`, `HostnameNormalizer`, `ExecutableIdentifyingProperty` |
| Lifetime events and removal | [`154-179`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L154) | mutates `policy.rules` | `LifetimeEvent` |
| Once-rule consumption | [`299-301`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L299), [`553`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L553) | `consumedOnceRules`, `onceDecisions` | `lifetimeMatches` |
| Name selection (spec row 12) | [`311-321`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L311) | none | `HostnameNormalizer` |
| Rule applicability (enabled, profile, user, direction, transport, protocol, ports, lifetime, identity, destination) | [`323-346`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L323), [`524-584`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L524) | reads indexes | `ExecutableIdentifyingProperty`, `IPAddress` |
| Candidate ranking | [`359-364`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L359), [`471-522`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L471) | none | `PrecedenceRuleComparator` |
| Blocklist resolution | [`366-380`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L366), [`443-469`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L443) | reads `disabledEntries` | `PrecedenceBlocklistGateway` |
| Failed-trust alternates and unresolved classification | [`386-411`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L386) | none | none |
| Presentation matchers (hide, notify, sound) | [`414-441`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L414) | none | none |
| Decision assembly, mode handling, requirement overlay | [`194-307`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L194) | writes the once state | all of the above |

**Verdict.** Several concepts. One public use case (decide a flow) is the reason the type exists, and `evaluate` is
the only entry that matters. The seven changes that touch it are independent: a new endpoint kind changes validation,
applicability and ranking. A new vendor ordering fact changes only ranking. A new presentation action changes only
presentation. A new lifetime event changes only the event handler. Tests already pin each at a distinct seam through the
public `evaluate`, which is why none of this blocks testing today. It does block reuse: `DNSBlockMatcher` and four importers
build a whole `PolicyEngine` to borrow validation or name lists. **Split:** `PolicyValidator` (returns a compiled policy with the
indexes), `RuleMatcher` (applicability, shared with the DNS matcher), `CandidateRanking` (ranking plus blocklist gateway),
`PresentationMatcher`, `LifetimeLedger` (events and once state) and a thin `PolicyEngine` that assembles the `Decision`.

### 3.2 Where the allow, deny or ask decision is made

| Site | What it decides | Lines | Priority considered | Lifetime check | Tie rule |
|---|---|---|---|---|---|
| `PolicyEngine.evaluate` | Final verdict for a flow | [`194-307`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L194) | yes, through the comparator | `lifetimeMatches` | first in list order |
| `DNSBlockMatcher.decision` | Whether the DNS proxy answers a name itself | [`85-105`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L85) | no | `denyApplies`, `allowInEffect` | earliest position |
| `PolicyEngine.apply` | Which rules a lifetime event removes | [`161-179`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L161) | n/a | its own switch | n/a |
| App `RuleStore.removeExpiredRules` | Which expired rules to delete | `app/.../RuleStore.swift:274` (outside this area) | n/a | its own test | n/a |

Precedence is decided once in the engine and is not decided once in the module.

### 3.3 `DNSHostnameCache.observeResponse` ([`DNSHostnameCache.swift:136-212`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L136), 75 lines)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Match the response to the pending query (scope, resolver, transaction, question, expiry) | [`137-146`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L137) | reads `pending` | `DNSPendingQuery` |
| Decide cacheability by response code | [`147-149`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L147) | removes `pending` | none |
| Walk the CNAME chain, bound it, take the minimum TTL | [`150-168`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L150) | none | `DNSName` |
| Build and store positive attributions | [`169-190`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L169) | writes `positive`, `negative` | `enforceCapacity` |
| Derive and store negative attributions | [`191-211`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L191) | writes `positive`, `negative` | `enforceCapacity` |

**Verdict.** The actor is one concept (a scoped cache with provenance). The method is not: lines 150-168 are a pure function
from a message and a question to a chain and a TTL, and lines 191-194 are another pure function from authorities to a negative TTL.
**Split:** `DNSAnswerInterpreter` (pure, testable without an actor) and the cache keeps matching, storage and eviction.

### 3.4 The `.lsrules` and `.lsbackup` converters

| File | Direction | Format concept | Mapping code | Reporting |
|---|---|---|---|---|
| `LSRulesImporter.swift` (`LSRulesParser`) | bytes to `LSRulesDocument` | strict `.lsrules` syntax | none | `issues`, `findings` |
| `LSRulesImporter.swift` (`LSRulesImporter`) | document to `Rule` | none | remote, protocol, pattern, ports, ID | `LSRulesFinding` |
| `LSRulesExporter.swift` | `Rule` to document | none | the reverse of the above, plus short-form folding | `LSRulesFinding` |
| `LSRulesDocument.swift` | document to JSON | `.lsrules` writer | key order, words | none |
| `LSBackupReader.swift` | bytes to `LSBackupDocument` | tolerant `.lsbackup` syntax | enum spellings (action, direction, priority, protocol) | `LSBackupFinding` |
| `LSBackupImporter.swift` | document to `Configuration` | none | owner, action, endpoint, process, ports, protocol, lifetime, group, profile | `LSBackupFinding` |
| `LSBackupExporter.swift` | `Configuration` to document | none | the reverse of the above | `LSBackupFinding` |
| `LSBackupDocument.swift` | document to JSON | `.lsbackup` writer | key conditions, words | none |

**Verdict.** One concept per format and per direction: right. The mapping step is the same step four times, and the two
formats share about half of it (`LSRulesSyntax`, `LSRulesImporter.pattern`, `LSRulesImporter.addressDestination` are reused by the backup
importer) and copy the other half. See [CC-CORE-06](#cc-core-06-the-format-mapping-tables-are-copied-between-the-four-ls-converters).

## 4. Findings

### 4.1 Single responsibility

#### SRP-CORE-01 `PolicyEngine` holds seven reasons to change
- **Severity:** Medium
- **Rules:** FR-02, FR-03, FR-04, FR-11
- **Where:** [`PolicyEngine.swift:28-590`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L28)
- **Evidence:** the responsibility map in section 3.1. Eight call sites build a full `PolicyEngine` only to validate or to borrow name lists:
  [`LSRulesImporter.swift:91`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L91) (once per rule),
  [`LSRulesImporter.swift:97`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L97),
  [`LSBackupImporter.swift:90`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L90),
  [`LSBackupImporter.swift:352`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L352),
  [`Subscriptions.swift:59`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L59),
  [`Subscriptions.swift:73`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L73),
  [`LSRulesExporter.swift:27`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L27),
  [`Configuration.swift:49`](../../../policy-core/Sources/PolicyCore/Configuration.swift#L49).
- **Why it matters:** this is the one type every decision passes through. A change to ranking, presentation or lifetimes edits the
  same 505-line file as a change to validation, and nothing in the type says which of its 9 properties each concern reads.
- **Fix direction:** extract by responsibility, characterization tests first: `PolicyValidator`, `RuleMatcher`, `CandidateRanking`,
  `PresentationMatcher`, `LifetimeLedger`. `PolicyEngine` keeps `evaluate` as the assembler.

#### SRP-CORE-02 `evaluate` combines, converts, overlays, matches presentation and consumes in 101 lines
- **Severity:** Medium
- **Rules:** FR-03, FR-41
- **Where:** [`PolicyEngine.swift:194-307`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L194)
- **Evidence:** one `do` block with more than 25 local variables. It runs the per-name evaluations, applies the row 12 adoption rule, combines the kinds,
  converts to an action and status (nested `switch` in `switch`), applies the row 21 overlay
  ([`269-280`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L269)), matches presentation, derives the blocklist hit, builds a 20-argument `Decision`
  ([`292-298`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L292)) and then mutates the once state. It is a `mutating` function that both decides and records.
- **Why it matters:** the decision and its side effect cannot be tested apart. A tied once-rule, a contradictory name set and an unsatisfied
  requirement all pass through the same local variables.
- **Fix direction:** stages with names: `combine(evaluations) -> Verdict`, `applyRequirementOverlay`, `makeDecision`. Return the consumption as part
  of the result and let the caller commit it.

#### SRP-CORE-03 `PolicyEngine.init` validates a policy and builds the indexes in 79 lines
- **Severity:** Medium
- **Rules:** FR-03, FR-23, FR-41
- **Where:** [`PolicyEngine.swift:59-137`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L59)
- **Evidence:** four loops mix rule-shape checks (ports, destination kinds, patterns, lifetimes), blocklist entry restrictions, disabled-entry parsing and address-set
  parsing, while also filling `addressSets` and `aceValues`. Validation is only reachable by building an engine (SRP-CORE-01).
- **Why it matters:** the same rules are not enforced when a `Policy` is decoded, so `Rule`, `Destination` and `Policy` can hold states the engine rejects (LSP-CORE-01).
- **Fix direction:** `PolicyValidator.validate(_:options:) throws -> CompiledPolicy`. The engine takes a `CompiledPolicy`. Importers call the validator.

#### SRP-CORE-04 `Rule` is three kinds of rule and a review flag in one 24-property struct
- **Severity:** Medium
- **Rules:** FR-02, FR-05, FR-13
- **Where:** [`Model.swift:108-146`](../../../policy-core/Sources/PolicyCore/Model.swift#L108)
- **Evidence:** the role is encoded by optionals and flags. `presentation == nil` means a filter rule, `bpfTarget == true` means a separate path, three legacy
  `Bool`s (`hideFromMonitor`, `notify`, `playSound`) act as extra rules, and `isApproved` is a review flag that the matcher never reads. The engine tests these
  at [`203`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L203), [`416-429`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L416), both exporters and the DNS matcher.
  `Decision` has 19 stored properties, 12 of them optional.
- **Why it matters:** each new reader of `Rule` has to remember the role tests. [BUG-CORE-03](#bug-core-03-lsrulesexporter-writes-hide-notify-and-sound-rules-as-ordinary-allow-rules) is a reader that forgot one.
- **Fix direction:** a `RuleRole` enum (`filter(Action)`, `presentation(PresentationKind, NotificationCondition)`, `bpf`) with a decoding shim for the stored format
  (a persisted-format change, so goldens first, FR-23).

#### SRP-CORE-05 The importers' `run` and `map` each do 7 to 8 named stages in one function
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** [`LSBackupImporter.swift:13-118`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L13) (95 lines), [`LSBackupImporter.swift:176-340`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L176) (147 lines),
  [`LSBackupExporter.swift:13-89`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L13) (74), [`LSBackupExporter.swift:120-240`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L120) (107),
  [`LSRulesExporter.swift:110-191`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L110) (77)
- **Evidence:** `map` has the comment sections `Owner`, `Action`, `Endpoint`, `Processes`, `Ports and protocol`, `Lifetime`, `Group and profile` and `Fields the clone does not keep`.
  Each section either assigns to `rule` or returns `skip(...)`. `run` has `Profiles and networks`, `Policy-level state`, `Rules`, the blocklist downgrade and the disabled-entry spread.
- **Why it matters:** a stage cannot be tested without a whole document. The endpoint and protocol stages are the same stages as in the `.lsrules` importer and exporter (CC-CORE-06).
- **Fix direction:** one function per commented stage, each returning a value or a typed skip reason. Share the stages between the two formats where they are identical.

#### SRP-CORE-06 `LSRulesCLI` is a command-line program inside the rule library
- **Severity:** Medium
- **Rules:** FR-10, FR-32, FR-03
- **Where:** [`LSRulesCLI.swift:1-144`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L1), [`main.swift:8-16`](../../../policy-core/Sources/PolicyCLI/main.swift#L8)
- **Evidence:** usage text, option parsing, `FileManager.default.contents` ([`124`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L124)), atomic writes, report formatting and exit codes are in `PolicyCore`.
  `PolicyCLI` only forwards. `execute` is 53 lines with three command bodies.
- **Why it matters:** every consumer of `PolicyCore` (app, daemon, service, platform, resolver) links a CLI and its usage text. The CLI is tested through the library, which is the only reason given for the placement.
- **Fix direction:** move it to the `PolicyCLI` target and test that target. Keep `LSRulesImporter` and `LSRulesExporter` in Core.

#### SRP-CORE-07 Three files hold several concepts under a name that fits one
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`Subscriptions.swift`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift) (`BlocklistParser` and `RuleImporter`), [`Model.swift`](../../../policy-core/Sources/PolicyCore/Model.swift) (24 types),
  [`LifetimeOptions.swift`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift) (storage mapping, preset durations and a menu model),
  [`PolicyEngine.swift:3-23`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L3) (the module-wide `PolicyError` and `LifetimeEvent`)
- **Evidence:** `RuleImporter` has nothing to do with subscriptions. `PolicyError` is thrown by 13 of the 29 files.
- **Why it matters:** a reader looking for the merge strategy opens `Subscriptions.swift`, which is where BUG-CORE-01 hides.
- **Fix direction:** `BlocklistParser.swift`, `RuleMerge.swift`, `PolicyError.swift`, `LifetimeStorage.swift` and a `LifetimeMenu` (see CC-CORE-04).

#### SRP-CORE-08 `DNSHostnameCache.observeResponse` interprets a DNS answer and stores it in one actor method
- **Severity:** Medium
- **Rules:** FR-03, FR-41
- **Where:** [`DNSHostnameCache.swift:136-212`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L136)
- **Evidence:** section 3.3. The CNAME walk ([`150-168`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L150)) needs no cache state. The magic numbers `16` and `17` encode the chain bound in two places.
- **Why it matters:** the CNAME rules (loop, ambiguity, depth, minimum TTL) are the security-relevant part and today they are only testable by building packets and feeding an actor.
- **Fix direction:** `DNSAnswerInterpreter` as a pure function over `DNSMessage` and `DNSQuestion`. The cache owns matching, storage, expiry and capacity.

### 4.2 Open/closed

#### OCP-CORE-01 14 `default:` branches over app-owned types hide new cases
- **Severity:** Medium
- **Rules:** FR-13
- **Where:** `PolicyEngine.swift` [`85`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L85), [`151`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L151), [`288`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L288), [`448`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L448), [`459`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L459),
  `LSBackupExporter.swift` [`210`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L210), `LSRulesExporter.swift` [`81`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L81), [`169`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L169),
  and six over `JSONValue` ([`LSBackupImporter.swift:152`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L152), [`371`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L371), [`LSBackupReader.swift:82`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L82), [`299`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L299), [`348`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L348), [`LSRulesImporter.swift:241`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L241)).
- **Evidence:** the 51 `default:` hits split as 5 dictionary subscripts (`[key, default: []]`), 32 over raw strings, integers, bytes or scalars at a decoding boundary, and 14 over app types.
  The worst two:
  ```
  PolicyEngine.swift:85       default: break      // switch destination.kind in init: a new kind passes validation unchecked
  LSRulesExporter.swift:169   default: break      // switch (rule.transport, rule.protocolNumber): a new transport is written with no protocol
  ```
  `blocklistTag` ([`458-460`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L458)) turns `DestinationKind` into a `UInt8` and the two later switches over the tag use `default:` again.
- **Why it matters:** adding a destination kind or a transport compiles cleanly and then validates nothing or exports a wider rule. The matching functions `destinationMatches` and `projection` are exhaustive, so the compiler would force those two but not these.
- **Fix direction:** list every case in the 8 enum switches (or add the missing methods to the enum). Replace the numeric tag with an enum (`BlocklistEntryKind`). Leave the 32 boundary defaults, and map unknown raw values once at the reader into an explicit `unknown(raw)` case where the value is kept.

#### OCP-CORE-02 The endpoint vocabulary is declared four times and switched at 14 sites in 9 files
- **Severity:** Medium
- **Rules:** FR-14
- **Where:** `DestinationKind` ([`Model.swift:7`](../../../policy-core/Sources/PolicyCore/Model.swift#L7)), `LSRulesRemote` ([`LSRulesDocument.swift:91`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L91)), `LSBackupRemote` ([`LSBackupDocument.swift:44`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L44)), and the recovered raw kinds ([`PolicyEngine.swift:490-502`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L490)).
- **Evidence:** switches over the endpoint: `PolicyEngine` `init`, `destinationMatches`, `projection`, `blocklistTag`, `LSRulesImporter.ordinaryRule`, `LSRulesParser.remote`, `LSRulesRule.jsonValue`, `LSRulesExporter.convert`, `LSBackupReader.remote`, `LSBackupRule.encode`,
  `LSBackupImporter.map`, `LSBackupExporter.convert`, `DNSBlockMatcher.init` and the `evaluate` hit kind.
- **Why it matters:** the next endpoint kind (for example the list endpoint that `LSBackupRemote.list` keeps opaque) is a 14-place edit.
- **Fix direction:** one table per vocabulary entry (case, `.lsrules` word, `.lsbackup` word, recovered raw kind and rank), derived lists everywhere else (see CC-CORE-06).

#### OCP-CORE-03 Lifetime semantics are written four times and the token-bound list five times
- **Severity:** Medium
- **Rules:** FR-04, FR-14
- **Where:** `lifetimeMatches` ([`PolicyEngine.swift:549-559`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L549)), `apply` ([`161-179`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L161)), `DNSBlockMatcher.denyApplies` ([`118-132`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L118)), `allowInEffect` ([`135-144`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L135)).
- **Evidence:** the four are exhaustive switches over `LifetimeKind` (good) with three different rules for a missing token (`false`, `false`, `true` for allows). The literal list `[.untilProcessExit, .untilLogout, .untilRestart, .untilLogin]` appears at
  [`PolicyEngine.swift:98`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L98), [`169`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L169), `policy-service/.../ConfigurationService.swift:397` and `app/.../RuleEditorView.swift:124`, although `LifetimeKind.requiresToken` ([`LifetimeOptions.swift:55`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift#L55)) exists for exactly this.
- **Why it matters:** a new lifetime kind compiles in the four switches but not in the list sites, and the `untilLogin` rule (never offered, kept for imported data) is the one most likely to be forgotten.
- **Fix direction:** one `LifetimeRule` value (`isLive(at:process:session:boot:)`, `removedBy(event)`, `needsToken`) used by the engine, the DNS matcher, the service and the editor.

### 4.3 Liskov substitution

#### LSP-CORE-01 The model structs decode into states the engine later rejects
- **Severity:** Medium
- **Rules:** FR-22, FR-23
- **Where:** [`Model.swift:90-96`](../../../policy-core/Sources/PolicyCore/Model.swift#L90), [`Model.swift:108-146`](../../../policy-core/Sources/PolicyCore/Model.swift#L108), [`Model.swift:169-185`](../../../policy-core/Sources/PolicyCore/Model.swift#L169), [`EncryptedConfigurationStore.swift:52-53`](../../../policy-core/Sources/PolicyCore/EncryptedConfigurationStore.swift#L52)
- **Evidence:** `Destination` has `value` and `values`, both optional and both settable, and the engine rejects both-set and neither-set only in `init` ([`PolicyEngine.swift:83`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L83)).
  `Rule.priority: Int?` and `Policy.filterEnabled: Bool?` use `nil` for a default value. `Rule`, `Policy` and `Destination` use synthesized `Codable`, and `Configuration.validate()` is a separate call that only the store's `load` and `save` make.
- **Why it matters:** any other decoder of `Policy` (the CLI reads policy JSON with a plain `JSONDecoder`, [`LSRulesCLI.swift:128-133`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L128)) can hold an invalid policy until something builds an engine.
- **Fix direction:** a validating `init(from:)` or a `ValidatedPolicy` wrapper produced by `PolicyValidator` (SRP-CORE-03), and typed destination payloads (`.domains([String])`) instead of `value` plus `values`.

#### LSP-CORE-02 `VendorValueLimits` holds helpers that tests exercise and production never calls
- **Severity:** Medium
- **Rules:** FR-04, FR-47, FR-49
- **Where:** [`VendorValueLimits.swift:9-26`](../../../policy-core/Sources/PolicyCore/VendorValueLimits.swift#L9), [`LSBackupReader.swift:270-286`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L270), [`ParityTests.swift:507-516`](../../../policy-core/Tests/PolicyCoreTests/ParityTests.swift#L507)
- **Evidence:** `VendorValueLimits.direction(vendorValue:)`, `protocolNumber(vendorValue:)`, `isVendorInternalPriority` and `userFacingPriorityRange` have no production caller. The reader re-implements
  direction (`0 incoming, 1 outgoing, 2 both`) and priority (`0...4`) in its own switches. `testRows5And16And17ImportLimits` tests the unused copy.
- **Why it matters:** the test passes while the production decoder could drift from it.
- **Fix direction:** call `VendorValueLimits` from the reader (or delete the helpers) and have the test go through `LSBackup.decode`.

### 4.4 Interface segregation

#### ISP-CORE-01 `DNSBlockMatcher` reaches into the internals of `PolicyEngine`
- **Severity:** Medium
- **Rules:** FR-04, FR-26
- **Where:** [`DNSBlockMatcher.swift:51-59`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L51), [`121`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L121), [`PolicyEngine.swift:461-462`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L461), [`PolicyEngine.swift:527-535`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L527)
- **Evidence:** the matcher reads `engine.options.trailingDot`, `engine.policy`, calls the internal `effectiveDestinationNames`, and the static `PolicyEngine.patternMatches`. The comments call these "shared with `DNSBlockMatcher`".
  The enabled-group, enabled-rule, presentation and bpf filters are copied from `evaluate` ([`57-58`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L57) against [`323-330`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L323)).
- **Why it matters:** a change to the engine's enabled test or name rule reaches the DNS proxy only if someone remembers the second copy.
- **Fix direction:** `RuleMatcher` (SRP-CORE-01) owns "is this rule enabled for this flow" and "which names does this rule match", and both types take it.

#### ISP-CORE-02 Public surface exists for tests and tools
- **Severity:** Low
- **Rules:** FR-28
- **Where:** `LSBackupKeys` ("for tests and tools", [`LSBackupDocument.swift:204`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L204)), `HostnameNormalizer.profile`, `LSRulesCLI`, `PrecedenceBlocklistGateway.upperExemplar`, `VendorValueLimits` helpers.
- **Evidence:** 8 public members with no production consumer outside the module (section CC-CORE-09). Tests use `@testable import`, so `public` is not needed for them.
- **Why it matters:** public API is a promise to 8 dependent packages.
- **Fix direction:** `internal` (or `package`) for these and delete what has no user.

### 4.5 Dependency inversion

#### DIP-CORE-01 Four `Date()` defaults let a caller evaluate lifetimes on wall time
- **Severity:** Medium
- **Rules:** FR-33
- **Where:** [`Model.swift:75`](../../../policy-core/Sources/PolicyCore/Model.swift#L75) (`Flow.init(... timestamp: Date = Date())`), [`DNSBlockMatcher.swift:85`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L85), [`LSBackup.swift:140`](../../../policy-core/Sources/PolicyCore/LSBackup.swift#L140), [`LSBackup.swift:155`](../../../policy-core/Sources/PolicyCore/LSBackup.swift#L155)
- **Evidence:** the engine reads `flow.timestamp` for `untilDate` rules ([`554`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L554)). A flow built without `timestamp:` silently uses the current time. `DNSBlockMatcher.decision(now:)` does the same for DNS queries.
  Everything else takes the time as a parameter: `DNSHostnameCache` (`at now`), `LifetimeEvent.timeAdvanced`, `LifetimeOption.lifetime(now:)`.
- **Why it matters:** the firewall's expiry behaviour depends on a default that tests override and production might not.
- **Fix direction:** remove the defaults. The service and the app already hold a clock.

#### DIP-CORE-02 Core writes files and calls the file system directly
- **Severity:** Medium
- **Rules:** FR-32, FR-20
- **Where:** [`EncryptedConfigurationStore.swift:39-43`](../../../policy-core/Sources/PolicyCore/EncryptedConfigurationStore.swift#L39), [`77-78`](../../../policy-core/Sources/PolicyCore/EncryptedConfigurationStore.swift#L77), [`LSRulesCLI.swift:124-142`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L124)
- **Evidence:** `FileManager.default` at 4 sites in `PolicyCore`: 3 in the store and 1 in `LSRulesCLI`. The key is an injected port (`ConfigurationKeyProvider`), the file is not.
- **Why it matters:** the store's failure paths (permission errors, a full disk, a swapped file) can only be tested against a real temporary directory, which `ConfigurationTests` does.
- **Fix direction:** a small `ConfigurationFile` port (`read`, `writeAtomically(permissions:)`) owned by the store, adapter in the daemon. The store keeps the envelope and revision logic.

### 4.6 Clean code

#### CC-CORE-01 431 lines over 160 characters
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** 256 in `Sources` and 174 in `Tests`, 1 in `Package.swift`. Per file: `LSBackupImporter.swift` 45, `LSBackupReader.swift` 30, `LSBackupExporter.swift` 28, `PolicyEngine.swift` 24, `LSRulesImporter.swift` 20, `DNSHostnameCache.swift` 18, `LSRulesDocument.swift` 16, `LSRulesExporter.swift` 15, `LSRulesCLI.swift` 12.
- **Evidence:** the worst: [`PolicyEngine.swift:506`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L506) (420 characters, the 15-field `PrecedenceRuleFields` construction), [`LSRulesImporter.swift:389`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L389) (326),
  [`Subscriptions.swift:31`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L31) (319), [`LSRulesExporter.swift:39`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L39) (311), [`LSRulesDocument.swift:125`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L125) (304), [`PolicyEngine.swift:305`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L305) (300).
  In tests: [`LSRulesValidationTests.swift:79`](../../../policy-core/Tests/PolicyCoreTests/LSRulesValidationTests.swift#L79) (474).
- **Why it matters:** the density hides logic. Line 506 builds the whole ranking input in one expression with three nested ternaries.
- **Fix direction:** wrap and name. `projection` should build its fields with named locals. Do this as the last step of each type's extraction, not as a separate sweep.

#### CC-CORE-02 17 functions over 40 lines, 5 over 90
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** see the appendix. `LSBackupImporter.map` 147, `LSBackupExporter.convert` 107, `PolicyEngine.evaluate` 101, `LSBackupImporter.run` 95, `LSBackupReader.rule` 94.
- **Evidence:** parameters over 6: `Flow.init` has 10 ([`Model.swift:75`](../../../policy-core/Sources/PolicyCore/Model.swift#L75)), `RuleGroup.init` 8, `LSBackupExportOptions.init` 7, `DNSBlockMatcher.decision` 7.
  Nesting: `possibleOrderings` has four nested `for` loops and an `if` ([`PolicyEngine.swift:477-483`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L477)).
- **Why it matters:** see SRP-CORE-02 and SRP-CORE-05.
- **Fix direction:** per the appendix verdicts. `possibleOrderings` becomes a product of rank candidates built once, not four loops.

#### CC-CORE-03 The engine scans and copies the whole rule list for every flow
- **Severity:** Medium
- **Rules:** FR-41 (performance), FR-04
- **Where:** [`PolicyEngine.swift:200-203`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L200), [`349-351`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L349), [`418-429`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L418), [`359-364`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L359)
- **Evidence:** per `evaluate`: a dictionary of groups is rebuilt, `policy.rules.filter` copies every `Rule` (a 24-field struct), `evaluateFilter` filters again once per name, `presentationMatches` walks the full list again, and the winner selection is
  pairwise over the ordinary candidates (`ordinary.filter { ... ordinary.contains ... }`, quadratic in the number of candidates). `DNSBlockMatcher` already indexes by name suffix and answers in a few hash probes. The README says the high-volume cost is "unverified".
- **Why it matters:** a subscription blocklist is hundreds of thousands of `Rule`s in one group. Each flow pays three linear passes with allocation.
- **Fix direction:** index in `CompiledPolicy` (SRP-CORE-03): by destination kind and name suffix for host and domain rules, a presentation list built once, groups kept in the compiled value. Add a benchmark test with a 300,000-rule blocklist before changing behaviour.

#### CC-CORE-04 English text in Core reaches the alert window
- **Severity:** Medium
- **Rules:** FR-10, FR-46
- **Where:** `Decision.reason` ([`Model.swift:218`](../../../policy-core/Sources/PolicyCore/Model.swift#L218)) set at [`PolicyEngine.swift:198`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L198), [`236`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L236), [`241`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L241), [`253`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L253), [`259`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L259), [`266`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L266), [`305`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L305),
  `Decision.limitations` ([`262`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L262), [`276-279`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L276), [`404-408`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L404)),
  `LifetimeOption.title` ([`LifetimeOptions.swift:92-110`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift#L92)), about 80 `LSBackupFinding` messages, the `LSRulesIssue` messages, `LSRulesCLI.usage`.
- **Evidence:** `app/.../AlertViews.swift:44` appends `request.limitations.first` to the unresolved-evidence warning in the alert, and `PolicyCoordinator.swift:373` and `:428` concatenate `decision.reason` into persisted reasons.
  One limitation reads "...(spec row 21, T4)" ([`PolicyEngine.swift:276`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L276)): an internal evidence tag, shown to the user.
  The app keeps its own localized lifetime titles (`AppSettings.swift:17`) so `LifetimeOption.title` has no production reader.
- **Why it matters:** the user sees untranslated engineering notes in a security prompt, and no string can change without touching Core. Tests assert on the text (section 4.7).
- **Fix direction:** `DecisionReason` and `DecisionLimitation` enums with associated values. The app owns one presentation table with a test that every case has an entry. Findings keep a typed code and the CLI formats them.

#### CC-CORE-05 Rule IDs are hashed from the `Codable` layout of `Rule`
- **Severity:** Medium
- **Rules:** FR-23, FR-40
- **Where:** [`LSRulesImporter.swift:142-149`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L142), [`LSBackupImporter.swift:161-168`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L161), [`Subscriptions.swift:35-41`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L35), [`Subscriptions.swift:76-81`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L76)
- **Evidence:** `lsrules-` and `lsbackup-` IDs are `SHA256(JSONEncoder(rule with id cleared))` cut to 16 bytes. `subscription-` IDs hash `groupID\0domain` in full. Three prefixes, two truncations, three copies of the hex formatting.
  `ruleID(for:)` sets no `dateEncodingStrategy`, `derivedID` sets `.iso8601`, `equivalenceKey` sets `.iso8601`. Tests check only `hasPrefix("lsbackup-")` ([`LSBackupTests.swift:105`](../../../policy-core/Tests/PolicyCoreTests/LSBackupTests.swift#L105)).
- **Why it matters:** renaming a `Rule` property, adding a field that is non-nil by default, or reordering keys changes every imported rule ID. The subscription updater and the app then see all rules as new and drop per-rule metadata keyed by ID (app `ruleMetadata`).
- **Fix direction:** hash an explicit, versioned canonical form built from the rule's fields in one `RuleIdentity` type. Add golden tests with fixed expected IDs for all three schemes before touching `Rule`.

#### CC-CORE-06 The format mapping tables are copied between the four LS converters
- **Severity:** Medium
- **Rules:** FR-04, FR-14, FR-23
- **Where:** transport and protocol number: [`PolicyEngine.swift:151`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L151), [`505`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L505), [`539`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L539), [`LSBackupImporter.swift:285-290`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L285), [`LSRulesImporter.swift:190-195`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L190),
  [`LSBackupExporter.swift:203-211`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L203), [`LSRulesExporter.swift:164-170`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L164), [`LSRulesProtocolTable.swift:146`](../../../policy-core/Sources/PolicyCore/LSRulesProtocolTable.swift#L146) and [`LSBackupDocument.swift:321`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L321).
- **Evidence:** 8 sites for transport and protocol. The remote words (`"local-net"`, `"multicast"`, `"broadcast"`, `"bonjour"`, `"bpf"`) are written out at [`LSBackupDocument.swift:278`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L278), [`LSBackupReader.swift:372`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L372), [`LSRulesDocument.swift:300`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L300) and [`LSRulesImporter.swift:361`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L361).
  The process pattern to text conversion is the same 20 lines twice: `LSBackupExporter.processString` ([`97-118`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L97)) and `LSRulesExporter.pattern` ([`196-216`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L196)), differing in one message and one final validator.
  Direction is converted at [`LSBackupReader.swift:270-281`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L270), [`LSBackupImporter.swift:248`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L248), [`LSBackupExporter.swift:190`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L190) and in `VendorValueLimits`.
- **Why it matters:** a fix to one format (a new protocol name, a pattern edge case) does not reach the other. The exporter copy is exactly the kind of code that diverges quietly.
- **Fix direction:** one `WireVocabulary` (enum-backed word tables, transport and protocol number conversion) and one `ProcessPatternSyntax` (pattern to text and back) used by all four converters and the two JSON writers. Add a golden round-trip across both formats first.

#### CC-CORE-07 Small primitives exist in several copies
- **Severity:** Low
- **Rules:** FR-04
- **Where:** CIDR parsing: [`PolicyEngine.swift:79`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L79), [`494`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L494), [`IPAddress.swift:17-25`](../../../policy-core/Sources/PolicyCore/IPAddress.swift#L17), [`IPAddressSet.swift:13-18`](../../../policy-core/Sources/PolicyCore/IPAddressSet.swift#L13), [`LSRulesDocument.swift:202-207`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L202).
- **Evidence:** also `addressString` in [`DNSWire.swift:95-102`](../../../policy-core/Sources/PolicyCore/DNSWire.swift#L95) (throws) and [`LSRulesDocument.swift:181-186`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L181) (returns `""` on failure), port-range merging in [`LSRulesDocument.swift:239-246`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L239) and `portCardinality` ([`PolicyEngine.swift:510-522`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L510)),
  the network-matcher validity test in [`Configuration.swift:53-55`](../../../policy-core/Sources/PolicyCore/Configuration.swift#L53) and [`LSBackupImporter.swift:50`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L50), and two definitions of a valid hostname:
  `HostnameNormalizer` accepts `_` ([`HostnameNormalizer.swift:57-58`](../../../policy-core/Sources/PolicyCore/HostnameNormalizer.swift#L57)) and `DNSName.canonicalHostname` rejects it ([`DNSWire.swift:17-18`](../../../policy-core/Sources/PolicyCore/DNSWire.swift#L17)) (see BUG-CORE-07).
  There are also two port types, `PortRange` and `LSRulesPortRange`.
- **Why it matters:** each copy is correct today. They are the shape of a future mismatch, and one of them already is (the underscore case).
- **Fix direction:** `IPAddress` owns `init(cidr:)`, `text` and `intervals`. `PortRange` owns `merged`. One `HostnameSyntax` states the accepted alphabet once.

#### CC-CORE-08 16 uncommented `try?` and a stringly typed error
- **Severity:** Medium
- **Rules:** FR-37, FR-38
- **Where:** the 16 sites: [`LSBackupExporter.swift:183`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L183), `LSBackupImporter.swift` [`90`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L90), [`166`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L166), [`237`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L237), [`240`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L240),
  [`LSBackupReader.swift:297`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L297), `LSRulesExporter.swift` [`57`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L57), [`143`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L143), `LSRulesImporter.swift` [`146`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L146), [`374`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L374),
  [`LSRulesCLI.swift:130`](../../../policy-core/Sources/PolicyCore/LSRulesCLI.swift#L130), `PolicyEngine.swift` [`73`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L73), [`127`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L127), [`389`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L389), [`390`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L390).
- **Evidence:** none has a same-line reason. Three matter. Lines 389 and 390 turn a ranking error into "does not outrank", so a failure silently changes which alternates are listed. Lines 146 and 166 use `?? Data()`, so a failed encode would give every rule the same ID (BUG-CORE-06).
  Line 73 and 127 replace the address-set error with a generic message. There are 72 `PolicyError.invalid("...")` throws with no typed cases, so no caller can tell a duplicate ID from a bad port without reading the text.
  `StrictJSON.parse` throws `LSRulesError.syntax`, so a general parser depends on one format's error ([`StrictJSON.swift:33`](../../../policy-core/Sources/PolicyCore/StrictJSON.swift#L33)).
- **Why it matters:** validation errors are shown to the user in the app (`RuleStore.importRules` wraps `String(describing: error)`).
- **Fix direction:** `PolicyValidationError` with cases and associated values, `throws(PolicyValidationError)` on the validator, `JSONSyntaxError` for the JSON reader, and a one-line reason on every remaining `try?`.

#### CC-CORE-09 Dead and test-only code ships
- **Severity:** Low
- **Rules:** FR-47
- **Where:** `PolicyEngine.apply(_:)`, `LifetimeEvent` and `nextExpiry` ([`PolicyEngine.swift:8-23`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L8), [`157-179`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L157)), `PolicyEngine.normalizedHostname` and `validHostname` ([`586-589`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L586)), `IPAddress.isLimitedBroadcast` ([`IPAddress.swift:27`](../../../policy-core/Sources/PolicyCore/IPAddress.swift#L27)),
  `HostnameNormalizer.profile` ([`17`](../../../policy-core/Sources/PolicyCore/HostnameNormalizer.swift#L17)), `LifetimeOption.title` and `createsStoredRule`, `LSBackupKeys.backupOnlyRule` ([`217`](../../../policy-core/Sources/PolicyCore/LSBackupDocument.swift#L217)), `VendorValueLimits` helpers (LSP-CORE-02), `DNSHostnameCache.negativeResult` and the negative cache,
  `LSBackupReader.skippedRules` ([`157`](../../../policy-core/Sources/PolicyCore/LSBackupReader.swift#L157), counted and never read), unused parameters `groups` in `effectiveNames` ([`464`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L464)) and `key` in `canonicalNames` ([`136`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L136)).
- **Evidence:** `grep` over production sources of the other 13 packages finds no caller. In the app, expired rules are removed by `AppModel.swift:186` every 30 ticks through `RuleStore.removeExpiredRules`, and no production code calls `engine.apply`.
  The negative cache (about 40 lines in `observeResponse` plus `enforceCapacity` branches) is written by the service path and read by nothing.
- **Why it matters:** `apply` models the daemon's cleanup that the product does not do. Rules bound to a process, session or boot stay in the configuration after they stop matching unless the app is running to remove expired ones.
- **Fix direction:** delete what has no user. Decide the owner of lifetime removal (the daemon, through `LifetimeLedger`, SRP-CORE-01) and then keep or delete `apply`.

#### CC-CORE-10 Comments carry history and point at a document outside the repository
- **Severity:** Low
- **Rules:** FR-45
- **Where:** 63 comments cite "row N" or "rows N" of `private research notes`, which lives in `private research notes/` and not in this repository. 8 more carry dates or run labels ("27 October 2026", "T1c", "T4"), for example [`PolicyEngine.swift:269`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L269), [`LifetimeOptions.swift:10`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift#L10). 11 files carry "Original code." or "original implementation".
- **Evidence:** the file headers of `LSBackup*.swift` and `ExecutableIdentifyingProperty.swift` define behaviour only by reference to spec sections.
- **Why it matters:** a reader of this repository cannot resolve a row number, and the rule the comment should state in the present tense is missing.
- **Fix direction:** replace "row N" with the rule in a sentence, keep evidence in commit messages and in the name of the test that pins it.

#### CC-CORE-11 One package, four names, and a stale README
- **Severity:** Medium
- **Rules:** FR-42
- **Where:** [`Package.swift:5`](../../../policy-core/Package.swift#L5) (`name: "OpenConnection"`), the folder `clone/`, the library `PolicyCore`, the tool `connection-policy`, and `deployment/generate.py:49` (`('Core','clone')`). `policy-core/README.md` (290 lines) and `policy-core/WORKLOG.md`.
- **Evidence:** eight manifests (`app`, `cli`, `daemon`, `platform`, `platform-es`, `resolver`, `service`, `subscriptions`) depend on `../clone` and name the package `"clone"` 16 times, because SwiftPM takes the identity from the folder. The manifest name `OpenConnection` is the product name and says nothing about a rule library.
  The word "clone" appears 92 times in the Core sources ("clone-only", "the clone's"). The repository has two command-line tools: `connection-policy` here and `openconnection` in `cli/`. The README opens with "does not block connections ... not observe live traffic yet", which describes an earlier milestone.
  `Rule.notify` (a `Bool`) and `PresentationKind.notify` mean different things. `Rule.enabled`, `Policy.filterEnabled`, `Rule.priority` use `nil` for the default.
- **Why it matters:** the first thing a new reader meets is a folder called `clone` that is the most important package. The README sends them to the wrong mental model.
- **Fix direction:** rename the folder and the manifest to `PolicyCore` (one edit in 8 manifests and `generate.py`), give the CLI a role name (`policy-lab`) or fold it into `cli/`, and rewrite the README as a current description with the evidence log moved out. Do it last, once other findings have settled.

### 4.7 Tests

#### TST-CORE-01 No test compares `DNSBlockMatcher` with `PolicyEngine`
- **Severity:** High
- **Rules:** FR-04, FR-49
- **Where:** [`DNSBlockMatcherTests.swift`](../../../policy-core/Tests/PolicyCoreTests/DNSBlockMatcherTests.swift) (19 tests, none builds an engine)
- **Evidence:** `grep -n "PolicyEngine\|evaluate(" DNSBlockMatcherTests.swift` finds nothing. BUG-CORE-02 passes every existing test.
- **Why it matters:** the DNS proxy blocks names on its own reading of the policy. The only protection against it blocking something the engine allows is a parity test over generated policies.
- **Fix direction:** a table-driven parity test: for each policy and name, `DNSBlockMatcher` blocking implies the engine denies every flow to that name for the same process, unless the table lists a documented exception.

#### TST-CORE-02 Persisted formats have no goldens
- **Severity:** Medium
- **Rules:** FR-23, FR-49
- **Where:** [`ConfigurationTests.swift`](../../../policy-core/Tests/PolicyCoreTests/ConfigurationTests.swift), [`LSBackupTests.swift:105`](../../../policy-core/Tests/PolicyCoreTests/LSBackupTests.swift#L105), [`PolicyEngineTests.swift:121-125`](../../../policy-core/Tests/PolicyCoreTests/PolicyEngineTests.swift#L121)
- **Evidence:** the store envelope (`format`, `version 1`, key ID, revision, AES-GCM with authenticated metadata) is round-tripped but no fixed ciphertext from a released version is loaded. Rule IDs are checked by prefix only. The `Policy` JSON is round-tripped once and `Examples/demo.json` is used by no test.
  `Examples/everything.lsrules` is a second copy of `LSRulesRoundTripTests.everything`.
  The `.lsbackup` side is stronger: a hand-written backup that does not come from the codec ([`LSBackupTests.swift:7-77`](../../../policy-core/Tests/PolicyCoreTests/LSBackupTests.swift#L7)) and a writer-format test.
  The `.lsrules` side imports the vendor documentation's own examples ([`LSRulesImportTests.swift:60`](../../../policy-core/Tests/PolicyCoreTests/LSRulesImportTests.swift#L60)).
- **Why it matters:** the first change to `Rule` or the envelope breaks every user's stored configuration or every imported ID, and nothing fails.
- **Fix direction:** check in a version-1 encrypted file and a `Policy` JSON, assert they load, and assert three fixed expected rule IDs.

#### TST-CORE-03 Tests are named after rounds and rows, and one file pins six types
- **Severity:** Low
- **Rules:** FR-11, FR-49
- **Where:** [`ParityTests.swift`](../../../policy-core/Tests/PolicyCoreTests/ParityTests.swift) (505 code lines, 36 tests named `testRow12...`), `LSRulesInteropTests.swift` (4 classes), `LSRulesValidationTests.swift` (2), `LSRulesImportTests.swift` (helper plus one class).
- **Evidence:** `ParityTests` covers name selection, requirement overlay, trusted alternates, presentation matchers, hostname normalization, lifetimes, import limits and a resolver endpoint (`DNSNamedResolverCacheTests` at line 553). Test names carry spec rows, not behaviours.
- **Why it matters:** a failing `testRow13PathRuleOutranksGroupRuleWithKnownRanks` does not say which type to open.
- **Fix direction:** move by the type under test (`PolicyEngine`, `HostnameNormalizer`, `LifetimeLedger`, `DNSHostnameCache`) and rename to behaviour sentences. Do it as each type is extracted.

#### TST-CORE-04 Assertions on message text, XCTest only, and gaps in the security paths
- **Severity:** Low
- **Rules:** FR-49
- **Where:** 9 assertions on message or report text (4 in codec tests, 5 in CLI tests, where text is the output), for example [`LSBackupTests.swift:351`](../../../policy-core/Tests/PolicyCoreTests/LSBackupTests.swift#L351), [`:476`](../../../policy-core/Tests/PolicyCoreTests/LSBackupTests.swift#L476), [`LSRulesValidationTests.swift:113`](../../../policy-core/Tests/PolicyCoreTests/LSRulesValidationTests.swift#L113).
- **Evidence:** all 18 test files use `XCTestCase` and none uses Swift Testing. `ConfigurationTests` and `DNSCacheTests` are `@MainActor` without need. No test covers IPv4-mapped IPv6 addresses, `LSRulesExporter` with presentation or BPF rules, `disabledInProfiles` in either exporter,
  `RuleImporter.merge` above a few rules, or `PolicyEngine.evaluate` over a 100,000-rule blocklist.
- **Why it matters:** the missing cases are exactly BUG-CORE-01, 03, 04 and 05.
- **Fix direction:** typed finding codes for assertions, then Swift Testing suites by type, and the missing cases as characterization tests before the fixes.

What is already right in the tests: no sleeps, every time value is explicit (`Date(timeIntervalSince1970:)` or `at:`), no real Keychain or network, a fixture JSON with recovered selection cases run in both input orders, hand-written spec inputs, and the vendor's documentation examples as a test input.

### 4.8 Defects

#### BUG-CORE-01 `RuleImporter.merge` is quadratic in list size
- **Verdict:** Confirmed (complexity traced, wall time not measured). **Severity:** High
- **Rules:** FR-41 (performance), FR-04
- **Where:** [`Subscriptions.swift:61-72`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L61), [`Subscriptions.swift:76-81`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L76), caller `subscription-updater/Sources/SubscriptionUpdater/Updater.swift:177`
- **Evidence:** for each incoming rule, `result.rules.indices.filter` computes `equivalenceKey` (a `JSONEncoder` pass and two `JSONSerialization` passes) for every rule already in the group. With `replaceGroup` the group starts empty and fills as it goes, so it costs N(N-1)/2 encodes. With `retainExisting` it is N times the existing size.
  `Updater.apply` calls it for every kind of subscription with no size limit, and `BlocklistParser.parse` accepts 16 MiB.
- **Trigger and outcome:** refresh a 100,000-domain subscription. The updater needs about 5 billion encodes, so the refresh does not finish in any useful time and holds a CPU in the root daemon. The app's own `importBlocklist` avoids the merge for the same reason.
- **Fix direction:** compute each rule's equivalence key once into a dictionary `[Data: [index]]` for the group and look up incoming keys. Keep the strategy semantics and add a 100,000-rule test.

#### BUG-CORE-02 `DNSBlockMatcher` blocks a name the engine allows when a higher-priority allow-any rule exists
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-04
- **Where:** [`DNSBlockMatcher.swift:57-76`](../../../policy-core/Sources/PolicyCore/DNSBlockMatcher.swift#L57), [`PolicyEngine.swift:359-380`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L359)
- **Evidence:** the matcher's type comment says "Allow rules with other destinations (any, IP, local network) are not consulted" and "a name is blocked only when the verdict cannot depend on anything the DNS query does not carry".
  The matcher has no field for `priority` at all.
  Trace: rule A, allow, process Firefox, destination any, priority 1. Rule B, deny, destination domain `ads.example`, priority 0, in a blocklist group or not. For a query from Firefox, `DNSBlockMatcher.init` skips A (kind is not host or domain) and indexes B, so `decision` returns B.
  The engine ranks A above B (priority is the first comparison, [`PrecedenceRuleComparator.swift:49`](../../../policy-core/Sources/PolicyCore/PrecedenceRuleComparator.swift#L49)), and for a blocklist B the gateway does not search when the candidate outranks the upper exemplar (priority 1 against 0), so a flow to `ads.example` is allowed.
  At priority 0 both agree (the blocklist hit wins).
- **Trigger and outcome:** the user sets "Allow everything for Firefox" with high priority and turns on DNS blocking. Firefox cannot resolve blocked names although the engine would allow the connection.
- **Fix direction:** the matcher consults the same ranking as the engine (`CandidateRanking`, SRP-CORE-01), or ignores an entry whenever any enabled allow with a priority above the entry's applies to the process. Add the parity test from TST-CORE-01.

#### BUG-CORE-03 `LSRulesExporter` writes hide, notify and sound rules as ordinary allow rules
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-04, FR-13
- **Where:** [`LSRulesExporter.swift:110-191`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L110), importer side [`LSBackupImporter.swift:200-208`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L200)
- **Evidence:** `convert` blocks on `userID`, `profileID`, lifetime and `requiresLocalIdentityBaseline` and then does `out.action = rule.action` ([`155`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L155)). It never reads `rule.presentation` or `rule.bpfTarget`.
  A backup rule with action `notify`, `playSound` or `hideFromMonitor` is imported as `Rule(presentation: ..., action: .allow)`. The only test of presentation in the exporter covers the legacy `Bool` flags ([`LSRulesInteropTests.swift:135-137`](../../../policy-core/Tests/PolicyCoreTests/LSRulesInteropTests.swift#L135)).
  `LSBackupExporter` handles both ([`134-139`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L134), [`168`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L168)).
- **Trigger and outcome:** import a `.lsbackup` that has a notify rule for a process, then run `connection-policy lsrules export --policy P.json --group G`. The file contains an `allow` rule with the notify rule's process and endpoint. Importing that file creates a live Allow where only a notification existed.
- **Fix direction:** add `presentation` and `bpfTarget` to the exporter's blockers with a finding, and cover both with tests. After SRP-CORE-04 the role switch makes this a compile error.

#### BUG-CORE-04 Group-level state is dropped by the exporters without a finding
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-23, FR-20
- **Where:** [`LSRulesExporter.swift:26-66`](../../../policy-core/Sources/PolicyCore/LSRulesExporter.swift#L26), [`LSBackupExporter.swift:22-71`](../../../policy-core/Sources/PolicyCore/LSBackupExporter.swift#L22), [`Model.swift:154-162`](../../../policy-core/Sources/PolicyCore/Model.swift#L154)
- **Evidence:** `RuleGroup.disabledInProfiles` is read only in `Configuration.policy(forProfile:)` ([`80-81`](../../../policy-core/Sources/PolicyCore/Configuration.swift#L80)). Neither exporter writes it or reports it, and `LSBackupCloneExtension` has no field for it, although `includeCloneExtensions` is documented as making a restore lossless
  ([`LSBackup.swift:128`](../../../policy-core/Sources/PolicyCore/LSBackup.swift#L128)). `LSRulesExporter` also ignores `group.disabledDomains`, `disabledHosts` and `disabledIPRanges`, so a blocklist exported from a group with entries switched off writes those entries as enabled.
- **Trigger and outcome:** switch a telemetry blocklist off for the Work profile, export with `includeCloneExtensions`, restore. The list is active in Work again. Export a blocklist with three disabled domains to `.lsrules`. The file blocks all of them.
- **Fix direction:** carry `disabledInProfiles` in the clone extension, add loss findings to `LSRulesExporter` for each group field it cannot state, and add tests for both.

#### BUG-CORE-05 IPv4-mapped IPv6 remote addresses never match IPv4 rules
- **Verdict:** Plausible (depends on what the Network Extension reports). **Severity:** Medium
- **Rules:** FR-04
- **Where:** [`IPAddress.swift:4-43`](../../../policy-core/Sources/PolicyCore/IPAddress.swift#L4), [`PolicyEngine.swift:570-583`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L570), `policy-service/.../TrustedFlowResolver.swift:74-83`
- **Evidence:** `IPAddress("::ffff:203.0.113.5")` parses as 16 bytes. `belongs(to:)` requires equal byte counts ([`19`](../../../policy-core/Sources/PolicyCore/IPAddress.swift#L19)) and `IPAddressSet.contains` checks `low.count == bytes.count`, so an IPv4 rule or CIDR never matches the mapped form. `isBuiltInLocalNetwork`, `isBonjourAddress` and `isMulticast` also treat it as IPv6.
  `TrustedFlowResolver.canonicalAddress` normalises the text but does not unmap. The service already unmaps loopback for its own exemption (`TrafficControls.swift:111-118`), so the case is known.
- **Trigger and outcome:** a dual-stack socket whose peer is reported as `::ffff:a.b.c.d` bypasses an IPv4 deny rule or a local-network allow. Whether the extension ever reports that form cannot be settled from code.
- **Fix direction:** unmap in one place (`IPAddress.init`, so every caller sees the IPv4 form) and add tests with mapped addresses for ip, cidr, local network and multicast.

#### BUG-CORE-06 A failed encode would give every imported rule the same ID
- **Verdict:** Latent. **Severity:** Low
- **Rules:** FR-38
- **Where:** [`LSRulesImporter.swift:146`](../../../policy-core/Sources/PolicyCore/LSRulesImporter.swift#L146), [`LSBackupImporter.swift:166`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L166)
- **Evidence:** `(try? encoder.encode(canonical)) ?? Data()` hashes empty data on failure. All rules then share one ID and the importer reports them as duplicates of the first.
- **Why it matters:** `Rule` contains only strings, integers, booleans and dates today, so encoding cannot fail, and no current caller reaches this. A future field (a `Double`) could.
- **Fix direction:** a throwing `RuleIdentity` (CC-CORE-05).

#### BUG-CORE-07 Hostnames with an underscore cannot be attributed by DNS
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-04
- **Where:** [`DNSWire.swift:12-23`](../../../policy-core/Sources/PolicyCore/DNSWire.swift#L12), [`DNSHostnameCache.swift:128`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L128), [`160`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L160), [`HostnameNormalizer.swift:57-58`](../../../policy-core/Sources/PolicyCore/HostnameNormalizer.swift#L57)
- **Evidence:** rules may hold `_` in a host or domain because the vendor does. `registerQuery` throws `unsupportedQuery` when the query name has no `canonicalHostname`, and a CNAME target without one throws `invalidResponse` for the whole response.
  So such a name never becomes a verified hostname.
- **Trigger and outcome:** a hostname rule for `my_service.example.com` cannot match a flow identified only through the DNS cache. A deny rule on it then falls through to the operation mode. A flow with a trusted `connectName` is not affected.
- **Fix direction:** one `HostnameSyntax` (CC-CORE-07). Decide whether DNS attribution accepts `_`.

#### BUG-CORE-08 `EncryptedConfigurationStore.save` leaves the file with default permissions until the next call
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-20
- **Where:** [`EncryptedConfigurationStore.swift:77-78`](../../../policy-core/Sources/PolicyCore/EncryptedConfigurationStore.swift#L77)
- **Evidence:** `output.write(to:options: [.atomic, ...])` creates the file with the process umask, and `setAttributes(0o600)` follows as a second call.
- **Trigger and outcome:** another local user can read the ciphertext envelope (key identifier and revision are in clear) in the window between the two calls. The content is AES-256-GCM, so the exposure is metadata only.
- **Fix direction:** write to a temporary file created with mode 0600 and rename. Folds into the `ConfigurationFile` port (DIP-CORE-02).

#### BUG-CORE-09 Disabled IP ranges match only by identical text and only when every value is disabled
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-23
- **Where:** [`PolicyEngine.swift:571`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L571), [`PolicyEngine.swift:123`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L123), [`LSBackupImporter.swift:101`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L101)
- **Evidence:** the rule is skipped only if `destination.allValues.allSatisfy { disabled.ranges.contains($0) }`. A list-valued IP rule with one disabled entry still blocks that entry. The importer stores the backup's disabled strings unchanged while rule destinations are rewritten to canonical `low-high` intervals ([`LSBackupImporter.swift:241`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L241)), so a disabled range written another way never matches.
- **Trigger and outcome:** an imported blocklist with a disabled address range written as CIDR keeps blocking it. The vendor's spelling of that list is not in the spec, so only the all-or-nothing rule is certain.
- **Fix direction:** compare parsed intervals (`IPAddressSet`) and filter the rule's values individually.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| `PrecedenceRuleComparator`, `PrecedenceEndpointComparator`, `PrecedenceBlocklistGateway` | Pure functions over plain facts, no `Rule` in sight, with a JSON fixture of recovered cases run in both input orders | [`PrecedenceRuleComparator.swift`](../../../policy-core/Sources/PolicyCore/PrecedenceRuleComparator.swift), [`ActivePrecedenceSelectionTests.swift`](../../../policy-core/Tests/PolicyCoreTests/ActivePrecedenceSelectionTests.swift) |
| Fail-closed evaluation | A ranking error returns Ask, unknown signature trust is unresolved, an unknown `Direction` or `Action` fails the decode | [`PolicyEngine.swift:303-306`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L303), [`396-402`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L396) |
| One place for profile effects | `Configuration.policy(forProfile:)` produces a plain `Policy`, so the engine never knows profiles exist beyond `Flow.profileID` | [`Configuration.swift:75-84`](../../../policy-core/Sources/PolicyCore/Configuration.swift#L75) |
| Injected time in the cache and the importers | `at now`, `now:` and `LifetimeEvent` payloads, no `Date()` inside logic | [`DNSHostnameCache.swift:123`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L123), [`LSBackup.swift:152`](../../../policy-core/Sources/PolicyCore/LSBackup.swift#L152) |
| Bounded, strict parsing | DNS compression loops, label and message caps, record counts. Strict JSON rejects duplicate keys, lone surrogates and deep nesting | [`DNSWire.swift:117-146`](../../../policy-core/Sources/PolicyCore/DNSWire.swift#L117), [`StrictJSON.swift:25-45`](../../../policy-core/Sources/PolicyCore/StrictJSON.swift#L25) |
| Loss-report design | Every conversion returns findings with a kind, a path and a rule-skipped flag, and `failOnLoss` turns losses into an error | [`LSBackup.swift:26-87`](../../../policy-core/Sources/PolicyCore/LSBackup.swift#L26), [`LSRulesDocument.swift:30-81`](../../../policy-core/Sources/PolicyCore/LSRulesDocument.swift#L30) |
| One reader/writer pair per format and direction | Reader, importer, exporter and writer are separate types per format | section 3.4 |
| Authenticated, revisioned store that never overwrites unreadable data | Metadata is authenticated, a stale write is rejected, a corrupt file throws and is never replaced | [`EncryptedConfigurationStore.swift:38-80`](../../../policy-core/Sources/PolicyCore/EncryptedConfigurationStore.swift#L38) |
| No global state | 0 `static let shared`, 0 `@unchecked Sendable`, 0 `nonisolated(unsafe)`, 0 `Task`, 0 `Task.sleep` in 5,482 source lines | `grep` over `policy-core/Sources` |
| Exhaustive switches over `LifetimeKind` | No `default:` in storage mapping, token requirement or live-ness | [`LifetimeOptions.swift:20-30`](../../../policy-core/Sources/PolicyCore/LifetimeOptions.swift#L20), [`PolicyEngine.swift:549-559`](../../../policy-core/Sources/PolicyCore/PolicyEngine.swift#L549) |
| Spec-independent test inputs | The `.lsbackup` fixture is written by hand from the spec, and the `.lsrules` tests import the vendor's documentation examples | [`LSBackupTests.swift:5-77`](../../../policy-core/Tests/PolicyCoreTests/LSBackupTests.swift#L5), [`LSRulesImportTests.swift:37-60`](../../../policy-core/Tests/PolicyCoreTests/LSRulesImportTests.swift#L37) |
| `DNSHostnameCache` as an actor with scoped, provenance-carrying entries | Process, user and network scope, resolver binding, packet digests, bounded capacity | [`DNSHostnameCache.swift:105-120`](../../../policy-core/Sources/PolicyCore/DNSHostnameCache.swift#L105) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Supported | No application-wide aggregate. `PolicyEngine` is large but owns one policy. |
| FR-02 | Partial | `PolicyEngine` has 9 properties, but `Rule` 24, `Decision` 19, `LSBackupRule` 38 and `LSBackupDocument` 22 have no recorded exception (SRP-CORE-04). |
| FR-03 | Partial | `evaluate` is `mutating` and decides and records in one call (SRP-CORE-02). Importers are pure. |
| FR-04 | Open | `DNSBlockMatcher` second decision site, 8 transport sites, 4 lifetime copies, duplicate exporter pattern code, unused `VendorValueLimits` copy tested instead of the reader (OCP-CORE-03, CC-CORE-06, LSP-CORE-02, BUG-CORE-02). |
| FR-05 | Partial | `EvaluationKind` and `SelectionStatus` are enums, but `Rule` role is optionals plus three `Bool`s. |
| FR-06 | Partial | `apply(_:)` changes `policy` while a `DNSBlockMatcher` built from the engine is not told. Indexes survive rule removal. |
| FR-07 | Partial | `LSBackupImporter.findings` is assigned from outside before `run` ([`LSBackup.swift:220`](../../../policy-core/Sources/PolicyCore/LSBackup.swift#L220)). Once state is a side effect of `evaluate`. |
| FR-08 | N/A | No views. |
| FR-09 | Supported | Computed properties are pure. |
| FR-10 | Open | English `reason`, `limitations`, `LifetimeOption.title`, finding messages and CLI usage in Core (CC-CORE-04). |
| FR-11 | Partial | `Model.swift`, `Subscriptions.swift`, `LifetimeOptions.swift` hold several concepts. `ParityTests` and four multi-class test files (SRP-CORE-07, TST-CORE-03). |
| FR-12 | N/A | No router. |
| FR-13 | Open | 14 `default:` over app-owned types (OCP-CORE-01). The other 37 are boundary or dictionary defaults. |
| FR-14 | Open | Endpoint vocabulary declared 4 times, switched at 14 sites (OCP-CORE-02). |
| FR-15 | Partial | The LS readers keep unknown values as `problems`. Stored config enums fail the whole decode on an unknown case. |
| FR-16 | N/A | No data sources. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No builders. |
| FR-19 | N/A | One real conformer of `ConfigurationKeyProvider` here. Fakes live in tests of other packages. |
| FR-20 | Supported | Failed reads throw, unreadable store files are never overwritten, writes throw. BUG-CORE-08 is a permission window, not a data loss. |
| FR-21 | Supported | No protocol extension defaults. |
| FR-22 | Supported | No `Identifiable` and `Hashable` types with divergent equality. `DNSQueryToken` is a UUID. |
| FR-23 | Partial | No golden for the envelope or generated IDs, `init(from:)` does not validate, date strategy not set in `ruleID(for:)` (TST-CORE-02, CC-CORE-05, LSP-CORE-01). |
| FR-24 | Supported | 0 `@unchecked Sendable`, 0 `nonisolated(unsafe)`. |
| FR-25 | N/A | No views or app root. |
| FR-26 | Supported | `ConfigurationKeyProvider` has 1 requirement. No string key prefixes (rule ID prefixes are under FR-40). |
| FR-27 | Supported | `PolicyEngine.policy` is `private(set)`. |
| FR-28 | Partial | One `[String: Any]` ([`Subscriptions.swift:78`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L78), internal). 8 public members have no production user (ISP-CORE-02). |
| FR-29 | Supported | Pure code takes domain values. |
| FR-30 | Supported | `PolicyCLI/main.swift` builds the only concrete graph. No default argument builds an I/O dependency. |
| FR-31 | Supported | No `static let shared`, no mutable statics. `StablePathKey.expressions` is an immutable `static let`. |
| FR-32 | Partial | `FileManager` in the store and the CLI, `Darwin` `inet_pton` in 3 files (DIP-CORE-02). |
| FR-33 | Partial | 4 `Date()` defaults, everything else injected (DIP-CORE-01). |
| FR-34 | Supported | `PolicyCore` imports nothing from the other packages. Eight packages depend on it. |
| FR-35 | N/A | No providers. The DNS cache takes bytes. |
| FR-36 | N/A | No sample mode. |
| FR-37 | Partial | `DNSWireError`, `DNSCacheError`, `ConfigurationStoreError` are typed. `PolicyError.invalid(String)` is thrown at 72 sites, and no `throws(...)` is used (CC-CORE-08). |
| FR-38 | Open | 16 `try?`, none with a reason (CC-CORE-08). |
| FR-39 | Supported | No tasks, no sleeps. |
| FR-40 | Partial | Format string and version `1` appear twice in the store, rule ID prefixes are string literals in 3 files, four unrelated byte limits (32 MiB, 16 MiB, 16 MiB, 512 MiB) (CC-CORE-05). |
| FR-41 | Open | 17 functions over 40 lines, 431 lines over 160 characters, `Flow.init` with 10 parameters, four nested loops (CC-CORE-01, CC-CORE-02). |
| FR-42 | Partial | `clone`, `OpenConnection`, `Core`, `PolicyCore`. Tri-state optionals and `Rule.notify` against `PresentationKind.notify` (CC-CORE-11). |
| FR-43 | Partial | `LifetimeDuration` uses `86_400` and `2_592_000` as `TimeInterval`s. DNS cache bounds are inline default arguments. The CNAME bound `16`/`17` is two literals. |
| FR-44 | N/A | No views. |
| FR-45 | Partial | 63 "row N" references to an external spec, dates and run labels in comments (CC-CORE-10). |
| FR-46 | Open | User text in Core with no catalogue (CC-CORE-04). |
| FR-47 | Partial | About 14 dead or test-only members (CC-CORE-09). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Partial | Hermetic, no sleeps, typed assertions mostly. All XCTest, 9 message-text assertions, no engine-versus-DNS-matcher parity, no goldens (TST-CORE-01, 02, 04). |

## 7. Proposed fix order for this area

1. **Characterization tests first** (closes the test side of TST-CORE-01, 02, 04): the engine versus `DNSBlockMatcher` parity table, a
   100,000-rule `RuleImporter.merge` and `evaluate` benchmark, `LSRulesExporter` with presentation and BPF rules, `disabledInProfiles` and group-disabled entries through both exporters,
   IPv4-mapped addresses, three golden rule IDs, a version-1 encrypted file and a `Policy` JSON.
2. **Fix BUG-CORE-01.** Index the group by equivalence key. Smallest safe change, large effect. (BUG-CORE-01)
3. **Fix BUG-CORE-03 and BUG-CORE-04.** Add the missing blockers and findings to the exporters and carry `disabledInProfiles`. (BUG-CORE-03, 04, TST-CORE-04)
4. **Fix BUG-CORE-05.** Unmap IPv4-mapped IPv6 in `IPAddress.init`. (BUG-CORE-05)
5. **Delete dead code and tighten `public`.** (CC-CORE-09, ISP-CORE-02, LSP-CORE-02)
6. **List every case in the 8 enum switches** and replace the numeric blocklist tag with an enum. (OCP-CORE-01)
7. **Remove the four `Date()` defaults.** (DIP-CORE-01)
8. **One `WireVocabulary` and one `ProcessPatternSyntax`** behind the golden round trips from step 1. (OCP-CORE-02, CC-CORE-06, CC-CORE-07)
9. **Extract `PolicyValidator` and `CompiledPolicy`**, then `RuleMatcher`, then switch `DNSBlockMatcher` to it and fix BUG-CORE-02 by sharing ranking. (SRP-CORE-01, SRP-CORE-03, ISP-CORE-01, BUG-CORE-02, CC-CORE-03)
10. **Extract `CandidateRanking`, `PresentationMatcher` and `LifetimeLedger`**, move the four lifetime copies into one rule, route the service and the editor to it, and decide who removes expired rules. (SRP-CORE-01, SRP-CORE-02, OCP-CORE-03, CC-CORE-09)
11. **Introduce `RuleRole` and typed validation errors** (a persisted-format step, so the goldens guard it). (SRP-CORE-04, LSP-CORE-01, CC-CORE-08, BUG-CORE-06)
12. **Split the importer and exporter stages** and the DNS answer interpreter. (SRP-CORE-05, SRP-CORE-08, CC-CORE-02)
13. **Typed reasons and limitations, and move `LSRulesCLI` to `PolicyCLI`.** The app owns the presentation table. (CC-CORE-04, SRP-CORE-06)
14. **A versioned `RuleIdentity` and a `ConfigurationFile` port**, which also closes the permission window. (CC-CORE-05, DIP-CORE-02, BUG-CORE-08)
15. **Settle hostname syntax and disabled-range matching.** (BUG-CORE-07, BUG-CORE-09)
16. **Reorganize tests by type under Swift Testing, wrap the long lines, rename the package** (`clone` to `PolicyCore`, 8 manifests and `generate.py`), and rewrite the README. (TST-CORE-03, CC-CORE-01, CC-CORE-10, CC-CORE-11, SRP-CORE-07)

## Appendix: size review

Sizes are code lines without comments and blanks, from the size report.

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `PolicyEngine.swift` | file | 505 | split planned | Follows the type split below: `PolicyValidator`, `RuleMatcher`, `CandidateRanking`, `PresentationMatcher`, `LifetimeLedger` and the assembling engine. |
| `PolicyEngine.swift` | `PolicyEngine` | 489 | split planned | Seven independent reasons to change (section 3.1), split by responsibility. |
| `PolicyEngine.swift` | `PolicyEngine.evaluate` | 101 | split planned | Combine, convert, requirement overlay, presentation, blocklist hit and assembly become named stages. |
| `PolicyEngine.swift` | `PolicyEngine.init` | 79 | split planned | Moves into `PolicyValidator`, which returns a compiled policy. |
| `PolicyEngine.swift` | `PolicyEngine.evaluateFilter` | 60 | split planned | Winner selection with blocklist gateway, failed-trust alternates and unresolved classification are three named stages. |
| `LSBackupImporter.swift` | `LSBackupImporter` | 313 | one concept | One mapper from document to configuration. Shrinks once `run` and `map` are staged. |
| `LSBackupImporter.swift` | `LSBackupImporter.map` | 147 | split planned | One function per commented stage (owner, action, endpoint, process, ports and protocol, lifetime, group and profile, dropped-field notes), each returning a value or a typed skip. |
| `LSBackupImporter.swift` | `LSBackupImporter.run` | 95 | split planned | Groups, profiles with triggers, rules, blocklist downgrade and disabled-entry spread are separate stages. |
| `LSBackupExporter.swift` | `LSBackupExporter.convert` | 107 | split planned | Shares stages with `LSRulesExporter.convert` (process, endpoint, direction, priority, ports, protocol). |
| `LSBackupExporter.swift` | `LSBackupExporter.run` | 74 | split planned | Groups with disabled lists, profiles with triggers, policy-level state and rules. |
| `LSBackupReader.swift` | `LSBackupReader` | 348 | one concept | One tolerant reader of one document. Length is the 21 top-level and 38 rule keys. |
| `LSBackupReader.swift` | `LSBackupReader.rule` | 94 | one concept | A straight sequence of one-key reads over the vendor's 38 rule keys. The repeated `path`, `scope` arguments want a cursor value, not a split. |
| `LSBackupReader.swift` | `LSBackupReader.document` | 66 | one concept | The same pattern for the 21 top-level keys. |
| `LSBackupReader.swift` | `LSBackupReader.remote` | 42 | one concept | One decision: which endpoint key the rule uses. |
| `LSBackupDocument.swift` | `LSBackupRule.encode` | 53 | one concept | The writer's key-by-key conditions mirror `LSBackupReader.rule`. |
| `LSRulesExporter.swift` | `LSRulesExporter.convert` | 77 | split planned | Same shared stages as `LSBackupExporter.convert`. |
| `LSRulesImporter.swift` | `LSRulesParser.remote` | 55 | one concept | One decision with three key shapes, each short. |
| `LSRulesImporter.swift` | `LSRulesParser.rule` | 42 | one concept | One strict read of one rule. |
| `LSRulesImporter.swift` | `LSRulesImporter.map` | 53 | one concept | Candidates, dedupe and validation in one pipeline. Gets shorter when validation moves out. |
| `LSRulesCLI.swift` | `LSRulesCLI.execute` | 53 | split planned | One handler per command (validate, import, export), and the whole type moves to `PolicyCLI`. |
| `DNSHostnameCache.swift` | `DNSHostnameCache.observeResponse` | 75 | split planned | The CNAME walk and the negative TTL derivation become `DNSAnswerInterpreter`. The cache keeps matching, storage and eviction. |
| `ParityTests.swift` | file | 505 | split planned | Tests for six production types under a round name. Move by the type under test (TST-CORE-03). |
| `ParityTests.swift` | `ParityTests` | 484 | split planned | Same split. |
| `LSBackupTests.swift` | `LSBackupTests` | 353 | split planned | Pins reader, importer, exporter and writer. Move by type, no size target. |
| `LSBackupTests.swift` | `testSpecBackupDecodesAndMaps` | 42 | one concept | One hand-written spec document decoded and asserted whole. |
| `LSBackupTests.swift` | `testWriterFormatFollowsTheSpec` | 41 | one concept | One writer output asserted against the spec. |
