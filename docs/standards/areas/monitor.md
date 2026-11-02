# Monitor: connection history and traffic statistics

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 37 findings below, 17 are closed,
> 17 are open and 3 are superseded. The status of each is in [finding-status.md](../finding-status.md#mon). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `traffic-stats/Sources/ConnectionHistory`, `traffic-stats/Sources/TrafficStats` (with `Resources/`), `traffic-stats/Tests`; 18 files, 3,917 lines (2,387 source, 1,530 tests). The pinned `public_suffix_list.dat` (16,563 lines) is third-party data and is not counted. `traffic-stats/README.md`, `WORKLOG.md`, `checkpoint.json` and `Verification/` were read for claims only.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | `UserTrafficHistory` is one coherent aggregate but hides two extractable value types, `PersistentTrafficHistory.init` runs 80 lines of five jobs, and two stores overlap on tiers, hiding and retention. |
| O Open/closed | Mixed | Three `default:` branches over `CounterKind`, and one wire format (snapshot) is defined half in `encodeSnapshot` and half in a 91-line `decodeSnapshot`. |
| L Liskov substitution | Mixed | `GenerationCounterStore` has five conformers and no shared contract suite. The storage contracts themselves are clear and honoured. |
| I Interface segregation | Good | Protocols have one or two requirements. The public surface carries a few test-only and dead members. |
| D Dependency inversion | Weak | Ten direct `FileManager.default` sites plus raw `rename`/`fsync`, no file port, the public suffix list read as a hidden global, and live-clock defaults. The failure paths cannot be tested. |
| Clean code | Mixed | Careful bounds checking and a good error vocabulary, but 16 over-wide source lines, 10 uncommented `try?`, display text inside persisted snapshots, many bare literals. |
| Tests | Mixed | Strong behaviour coverage (torn tails, rollback, hide, multi-user) but all XCTest, no frozen byte fixtures, no fault injection, and a 10-second test in the default run. |

## 1. Summary

- **Two history stores are live and overlap.** `ConnectionHistoryStore` (flow table, JSON archive) is built at [`DaemonRuntime.swift:187`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L187) and fed by [`ProviderIPC.swift:239-250`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L239). `TrafficHistory` through `PersistentTrafficHistory` (aggregates, journal) is fed by `TrafficStatsHub`. They each own tier definitions, hide semantics, per-user limits, retention and encryption, with different rules (SRP-MON-07). The monitor README still says the package "is not connected to actual network traffic yet".
- **`UserTrafficHistory` is the heart and is sound.** Value type, saturating counters, a per-connection ledger so `hide` subtracts exactly what ingestion added, bounded keys and buckets ([`UserTrafficHistory.swift:15-368`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L15)). Its 301-line size is one aggregate. Two parts could still be tested alone: the key table and the tier buckets (SRP-MON-01).
- **`applyEvent` (62 lines) and `decodeSnapshot` (91 lines) are the two review items.** `applyEvent` mixes validation, admission decisions, an eviction and crediting ([`UserTrafficHistory.swift:236-300`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L236)). `decodeSnapshot` is a straight section-by-section read that mirrors a 35-line encoder in the same file, so every format change touches both halves (SRP-MON-03, SRP-MON-04).
- **`PersistentTrafficHistory.init` is 80 code lines and is missing from the size report.** It selects the counter, loads or creates the snapshot, parses journal frames, truncates the tail, checks rollback and opens the handle ([`PersistentTrafficHistory.swift:49-131`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L49)). The frame layout is written in `append` and read in `init` (SRP-MON-02).
- **Snapshot formats are versioned, but only round-trip tests pin them.** Per-user versions 1 and 3, container version 2, journal tags 16/32/48/64 + kind are all reasoned about and tested ([`Snapshot.swift:59-66`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L59), `ViaTests.testVersionNumbersDoNotCollide`). No committed byte fixture pins the snapshot body, the `OCTSNP01`/`OCTLOG01` framing, the AAD or the persisted `CounterKind` and `Outcome` raw values (TST-MON-02).
- **Failed reads are never empty in TrafficStats.** A bad snapshot, journal magic or generation file throws and no file is touched ([`PersistentTrafficHistory.swift:68-79`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L68)), and `TrafficStatsHub.open` maps it to a typed `Integrity`. Writes throw. The one soft spot is `PublicSuffixList.bundled`, which turns any load failure into nil and silently changes the domain key (CC-MON-08).
- **There is no file port.** Ten `FileManager.default` sites, direct `rename`, `fsync` and `Darwin.open` calls. The failure paths that matter most (rename fails, handle closed, truncate fails) cannot be injected, and two defects sit exactly there (BUG-MON-01, BUG-MON-02, DIP-MON-01).
- **Atomic file replacement exists twice.** `FileGenerationCounter.store` and `atomicWrite` do the same temp, write, sync, rename. Only one syncs the directory afterwards (SRP-MON-06).
- **The suffix list is a hidden global.** `derivedDomain` reads `PublicSuffixList.bundled` directly ([`UserTrafficHistory.swift:202`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L202)). Journal replay then derives keys from whatever list this build ships. The README admits this. The app keeps a second registrable-domain policy with its own global.
- **Punycode and the suffix list are one concept.** Host in, registrable domain out. The Punycode encoder is a private step of host normalisation, 41 code lines, a straight RFC 3492 sequence. Keep it in `PublicSuffixList.swift`.
- **The 1-million-event test is hermetic and slow.** In memory only, a seeded xorshift, no I/O. It takes 10.5 s of the 16.2 s TrafficStats suite in the debug log and asserts conservation of bytes, which is worth keeping at a smaller size (TST-MON-03).
- **Raw counts.** 10 real `try?` (the grep count of 11 includes `RankedEntry?`), 3 real `default:` over an app enum (the grep count of 22 is mostly `[key, default:]` dictionary subscripts), 10 `FileManager.default`, 5 `Date()` default arguments, 2 `@unchecked Sendable`, 0 `Task`, 0 sleeps in production.
- **Defects found:** five, none High. One confirmed (a failed compaction leaves a closed journal handle), four plausible (see 4.8).

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `ConnectionHistory/Model.swift` | 117 | `HistoryError`, `ConnectionDescriptor`, `TrafficCounter`, `TrafficObservation`, `HistoryLimits`, `TimelineBucket`, `ConnectionRecord`, `UserHistorySnapshot`, `CurrentRuleProjection`, `ComparedConnection` | Public value vocabulary of the flow history | Foundation | Good. `CurrentRuleProjection` and `ComparedConnection` are unused in production (ISP-MON-01). |
| `ConnectionHistory/ConnectionHistoryStore.swift` | 253 | `TimelineState`, `VisibleState`, `HiddenBaseline`, `UserState`, `HistoryState`, actor `ConnectionHistoryStore` | Persisted state types, tier arithmetic, actor operations (open, observe, hide, snapshot, prune), maintenance, 75 lines of validation | CryptoKit, `Date()` defaults | Mixed. Split validation and state types from the actor (SRP-MON-05). |
| `ConnectionHistory/EncryptedHistory.swift` | 93 | `HistoryEnvelope`, `SaveMark`, extension of the store | AES-GCM archive, chunked JSON writer, atomic save, size-limited load | CryptoKit, `FileManager` | Good. One concept, versioned envelope. File I/O inline (DIP-MON-01). |
| `TrafficStats/Model.swift` | 165 | `Counters`, `CounterKind`, `Outcome`, `TrafficEvent`, `HistoryOperation`, `RejectReason`, `IngestReport`, `TierSpec`, `DomainGrouping`, `HistoryConfiguration`, `UserScope`, query value types | Vocabulary, configuration and validation | Foundation | Good. One vocabulary. |
| `TrafficStats/UserTrafficHistory.swift` | 306 | `UserTrafficHistory` (+ `Tier`, `Intern`, `Conn`) | Key tables, tier placement and roll-up, retention sweep, ingestion, hiding, rule usage | CryptoKit, `PublicSuffixList.bundled` | One aggregate with two extractable parts (SRP-MON-01, SRP-MON-03). |
| `TrafficStats/Queries.swift` | 120 | extension of `UserTrafficHistory` | Connection list, top lists, counters, time series | none | Good. Duplicated by `TrafficHistory` (SRP-MON-08). |
| `TrafficStats/Snapshot.swift` | 182 | extensions of `HistoryOperation` and `UserTrafficHistory` | Journal operation codec, per-user snapshot codec | `ByteWriter`, `ByteReader` | Mixed. Format split across encode and decode (SRP-MON-04). |
| `TrafficStats/Codec.swift` | 81 | `TrafficStatsError`, `ByteWriter`, `ByteReader` | Varint codec and the module's error enum | Foundation | Good. Every count is checked against remaining input. |
| `TrafficStats/TrafficHistory.swift` | 200 | `TrafficHistory` | Multi-user wrapper: routing, shared clock, scoped queries, container snapshot | `UserTrafficHistory` | Good. Duplicates the query surface and carries white-box members (ISP-MON-01). |
| `TrafficStats/PersistentTrafficHistory.swift` | 239 | actor `PersistentTrafficHistory`, `RecoveryInfo` | Journal, snapshot, crash recovery, compaction, generation sync | CryptoKit, `FileManager`, POSIX | Mixed. 80-line init, frame format twice, no file port (SRP-MON-02, DIP-MON-01). |
| `TrafficStats/Generation.swift` | 53 | `GenerationCounterStore`, `InMemoryGenerationCounter`, `FileGenerationCounter`, `GenerationProtection` | Anti-rollback counter port and two adapters | CryptoKit, `FileManager` | Good concept. Duplicates atomic write (SRP-MON-06). |
| `TrafficStats/PublicSuffixList.swift` | 184 | `PublicSuffixList`, `Punycode` | PSL parser, host normalisation, lookup, pinned-copy loader, Punycode | CryptoKit, `Bundle.module` | One concept (host to registrable domain). Two parse paths (CC-MON-09). |
| `Tests/ConnectionHistoryTests/ConnectionHistoryTests.swift` | 220 | 2 `XCTestCase` | Flow history and archive tests | XCTest | Good coverage, 20 over-wide lines. |
| `Tests/TrafficStatsTests/TrafficStatsTests.swift` | 445 | `TrafficStatsTests` (433) | Tiers, queries, hide, persistence, perf | XCTest | Split planned (TST-MON-04). |
| `Tests/TrafficStatsTests/MultiUserTests.swift` | 226 | `MultiUserTests` | Scope, partitions, user hide | XCTest | Good. Named after a feature. |
| `Tests/TrafficStatsTests/RollbackTests.swift` | 193 | `RollbackTests` | Generation counter and rollback | XCTest | Good. Named after a feature. |
| `Tests/TrafficStatsTests/PublicSuffixTests.swift` | 128 | `PublicSuffixTests` | PSL, Punycode vectors | XCTest | Good. One test named after a fixed defect. |
| `Tests/TrafficStatsTests/ViaTests.swift` | 139 | `ViaTests` | Helper (`via`) field and format versions | XCTest | Good content. Suite named after a feature. |

## 3. Responsibility maps of the major types

### 3.1 `UserTrafficHistory` ([`UserTrafficHistory.swift:15-368`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L15), 301 code lines, 10 stored properties, plus `Queries.swift` and `Snapshot.swift`)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Key table (name to key, slot reuse, release when unused) | [`26-31`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L26), [`74-108`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L74) | `interns` | `CounterKind`, `maxKeysPerKind` |
| Tier placement, bump, unbump, roll-up on `advance` | [`22-25`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L22), [`113-165`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L113) | `tiers`, `watermark` | `HistoryConfiguration.tiers` |
| Retention sweep and ledger compaction | [`167-188`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L167) | `nextSweep`, `connections`, `hiddenDigests` | `place` |
| Domain derivation | [`197-209`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L197) | none | `PublicSuffixList.bundled` (global) |
| Ingestion state machine (open, data, close) | [`212-319`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L212) | `connections`, `totals` | key table, tiers, `digest` |
| Rule usage | [`226-232`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L226), [`321-325`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L321) | `ruleStats` | none |
| Hiding (destructive aggregation) | [`327-362`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L327) | `hiddenDigests` | tiers (`unbump`), key table (`releaseIfUnused`), ledger |
| Queries | `Queries.swift:3-142` | none | tiers, key table |
| Snapshot codec | `Snapshot.swift:59-194` | none | `ByteWriter`, `ByteReader` |

**Verdict.** One aggregate. Ingestion, hide and the ledger share one invariant (hide must subtract exactly what ingestion added), so they stay on the type. The key table and the tier buckets each have their own invariants (slot 0 reserved, free-list reuse, bucket key cap, roll-up never double counts) and could be tested without the rest.

### 3.2 `PersistentTrafficHistory` ([`PersistentTrafficHistory.swift:12-293`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L12), 239 code lines, 13 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Open and recover (counter choice, snapshot, journal replay, tail truncation, rollback check) | [`49-131`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L49) | all stored properties | `TrafficHistory`, `GenerationCounterStore`, `FileManager` |
| Ingest and journal append | [`137-176`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L137), [`221-240`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L221) | `lastSeq`, `logBytes`, `handle` | `clock`, `HistoryOperation.encode` |
| Hide and forget, then compact | [`178-207`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L178) | `snapshotSeq` | `writeSnapshot`, `writeLog` |
| Generation sync | [`213-217`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L213) | `counterWritten` | `counter` |
| Sealing and framing | [`242-265`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L242) | none | CryptoKit |
| Atomic file write | [`267-292`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L267) | none | POSIX, `FileManager` |

**Verdict.** It is the persistence adapter of one aggregate, which is one job, but it does the I/O itself with no port, and its init is a whole recovery procedure. Extract the journal frame (encode and decode in one place) and make recovery a function that decides, with init performing.

### 3.3 `ConnectionHistoryStore` ([`ConnectionHistoryStore.swift:4-269`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L4), 253 code lines)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Timeline bucket arithmetic | [`4-33`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L4) | `TimelineState.counters` | `TimelineTier` |
| Persisted state shapes | [`34-52`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L34) | none | Codable |
| Operations (open, observe, hide, snapshot, prune) | [`56-157`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L56) | `state`, `lastSave` | `Date()` defaults |
| Commit and maintenance | [`159-181`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L159) | `state.watermark` | `validateBudget` |
| Keys and acceptance rules | [`182-195`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L182) | none | CryptoKit |
| Validation of input, limits, budget, whole state | [`196-268`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L196) | none | all state types |

**Verdict.** The actor is tidy (copy, mutate, validate, commit) and atomic by construction. The file holds four concerns. Validation (73 lines) and state types belong in their own files.

## 4. Findings

### 4.1 Single responsibility

#### SRP-MON-01 `UserTrafficHistory` bundles a key table, tier buckets, ingestion, hiding and retention
- **Severity:** Medium
- **Rules:** FR-02, FR-11
- **Where:** [`UserTrafficHistory.swift:15-368`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L15)
- **Evidence:** 301 code lines, with `intern`, `releaseIfUnused`, `lookup`, `name(of:)` ([`74-108`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L74)) and `place`, `bump`, `unbump`, `advance` ([`113-165`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L113)) sharing only `configuration` with the rest.
- **Why it matters:** the key table and the roll-up are the parts that carry the memory bound and the "totals never double count" guarantee. Today they can only be exercised through whole-history tests.
- **Fix direction:** extract `KeyTable` and `TierBuckets` as value types with their own tests. Keep `Conn.ledger`, `applyEvent`, `credit` and `hide` on the aggregate, because `hide` must undo exactly what ingestion added. Do not split for size.
- **Status:** done in wave 5. `KeyTable.swift`, `TierBuckets.swift`, `DestinationTable.swift` and `NameSweep.swift` carry the key tables, the tier buckets with their capped roll-up, the destination table and the name sweep, each with tests of its own (`AllTimeTiersTests`, `DestinationSweepTests`). `UserTrafficHistory` is 285 code lines, one aggregate.

#### SRP-MON-02 `PersistentTrafficHistory.init` runs five jobs in 80 code lines
- **Severity:** Medium
- **Rules:** FR-03, FR-41
- **Where:** [`PersistentTrafficHistory.swift:49-131`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L49)
- **Evidence:** counter selection (60-64), snapshot load or create (68-79), journal frame parse and replay (84-116), tail truncation (109-113), rollback check (121-126), handle open (127-130). The frame layout is read at [`93-96`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L93) and written at [`227-231`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L227). The init has 8 parameters. The size report does not list it.
- **Why it matters:** this is the crash-recovery and anti-rollback path. It decides and performs in one body, so a test cannot ask "given these bytes, what is the recovery plan" without real files.
- **Fix direction:** a `JournalFrame` type that encodes and decodes one record, a pure `recoveryPlan(snapshot:journal:recorded:)` that returns the replay list, the cut offset and the rollback verdict, and an init that performs the plan. Group the 8 parameters into an options value.
- **Status:** open. `PersistentTrafficHistory.init` still parses the journal frames inline and is not in the size report. The file port is done (DIP-MON-01), and `JournalFiles` holds the journal handle; the plan and frame types are not extracted. Not part of the history store item.

#### SRP-MON-03 `applyEvent` validates, decides admission, evicts and credits
- **Severity:** Low
- **Rules:** FR-03, FR-41
- **Where:** [`UserTrafficHistory.swift:236-300`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L236)
- **Evidence:** 62 code lines. The `.open` case checks duplicate and capacity, calls `evictClosedConnections()` inside the capacity test ([`247-250`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L247)), normalises five optional fields, interns four keys, builds `Conn` and credits.
- **Why it matters:** an eviction hidden inside an admission check makes the decision impure and hard to test as a table.
- **Fix direction:** `validate(event)`, `admitOpen(event)` returning accept or a `RejectReason`, then `openConnection`, `recordData`, `closeConnection`. The three kinds stay in one switch.
- **Status:** done. `applyEvent` validates and routes in about 20 lines to `openConnection`, `recordData`, `recordHiddenData` and `closeConnection`, and the nameless events (an empty connection ID) take their own path in `NamelessTraffic.swift`. The eviction of closed rows is still inside the capacity test of `openConnection`.

#### SRP-MON-04 The snapshot format is defined half in the encoder and half in a 91-line decoder
- **Severity:** Medium
- **Rules:** FR-23, FR-41
- **Where:** [`Snapshot.swift:68-102`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L68), [`Snapshot.swift:104-194`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L104)
- **Evidence:** the `via` field needed an edit at [`91`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L91), another at [`168`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L168), two version constants and a comment block. `decodeSnapshot` has 7 sections and two nested validation closures (`validKey`, `optKey`) that capture `h`.
- **Why it matters:** each format change must be made twice, in two places 70 lines apart, and the only check that they still agree is a round-trip test.
- **Fix direction:** one codec per section (interns, tiers, totals, connections, hidden digests, rule usage) with `encode` and `decode` side by side, called from a short `encodeSnapshot` and `decodeSnapshot`. The straight sequence is not the problem. The split of one format over two functions is.
- **Status:** done in wave 5. `Snapshot.swift` holds the short `encodeSnapshot` and `decodeSnapshot` and the one `SnapshotFormat`; `SnapshotSections.swift` and the types' own files hold each section's `encode` and `decode` side by side (`DestinationTable`, `ConnectionDetail`, `KeyTable`, `TierBuckets`). One `JournalTag` table serves the journal's encode and decode (OCP-MON-02). Per-user version 4 added its fields in one place each.

#### SRP-MON-05 `ConnectionHistoryStore.swift` holds state types, tier math, the actor and 73 lines of validation
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`ConnectionHistoryStore.swift:4-52`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L4), [`196-268`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L196)
- **Evidence:** five `Codable` types, then the actor, then `validateDate`, `validate(descriptor)`, `validate(limits)`, `validateBudget`, `validateState`.
- **Why it matters:** the persisted shapes change for a different reason (format) than the actor (behaviour), and validation could be tested without an actor.
- **Fix direction:** `HistoryState.swift` for the persisted shapes and `TimelineState`, and `HistoryValidation.swift` for the checks.
- **Status:** done in wave 5, by deleting the file. The `ConnectionHistory` target is gone; `LegacyConnectionHistoryArchive.swift` in TrafficStats is a read-only decoder of the old archive for the one-time import (216 lines, deleted one release after the import has shipped).

