# Subscriptions (SubscriptionUpdater)

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 29 findings below, 15 are closed,
> 14 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#sub). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `subscription-updater/` (target `SubscriptionUpdater`, its tests, `Package.swift`). 9 files, 1,470 lines (816 source in 6 files, 641 tests in 2 files, 13 manifest). The package depends only on `clone` (`PolicyCore`). It is compiled in Swift 5 language mode ([`Package.swift:10-11`](../../../subscription-updater/Package.swift#L10)). The only production consumer is `daemon-host/` (`DaemonRuntime`, `SubscriptionManager`, `SubscriptionScheduler`).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | `SubscriptionUpdater.update` interleaves decisions and I/O, and `Lists.swift` holds five concepts. The other files are tight. |
| O Open/closed | Mixed | A new list format needs edits in five places, and `parseCounts` is a stringly vocabulary. The `ContentFormat` switch has no `default:`. |
| L Liskov substitution | Good | One real protocol (`SubscriptionFetching`) with one production conformer. Nothing found that breaks substitution. |
| I Interface segregation | Mixed | The updater actor serves three consumers with nine methods and the daemon bypasses part of it by reading the store directly. |
| D Dependency inversion | Weak | No transport port, `FileManager.default` on six lines, a test hook shipped in production, three `@unchecked Sendable`, Swift 5 mode forced by a retroactive conformance. |
| Clean code | Mixed | Careful security behaviour (HTTPS only, streaming caps, last-good rules). But 22 source lines over 160 characters, English prose persisted as state, and four small defects. |
| Tests | Mixed | 37 tests, no sleeps, injected clock. But XCTest only, inline strings instead of fixtures, and no pin on persisted rule IDs or on a corrupt store. |

## 1. Summary