#### SRP-MON-06 Atomic file replacement exists twice and the copies differ
- **Severity:** Medium
- **Rules:** FR-04, FR-32
- **Where:** [`Generation.swift:57-68`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L57), [`PersistentTrafficHistory.swift:278-292`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L278)
- **Evidence:** both remove a temp file, create it `0o600`, write, sync, close, `rename`. `atomicWrite` then syncs the directory (`289-290`). `FileGenerationCounter.store` does not.
- **Why it matters:** the counter is the anti-rollback record. After a crash the rename can be lost while the journal it vouches for is durable, which then reads as an older counter. The two copies will drift further.
- **Fix direction:** one `AtomicFile.replace(url, parts:, durable:)` used by both, behind the file port of DIP-MON-01.
- **Status:** done. The counter, the snapshot and the journal header are written through `FileSystem.replace(_:mode:durable:writing:)` of the `FileSystemPort`, which syncs the directory after the rename.

#### SRP-MON-07 Two history stores overlap and follow different rules
- **Severity:** Medium
- **Rules:** FR-04, FR-14
- **Where:** [`ConnectionHistoryStore.swift:56`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L56), [`TrafficHistory.swift:14`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L14)
- **Evidence:** both define tiers (`TimelineTier` with `intervalSeconds`, `TierSpec` with `bucketSeconds`), a destructive `hide` that keeps a salted digest, per-user limits, retention, encryption and a persisted archive. Stale open connections are retired by `sweep` in TrafficStats ([`UserTrafficHistory.swift:167-178`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L167)) and never in ConnectionHistory (BUG-MON-03). Id limits differ (128 bytes versus 4096). "Latest time" is a `Date` in one and `Int64` seconds in the other.
- **Why it matters:** a rule fixed in one store stays wrong in the other. The monitor view reads both.
- **Fix direction:** decide the owner of each fact. Share one tier value type. Either TrafficStats covers the per-flow table too, or the flow table says in its README that it keeps no aggregates and drops its own timelines. This needs an owner decision before code.
- **Status:** done in wave 5 by the owner's decisions of 30 October 2026 ([history-store-design.md](../history-store-design.md)): `TrafficStats` is the one store, rows are kept 3 days, and the destination table, the recording switch and the erase belong to it. Ids are limited to 4,096 bytes, times are `Int64` seconds, and `ConnectionHistory`, `HistoryCheckpointer` and `history.enc` are gone after their one-time import.

#### SRP-MON-08 The query surface is written twice
- **Severity:** Low
- **Rules:** FR-04
- **Where:** [`Queries.swift:24-142`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L24), [`TrafficHistory.swift:128-211`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L128)
- **Evidence:** `connections`, `top`, `topProcesses`, `topDomains`, `topHosts`, `topRules`, `counters`, `timeSeries`, `ruleUsage` exist on both types. The four `topX` wrappers are one line each on both.
- **Why it matters:** eight one-line forwarders per type and a merge step per query, all to support one scope parameter.
- **Fix direction:** keep the per-user queries and one generic merge over `targets(scope)`. Drop the per-kind wrappers in favour of `top(kind, ...)` (callers already use it).
- **Status:** open. `ConnectionHistory`'s copy of the surface is gone, but `UserTrafficHistory` and `TrafficHistory` still both carry `connections`, `top`, `counters`, `timeSeries` and the four one-line `topProcesses`, `topDomains`, `topHosts` and `topRules` wrappers. The destination query (`destinations(matching:sort:limit:offset:)`) follows the same two-level shape.

### 4.2 Open/closed

#### OCP-MON-01 `default:` over `CounterKind` at three sites
- **Severity:** Low
- **Rules:** FR-13
- **Where:** [`UserTrafficHistory.swift:67`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L67), [`Queries.swift:100`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L100), [`Queries.swift:117`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L117)
- **Evidence:** `default: return Intern(names: ["(other)"])` and `default: guard let k = lookup(kind, name) else { return Counters() }; key = k`. `CounterKind` has six cases (`Model.swift:31-33`). The grep count of 22 is 17 dictionary-subscript `default:` arguments, 2 switches over raw bytes that throw `corrupt` (`Codec.swift:80`, `Snapshot.swift:54`, correct boundary mapping) and these 3.
- **Why it matters:** a seventh kind silently gets the "(other)" table and a lookup path that was never written for it.
- **Fix direction:** list `.process, .host, .domain, .rule` explicitly. A computed `isSingleKey` on the enum replaces the two query switches.