- **The network edge is fail-closed and well specified.** `HTTPSFetcher` accepts HTTPS only, re-validates every redirect target, caps the body on declared length and while streaming, uses an ephemeral session and a TLS 1.2 floor ([`Fetcher.swift:37-68`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L37), [`Fetcher.swift:90-112`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L90)). A failed update keeps the last good rules ([`Updater.swift:100-108`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L100)). Keep all of it.
- **There is no transport port.** `HTTPSFetcher` builds its own `URLSession`, applies the response policy (status, 304, content type) in the same function, and ships a `protocolClasses` field that exists only so tests can inject `URLProtocol` stubs ([`Fetcher.swift:34`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L34)). See DIP-SUB-01.
- **`update(id:policy:force:)` decides and does in one function of 42 lines (about 38 of code).** The success, not-modified and failure state changes are written out three times, each followed by a hand-built `UpdateResult` ([`Updater.swift:68-109`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L68)). The function also commits "success" to disk before the caller has applied the rules (BUG-SUB-05). See SRP-SUB-01.
- **`Lists.swift` is five concepts in one file** (shared text helper, Adblock parser, IP text helper, address-list parser, rule-ID hashing). Each changes for a different reason and each is testable alone ([`Lists.swift:7-274`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L7)).
- **The parsers are pure and well shaped.** They take `Data`, return a counted result and never guess ("counted, never guessed at"). `ContentFormat` is an enum and its switch has no `default:` ([`Updater.swift:126-157`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L126)). Tests use short inline lists, not fixture files from real lists.
- **Four small defects were traced.** CRLF lists get doubled line numbers (BUG-SUB-02, verified by running `components(separatedBy: .newlines)` on `"a\r\nb\r\nc"`, which returns five elements). Adblock rule IDs differ from the plain-list IDs the comment says they match (BUG-SUB-03). `$important` blocks are dropped by ordinary exceptions (BUG-SUB-04). A cancelled fetch is recorded as a failure with backoff (BUG-SUB-01).
- **Errors are typed but carry prose, and the prose is persisted.** `FetchError` has English `errorDescription` strings in a non-UI module ([`Model.swift:98-110`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L98)). `update` stores the text in `SubscriptionState.lastError` ([`Updater.swift:103-104`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L103)). Untyped `PolicyError.invalid(String)` is thrown for validation (CC-SUB-03).
- **The module forces Swift 5 mode.** `RuleImportStrategy` (owned by `PolicyCore`) is made `@unchecked Sendable` here with a retroactive conformance ([`Model.swift:4`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L4)), and two more `@unchecked Sendable` classes guard state with locks ([`Store.swift:8`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L8), [`Fetcher.swift:71`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L71)). See DIP-SUB-04.
- **Code is dense.** 22 source lines exceed 160 characters (33 with tests), worst [`Updater.swift:121`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L121) at 268, [`Content.swift:13`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L13) at 241, [`Model.swift:27`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L27) at 224. 70 source lines exceed 120.
- **One fact has two owners across modules.** The subscription phase (`neverUpdated`, `upToDate`, `failing`, `disabled`) is computed in the updater ([`Updater.swift:120`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L120)) and again in the daemon ([`SubscriptionManager.swift:71`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L71)), which ignores `UpdateResult.status` (CC-SUB-06).
- **Tests are hermetic but narrow in kind.** No sleeps (clock injected through `MutableClock`), temp directories, `URLProtocol` stubs. But no test of a corrupt store, of cancellation, of CRLF line numbers, or of the persisted rule-ID format.

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Model.swift` | 90 | `SubscriptionKind`, `SubscriptionConfig`, `SubscriptionState`, `SubscriptionRecord`, `SubscriptionPhase`, `SubscriptionStatus`, `UpdateOutcome`, `UpdateResult`, `FetchError`, retroactive `Sendable` | Persisted values, status values, fetch errors with prose | `PolicyCore` | Mixed: values and the error type with its English text share one file. |
| `Updater.swift` | 153 | `BackoffPolicy`, `SubscriptionUpdater` (actor) | Management, schedule queries, one update, state transitions, format dispatch, apply | `SubscriptionStore`, `SubscriptionFetching`, parsers, `RuleImporter` | Mixed: SRP-SUB-01. |
| `Lists.swift` | 220 | `ListText`, `AdblockParseResult`, `AdblockListParser`, `IPAddressText`, `AddressListEntry`, `AddressListParseResult`, `AddressListParser` | Line splitting, rule IDs, two list formats, C-library address parsing | `CryptoKit`, `HostnameNormalizer` | Weak: five concepts, SRP-SUB-02. Each part is individually clean. |
| `Content.swift` | 43 | `ContentFormat`, `LSRulesParser`, `ContentSniffer`, `LSRulesParsers` | Decide a body's format, wrap the `.lsrules` importer | parser internals | Good in size. The sniffer reads parser internals (`AdblockListParser.cosmeticMarkers`, `AddressListParser.looksLikeAddressList`). |
| `Store.swift` | 59 | `SubscriptionStore` (`@unchecked Sendable`) | JSON records and last-good rule sets, locking, atomic writes, permissions | `FileManager.default`, `CryptoKit` | Good: one aggregate, one directory. DIP-SUB-02 and CC-SUB-05 apply. |
| `Fetcher.swift` | 112 | `FetchRequest`, `FetchResponse`, `SubscriptionFetching`, `FetchLimits`, `HTTPSFetcher`, `Collector` | Port, limits, session setup, status policy, redirect policy, size caps, completion mapping | `URLSession` | Mixed: DIP-SUB-01. |
| `SubscriptionUpdaterTests.swift` | 327 | `StubProtocol`, `MutableClock`, `SubscriptionUpdaterTests` | Fetcher, updater, store, sniffer and backoff tests | all | Mixed: pins five production types (TST-SUB-04). |
| `ListFormatTests.swift` | 246 | `ListFormatTests` | Adblock, address list and sniffer tests | parsers | Good. Inline strings only (TST-SUB-02). |

## 3. Responsibility maps of the major types

### 3.1 `SubscriptionUpdater` ([`Updater.swift:17-179`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L17), actor, 5 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Subscription management (add, remove, set active) | [`30-47`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L30) | none | `SubscriptionStore`, clock |
| Schedule queries (`statuses`, `dueIDs`, `nextWake`) | [`48-54`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L48) | none | store, clock |
| Run a batch (`updateDue`) | [`58-65`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L58) | local `current` policy | `update` |
| Orchestrate one update (validate URL, fetch, branch) | [`68-109`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L68) | local `state` | fetcher, store |
| State transitions (success, not-modified, failure, backoff) | [`85-96`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L85), [`101-105`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L101) | `SubscriptionState` | `BackoffPolicy` |
| Status projection | [`119-122`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L119) | none | none |
| Format dispatch, kind policy, count dictionaries | [`124-158`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L124) | none | `ContentSniffer`, three parsers, `LSRulesParser` |
| Apply to the policy (groups, disabled carry-over, new allow rules) | [`163-178`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L163) | none | `RuleImporter` |

**Verdict.** Eight jobs in one actor, but they are small and the actor owns no state of its own (all state is in the store). It is one concept (run subscriptions) with two seams worth cutting: the pure state transitions and the format dispatch.

### 3.2 `HTTPSFetcher` and `Collector` ([`Fetcher.swift:31-126`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L31))

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| URL policy (HTTPS, no credentials) | [`38`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L38), [`93`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L93) | none | `BlocklistParser` |
| Session configuration (ephemeral, TLS floor, timeouts) | [`39-45`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L39) | none | `URLSessionConfiguration` |
| Conditional request headers | [`46-50`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L46) | none | none |
| Cancellation bridge | [`55-59`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L55) | none | `Collector` |
| Response policy (304, 200, other) | [`60-67`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L60) | none | `FetchError` |
| Redirect cap and downgrade refusal | [`90-97`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L90) | `redirects` | `Collector` |
| Declared-length and streamed body caps | [`99-112`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L99) | `data`, `failure` | `Collector` |
| Completion and error mapping | [`114-126`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L114) | `finished`, `continuation` | `Collector` |

**Verdict.** Transport and response policy are mixed in `fetch`. `Collector` is a coherent delegate (lock-protected, single completion). Cut the response policy out and put a transport behind a port (DIP-SUB-01).

## 4. Findings

### 4.1 Single responsibility

#### SRP-SUB-01 `SubscriptionUpdater.update` decides state transitions and also performs the I/O sequence
- **Severity:** Medium
- **Rules:** FR-03, FR-41
- **Where:** [`Updater.swift:68-109`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L68)
- **Evidence:** the success branches repeat the same bookkeeping and the same result construction.
  ```swift
  state.lastSuccess = now; state.lastError = nil; state.consecutiveFailures = 0
  state.nextDue = now.addingTimeInterval(record.config.updateInterval)
  try save(state, id: id)
  return UpdateResult(policy: next, status: status(SubscriptionRecord(config: record.config, state: state)), outcome: .notModified)
  ```
  Lines 85-88 and 94-98 differ only in four fields, and the catch repeats the result shape at line 107.
- **Why it matters:** the rules "what a success, a not-modified answer and a failure do to a subscription's state" cannot be tested without a fetcher, a store and a clock. A change to backoff or to `nextDue` has three places to edit.
- **Fix direction:** pure transitions on `SubscriptionState` (`recordingSuccess(at:interval:validators:counts:)`, `recordingNotModified`, `recordingFailure(at:backoff:error:)`) tested alone. `update` keeps fetch, parse, apply, persist.

#### SRP-SUB-02 `Lists.swift` holds five unrelated concepts
- **Severity:** Medium
- **Rules:** FR-11
- **Where:** [`Lists.swift:7`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L7) (`ListText`), [`:52`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L52) (`AdblockListParser`), [`:152`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L152) (`IPAddressText`), [`:199`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L199) (`AddressListParser`)
- **Evidence:** 274 lines, 7 top-level types, four `// MARK:` sections that each could be tested alone. `IPAddressText` wraps `inet_pton` and `inet_ntop`, `ListText.ruleID` hashes persisted identifiers, the two parsers share only `ListText.lines`.
- **Why it matters:** the Adblock parser and the address parser change for different reasons (list-format evolution versus network semantics), and rule-ID derivation is a persisted format that deserves its own file and a golden test.
- **Fix direction:** one file per concept, named after it: `AdblockListParser.swift`, `AddressListParser.swift`, `IPAddressText.swift`, `ListText.swift` (lines and rule IDs). This is not a size split. The file is under 400 lines.

#### SRP-SUB-03 `SubscriptionUpdater` persists "success" before the caller has applied the rules
- **Severity:** Medium
- **Rules:** FR-03, FR-06
- **Where:** [`Updater.swift:89-98`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L89), consumer [`SubscriptionScheduler.swift:128-137`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L128)
- **Evidence:** in the `.content` branch the updater writes last-good rules and the new `etag`, `lastSuccess`, `ruleCount` and `nextDue` ([`Updater.swift:92-97`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L92)) and returns `.updated`. Only then does the daemon call `configuration.replaceGroupRules`. A failed apply is remembered in the in-memory dictionary `unapplied` ([`SubscriptionScheduler.swift:38`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L38)).
- **Why it matters:** two owners of one fact ("this version is live"). See BUG-SUB-05 for the consequence after a restart.
- **Fix direction:** `update` returns a pending result that carries the new state, and the caller commits it after the policy write succeeds (or the updater takes an `apply` closure and commits after it).

### 4.2 Open/closed

#### OCP-SUB-01 A new list format needs edits in five places
- **Severity:** Medium
- **Rules:** FR-14, FR-18
- **Where:** [`Content.swift:4`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L4) (`ContentFormat`), [`Content.swift:28-30`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L28) (sniff order), [`Updater.swift:126-157`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L126) (parse switch), [`Updater.swift:141-150`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L141) (count keys), and the app's label table ([`Subscriptions.swift:23-26`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L23))
- **Evidence:** the three list branches of `parse` each open with the same guard (`guard config.kind == .blocklist else { throw ... }`, lines 128, 135, 146) and each builds its own count dictionary. The sniffer calls `AdblockListParser.cosmeticMarkers` and `AddressListParser.looksLikeAddressList` directly.
- **Why it matters:** the README states it: "a switch over it in the service must add those cases". Every format round has to touch the updater actor, which owns unrelated work.
- **Fix direction:** one descriptor per format (`sniff(head:) -> Bool`, `parse(data:groupID:) -> ParsedList`) registered in one list that the sniffer and the updater iterate. The kind guard moves to one place.