#### OCP-MON-02 Journal operations are added in four places
- **Severity:** Low
- **Rules:** FR-14
- **Where:** [`Snapshot.swift:4-56`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L4), [`UserTrafficHistory.swift:213-224`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L213), [`TrafficHistory.swift:57-68`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L57)
- **Evidence:** a new `HistoryOperation` needs `encode`, `decode`, `UserTrafficHistory.apply` and `TrafficHistory.apply`. The tag arithmetic (`16 + kind`, `32 + kind`, `48 + kind`, `64 + kind`) is inline at [`Snapshot.swift:14-15`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L14).
- **Why it matters:** low today (three operations) but the tag scheme is a bit-layout kept in prose and in two branches.
- **Fix direction:** a `JournalTag` value (base, hasUser, hasVia) with one table, used by encode and decode. This folds into SRP-MON-04.

### 4.3 Liskov substitution

#### LSP-MON-01 `GenerationCounterStore` has five conformers and no shared contract suite
- **Severity:** Low
- **Rules:** FR-19
- **Where:** [`Generation.swift:12-69`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L12), `daemon-host/Sources/DaemonHost/GenerationCounters.swift:33` (`ProtectedGenerationCounter`), `RollbackTests.swift:188` (`Flaky`)
- **Evidence:** `FileGenerationCounter`, `InMemoryGenerationCounter`, the daemon's Keychain-backed counter and a test double. Each is tested on its own. None runs the same cases (nil before first store, last write wins, a failing store surfaces as a throw).
- **Why it matters:** the anti-rollback guarantee depends on every adapter behaving the same way at the edges.
- **Fix direction:** one parameterised contract suite in the monitor tests, registered by each conformer including the daemon's.

### 4.4 Interface segregation

#### ISP-MON-01 The public surface carries dead and test-only members
- **Severity:** Low
- **Rules:** FR-28, FR-36, FR-47
- **Where:** [`Model.swift:112-126`](../../../traffic-stats/Sources/ConnectionHistory/Model.swift#L112), [`Generation.swift:19-25`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L19), [`TrafficHistory.swift:213-217`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L213), [`Model.swift:5`](../../../traffic-stats/Sources/ConnectionHistory/Model.swift#L5)
- **Evidence:** `CurrentRuleProjection` and `ComparedConnection` are used only by `ConnectionHistoryTests`. `InMemoryGenerationCounter` is a public fake used only by tests. `TrafficHistory.allKey`, `tiers`, `interns` are labelled "white-box tests". `HistoryError.unauthorized` is never thrown. The comment `// MARK: Internal views of user 0's partition` sits in production code.
- **Why it matters:** each is surface a consumer may start to depend on, and the "current policy never rewrites history" idea has a type but no caller.
- **Fix direction:** delete the two unused types or find their caller. Move the fake and the white-box views to a test-support target or mark them `package`.

### 4.5 Dependency inversion

#### DIP-MON-01 There is no file-system port and the failure paths cannot be tested
- **Severity:** Medium
- **Rules:** FR-32, FR-49
- **Where:** `FileManager.default` at [`Generation.swift:44,62,63`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L44), [`PersistentTrafficHistory.swift:55,256,280,281`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L55), [`EncryptedHistory.swift:104,107,111`](../../../traffic-stats/Sources/ConnectionHistory/EncryptedHistory.swift#L104). Raw `rename`, `fsync`, `Darwin.open` at [`PersistentTrafficHistory.swift:287-290`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L287).
- **Evidence:** 10 `FileManager.default` sites and four POSIX calls. Tests use real temp directories (`tempDir()` in four classes) and can only provoke failures by editing files by hand.
- **Why it matters:** the defects in 4.8 (closed handle after a failed compaction, a swallowed truncate failure) are exactly the paths a fake could reach. The tests prove recovery from torn data and not from failing writes.
- **Fix direction:** a small `StoreFiles` port owned by TrafficStats (read, create-exclusive, append, truncate, sync, atomic replace, remove) with the real adapter and a fault-injecting fake. Both stores and the counter use it.

#### DIP-MON-02 The wall clock enters through default arguments
- **Severity:** Low
- **Rules:** FR-33
- **Where:** [`ConnectionHistoryStore.swift:67,91,122,139`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L67), [`PersistentTrafficHistory.swift:52`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L52)
- **Evidence:** `now: Date = Date()` on four public methods, `clock: ... = { Int64(Date().timeIntervalSince1970) }`. The service passes its own clock to `open`, `observe` and `hide` ([`ProviderIPC.swift:239-250`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L239)) but calls `snapshot(viewerUID:)` with the default ([`AgentIPC.swift:479`](../../../policy-service/Sources/PolicyService/AgentIPC.swift#L479)). Two stores take time as `Date` and as `Int64`.
- **Why it matters:** the monotonic watermark of `ConnectionHistoryStore` makes a second clock harmful, not just untidy (BUG-MON-04).
- **Fix direction:** drop the defaults and make `now` mandatory, or take one injected clock at init. Use one time type across both stores.

#### DIP-MON-03 Domain derivation reads the bundled suffix list as a hidden global
- **Severity:** Medium
- **Rules:** FR-31, FR-04
- **Where:** [`UserTrafficHistory.swift:197-209`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L197), [`PublicSuffixList.swift:190`](../../../traffic-stats/Sources/TrafficStats/PublicSuffixList.swift#L190)
- **Evidence:** `static func derivedDomain` calls `PublicSuffixList.bundled` twice. `static let bundled: PublicSuffixList? = try? loadBundled()`. Events are journaled raw and the domain is derived on replay, so replay uses the list of the running build. The README says "Replaying a journal with a different pinned list could derive different keys for the same events, so keep the list stable". The app has its own copy of the policy with a `nonisolated(unsafe) static var list` and a lock ([`RegistrableDomain.swift`](../../../app/Sources/OpenConnectionKit/Models/RegistrableDomain.swift)).
- **Why it matters:** the pure core is not pure, a list update changes keys on replay, and tests cannot try a different list. Two registrable-domain policies disagree on IP literals (monitor keeps the host, the app returns nil).
- **Fix direction:** an injected `DomainGrouper` (protocol with one method) held by the history. TrafficStats owns the one registrable-domain policy and the app calls it. Journal the derived domain, not the raw host, so replay is independent of the list.

#### DIP-MON-04 Defaults build an I/O dependency
- **Severity:** Low
- **Rules:** FR-30
- **Where:** [`PersistentTrafficHistory.swift:51`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L51), [`PersistentTrafficHistory.swift:61`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L61)
- **Evidence:** `generationProtection: GenerationProtection = .directoryFile` constructs a `FileGenerationCounter` when the caller says nothing. `TrafficStatsHub` repeats the default.
- **Why it matters:** the weak protection (restorable with the data) is what you get when a call site forgets the argument.
- **Fix direction:** make the protection a required argument.

### 4.6 Clean code

#### CC-MON-01 Lines over 160 characters
- **Severity:** Low
- **Rules:** FR-41
- **Where:** 16 in sources, 37 in tests, 158 and 127 over 120. Worst in sources: [`TrafficHistory.swift:144`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L144) (215), [`ConnectionHistoryStore.swift:79`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L79) (192), [`Model.swift:88`](../../../traffic-stats/Sources/ConnectionHistory/Model.swift#L88) (180), [`Generation.swift:63`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L63) (171). Worst in tests: `ConnectionHistoryTests.swift:9` (424), `TrafficStatsTests.swift:352` (233).
- **Evidence:** `awk 'length>160'`. Most are a guard with five conditions or a one-line closure.
- **Why it matters:** the dense style hides the second and third statement on a line (see `applyEvent` 261-262).
- **Fix direction:** break at the next edit. A formatter rule closes it.

#### CC-MON-02 Ten `try?` without a reason
- **Severity:** Medium
- **Rules:** FR-38
- **Where:** [`PublicSuffixList.swift:190`](../../../traffic-stats/Sources/TrafficStats/PublicSuffixList.swift#L190), [`TrafficHistory.swift:77`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L77), [`PersistentTrafficHistory.swift:133,236,251,252,280,286`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L133), [`Generation.swift:62,66`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L62)
- **Evidence:** `try? handle.truncate(atOffset: UInt64(logBytes)); try? handle.seek(toOffset: UInt64(logBytes))` (236) is the one that matters (BUG-MON-02). `try? AES.GCM.open` (252) collapses "wrong key" and "tampered" into nil, which `loadSnapshot` reports as `wrongKeyOrCorrupt`. `try? UserTrafficHistory(...)` (77) cannot fail after `validate()` and should be a `try`. The remaining ones are close and remove-temp calls, harmless but uncommented. `Queries.swift:74` matches the grep only because of `RankedEntry?`.
- **Why it matters:** file calls in a recovery path are where silent failure costs data.
- **Fix direction:** `do/catch` with a log line for the truncate and seek. A one-line harmless comment on the close and remove calls. A plain `try` on the partition init.

#### CC-MON-03 Display text lives in logic and is persisted
- **Severity:** Medium
- **Rules:** FR-10, FR-46
- **Where:** [`UserTrafficHistory.swift:65-67`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L65), [`104,107`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L104), [`255`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L255), [`Snapshot.swift:76`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L76)
- **Evidence:** `Intern(names: ["All traffic"])`, `["Hidden Connections"]`, `["(other)"]`, `"?"`, `"(unknown)"`. `encodeSnapshot` writes every name, including slot 0, into the encrypted snapshot. Queries return them as `RankedEntry.name`.
- **Why it matters:** a UI label is stored in the data and compared as an identity. Translating or renaming it is a format change.
- **Fix direction:** the core returns the kind (`.all`, `.hidden`, `.overflow`, `.unknown`) and the app owns the label. Persist no label for reserved slots.

#### CC-MON-04 Literals in logic
- **Severity:** Low
- **Rules:** FR-43, FR-40
- **Where:** key packing `<< 28` and mask `0x0fff_ffff` at [`UserTrafficHistory.swift:74,75,94,106`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L74) and [`Snapshot.swift:132`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L132), `200_000` at [`Snapshot.swift:137`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L137), chunk `10_000` at [`PersistentTrafficHistory.swift:152`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L152), `128 * 1024 * 1024` three times at [`EncryptedHistory.swift:49,85,112`](../../../traffic-stats/Sources/ConnectionHistory/EncryptedHistory.swift#L49), validation limits at [`ConnectionHistoryStore.swift:202-218`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L202).
- **Evidence:** two different "latest valid time" constants for one idea: `253_402_300_800` (year 9999, `ConnectionHistoryStore.swift:198`) and `32_503_680_000` (year 3000, `UserTrafficHistory.swift:18`).
- **Why it matters:** the 28-bit split is a persisted layout and a cap (`maxKeysPerKind < 1 << 28`) that has to agree with it.
- **Fix direction:** a `KeyLayout` with `kindShift`, `indexMask`, and named limits on a policy type. One `maxTimestamp`.

#### CC-MON-05 Errors are typed but loosely used
- **Severity:** Low
- **Rules:** FR-37
- **Where:** [`PersistentTrafficHistory.swift:168,173`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L168), [`Codec.swift:4-13`](../../../traffic-stats/Sources/TrafficStats/Codec.swift#L4), [`Model.swift:3-6`](../../../traffic-stats/Sources/ConnectionHistory/Model.swift#L3)
- **Evidence:** a timestamp from the future throws `invalidConfiguration("time in the future")`. `ingest`, `compact` and `init` are plain `throws`, so CryptoKit and `FileHandle` errors reach callers untyped. `TrafficStatsError.io(String)` and `.corrupt(String)` carry free text. `TrafficStatsHub.open` matches only `rollbackDetected` and `wrongKeyOrCorrupt` and lumps the rest.
- **Why it matters:** callers cannot tell "disk full" from "format too new" without parsing text.
- **Fix direction:** add `.futureTimestamp`, make the I/O cases carry an operation enum and the underlying `errno`, and use `throws(TrafficStatsError)`.

#### CC-MON-06 Comments carry history and vendor references, and process files sit in the module
- **Severity:** Low
- **Rules:** FR-45
- **Where:** [`Model.swift:112`](../../../traffic-stats/Sources/TrafficStats/Model.swift#L112), [`UserTrafficHistory.swift:11`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L11), [`Generation.swift:78`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L78), `traffic-stats/README.md`, `WORKLOG.md`, `checkpoint.json`, `Verification/*.log`
- **Evidence:** "mirror the vendor file names traffic-5-5m-1s ...", "the behavior before this feature existed", "(the old behavior)". The README says the package "is not connected to actual network traffic yet" and "nine XCTest cases".
- **Why it matters:** the README contradicts the daemon wiring, and "vendor" references sit in a package that calls itself original.
- **Fix direction:** present-tense comments, an updated README, and move logs and the worklog out of the package.
- **Status:** done in wave 5 for the files: `traffic-stats/README.md` describes the one store, and `WORKLOG.md`, `checkpoint.json` and `Verification/` are deleted. The comment findings (`Model.swift`, `UserTrafficHistory.swift`, `Generation.swift`) are not part of this.

#### CC-MON-07 Persisted names are written twice
- **Severity:** Low
- **Rules:** FR-40
- **Where:** [`PersistentTrafficHistory.swift:43-44`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L43) and [`57`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L57), [`61`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L61), [`Generation.swift:31,38`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L31), [`EncryptedHistory.swift:26,88`](../../../traffic-stats/Sources/ConnectionHistory/EncryptedHistory.swift#L26)
- **Evidence:** `"traffic.snapshot"` and `"traffic.log"` appear in both the computed URLs and the init locals. The envelope format string `"OpenConnection.History"` and version `1` appear in `seal` and `restore`. The HKDF info string is a bare literal.
- **Why it matters:** these are persisted identifiers. A typo in one copy orphans a store.
- **Fix direction:** one `StoreLayout` enum with file names, magics, HKDF label and format string.

#### CC-MON-08 A failed list load silently changes the domain key
- **Severity:** Medium
- **Rules:** FR-20, FR-38
- **Where:** [`PublicSuffixList.swift:190`](../../../traffic-stats/Sources/TrafficStats/PublicSuffixList.swift#L190), [`UserTrafficHistory.swift:202-208`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L202)
- **Evidence:** a hash or size mismatch, a missing file or non-UTF-8 content all become `nil`, and `derivedDomain` falls back to "last two labels". The app's own comment warns that `Bundle.module` aborts when the resource bundle is missing ([`RegistrableDomain.swift`](../../../app/Sources/OpenConnectionKit/Models/RegistrableDomain.swift)), which `try?` does not catch. [`TrafficStatsBundleShim.swift`](../../../deployment/Sources/TrafficStatsBundleShim.swift) redefines `Bundle.module` as `.main` for the Xcode build.
- **Why it matters:** `www.bbc.co.uk` becomes `co.uk` for every new connection and the cause is invisible. A SwiftPM process without the bundle can abort in the root daemon.
- **Fix direction:** `loadBundled()` returns a typed result. The history records `domainGroupingDegraded` once in `RecoveryInfo` or a status, and the resource is looked up without `Bundle.module`.

#### CC-MON-09 `PublicSuffixList` has two parse paths
- **Severity:** Low
- **Rules:** FR-04
- **Where:** [`PublicSuffixList.swift:34-65`](../../../traffic-stats/Sources/TrafficStats/PublicSuffixList.swift#L34), [`69-79`](../../../traffic-stats/Sources/TrafficStats/PublicSuffixList.swift#L69)
- **Evidence:** a byte-level ASCII fast path and a general `String` path (`handle`) implement the same rules. The slow path runs only when the text contains U+0085, U+2028 or U+2029, or a line has non-ASCII bytes. No test feeds the real list through both.
- **Why it matters:** the fast path was written for memory and is the one that runs. The slow path is untested code that must give identical results.
- **Fix direction:** a test that parses the real list through both and compares `normal`, `wildcard`, `exception` and `ruleCount`.

#### CC-MON-10 `forgetRule` always compacts and the host filter is locale-dependent
- **Severity:** Low
- **Rules:** FR-46, FR-43
- **Where:** [`PersistentTrafficHistory.swift:194`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L194), [`Queries.swift:13`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L13)
- **Evidence:** `forgetRule` calls `compact()` unconditionally (a full snapshot rewrite, fsync and a generation bump). `TrafficStatsHub` calls it once per deleted rule id. `hide` guards with `if n > 0`. `matches` uses `localizedCaseInsensitiveContains`, so the match depends on the user's locale, and an empty `hostContains` matches nothing.
- **Why it matters:** deleting 200 rules is 200 snapshot rewrites. A host filter should not change with the system language.
- **Fix direction:** make `forgetRule` return whether anything changed and batch the ids. Use a locale-free, case-folded comparison and define empty as "no filter".

### 4.7 Tests

#### TST-MON-01 All tests are XCTest and several suites are named after features or fixes
- **Severity:** Low
- **Rules:** FR-49, FR-11
- **Where:** `ViaTests.swift`, `MultiUserTests.swift`, `RollbackTests.swift`, `PublicSuffixTests.swift:28` (`testCoUkIsNoLongerTheDomainOfBBC`), `MultiUserTests.swift:186` (`testSingleUserSnapshotFromBeforeThisChangeStillLoadsAsUserZero`), `TrafficStatsTests.swift:29` (`testDefaultTiersMatchVendorFileNames`)
- **Evidence:** 6 `XCTestCase` classes, no Swift Testing. Names refer to a fixed defect, "this change" and the vendor.
- **Why it matters:** the names record history rather than behaviour.
- **Fix direction:** rename by production type and behaviour sentence when moving to Swift Testing. Pin the legacy-snapshot behaviour under a name like `snapshotVersion1LoadsAsUserZero`.

#### TST-MON-02 No frozen byte fixture pins any persisted format
- **Severity:** Medium
- **Rules:** FR-23
- **Where:** `ViaTests.swift:29-60,95-145`, `MultiUserTests.swift:171-212`, `ConnectionHistoryTests.swift:178-202`
- **Evidence:** tests pin tag numbers (17, 33, 49, 65), version numbers (1, 2, 3) and hand-assembled legacy journal records. The legacy snapshot is built with the current encoder, not read from a committed file. Nothing pins the `OCTSNP01`/`OCTLOG01` headers and frame layout, the AAD (magic plus little-endian sequence), the HKDF label of the generation file, the 48-byte generation layout, the `CounterKind`, `Outcome` and `Kind` raw values that are persisted inside keys and tags, or the `ConnectionHistory` envelope and `Codable` field set. `testChunkedPlaintextMatchesTheWholeStateEncoder` compares against `JSONEncoder` over the same Swift types, so adding a field changes both sides.
- **Why it matters:** a refactor that changes the AAD or reorders `CounterKind` passes every test and makes every existing store unreadable (`wrongKeyOrCorrupt`). Adding a stored property to `UserState` or `ConnectionDescriptor` breaks `restore` of existing archives and the daemon then fails `prepare` ([`DaemonRuntime.swift:187`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L187)).
- **Fix direction:** commit one small fixture per format (snapshot v1, v2, v3, a three-record journal, a generation file, a history archive) made with a fixed key and salt, and a test that decodes each and re-encodes the snapshots byte for byte. Pin the enum raw values in a table test.

#### TST-MON-03 The 1-million-event test is hermetic but slow and untimed
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`TrafficStatsTests.swift:465-505`](../../../traffic-stats/Tests/TrafficStatsTests/TrafficStatsTests.swift#L465)
- **Evidence:** in memory, seeded xorshift, no network, no disk, so it is hermetic and deterministic. `Verification/monitor-tests-3.log:112` records 11.1 s of a 16.2 s suite. It prints `PERF` lines and asserts no time bound. Lines 469-470 (`let rng = SystemRandomNumberGenerator(); _ = rng`) are dead.
- **Why it matters:** every `swift test` pays for it, and the number is never checked, so a slowdown goes unnoticed.
- **Fix direction:** keep a 50,000-event conservation test in the default run (same assertions: byte sums, bucket bound, window equality). Move the 1M run to a tagged performance test with a generous bound. Delete the dead lines.

#### TST-MON-04 `TrafficStatsTests` is a 433-line class with copied helpers
- **Severity:** Low
- **Rules:** FR-11, FR-49
- **Where:** [`TrafficStatsTests.swift:17-506`](../../../traffic-stats/Tests/TrafficStatsTests/TrafficStatsTests.swift#L17), `tempDir()` at `TrafficStatsTests.swift:21`, `RollbackTests.swift:14`, `MultiUserTests.swift:14`, `ViaTests.swift:15`
- **Evidence:** five `MARK` sections (Tiers, Counters and queries, Hidden connections, Persistence, Performance) in one class. `tempDir()` is copied into four classes and the event builders (`openEv`, `ev`, `open`) three times. A fixed clock exists twice (`clk`, `fixedClock`).
- **Why it matters:** one failing helper edit needs four fixes.
- **Fix direction:** suites per production type (`UserTrafficHistory`, `TrafficHistory`, `PersistentTrafficHistory`, `PublicSuffixList`) and a shared test-support target for the temp directory, clock and event builders.

#### TST-MON-05 The write-failure paths have no tests
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** `RollbackTests.swift:187-209` (a failing counter) is the only injected failure.
- **Evidence:** torn tails, reordering, key errors and rollback are covered. A failing journal write, a failing truncate, a failing `writeLog` after the snapshot rename, a full disk on `store` and a failing directory sync are not, because nothing can inject them (DIP-MON-01).
- **Why it matters:** BUG-MON-01 and BUG-MON-02 live in these paths.
- **Fix direction:** after the file port exists, one test per failure with the expected state afterwards: recording continues or reports a typed, recoverable error.

#### TST-MON-06 Suffix tests depend on the real list and miss the slow parse path
- **Severity:** Low
- **Rules:** FR-49
- **Where:** `PublicSuffixTests.swift:6` (`PublicSuffixList.bundled!`), `PublicSuffixTests.swift:146`
- **Evidence:** most assertions use the pinned list, so updating it can change expectations (for example `amazonaws.com`). The U+2028 and U+0085 path of `init(parsing:)` has no test (see CC-MON-09).
- **Why it matters:** a routine list refresh should not need test edits, and a test of an algorithm should use a small synthetic list (`testSyntheticListCoversAllRuleKinds` already does).
- **Fix direction:** keep the real-list tests as a small set tagged by the update procedure, and cover the rest with synthetic lists.

### 4.8 Defects

#### BUG-MON-01 A failed `compact()` leaves the actor with a closed journal handle
- **Severity:** Medium
- **Verdict:** Confirmed
- **Rules:** FR-20, FR-38
- **Where:** [`PersistentTrafficHistory.swift:197-207`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L197)
- **Evidence:**
  ```
  lastSeq = next; snapshotSeq = next
  try handle.close()
  try Self.writeLog(header: logURL, dir: directory, durable: durable)
  handle = try FileHandle(forWritingTo: logURL); try handle.seekToEnd(); logBytes = 8
  ```
- **Trace:** the snapshot rename succeeds and `lastSeq` advances. The handle is closed. `writeLog` throws (create, write, sync or rename fails, for example disk full). The function exits and `handle` still refers to the closed file. Every later `append` writes to a closed handle, throws `io("journal append failed")`, and `ingest`, `advance` and `recordRuleMatch` all fail until the process restarts. `TrafficStatsHub.process` only counts `droppedJobs` and `status()` still reports `ok`.
- **Fix direction:** open the new log first, then swap the handle, then close the old one. The port from DIP-MON-01 makes it testable.

#### BUG-MON-02 `append` ignores a failed truncate and can bury later records behind a torn one
- **Severity:** Low
- **Verdict:** Plausible
- **Rules:** FR-38, FR-20
- **Where:** [`PersistentTrafficHistory.swift:232-238`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L232)
- **Evidence:** `try? handle.truncate(atOffset: UInt64(logBytes)); try? handle.seek(toOffset: UInt64(logBytes))`.
- **Trace:** a write that fails halfway leaves a partial record. If the truncate also fails, the next `append` writes after the partial bytes (the seek failed too) and `lastSeq` was not advanced. On recovery the scan stops at the torn record and truncates everything after it, including later records that were acknowledged. It needs a write failure followed by a truncate failure, which depends on the file system.
- **Fix direction:** if the repair fails, mark the store failed and refuse further appends until reopened.

#### BUG-MON-03 Flows that never report `closed` are never retired and later exhaust the table
- **Severity:** Medium
- **Verdict:** Plausible
- **Rules:** FR-04
- **Where:** [`ConnectionHistoryStore.swift:80`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L80), [`170-175`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L170)
- **Evidence:** `maintain` drops a visible flow only when `latest.closed && latest.observedAt < cutoff`. A flow with `latest == nil` or an open `latest` stays. `open` throws `capacityExceeded` at `maximumVisibleFlows` (10,000). Hidden baselines follow the same filter, so a hidden flow without a close also stays.
- **Trace:** if a provider restarts or a close report is lost, its flows remain forever. After 10,000 such flows `history.open` throws in `ProviderIPC.report` ([`ProviderIPC.swift:239`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L239)), which aborts the function before `traffic?.recordTraffic` runs ([`ProviderIPC.swift:247`](../../../policy-service/Sources/PolicyService/ProviderIPC.swift#L247)), so TrafficStats also stops receiving byte counts for new flows. TrafficStats has no such leak: `sweep` retires open connections by `lastSeen`.
- **Fix direction:** retire open flows idle longer than `closedDetailRetentionSeconds` the way `sweep` does, and let a history failure not abort the statistics feed.
- **Status:** done in wave 5. One store, and `sweep` retires an open row 3 days after its last traffic whether or not the table is full. A closed provider connection and a `retire` call close the rows of the flows that never reported closed (`ProviderFlowSession.close` and `retire` through `TrafficRecorder`), and the hub cannot fail a report, so no store failure stops the statistics feed (invariants.md K31). Tests: `ProviderCloseClosesItsFlowsTests` and `ReportFeedsStatisticsWithoutHistoryTests` in `policy-service/Tests/PolicyServiceTests/ReportFeedTests.swift`.

#### BUG-MON-04 The persisted watermark makes a backwards clock step stop recording
- **Severity:** Medium
- **Verdict:** Plausible
- **Rules:** FR-33
- **Where:** [`ConnectionHistoryStore.swift:165-168`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L165)
- **Evidence:** `guard now >= next.watermark else { throw HistoryError.staleObservation }`. `open`, `observe`, `hide`, `snapshot` and `prune` all call `maintain` first. The watermark is part of the saved archive.
- **Trace:** if the wall clock is set backwards (a wrong clock corrected, sleep resume, a large NTP step), every call throws until real time passes the stored watermark. A clock that was wrong by a day stops history for a day, and across a restart for as long again. The README puts the duty on the host and the service does not handle it. The snapshot call uses a second clock (DIP-MON-02), so a UI read can fail while a report succeeds.
- **Fix direction:** clamp `now` to the watermark for maintenance and record the skew, as `TrafficHistory.advance` already does by ignoring older times.
- **Status:** done in wave 5, by removal. The store has one clock and `Int64` seconds. It places an event by its own time and never refuses one because it is older than the watermark; an event more than `maxFutureSkew` ahead of the wall clock is refused before it is journaled, and the daemon keeps no saved watermark of its own.

#### BUG-MON-05 `bump` and `unbump` disagree at the key cap, so `hide` can subtract from the wrong key
- **Severity:** Low
- **Verdict:** Plausible
- **Rules:** FR-04
- **Where:** [`UserTrafficHistory.swift:121-138`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L121)
- **Evidence:** `bump` redirects a key to slot 0 of its kind ("(other)") when the bucket holds `maxKeysPerBucket` keys and the key is absent. `unbump` redirects only if the key is absent now.
- **Trace:** with 50,000 keys in one bucket, connection A's process key is redirected to "(other)". Later another connection adds that same key to the bucket (after some key was removed by a hide). Hiding A now subtracts from the key and leaves "(other)" too high. It needs a full bucket (a one-second bucket would need 50,000 distinct keys in a second, a 600-second bucket 50,000 in ten minutes).
- **Fix direction:** record in the ledger which slot each contribution went to, or on overflow always credit the same slot kind and subtract from it.
- **Status:** done in wave 5. The ledger keeps, per slot and key, the share that went to the kind's "(other)" key (`Conn.overflowed`), `unbump` subtracts it from there, and per-user snapshot version 4 persists it, so a hide after a restart takes the share from the right key. Tests: `KeyCapHideTests` and `SnapshotUpgradeTests.testHideAfterARestoreTakesTheOverflowShareFromOther`.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| `Counters` with saturating add and floor-zero subtract | Totals never trap or wrap, and subtract never underflows | [`Model.swift:3-28`](../../../traffic-stats/Sources/TrafficStats/Model.swift#L3) |
| Per-connection ledger so `hide` is exact | Hide removes what ingestion added, per slot and key, and releases unused names | [`UserTrafficHistory.swift:40-42`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L40), `TrafficStatsTests.testHideAfterRollupSubtractsExactly` |
| "Each sample lives in one tier" roll-up | Window sums never double count and memory stays bounded | [`UserTrafficHistory.swift:140-165`](../../../traffic-stats/Sources/TrafficStats/UserTrafficHistory.swift#L140), `testMemoryStaysBoundedOverLongRun` |
| Bounds-checked byte reader | Every count is checked against remaining input before allocating | [`Codec.swift:40-89`](../../../traffic-stats/Sources/TrafficStats/Codec.swift#L40), truncation loops in the snapshot tests |
| Journal with authenticated sequence numbers | Reordering, splicing and replay fail, a torn tail is truncated and reported | [`PersistentTrafficHistory.swift:84-116`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L84), `testRecordsCannotBeReorderedOrSpliced` |
| Anti-rollback counter behind a one-method-pair port | Hosts can place the counter outside the backup scope, and the limits are stated plainly | [`Generation.swift:12-16`](../../../traffic-stats/Sources/TrafficStats/Generation.swift#L12), `testExternalCounterSurvivesAWholeDirectoryRestoreWhereTheDirectoryFileDoesNot` |
| Wrong key never touches files | The snapshot is opened first to prove the key before the counter is read | [`PersistentTrafficHistory.swift:68-70`](../../../traffic-stats/Sources/TrafficStats/PersistentTrafficHistory.swift#L68), `testWrongKeyDoesNotDamageFiles` |
| Version numbers chosen not to collide | A bare per-user snapshot and the multi-user container are told apart by the first byte | [`Snapshot.swift:59-66`](../../../traffic-stats/Sources/TrafficStats/Snapshot.swift#L59), `testVersionNumbersDoNotCollide` |
| Copy, mutate, validate, commit in the flow store | A failed operation never leaves partial state | [`ConnectionHistoryStore.swift:159-164`](../../../traffic-stats/Sources/ConnectionHistory/ConnectionHistoryStore.swift#L159), `testCapacityAndTimelineFailureDoNotPartiallyMutate` |
| Partitions per user with a shared clock | A connection id can repeat across users and a quiet user's data still ages out | [`TrafficHistory.swift:14-83`](../../../traffic-stats/Sources/TrafficStats/TrafficHistory.swift#L14), `MultiUserTests` |
| Pinned suffix list with a hash and size record | The data is verifiable and the update procedure is written down | [`PublicSuffixList.swift:172-187`](../../../traffic-stats/Sources/TrafficStats/PublicSuffixList.swift#L172), `public_suffix_list.source.json`, `testBundledListIsPinnedWithSourceAndHash` |
| Pure core takes `at` from the event | No wall clock in `TrafficHistory`, so replay is deterministic and tests need no clock | [`Model.swift:126-128`](../../../traffic-stats/Sources/TrafficStats/Model.swift#L126) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | N/A | No application-wide aggregate. The module is a library. |
| FR-02 | Supported | Largest type has 13 stored properties (`PersistentTrafficHistory`). Under the 15 limit. |
| FR-03 | Partial | The pure/performing split exists at the module level (`TrafficHistory` pure, `PersistentTrafficHistory` performs). Inside, `init` and `applyEvent` mix both (SRP-MON-02, SRP-MON-03). |
| FR-04 | Partial | Two history stores, two atomic writers, two query surfaces, two suffix policies (SRP-MON-06, SRP-MON-07, SRP-MON-08, DIP-MON-03). |
| FR-05 | N/A | No multi-state flow. |
| FR-06 | Supported | No follow-up call is needed for correctness. |
| FR-07 | Supported | Outcomes are return values (`RejectReason?`, `IngestReport`). |
| FR-08 | N/A | No views. |
| FR-09 | Supported | Getters are pure. `ConnectionHistoryStore.snapshot` mutates `state` (watermark, prune) but is a method, not a getter. |
| FR-10 | Open | Display text in logic and in snapshots (CC-MON-03). |
| FR-11 | Partial | One concept per file mostly. `ConnectionHistoryStore.swift` mixes four. Suites named after features (SRP-MON-05, TST-MON-01). |
| FR-12 | N/A | No screens. |
| FR-13 | Partial | 3 `default:` over `CounterKind`. External bytes are mapped once at the boundary (OCP-MON-01). |
| FR-14 | Partial | Journal operations and tier definitions are declared more than once (OCP-MON-02, SRP-MON-07). |
| FR-15 | N/A | No JavaScript. |
| FR-16 | N/A | Not a data source. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No reusable component. |
| FR-19 | Open | `GenerationCounterStore` has five conformers and no shared suite (LSP-MON-01). |
| FR-20 | Partial | TrafficStats reads throw and nothing is overwritten. Writes throw. Open at `PublicSuffixList.bundled` and in the closed-handle and swallowed-truncate paths (CC-MON-08, BUG-MON-01, BUG-MON-02). |
| FR-21 | Supported | No protocol extension defaults. |
| FR-22 | Supported | No `Identifiable` types and no `hashValue` keys. |
| FR-23 | Partial | Snapshot versions 1/2/3 and journal tags are versioned and tested, `ConnectionHistory` has an authenticated envelope version. No frozen fixtures and no pinned raw values (TST-MON-02). Dates are explicit (Unix seconds, milliseconds in the flow archive). |
| FR-24 | Partial | 2 `@unchecked Sendable` in `Generation.swift`, one of them with a lock. Not in an allow-listed primitives file. |
| FR-25 | N/A | No views or models. |
| FR-26 | Supported | Protocols have 1 or 2 requirements. |
| FR-27 | N/A | Not observable services. |
| FR-28 | Partial | No `[String: Any]` in sources. `public` includes test-only members (ISP-MON-01). |
| FR-29 | Supported | Pure code takes domain values. |
| FR-30 | Partial | A default argument constructs a file counter (DIP-MON-04). |
| FR-31 | Open | `PublicSuffixList.bundled` global read by the pure core (DIP-MON-03). |
| FR-32 | Open | 10 `FileManager.default` sites, POSIX calls, `Bundle.module`, no port (DIP-MON-01). |
| FR-33 | Partial | Closures and `now:` parameters exist. 5 live `Date()` defaults, two time types (DIP-MON-02). |
| FR-34 | Supported | Both products depend on nothing in the repository. |
| FR-35 | N/A | No remote provider. |
| FR-36 | Partial | `InMemoryGenerationCounter` is a public fake in a production target (ISP-MON-01). |
| FR-37 | Partial | Typed enums in both modules, but free-text payloads and untyped `throws` (CC-MON-05). |
| FR-38 | Open | 10 `try?`, none commented (CC-MON-02). |
| FR-39 | Supported | No `Task`, no sleeps in production. |
| FR-40 | Partial | File names, magics and format strings repeated (CC-MON-07). |
| FR-41 | Open | 16 lines over 160 in sources, `decodeSnapshot` 91, init 80, `applyEvent` 62, init with 8 parameters (CC-MON-01, SRP-MON-02, SRP-MON-04). |
| FR-42 | Partial | "History", "statistics" and "monitor" name two stores. |
| FR-43 | Partial | Caps are on `HistoryConfiguration` and `HistoryLimits`. Bit layout, chunk sizes and file limits are bare (CC-MON-04). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Many comments state the rule. Some carry history or vendor notes, and process files are in the module (CC-MON-06). |
| FR-46 | Partial | One locale-dependent filter (CC-MON-10). |
| FR-47 | Partial | Dead types and white-box members in production (ISP-MON-01). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Partial | Hermetic, no sleeps, strong behaviour tests. XCTest only, one slow test, no fault injection, no byte fixtures (TST-MON-01 to TST-MON-05). |

## 7. Proposed fix order for this area

1. **Characterize the formats.** Commit the byte fixtures for snapshot v1, v2, v3, a journal, the generation file and the history archive, and pin `CounterKind`, `Outcome` and `Kind` raw values. Closes TST-MON-02. No production change.
2. **Fix the two cheap defects with tests first.** Open the new log before closing the old handle (BUG-MON-01) and make a failed repair in `append` fatal for the store (BUG-MON-02). Write the failing tests with a throwaway file wrapper, then replace it in step 6. Closes the defects and the first half of TST-MON-05.
3. **Retire stale flows and clamp the watermark** in `ConnectionHistoryStore`, and stop `ProviderIPC.report` from skipping the statistics feed on a history error (BUG-MON-03, BUG-MON-04). Needs the owner decision in step 8.
4. **Small mechanical clean-ups.** Real `try` for the partition init, commented or logged `try?`, `default:` lists, named layout constants, one `StoreLayout`, display text out of the core, line widths. Closes CC-MON-01, CC-MON-02, CC-MON-03, CC-MON-04, CC-MON-07, OCP-MON-01.
5. **Domain grouping as an injected value.** `DomainGrouper` protocol, journal the derived domain, typed load result, one policy for the app. Closes DIP-MON-03, CC-MON-08, CC-MON-09 and the replay concern.
6. **File port.** `StoreFiles` with the real adapter and a fault-injecting fake, one `AtomicFile.replace`, one clock type, required generation protection. Closes DIP-MON-01, DIP-MON-02, DIP-MON-04, SRP-MON-06, TST-MON-05, and CC-MON-05 with typed I/O errors.
7. **Split by responsibility.** `JournalFrame` and a pure recovery plan (SRP-MON-02), per-section snapshot codecs (SRP-MON-04, OCP-MON-02), `KeyTable` and `TierBuckets` (SRP-MON-01), `applyEvent` stages (SRP-MON-03), `HistoryState.swift` and `HistoryValidation.swift` (SRP-MON-05). Each step keeps the fixtures from step 1 green.
8. **Owner decision on the two stores** (SRP-MON-07), then one query surface (SRP-MON-08), unused types removed (ISP-MON-01) and a shared counter contract suite (LSP-MON-01).
9. **Move tests** to Swift Testing by production type with shared test support, a 50,000-event conservation test in the default run, the 1M run tagged (TST-MON-01, TST-MON-03, TST-MON-04, TST-MON-06). `forgetRule` batching and the locale-free filter (CC-MON-10) go with the first behaviour change.

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `TrafficStats/UserTrafficHistory.swift` | `UserTrafficHistory` (type) | 301 | split planned | One aggregate, but `KeyTable` and `TierBuckets` leave as value types with their own tests. Ingestion, hide and the ledger stay together. |
| `TrafficStats/UserTrafficHistory.swift` | `applyEvent` (line 236) | 62 | split planned | Becomes `validate`, `admitOpen` (pure decision) and one function per kind. The switch stays. |
| `TrafficStats/Snapshot.swift` | `decodeSnapshot` (line 104) | 91 | split planned | One format, but encode and decode move into per-section codecs side by side. The size report's "strong reason" applies to a straight sequence, not to a format held in two halves. |
| `TrafficStats/PersistentTrafficHistory.swift` | `init` (line 49), not in the size report | 80 | split planned | `JournalFrame`, a pure recovery plan, and an init that performs it. |
| `TrafficStats/PublicSuffixList.swift` | `Punycode.encode` (line 195) | 41 | one concept | RFC 3492 is one straight algorithm. It is a private step of host normalisation for suffix lookup, so it stays in `PublicSuffixList.swift` with its known-vector test. |
| `TrafficStats/PublicSuffixList.swift` | `PublicSuffixList` (type and file, 184) | 184 | one concept | Host in, registrable domain out: parse, normalise (Punycode), look up, load the pinned copy. Under the size triggers. |
| `ConnectionHistory/ConnectionHistoryStore.swift` | file, `validateState` (line 232) | 253, 37 | split planned | `HistoryState.swift` and `HistoryValidation.swift` leave the file, since persisted shapes and checks change for different reasons than the actor. `validateState` itself is one invariant check. |
| `Tests/TrafficStatsTests/TrafficStatsTests.swift` | file and `TrafficStatsTests` (type) | 445, 433 | split planned | One suite per production type plus shared test support. Sections already exist as `MARK` lines. |
| `Tests/TrafficStatsTests/TrafficStatsTests.swift` | `testIngestOneMillionSyntheticEvents` (line 465) | 41 | split planned | A 50,000-event conservation test for the default run, the 1M run as a tagged performance test. |