#### OCP-SUB-02 `parseCounts` is an unregistered stringly vocabulary
- **Severity:** Medium
- **Rules:** FR-14, FR-15, FR-40
- **Where:** [`Model.swift:51`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L51), writers [`Updater.swift:141-150`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L141), reader [`Subscriptions.swift:24`](../../../app/Sources/OpenConnectionKit/Models/Subscriptions.swift#L24)
- **Evidence:** `parseCounts: [String: Int]?` with keys `"cosmeticRulesIgnored"`, `"unsupportedRules"`, `"exceptions"`, `"removedByExceptions"`, `"unrepresentableExceptions"`, `"ipv4"`, `"ipv6"`, `"wholeSpaceRefused"` typed in one place and re-typed in the app and the tests. The daemon forwards the dictionary as `[String: Int]` ([`SubscriptionManager.swift:75`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L75)).
- **Why it matters:** a renamed key shows the raw key in the UI (the label helper falls back to it) and no test notices. The dictionary is also a persisted format.
- **Fix direction:** `enum ParseCount: String, Codable { case cosmeticRulesIgnored, ... }` with an `unknown(raw)` case, declared with the parsers that produce it, and `[ParseCount: Int]` in the state.

### 4.3 Liskov substitution

None found. Checked: `SubscriptionFetching` (one production conformer, no fakes, tests drive `HTTPSFetcher` through `URLProtocol`), `LSRulesParser` (a closure, one production value), the `Equatable` and `Sendable` conformances of the value types. FR-19 is N/A until a second conformer exists (DIP-SUB-01 creates one).

### 4.4 Interface segregation

#### ISP-SUB-01 The updater actor has nine public methods for three consumers, and the daemon reads the store behind it
- **Severity:** Medium
- **Rules:** FR-26, FR-47
- **Where:** [`Updater.swift:30-109`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L30), [`SubscriptionManager.swift:16`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L16), [`:21`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L21), [`:34`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L34), [`:52`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L52), [`:65`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L65)
- **Evidence:** management (`add`, `remove`, `setActive`), scheduling (`dueIDs`, `nextWake`) and updating (`update`) share one type. `SubscriptionManager.init` takes both `updater` and `store` and calls `store.load()` four times. `statuses()` and `updateDue(policy:)` have no production caller (checked in `daemon-host/`, `policy-service/`, `app/`, `cli/`).
- **Why it matters:** two access paths to one aggregate (the actor and the raw store), plus two public methods that only tests use.
- **Fix direction:** separate capabilities (`SubscriptionCatalog`, `SubscriptionSchedule`, `SubscriptionRunner`), expose records through the catalog only, and delete or move test-only members.

### 4.5 Dependency inversion

#### DIP-SUB-01 The fetcher owns its transport, and a test hook ships in production
- **Severity:** Medium
- **Rules:** FR-35, FR-36, FR-37, FR-47
- **Where:** [`Fetcher.swift:31-68`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L31)
- **Evidence:**
  ```swift
  /// Tests inject URLProtocol stubs here. Production passes nil.
  public var protocolClasses: [AnyClass]?
  ```
  `fetch` builds the `URLSessionConfiguration`, the `URLSession` and the `Collector`, and then decides what 304, 200 and other statuses mean. `SubscriptionFetching` is the only abstraction and its one conformer does everything.
- **Why it matters:** the response policy (what is an acceptable answer from a list host) is a security rule with no unit test that does not go through a real `URLSession`. Cancellation is mapped to a `.transport` failure (BUG-SUB-01) because there is no `ProviderError` with a `.cancelled` case.
- **Fix direction:** an `HTTPTransport` port (request in, status, headers and bounded body out) with a `URLSession` adapter, a pure `ResponsePolicy` (304, 200, content type, size) with golden tests, `throws(FetchError)` with `.cancelled`, and a fake transport for tests. Remove `protocolClasses`.

#### DIP-SUB-02 `SubscriptionStore` calls `FileManager.default` on six lines
- **Severity:** Medium
- **Rules:** FR-32, FR-24
- **Where:** [`Store.swift:16`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L16), [`:31`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L31), [`:54`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L54), [`:60`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L60), [`:64`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L64), [`:66`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L66)
- **Evidence:** `fileExists`, `removeItem`, `createDirectory`, `setAttributes` and `Data(contentsOf:)` are called directly. The class is `@unchecked Sendable` and guards itself with an `NSLock` ([`Store.swift:8`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L8)).
- **Why it matters:** failure paths (disk full, permission denied, a half-written file) cannot be driven in tests, which is why there is no corrupt-store test.
- **Fix direction:** a small `FileStorage` port owned by this module (read, write atomically with mode, remove), a real adapter, an in-memory fake in tests, and an actor instead of lock plus `@unchecked`.

#### DIP-SUB-03 The clock default and optional parser default are built inside the initializer
- **Severity:** Low
- **Rules:** FR-30, FR-33, FR-06
- **Where:** [`Updater.swift:24`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L24), [`:152`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L152)
- **Evidence:** `clock: ... = { Date() }` (the only `Date()` in the module) and `lsrulesParser: LSRulesParser? = nil`. With the nil default every rule-group subscription fails at runtime with ".lsrules parser not configured". The daemon passes it ([`DaemonRuntime.swift:193`](../../../daemon-host/Sources/DaemonHost/DaemonRuntime.swift#L193)), so today it works.
- **Why it matters:** a forgotten argument silently disables a whole subscription kind.
- **Fix direction:** make both arguments required and keep the live clock in one live-clock file.

#### DIP-SUB-04 A retroactive `@unchecked Sendable` on a `PolicyCore` type forces Swift 5 mode
- **Severity:** Medium
- **Rules:** FR-24, FR-04
- **Where:** [`Model.swift:4`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L4), [`Package.swift:10-11`](../../../subscription-updater/Package.swift#L10), README "Open" section
- **Evidence:** `extension RuleImportStrategy: @retroactive @unchecked Sendable {}`. The README says the target is built in Swift 5 mode "because clone's `RuleImportStrategy` is not `Sendable`". `deployment/generate.py:96` repeats the choice for the Xcode build.
- **Why it matters:** strict concurrency is off for the whole module, including `SubscriptionStore` and `Collector`, which share mutable state under locks. The conformance belongs to the owner of the type.
- **Fix direction:** declare `Sendable` on `RuleImportStrategy` in `PolicyCore` (it is a plain enum of cases), delete the extension, switch the target to Swift 6, and move the lock-guarded classes to actors or the single allow-listed primitives file.

### 4.6 Clean code

#### CC-SUB-01 22 source lines exceed 160 characters
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** `Updater.swift` 24, 98, 120, 121, 138, 154, 166. `Fetcher.swift` 26, 38, 67, 90, 93, 99, 102. `Content.swift` 12, 13, 21. `Lists.swift` 88, 98. `Store.swift` 16, 68. `Model.swift` 27.
- **Evidence:** longest are [`Updater.swift:121`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L121) (268, a ten-argument initializer call), [`Content.swift:13`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L13) (241, five `||` conditions with a mixed `&&`), [`Model.swift:27`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L27) (224), [`Fetcher.swift:67`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L67) (207), [`Fetcher.swift:38`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L38) (206). 70 source lines exceed 120.
- **Why it matters:** the densest lines are the security checks (content-type refusal, redirect refusal), which are the lines a reviewer must read most carefully.
- **Fix direction:** one condition per line, named predicates (`isMarkup(declared:)`, `isBinary(head:)`), memberwise status construction.

#### CC-SUB-02 Two `try?` without a reason
- **Severity:** Low
- **Rules:** FR-38
- **Where:** [`Fetcher.swift:38`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L38), [`Fetcher.swift:93`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L93)
- **Evidence:** `(try? BlocklistParser.validateSubscriptionURL(...)) != nil` used as a Boolean check in a security guard. Both fail closed (the request is refused), and the module has no other `try?`.
- **Why it matters:** the intent is right but the pattern hides which condition failed, and the redirect error carries only the URL.
- **Fix direction:** call a `isAcceptableSubscriptionURL(_:) -> Bool` predicate from `PolicyCore`, or catch and map to `.insecureURL` with the reason.

#### CC-SUB-03 Errors carry English prose, and the prose is persisted
- **Severity:** Medium
- **Rules:** FR-10, FR-37, FR-46
- **Where:** [`Model.swift:87-110`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L87), [`Updater.swift:103-107`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L103), [`Model.swift:45`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L45), [`Model.swift:77`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L77), [`Lists.swift:14`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L14)
- **Evidence:**
  ```swift
  let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
  state.lastError = message
  ```
  `UpdateOutcome.failed(String)` and `SubscriptionState.lastError: String?` hold prose. Validation uses `PolicyError.invalid("Subscription requires id and group id")` and `PolicyError.invalid("List must be UTF-8 and at most 16 MiB")`. `FetchError.unexpectedContent(String)` embeds free text.
- **Why it matters:** the app cannot localise or branch on a stored failure, a change of wording changes persisted data, and `String(describing: error)` leaks Swift type syntax for any untyped error.
- **Fix direction:** persist a `FetchFailure` code enum (`insecureURL`, `redirectRefused`, `tooLarge`, `httpStatus(Int)`, `timeout`, `unexpectedContent(Reason)`, `cancelled`), keep prose in the app's catalogue, type the entry points (`throws(FetchError)`).

#### CC-SUB-04 A corrupt `subscriptions.json` blocks every operation and is never moved aside
- **Severity:** Medium
- **Rules:** FR-20
- **Where:** [`Store.swift:30-35`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L30), [`Store.swift:39-45`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L39)
- **Evidence:** `loadLocked` throws on a decode failure or a version mismatch (good: a failed read is not an empty result). But `mutate` calls it first, so `add`, `remove`, `setActive` and every `update` throw forever until someone deletes the file by hand. Nothing moves the unreadable file aside or reports a recovery path.
- **Why it matters:** the user cannot add or remove a blocklist after a partial write or a downgrade. In the daemon, `try? await updater.dueIDs()) ?? []` ([`SubscriptionScheduler.swift:97`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L97)) turns the same failure into "nothing is due", so updates stop silently.
- **Fix direction:** on an unreadable file, move it to `subscriptions.json.unreadable-<date>`, surface a typed `.storeUnreadable` state to the caller, and start from an explicit empty list only after the user confirms.

#### CC-SUB-05 Limits are literals in four files, and the two body caps disagree
- **Severity:** Low
- **Rules:** FR-43, FR-40
- **Where:** [`Fetcher.swift:25`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L25) (64 MiB), [`Lists.swift:8-9`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L8) (16 MiB, 4096), [`Content.swift:13-14`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L13) (`prefix(4096)`), [`Updater.swift:7`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L7) (300, 86_400), [`Model.swift:25`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L25) (3600)
- **Evidence:** the fetcher accepts 64 MiB, the parsers refuse above 16 MiB. A 20 MiB list downloads fully and then fails with a message about UTF-8 and 16 MiB. `clone` carries a third copy of both numbers ([`Subscriptions.swift:12`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L12), `:17`).
- **Why it matters:** one concept ("the largest list we accept") has two answers, so the failure arrives after the cost.
- **Fix direction:** one `ListLimits` policy type with named, unit-bearing constants, used by the fetcher and all parsers.

#### CC-SUB-06 The phase decision and the status value exist twice, and part of the API is unused
- **Severity:** Medium
- **Rules:** FR-04, FR-47
- **Where:** [`Updater.swift:119-122`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L119), [`SubscriptionManager.swift:71`](../../../daemon-host/Sources/DaemonHost/SubscriptionManager.swift#L71), [`Updater.swift:48`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L48), [`:58`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L58)
- **Evidence:** both sites contain `!active ? .disabled : failures > 0 ? .failing : lastSuccess == nil ? .neverUpdated : .upToDate`. The daemon never reads `UpdateResult.status`. `statuses()` and `updateDue(policy:)` are called only from tests.
- **Why it matters:** two implementations of one rule drift (FR-04), and a nested ternary hides the precedence.
- **Fix direction:** one `SubscriptionState.phase(active:)` computed property in this module, used by the daemon. Delete `statuses()`, `updateDue` and `UpdateResult.status`, or move them into the test target.

#### CC-SUB-07 `parse` returns an unnamed three-tuple and repeats the kind guard
- **Severity:** Low
- **Rules:** FR-07, FR-41
- **Where:** [`Updater.swift:124-158`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L124)
- **Evidence:** `throws -> ([Rule], Int, [String: Int])`, and `guard config.kind == .blocklist` three times (lines 128, 135, 146).
- **Why it matters:** callers destructure by position (`let (rules, rejected, counts)`), and the guard text differs only in the format name.
- **Fix direction:** `struct ParsedList { rules, rejectedLineCount, counts }`, and one kind check before dispatch (part of OCP-SUB-01).

#### CC-SUB-08 `AdblockListParser.parse` mixes reading with exception semantics
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`Lists.swift:95-137`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L95)
- **Evidence:** 41 code lines: a classify loop (99-110), a nested `normalize` function (111-117), two normalization loops (119-126), and the exception rules (128-135) written inline.
- **Why it matters:** the exception rule ("an exception removes the named domain and everything below it, and an exception below a still-blocked parent is counted") is a named policy with no name.
- **Fix direction:** `static func applyExceptions(to blocked: Set<String>, excepted: Set<String>) -> (kept: Set<String>, removed: Int, unrepresentable: Int)` in the same type. The length drops as a consequence.

#### CC-SUB-09 Small items
- **Severity:** Low
- **Rules:** FR-31, FR-45, FR-47
- **Where:** [`Store.swift:68-69`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L68), [`Content.swift:13`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L13), [`Lists.swift:213`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L213), [`Lists.swift:139`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L139)
- **Evidence:** (a) `private static var encoder: JSONEncoder { ... }` builds a new encoder per call. It is a computed property, not shared state, but it reads like one. (b) The `declared == "application/octet-stream" && data.prefix(4096).contains(0)` clause is redundant, because line 15 rejects any head containing a zero byte. (c) Only `/0` and the full range are refused as "whole address space", so `0.0.0.0/1` plus `128.0.0.0/1` pass. (d) The doc comment on `AdblockListParser.rules` claims the "same shape and IDs as plain domain lists", which is false (BUG-SUB-03).
- **Fix direction:** `private static let` formatters, delete the dead clause, decide and document the address-space policy (refuse a range wider than a named prefix), correct the comment with the ID fix.

### 4.7 Tests

#### TST-SUB-01 XCTest only, with a shared mutable stub
- **Severity:** Low
- **Rules:** FR-49, FR-24
- **Where:** [`SubscriptionUpdaterTests.swift:7-30`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/SubscriptionUpdaterTests.swift#L7)
- **Evidence:** both test files use `XCTestCase`. `StubProtocol` keeps `nonisolated(unsafe) static var handler` and `seen` ([`:9-10`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/SubscriptionUpdaterTests.swift#L9)), so tests cannot run in parallel. Names start with `test` and describe a unit, not a behaviour sentence.
- **Why it matters:** hidden global state between tests, and no discovery by suite.
- **Fix direction:** Swift Testing suites with behaviour names, and a fake `HTTPTransport` instance per test (after DIP-SUB-01) instead of a global `URLProtocol`.

#### TST-SUB-02 Parsers are tested with inline snippets, and persisted rule IDs are not pinned
- **Severity:** Medium
- **Rules:** FR-23, FR-49
- **Where:** [`ListFormatTests.swift`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/ListFormatTests.swift#L1) (all tests), [`Lists.swift:20-23`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L20)
- **Evidence:** 17 parser and sniffer tests, all with literals of two to ten lines. No fixture file from a real list (hosts file, Adblock export, IP set), and no test asserts a rule ID value (`grep "subscription-"` finds nothing in the tests).
- **Why it matters:** the ID is the key under which "disabled by the user" survives an update ([`Updater.swift:168-175`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L168)). A changed hash silently resets every user's disabled rules.
- **Fix direction:** fixture files per format under `Tests/.../Fixtures`, golden tests for `ruleID`, and a round-trip test of `SubscriptionStore` with a stored schema file for version 1.

#### TST-SUB-03 No test for the failure paths that matter
- **Severity:** Medium
- **Rules:** FR-49, FR-20, FR-37
- **Where:** [`SubscriptionUpdaterTests.swift`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/SubscriptionUpdaterTests.swift#L39)
- **Evidence:** not covered: a corrupt or future-version `subscriptions.json`, a corrupt last-good file during a 304, cancellation mid-fetch, CRLF line numbers (the CRLF test asserts only domains and duplicates, [`ListFormatTests.swift:92-96`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/ListFormatTests.swift#L92)), a failing `save` in the middle of `updateDue`, a timeout, a redirect to a second HTTPS host.
- **Why it matters:** these are exactly the paths of BUG-SUB-01, BUG-SUB-02 and BUG-SUB-05.
- **Fix direction:** characterization tests first, then the fixes (section 7).

#### TST-SUB-04 One test class pins five production types
- **Severity:** Low
- **Rules:** FR-11, FR-49
- **Where:** [`SubscriptionUpdaterTests.swift:39-368`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/SubscriptionUpdaterTests.swift#L39)
- **Evidence:** 20 tests in `SubscriptionUpdaterTests` cover `HTTPSFetcher` (oversize, redirects, 304), `SubscriptionUpdater` (schedule, strategies), `BackoffPolicy`, `ContentSniffer` and `SubscriptionStore` (0600 permission) together.
- **Why it matters:** a reader cannot find "the tests of the store".
- **Fix direction:** `HTTPSFetcherTests`, `SubscriptionUpdaterTests`, `BackoffPolicyTests`, `ContentSnifferTests`, `SubscriptionStoreTests`.

### 4.8 Defects

#### BUG-SUB-01 A cancelled fetch is recorded as a transport failure and starts the backoff
- **Verdict:** Latent. **Severity:** Low
- **Rules:** FR-37, FR-39
- **Where:** [`Fetcher.swift:55-59`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L55), [`Fetcher.swift:119-122`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L119), [`Updater.swift:100-108`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L100)
- **Trace:** a cancelled task calls `task.cancel()`. `didCompleteWithError` receives `NSURLErrorCancelled`, which is mapped to `.transport(...)` because only `NSURLErrorTimedOut` is special-cased. `update` catches every error, increments `consecutiveFailures`, stores the message and sets `nextDue` to the backoff delay.
- **Outcome:** a user pressing Cancel (or a daemon shutdown that cancels the task) marks the subscription as failing and delays its next update by 5 minutes or more. No current caller cancels: the daemon runs updates in an unstructured `Task` that nobody cancels ([`SubscriptionScheduler.swift:122`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L122)).
- **Fix direction:** `.cancelled` in the error enum, rethrown by `update` without touching the state.

#### BUG-SUB-02 Lists with CRLF line endings get doubled line numbers
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-04
- **Where:** [`Lists.swift:17`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L17), [`Content.swift:26`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L26), same call in [`policy-core/.../Subscriptions.swift:14`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L14)
- **Trace:** `text.components(separatedBy: .newlines)` splits on each character of the set, so `"a\r\nb\r\nc"` yields `["a", "", "b", "", "c"]` (checked by compiling and running that one line outside the repository). `ListText.lines` documents "CR, LF and CRLF". Each CRLF adds an empty element, so `invalidLineNumbers` and `rejectedLineNumbers` report `2n-1` for line `n`.
- **Outcome:** the numbers of rejected lines are wrong for every Windows-style list. The updater only stores the counts today, so the damage is limited to the public result structs and to any future "line 42 is invalid" display. The sniffer is unaffected in effect.
- **Fix direction:** split on `\r\n`, `\n` and `\r` in one shared `ListText.lines` used by `clone` too, with a CRLF line-number test.

#### BUG-SUB-03 Adblock rule IDs differ from plain-list rule IDs, contrary to the comment
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-04, FR-45, FR-23
- **Where:** [`Lists.swift:20-23`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L20), [`Lists.swift:139-143`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L139), [`policy-core/.../Subscriptions.swift:37-38`](../../../policy-core/Sources/PolicyCore/Subscriptions.swift#L37)
- **Trace:** the comment says "same shape and IDs as plain domain lists". Here the ID hashes `"\(group)\0\(kind)\0\(value)"` with `kind` `"domain"`. `BlocklistParser.rules` hashes `"\(groupID)\0\(domain)"`. The inputs differ, so the digests differ for the same domain and group.
- **Outcome:** a group whose source changes from a hosts list to an Adblock list loses the carried-over disabled state, and under `retainExisting` or `preferImported` the same domain can appear twice in one group. Both rules deny, so blocking is unaffected, but counts and per-rule controls are.
- **Fix direction:** one `BlocklistRuleID` function in `PolicyCore` used by every parser, pinned by a golden test, and a decision on whether to keep the old IDs for plain lists.

#### BUG-SUB-04 An ordinary exception removes a `$important` block
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-04
- **Where:** [`Lists.swift:54`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L54), [`Lists.swift:129-131`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L129), test [`ListFormatTests.swift:29-43`](../../../subscription-updater/Tests/SubscriptionUpdaterTests/ListFormatTests.swift#L29)
- **Trace:** `$important` is treated as a "neutral" option, and every exception then removes the named domain and its subdomains. In common Adblock filter semantics an `$important` blocking rule is not overridden by an ordinary `@@` exception. I could not check this against the list vendors, so the verdict depends on which semantics the product wants.
- **Outcome:** a domain the list author marked as not overridable can be unblocked by an exception line in the same list. The effect is that fewer domains are blocked than the author intended, never more.
- **Fix direction:** decide the semantics, and either keep `$important` blocks out of the exception removal or count them as a named case with a test.

#### BUG-SUB-05 A restart between "state saved" and "rules applied" leaves old rules with new validators
- **Verdict:** Plausible. **Severity:** Medium
- **Rules:** FR-03, FR-06
- **Where:** [`Updater.swift:82-84`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L82), [`Updater.swift:92-97`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L92), [`SubscriptionScheduler.swift:38`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L38), [`:150-158`](../../../daemon-host/Sources/DaemonHost/SubscriptionScheduler.swift#L150)
- **Trace:** (1) `update` fetches new content, saves last-good rules and saves `etag`, `lastSuccess` and `nextDue` for the new version. (2) The daemon's `replaceGroupRules` fails (disk, revision conflict) or the daemon stops. The pending rules sit only in the in-memory `unapplied` dictionary. (3) After a restart the dictionary is gone. (4) At the next due time the fetch sends the new `etag` and gets 304. (5) The 304 branch restores last-good rules only if the policy has no rule of that group at all (`!policy.rules.contains(where: ...)`). The policy still holds the older version's rules, so nothing is restored.
- **Outcome:** the group keeps the old list until the upstream content changes again. The status shows success and the rule count of the new version. It depends on a failed apply followed by a restart, which I could not trigger from the code alone.
- **Fix direction:** on 304, compare last-good with the group's current rules (not mere presence), or commit the new validators only after the policy write succeeds (SRP-SUB-03).

#### BUG-SUB-06 `updateDue` discards earlier results when a later update throws
- **Verdict:** Latent. **Severity:** Low
- **Rules:** FR-07, FR-37
- **Where:** [`Updater.swift:58-65`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L58)
- **Trace:** `update(id:)` catches fetch and parse errors but rethrows store failures (`save`, `store.load`). In the loop a throw on the second subscription leaves the function without returning `current`, so the first subscription's merged policy is lost while its state and last-good file were already saved.
- **Outcome:** the first list is marked updated and not due, but its rules never reached the caller. No production caller uses `updateDue` (the daemon runs `update(id:)` one at a time), so this is dead-code risk. It matters only if `updateDue` is adopted.
- **Fix direction:** delete `updateDue`, or return partial results plus the error.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| HTTPS only, per-redirect validation, declared-length and streamed caps, ephemeral session | Fail-closed handling of hostile or broken list hosts. | [`Fetcher.swift:37-112`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L37) |
| 304 without a conditional request is an error | Refuses a server that answers something it was not asked. | [`Fetcher.swift:62-64`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L62) |
| Last-good rules kept and the policy returned untouched on any failure | A failed update never weakens or empties a blocklist. | [`Updater.swift:100-108`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L100) |
| Parsers return counted results and never approximate | Visible, honest handling of unsupported rules. | [`Lists.swift:28-50`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L28) |
| `ContentSniffer` rejects HTML, XML, binary and empty bodies whatever the declared type | An error page never becomes a blocklist. | [`Content.swift:10-31`](../../../subscription-updater/Sources/SubscriptionUpdater/Content.swift#L10) |
| `ContentFormat` switch without `default:` | A new case is a compile error at the dispatch. | [`Updater.swift:126-157`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L126) |
| Whole-address-space entries refused and counted | A list cannot lock the machine out of the network with one line. | [`Lists.swift:213`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L213), [`:222`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L222) |
| Addresses parsed by `inet_pton` | One trusted parser for IPv4 and IPv6. | [`Lists.swift:155-166`](../../../subscription-updater/Sources/SubscriptionUpdater/Lists.swift#L155) |
| Atomic writes with 0700 and 0600 permissions and a versioned envelope | Safe persistence and a place to evolve the format. | [`Store.swift:63-67`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L63) |
| Injected clock and `BackoffPolicy` as a pure value | Time-driven behaviour tested without sleeps. | [`Updater.swift:4-13`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L4) |
| Disabled state carried over by rule ID, new allow rules imported disabled | The user's review decisions survive updates. | [`Updater.swift:163-178`](../../../subscription-updater/Sources/SubscriptionUpdater/Updater.swift#L163) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Supported | The actor owns subscription runs only. State lives in the store. |
| FR-02 | Supported | 5 stored properties in the actor. |
| FR-03 | Partial | Parsers are pure. `update` interleaves decide and do (SRP-SUB-01, SRP-SUB-03). |
| FR-04 | Partial | Phase decided twice (CC-SUB-06), rule-ID formula twice (BUG-SUB-03), size limits three times (CC-SUB-05). |
| FR-05 | Supported | `SubscriptionPhase` is an enum, derived, no flag groups. |
| FR-06 | Partial | Status is derived. The "state saved, rules applied later" split is a follow-up dependency (SRP-SUB-03). |
| FR-07 | Partial | Results are return values. `parse` returns an unnamed tuple (CC-SUB-07). |
| FR-08 | N/A | No views. |
| FR-09 | Supported | No getter writes state. |
| FR-10 | Partial | English `errorDescription` and persisted prose (CC-SUB-03). |
| FR-11 | Partial | `Lists.swift` five concepts (SRP-SUB-02). Other files are one concept each. |
| FR-12 | N/A | No screens. |
| FR-13 | Supported | No `default:` in the module. External content types map once to `ContentFormat` (no `unknown` case yet). |
| FR-14 | Partial | Formats spread over five places (OCP-SUB-01). |
| FR-15 | N/A | No JavaScript vocabulary. The `parseCounts` keys are covered under FR-40. |
| FR-16 | N/A | Not a refreshable-source registry. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | Partial | The fetcher and sniffer are reusable components, but not behind injection points. |
| FR-19 | N/A | One conformer of `SubscriptionFetching`. |
| FR-20 | Partial | Writes throw and failed reads throw. Unreadable data is not moved aside (CC-SUB-04). |
| FR-21 | Supported | No protocol extensions. |
| FR-22 | N/A | No `Identifiable & Hashable` identity types. |
| FR-23 | Partial | Versioned envelope and explicit ISO 8601 dates. No golden tests, rule IDs unpinned (TST-SUB-02). |
| FR-24 | Open | Three `@unchecked Sendable` in source ([`Model.swift:4`](../../../subscription-updater/Sources/SubscriptionUpdater/Model.swift#L4), [`Store.swift:8`](../../../subscription-updater/Sources/SubscriptionUpdater/Store.swift#L8), [`Fetcher.swift:71`](../../../subscription-updater/Sources/SubscriptionUpdater/Fetcher.swift#L71)) plus test stubs. |
| FR-25 | N/A | No views or models. |
| FR-26 | Partial | The updater has nine public methods for three consumers (ISP-SUB-01). |
| FR-27 | N/A | Not an observable service. |
| FR-28 | Partial | `[String: Int]` in `SubscriptionState` crosses to the daemon and app (OCP-SUB-02). |
| FR-29 | Supported | Parsers take `Data` and domain values. |
| FR-30 | Partial | `{ Date() }` and the nil parser default are built in the initializer (DIP-SUB-03). |
| FR-31 | Supported | No globals. `static var encoder` is computed, not shared state. |
| FR-32 | Open | `FileManager.default` on six lines, `URLSession` directly. |
| FR-33 | Partial | Clock injected as a closure. The live default sits in the initializer. |
| FR-34 | Supported | Depends only on `PolicyCore`. |
| FR-35 | Open | No transport port, no response policy type (DIP-SUB-01). |
| FR-36 | Partial | The `protocolClasses` test hook is public production API. |
| FR-37 | Partial | `FetchError` is typed, entry points are untyped `throws`, cancellation is not mapped (BUG-SUB-01). |
| FR-38 | Partial | Two `try?` without a comment (CC-SUB-02). File calls throw. |
| FR-39 | Supported | No sleeps, no tasks. Cancellation mapping is covered under FR-37. |
| FR-40 | Partial | `parseCounts` keys, `subscriptions.json` and `last-good` names, and limits have no registry. |
| FR-41 | Open | 22 source lines over 160, one function of 41 lines (CC-SUB-01, CC-SUB-08). |
| FR-42 | Supported | Names read as roles. The glossary term "blocklist" is used consistently. |
| FR-43 | Partial | Limits are literals in four files (CC-SUB-05). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Mostly present-tense rule comments. One false claim (BUG-SUB-03). |
| FR-46 | Open | User-visible failure text produced in a non-UI module (CC-SUB-03). |
| FR-47 | Partial | `statuses()`, `updateDue`, `UpdateResult.status` unused in production (ISP-SUB-01, CC-SUB-06). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Partial | 37 hermetic tests without sleeps. XCTest only, no fixtures, no golden pins (TST-SUB-01, TST-SUB-02). |

## 7. Proposed fix order for this area

1. **Characterization tests first** (TST-SUB-02, TST-SUB-03): pin the persisted rule IDs, a CRLF list with line numbers, a corrupt and a future-version `subscriptions.json`, a 304 with stale rules in the policy, and a cancelled fetch. These tests describe today's behaviour and then flip with each fix.
2. **Fix the small defects with regression tests** (BUG-SUB-02, BUG-SUB-03, BUG-SUB-04): one shared `ListText.lines` for this module and `clone`, one rule-ID function in `PolicyCore`, and a decision on `$important`.
3. **Make `RuleImportStrategy` `Sendable` in `PolicyCore`**, delete the retroactive conformance, move the target to Swift 6 and replace the lock-guarded classes (DIP-SUB-04, DIP-SUB-02).
4. **Extract the pure state transitions** and make the apply-then-commit order explicit (SRP-SUB-01, SRP-SUB-03, BUG-SUB-01, BUG-SUB-05, BUG-SUB-06).
5. **Split `Lists.swift` by concept** and name the exception rule (SRP-SUB-02, CC-SUB-08).
6. **Introduce the transport port, `ResponsePolicy` and typed errors with `.cancelled`**, remove `protocolClasses`, persist failure codes instead of prose (DIP-SUB-01, CC-SUB-03).
7. **Format descriptors and typed `ParseCount`** (OCP-SUB-01, OCP-SUB-02, CC-SUB-07).
8. **Store port, corrupt-file handling and the single phase decision** (DIP-SUB-02, CC-SUB-04, CC-SUB-06, ISP-SUB-01).
9. **Line width, named limits and small items** (CC-SUB-01, CC-SUB-02, CC-SUB-05, CC-SUB-09, DIP-SUB-03).
10. **Test structure**: one suite per production type, Swift Testing, fake transport instead of a global stub (TST-SUB-01, TST-SUB-04).

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `Lists.swift` | `AdblockListParser.parse` (line 95) | 41 | split planned | One pipeline, but the exception rule (lines 128-135) is a named policy that moves to `applyExceptions`. The reduction is a consequence, not the aim (CC-SUB-08). |
| `Lists.swift` | whole file | 220 | split planned | Under the 400 trigger, but it holds five concepts. Split by concept into four files (SRP-SUB-02). |
| `Updater.swift` | `SubscriptionUpdater.update` (line 68) | about 38 | split planned | Under 40 code lines, but it mixes decide and do. Pure state transitions move out (SRP-SUB-01). |
| `Updater.swift` | `SubscriptionUpdater` | 153 | one concept | One job (run subscriptions), small, no own state. Two seams are cut, the actor stays. |
| `Fetcher.swift` | `HTTPSFetcher` and `Collector` | 112 | split planned | Transport and response policy are separated behind a port (DIP-SUB-01). Not a size split. |
| `Store.swift` | `SubscriptionStore` | 59 | one concept | One aggregate in one directory. Only its file access moves behind a port. |
| `SubscriptionUpdaterTests.swift` | `SubscriptionUpdaterTests` | about 290 | split planned | Under 300, but it pins five production types (TST-SUB-04). |
