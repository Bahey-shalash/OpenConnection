# Geo: IP address to location

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 29 findings below, 10 are closed,
> 19 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#geo). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `geo-lookup/Sources/GeoLookup`, `geo-lookup/Sources/geo-build`, `geo-lookup/Tests`; 14 files, 1,753 lines (1,143 source, 610 tests). `geo-lookup/README.md`, `WORKLOG.md`, `Data/SOURCE.json`, `Data/ATTRIBUTION.txt` and the `.ocgeo` header were read for claims. The 51 MiB `Data/geoip.ocgeo` is data and is not counted.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | `GeoDatabaseBuilder` holds a CSV parser, three interning tables and the file writer, and the file header is defined once in the reader and once in the writer. |
| O Open/closed | Good | A strict versioned format with one reader, and a small `GeoDownloading` port. The metadata JSON shape is an unversioned part of the format. |
| L Liskov substitution | Good | Immutable database, one-requirement port. The port contract is stated in a comment and not tested against every conformer. |
| I Interface segregation | Good | Small surface. A few members are public for tests only. |
| D Dependency inversion | Mixed | The downloader is a port owned by this package. The store is a concrete class the updater cannot fake, with 11 `FileManager.default` sites and direct POSIX renames. |
| Clean code | Mixed | Careful bounds checks and good comments, but 37 over-wide source lines, 21 `try?` lines, stringly update outcomes and a failed state read that returns empty. |
| Tests | Mixed | Wide behaviour and robustness coverage with no network, but no frozen `.ocgeo` fixture, two sleeps, a non-reproducible fuzz and message-text assertions. |

## 1. Summary

- **The `.ocgeo` format is versioned and strictly checked, and not frozen.** Magic `OCGEOIP1`, a `u32` version that must equal 1, a fixed 208-byte header, section offsets that must be contiguous, and a SHA-256 trailer ([`GeoFormat.swift:3-40`](../../../geo-lookup/Sources/GeoLookup/GeoFormat.swift#L3), [`GeoDatabase.swift:44-76`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L44)). The layout is documented in one doc comment. No committed fixture pins it: tests build a file with the current builder and read it with the current reader (TST-GEO-01).
- **The metadata section is part of the format and has no version of its own.** `GeoMetadata` is decoded with `JSONDecoder` into a struct with 13 required fields ([`GeoDatabase.swift:77-80`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L77)). Adding a field makes every installed file, the shipped seed included, fail as `corrupt("metadata")`. `GeoState` has the same coupling and fails silently to empty (OCP-GEO-01, CC-GEO-03).
- **The header is written in one file and read in another.** `GeoDatabase.init` (46 code lines) reads offsets as `32 + index * 16`, `176 + i * 4` and so on. `GeoDatabaseBuilder.layout()` writes the same bytes by appending in order. Only the doc comment links them (SRP-GEO-02).
- **`GzipStreamDecoder.process` is a state switch with a buffer-walking loop inside one case.** The state machine is an `enum` and is correct. The `.body` case (the inflate loop with holdback of the 8-byte trailer) is the second half to extract (SRP-GEO-03).
- **There are 21 `try?` lines (23 uses) and 11 `FileManager.default` sites.** The ones that matter hide failures: an unreadable state file becomes an empty `GeoState`, `updateState` errors are dropped by the updater, and a file that cannot be opened is reported as `truncated` (CC-GEO-02, CC-GEO-03).
- **Remote handling is a good port with weak typing.** `GeoDownloading.download(_:to:maximumBytes:)` is owned by this package and implemented in the daemon. Redirect refusal, the 404 mapping and the size cap are required by a doc comment and enforced inside the adapter. The result flows back as `GeoUpdateOutcome.failed(String)`, which is persisted as `GeoState.lastFailure` text and compared to pick the retry delay ([`GeoUpdater.swift:62-66`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L62)). Tests assert on that text (CC-GEO-04).
- **`geo-build` does no download.** It converts a local `.csv.gz`, validates deeply and prints the metadata. The only remote code is the updater and the daemon's `URLSessionGeoDownloader`.
- **One `Task.detached`, awaited immediately.** The build and validation run off the actor at [`GeoUpdater.swift:112`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L112). Cancelling `check()` does not stop the 12-second build, and the install still follows (DIP-GEO-03).
- **The updater's safety rules are well designed.** Host allow-list, redirects refused, size cap, deep validation, range floors, "no shrinking below half", a kept previous file and a swap that readers see atomically. Keep all of it.
- **Two defects**, both low: IPv6 ranges that overlap are accepted silently, and a state-write failure after the swap reports an update failure although the new file is live.
- **Tests.** 34 tests, 3.4 s, 2.05 s of it in one sleeping test. All XCTest.

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Sources/GeoLookup/GeoFormat.swift` | 65 | `GeoFormat`, `GeoError`, `Data` and `[UInt8]` helpers, `GeoVarintReader` | Format constants and doc, error enum, little-endian helpers, bounded varint reader | Foundation | Good. One concept (the format). `GeoError` mixes four layers (CC-GEO-04). |
| `Sources/GeoLookup/GeoLocation.swift` | 49 | `GeoLocation`, `GeoMetadata`, `GeoSource` | Public result value, file metadata, source constants and URL rules | Foundation | Good. Three small types of one source concept. |
| `Sources/GeoLookup/GeoDatabase.swift` | 220 | `GeoDatabase`, `GeoAddress` | Header validation, lookup, place decode, deep validation, address text parsing | CryptoKit, Darwin | Mixed. 46-line init, 7-parameter `findPlace`, `GeoAddress` split across two files (SRP-GEO-02, SRP-GEO-05). |
| `Sources/GeoLookup/GeoDatabaseBuilder.swift` | 280 | `GeoRangeEncoder`, `GeoDatabaseBuilder`, `GeoAddress` extension | CSV split and row parse, interning, range encoding, layout, file write | CryptoKit, Darwin, `FileManager` | Mixed. Two formats in one class (SRP-GEO-01). |
| `Sources/GeoLookup/GzipStream.swift` | 113 | `GzipStreamDecoder`, `GeoArchive` | Incremental gzip, archive hash, build from gzip | Compression, CryptoKit | Mixed. `GeoArchive` is not gzip (SRP-GEO-05). |
| `Sources/GeoLookup/GeoDatabaseStore.swift` | 92 | `GeoInstallRecord`, `GeoState`, `GeoDatabaseStore` | State file, current and previous files, seed install, atomic swap | `FileManager`, Darwin | Mixed. Opening decides and writes (SRP-GEO-04). |
| `Sources/GeoLookup/GeoUpdater.swift` | 105 | `GeoDownloading`, `GeoUpdatePolicy`, `GeoUpdateOutcome`, actor `GeoDatabaseUpdater` | Monthly procedure, retry policy, build and install | `GeoDatabaseStore`, `Task.detached` | Good design, weak typing (CC-GEO-04, DIP-GEO-01). |
| `Sources/geo-build/main.swift` | 29 | none | Command line: arguments, build, validate, print | `GeoArchive`, `GeoDatabase` | Good for a tool. One exit code (CC-GEO-08). |
| `Tests/GeoLookupTests/DatabaseTests.swift` | 131 | `DatabaseTests` | Lookups, IPv6, builder rejections, coordinates | XCTest | Good. |
| `Tests/GeoLookupTests/GzipTests.swift` | 50 | `GzipTests` | Gzip chunking, errors, build from gzip, source rules | XCTest, `/usr/bin/gzip` | Good. Spawns a system tool. |
| `Tests/GeoLookupTests/MemoryTests.swift` | 60 | `MemoryTests` | In-place read, checksum, vouched open, streamed build | XCTest | Good. Name refers to a goal, not a type. |
| `Tests/GeoLookupTests/RobustnessTests.swift` | 45 | `RobustnessTests` | Wrong input, flipped bytes, random corruption | XCTest | Good intent. Fuzz is not seeded (TST-GEO-03). |
| `Tests/GeoLookupTests/StoreAndUpdaterTests.swift` | 213 | `FakeDownloader`, `StoreAndUpdaterTests`, `BundledDatabaseTests` | Store, updater, real-file spot checks | XCTest | Mixed. Sleeps, message text (TST-GEO-02, TST-GEO-04). |
| `Tests/GeoLookupTests/Support.swift` | 65 | `Fixture`, `GeoTestCase` | CSV fixtures, builders, gzip helper, temp directories | XCTest | Mixed. Static mutable cleanup list (TST-GEO-05). |

## 3. Responsibility maps of the major types

### 3.1 `GeoDatabase` ([`GeoDatabase.swift:7-238`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L7), 220 code lines with `GeoAddress`)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Open mapped file, optional streamed hash | [`22-39`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L22) | `data` | `FileHandle`, CryptoKit |
| Validate header, section table, counts, metadata | [`41-87`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L41) | `sections`, counts, `metadata` | `GeoFormat` |
| Lookup (address text, IPv4 key, IPv6 high key) | [`93-141`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L93) | none | `GeoAddress`, `GeoVarintReader` |
| Decode a place | [`143-192`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L143) | none | countries, regions, strings sections |
| Deep validation | [`194-237`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L194) | none | same index decoding as lookup |
| Address text parsing | [`240-258`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L240) | none | `inet_pton` |

**Verdict.** One read-only view of one file format. The class is immutable after init. The pieces to pull out are the header (SRP-GEO-02), `GeoAddress` into its own file, and the index entry decoding that `findPlace` and `validateRanges` both repeat (CC-GEO-07).

### 3.2 `GeoDatabaseBuilder` ([`GeoDatabaseBuilder.swift:57-301`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L57), about 245 code lines, 15 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Line framing and row dispatch | [`80-114`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L80) | `line`, `lineNumber`, `sawV6`, `finished` | `GeoRangeEncoder` |
| DB-IP CSV field split and number parse | [`167-211`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L167) | none | none |
| Country, region, string and place tables | [`116-164`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L116) | `countryIndex`, `countries`, `regionIndex`, `regions`, `strings`, `stringIndex`, `placeIndex`, `places` | `GeoFormat` limits |
| Range encoding per address family | [`6-53`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L6) | encoder state | `GeoFormat.blockEntries` |
| File layout (header and nine sections) | [`256-300`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L256) | none | `GeoMetadata`, `GeoFormat` |
| File output (memory or temp file and rename) | [`216-253`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L216) | none | `FileManager`, `rename`, CryptoKit |

**Verdict.** Three reasons to change in one class: DB-IP changes its CSV, the place tables change with the data model, and the file format changes. The type is under the size trigger (245 lines). The reason to split is responsibility.

### 3.3 `GeoDatabaseStore` ([`GeoDatabaseStore.swift:30-115`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L30), 92 code lines including the records)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| State file read and write | [`44-61`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L44) | `geo-state.json` | `JSONEncoder`, `rename` |
| Choose the database (current, previous, seed) | [`64-87`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L64) | none | `GeoDatabase`, `GeoInstallRecord` |
| Install the seed copy | [`69-78`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L69) | `geoip.ocgeo`, state | `copyItem`, `rename`, `Date()` |
| Atomic install and keep previous | [`93-114`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L93) | files and state | `renamex_np` |

**Verdict.** One directory with one lock, which is a reasonable owner. The problems are `openCurrent` writing while it reads (SRP-GEO-04) and the state encoding written three times (SRP-GEO-06).

### 3.4 `GeoDatabaseUpdater` ([`GeoUpdater.swift:34-131`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L34), 97 code lines, 5 stored properties)

| Responsibility | Lines | State it owns | Collaborators |
|---|---|---|---|
| Schedule decision (month, retry delay) | [`46-65`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L46) | none | `GeoState`, `policy` |
| Orchestrate candidates and record outcomes | [`69-98`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L69) | `running` | `store` |
| Download, build, validate, install | [`100-128`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L100) | none | `downloader`, `GeoArchive`, `GeoDatabase`, `Task.detached` |

**Verdict.** One procedure. The schedule decision is already separate and nearly pure. The retry delay is chosen by comparing stored text (CC-GEO-04).

## 4. Findings

### 4.1 Single responsibility

#### SRP-GEO-01 `GeoDatabaseBuilder` holds a DB-IP CSV parser, place tables and the `.ocgeo` writer
- **Severity:** Medium
- **Rules:** FR-02, FR-11
- **Where:** [`GeoDatabaseBuilder.swift:57-301`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L57)
- **Evidence:** 15 stored properties (the limit). `split` and `parseCoordinate` (167-211) know only DB-IP. `placeReference` (130-164) owns three interning tables. `layout`, `finish` and `finish(writingTo:)` (216-293) know only the target format.
- **Why it matters:** a DB-IP column change and a format change edit the same class. The CSV parser cannot be tested without building a database, and the writer cannot be tested without CSV text.
- **Fix direction:** `DBIPCSVReader` (framing, split, coordinate parse, row to record), `GeoPlaceTable` (countries, regions, strings, places), `OCGeoWriter` (layout and file output). `GeoRangeEncoder` stays as it is. The builder becomes a short coordinator.
- **Status:** done in wave 5. `DBIPCSVReader.swift` (framing, fields, coordinates, `DBIPRow`), `GeoPlaceTable.swift` (country, region, string and place tables), `OCGeoWriter.swift` (sections, header, in-memory and streamed output) and `GeoRangeEncoder.swift`. `GeoDatabaseBuilder` is a 46-line coordinator with 7 stored properties. `GeoDatabaseBuilder.parseCoordinate` stays as a one-line forward because `DatabaseTests` calls it.

#### SRP-GEO-02 The file header is read in one file and written in another
- **Severity:** Medium
- **Rules:** FR-23, FR-41
- **Where:** [`GeoDatabase.swift:41-87`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L41), [`GeoDatabaseBuilder.swift:256-293`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L256), [`GeoFormat.swift:3-24`](../../../geo-lookup/Sources/GeoLookup/GeoFormat.swift#L3)
- **Evidence:** `data.geoU64(32 + index * 16)`, `data.geoU64(40 + index * 16)`, `data.geoU32(176 + i * 4)` in the reader. In the writer the same layout is produced by append order: `out.geoAppend(GeoFormat.version); out.geoAppend(UInt32(GeoFormat.headerSize)); ...` and `for value in [countries.count, regions.count, places.count, ...]`. The init has 46 code lines of validation in one straight sequence.
- **Why it matters:** adding a section or a count means editing two files and the doc comment, and the only guard is a round trip. The ninth-section loop and the seven counts are position-coupled.
- **Fix direction:** a `GeoHeader` value with `init(parsing: Data) throws` and `func bytes() -> [UInt8]` in `GeoFormat.swift`. `GeoDatabase.init` calls `GeoHeader(parsing:)` and then validates the checksum and metadata. The writer calls `bytes()`. The straight validation sequence moves with it unchanged.
- **Status:** done in wave 5, in `GeoHeader.swift` (not `GeoFormat.swift`). `GeoHeader(parsing:)` runs the same checks in the same order; `GeoDatabase.init` and `OCGeoWriter` are its only users. The writer stores section lengths and derives the offsets.

#### SRP-GEO-03 `GzipStreamDecoder.process` mixes the state machine and the inflate loop
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`GzipStream.swift:22-67`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L22)
- **Evidence:** 44 code lines. The `.header`, `.trailer` and `.done` cases are short. `.body` (34-57) holds an unsafe-pointer closure with a `while true` loop, CRC update, `emit` and the "only a call that makes no progress ends the loop" rule.
- **Why it matters:** the part that took a working-log entry to get right (the decoder swallowing input past the end) is buried in the middle of a switch.
- **Fix direction:** `inflate(feedable:emit:) throws -> (done: Bool, consumed: Int)` and `verifyTrailer()`. The `State` enum and the switch stay. The decoder is the one place in the area that already uses an enum for a state machine.

#### SRP-GEO-04 `GeoDatabaseStore.openCurrent` decides which file to use and also installs the seed
- **Severity:** Medium
- **Rules:** FR-03, FR-09
- **Where:** [`GeoDatabaseStore.swift:64-79`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L64)
- **Evidence:** a method that reads (`open(currentURL, ...)`, `open(previousURL, ...)`) and then copies the seed (`copyItem`), renames it over `currentURL`, builds a `GeoInstallRecord` with `Date()` and writes the state, all with `try?`. `GeoDatabaseProvider.init` calls it ([`GeoSupport.swift:11`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L11)).
- **Why it matters:** constructing a provider writes to disk. A damaged `current` is overwritten by the seed copy and not moved aside. The decision and its effect cannot be tested apart.
- **Fix direction:** `func plan() -> OpenPlan` (`.current`, `.previous`, `.seed(installCopy: Bool)`, `.none`) and `func execute(_ plan:)`. `openCurrent` becomes a read. The seed install is an explicit step the daemon calls once at start.

#### SRP-GEO-05 File and type names do not match
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`GzipStream.swift:108-130`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L108) (`GeoArchive`), [`GeoDatabase.swift:240-258`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L240) and [`GeoDatabaseBuilder.swift:303-320`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L303) (`GeoAddress`), [`GeoUpdater.swift`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L34) (`GeoDatabaseUpdater`)
- **Evidence:** `GeoArchive` (SHA-256 of a file and build from gzip) lives in `GzipStream.swift`. `GeoAddress.parse` is in one file and `GeoAddress.parseBytes` in another. The updater file is `GeoUpdater.swift`.
- **Why it matters:** a reader looking for address parsing finds half of it.
- **Fix direction:** `GeoAddress.swift` with both parsers, `GeoArchive.swift`, `GeoDatabaseUpdater.swift`.
- **Status:** done in wave 5: `GeoAddress.swift`, `GeoArchive.swift`, `GeoDatabaseUpdater.swift`.

#### SRP-GEO-06 The state file is encoded and written three times
- **Severity:** Low
- **Rules:** FR-04
- **Where:** [`GeoDatabaseStore.swift:56-60`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L56), [`76`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L76), [`109-113`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L109)
- **Evidence:** `updateState` builds the encoder (iso8601, pretty, sorted), writes a temp file, sets `0o600` and renames. `install` repeats it. `openCurrent` encodes with a one-off closure inside `try?` and writes non-atomically with `try? data.write(to: stateURL)`.
- **Why it matters:** the third copy skips the temp file and the permissions, so a crash can leave a half-written state file, which `readState` then turns into an empty state.
- **Fix direction:** one `writeState(_:)` used by all three.
- **Status:** done. Two copies were already merged into `writeState`; wave 5 folded the seed install's write into it as well, so every state write is a durable replace with mode 0600.

### 4.2 Open/closed

#### OCP-GEO-01 The metadata and state JSON shapes are unversioned parts of persisted data
- **Severity:** Medium
- **Rules:** FR-23
- **Where:** [`GeoLocation.swift:21-45`](../../../geo-lookup/Sources/GeoLookup/GeoLocation.swift#L21), [`GeoDatabase.swift:77-80`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L77), [`GeoDatabaseStore.swift:5-26`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L5), [`GeoDatabaseStore.swift:48-52`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L48)
- **Evidence:** `GeoMetadata` has 13 non-optional stored properties and `JSONDecoder` uses the synthesized keys. A new required property makes the decode throw, and `GeoDatabase.init` maps that to `corrupt("metadata")`. `GeoState` and `GeoInstallRecord` decode the same way, and a failure becomes `GeoState()`. Dates use `.iso8601` on both sides, which is explicit and good.
- **Why it matters:** the day someone adds a field, the shipped 51 MiB seed and every installed file stop opening, the app has no map data until the next monthly download, and the state resets so the updater thinks nothing is installed.
- **Fix direction:** decode with optional new fields and a `metadataVersion` (or `schema`) key, treat a missing key as version 1, and keep a fixture of the version 1 metadata JSON in the tests.

### 4.3 Liskov substitution

#### LSP-GEO-01 The `GeoDownloading` contract is a comment and has no shared suite
- **Severity:** Low
- **Rules:** FR-19
- **Where:** [`GeoUpdater.swift:3-7`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L3), `StoreAndUpdaterTests.swift:4` (`FakeDownloader`), `daemon-host/Tests/DaemonHostTests/GeoAndDNSTests.swift:69` (second `FakeDownloader`), [`GeoSupport.swift:33`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L33) (`URLSessionGeoDownloader`)
- **Evidence:** "Implementations must refuse redirects away from `GeoSource.allowedDownloadHost`, throw `GeoError.notFound` for HTTP 404 and stop at `maximumBytes`." The real adapter is tested in the daemon package with URL protocol stubs. The two fakes never run those cases, and each package carries its own private fake.
- **Why it matters:** the updater's behaviour depends on `notFound` and on a refusal for oversize, and a new conformer could break either quietly.
- **Fix direction:** a parameterised contract suite in `geo` that takes a downloader factory and a way to serve a status, a redirect and a large body. The daemon adapter registers in it. One shared fake in a test-support target.

### 4.4 Interface segregation

#### ISP-GEO-01 A few public members exist only for tests, and `@unchecked Sendable` is probably not needed
- **Severity:** Low
- **Rules:** FR-28, FR-24
- **Where:** [`GeoDatabaseBuilder.swift:57`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L57), [`GeoDatabaseStore.swift:53`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L53), [`GeoDatabase.swift:7`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L7), [`GeoDatabaseStore.swift:30`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L30)
- **Evidence:** `GeoDatabaseBuilder` is `public` and is used outside the package only by a daemon test. `GeoState` has `public var` fields and `updateState(_:)` takes a closure over `inout GeoState`, so any caller can rewrite the installed record. `GeoDatabase` has only `let` properties of `Sendable` types, and `GeoDatabaseStore` only `let` properties including an `NSLock`. Both look like they satisfy `Sendable` without `@unchecked` (to confirm by compiling).
- **Why it matters:** `@unchecked` stops the compiler from checking the day a mutable field is added.
- **Fix direction:** make the builder `package`, expose state through narrow methods, and try plain `Sendable` on both classes.

### 4.5 Dependency inversion

#### DIP-GEO-01 The updater depends on a concrete store, and the file calls are direct
- **Severity:** Medium
- **Rules:** FR-32, FR-35, FR-49
- **Where:** [`GeoUpdater.swift:35`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L35), `FileManager.default` at [`GeoDatabaseStore.swift:40,59,60,72,77,95`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L40), [`GeoUpdater.swift:103`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L103), [`GeoDatabaseBuilder.swift:231,250,251`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L231), [`main.swift:27`](../../../geo-lookup/Sources/geo-build/main.swift#L27)
- **Evidence:** 11 `FileManager.default` sites and 7 direct `rename` or `renamex_np` calls. `GeoDatabaseUpdater.init(store: GeoDatabaseStore, ...)`. The updater tests use real temp directories and cannot make the swap or a state write fail.
- **Why it matters:** BUG-GEO-02 sits in the install step and cannot be tested. `renamex_np(..., RENAME_SWAP)` is also unsupported on some volumes, with no fallback and no test.
- **Fix direction:** a small `GeoStoring` protocol (`state`, `updateState`, `stagingURL`, `install`) owned by the updater, with `GeoDatabaseStore` as the real adapter and a fault-injecting fake. The file calls stay inside the adapter.

#### DIP-GEO-02 The clock is injected in the updater and bypassed elsewhere
- **Severity:** Low
- **Rules:** FR-33
- **Where:** [`GeoUpdater.swift:41`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L41), [`GeoDatabaseStore.swift:75`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L75), [`GeoLocation.swift:40`](../../../geo-lookup/Sources/GeoLookup/GeoLocation.swift#L40), [`GzipStream.swift:118`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L118)
- **Evidence:** the updater takes `clock:` (default `{ Date() }`). `openCurrent` stamps `installedAt: Date()` itself. `GeoMetadata.init` and `GeoArchive.buildDatabase` default `builtAt` to `Date()`. `main.swift` uses `Date()` for timing, which is fine in a tool.
- **Why it matters:** the seed install record uses a different clock than the updater's records.
- **Fix direction:** pass `installedAt` into `openCurrent` or the planned seed step, and drop the `builtAt` defaults.

#### DIP-GEO-03 The build runs in `Task.detached` and ignores cancellation
- **Severity:** Low
- **Rules:** FR-39
- **Where:** [`GeoUpdater.swift:111-122`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L111)
- **Evidence:** `try await Task.detached(priority: .utility) { ... }.value`. The detached task is awaited at once, so it has an owner for its result, but cancelling the caller does not cancel it and nothing in `buildDatabase` checks `Task.isCancelled`. After a cancelled `check()` the build finishes and `store.install` still runs on the next line.
- **Why it matters:** the daemon cancels its scheduler on stop. A stop during the 12-second build keeps CPU and a few hundred MB busy and may swap a database in during shutdown.
- **Fix direction:** make the build a `nonisolated` async function (it already runs off the actor that way) and check cancellation between chunks and before `install`. Drop `Task.detached`.

### 4.6 Clean code

#### CC-GEO-01 Lines over 160 characters
- **Severity:** Low
- **Rules:** FR-41
- **Where:** 37 in sources, 12 in tests, 119 over 120 in sources. Worst: [`GeoDatabase.swift:235`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L235) (253), [`GeoUpdater.swift:119`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L119) (242), [`GeoDatabaseBuilder.swift:130`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L130) (219), [`GeoDatabase.swift:165`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L165) (219), [`main.swift:31`](../../../geo-lookup/Sources/geo-build/main.swift#L31) (215).
- **Evidence:** `awk 'length>160'`. `GeoDatabase.swift:235` holds a `guard` with a ternary index decode, a comparison and a throw.
- **Why it matters:** the index-entry decode in that line is the same expression as at lines 116 and 220.
- **Fix direction:** break at the next edit. The index decode becomes one helper (CC-GEO-07).

#### CC-GEO-02 21 `try?` lines
- **Severity:** Medium
- **Rules:** FR-38
- **Where:** [`GeoDatabaseStore.swift:49,51,60,69,72,76,77,84,86,102`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L49), [`GeoUpdater.swift:77,97,103`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L77), [`GeoDatabaseBuilder.swift:234,250,251`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L234), [`GeoDatabase.swift:30,31,80`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L30), [`GzipStream.swift:111,123`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L111)
- **Evidence:** 23 uses, none with a reason. The harmful ones: `try? store.updateState { $0.lastAttemptAt = now }` (updater 77) and `$0.lastFailure = ...` (97) drop a failed state write, so the back-off and the failure record silently stop working. `guard let handle = try? FileHandle(forReadingFrom: url) else { throw GeoError.truncated }` reports a permission error as a truncated file. `try? decoder.decode(GeoMetadata...)` loses the decode reason. Closing handles and removing temp files are harmless but uncommented.
- **Why it matters:** the updater's retry delay and the install record are the only audit trail of what was downloaded.
- **Fix direction:** `do/catch` with a log line for the state writes and the file open. A one-line harmless comment on close and remove.

#### CC-GEO-03 A failed read is an empty result
- **Severity:** Medium
- **Rules:** FR-20
- **Where:** [`GeoDatabaseStore.swift:48-52`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L48), [`GeoDatabaseStore.swift:72`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L72), [`GeoDatabase.swift:151-154`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L151)
- **Evidence:** `guard let data = try? Data(contentsOf: stateURL), data.count <= 65_536 else { return GeoState() }` and `return (try? decoder.decode(GeoState.self, from: data)) ?? GeoState()`. The test `testSwapIsAtomicForReadersAndCorruptStateIsIgnored` pins this as intended. The next `updateState` or `install` overwrites the unreadable file. `openCurrent` renames the seed copy over a damaged `current` without keeping it. `lookup` answers `nil` for a damaged place, the same as for "no data".
- **Why it matters:** after a bad state file the updater believes nothing is installed, downloads again and replaces a good database. A damaged place is indistinguishable from an unlocated address. For a map this is a soft failure, but the rule is the same one that protects the configuration.
- **Fix direction:** `readState() throws`, with an unreadable file moved to `geo-state.json.damaged` and a typed `StateLoad` (`.fresh`, `.loaded`, `.recovered(moved:)`). Report the number of damaged places from `validateDeeply` and let `lookup` stay `nil` by design, documented.

#### CC-GEO-04 Outcomes, failures and errors are strings
- **Severity:** Medium
- **Rules:** FR-37, FR-40, FR-49
- **Where:** [`GeoUpdater.swift:21-30`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L21), [`62-66`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L62), [`130`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L130), [`GeoFormat.swift:42-46`](../../../geo-lookup/Sources/GeoLookup/GeoFormat.swift#L42), [`GeoDatabaseStore.swift:5-26`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L5)
- **Evidence:** `case failed(String)`. `GeoState.lastFailure: String?` is persisted. `let wait = state.lastFailure == Self.notPublishedMessage ? policy.retryWhenNotPublished : policy.retryAfterFailure`. `describe(error)` formats `"\(error)"` for `GeoError` (so `notPlausible("too few ranges")` ends in logs and state) and the type name for anything else. `GeoError` has 14 cases for four layers (format, input, transport, plausibility) and `downloadFailed` is thrown for local file errors at [`GeoDatabaseStore.swift:60,100,104,113`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L60) and [`GeoDatabaseBuilder.swift:231,251`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L231). `GeoDownloading.download` is untyped `throws`.
- **Why it matters:** retry behaviour hangs on equality of a display string, tests assert on text (TST-GEO-04), and a caller cannot tell a refused host from a full disk.
- **Fix direction:** `GeoUpdateFailure` enum (`notPublished`, `refused`, `network`, `notPlausible(reason)`, `storage`, `buildFailed`), persisted as a raw code, with the text produced by the presenter. Split `GeoError` into `GeoFormatError`, `GeoBuildError` and the failure enum. `download` becomes `throws(GeoDownloadError)` with a `.notFound` case.

#### CC-GEO-05 Literals in logic
- **Severity:** Low
- **Rules:** FR-43
- **Where:** `renamex_np(staged.path, currentURL.path, 2)` ([`GeoDatabaseStore.swift:100`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L100)), `65_536` ([`GeoDatabase.swift:79`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L79), [`GeoDatabaseStore.swift:49`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L49)), `100_000_000` ([`GeoDatabase.swift:60`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L60)), `1 << 20` four times, `0xFFFE`, `0x00FF_FFFF`, `255`, `6 * 3600`, `24 * 3600` ([`GeoUpdater.swift:16-17`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L16)).
- **Evidence:** the flag `2` has a comment saying it is `RENAME_SWAP`. The retry delays are `TimeInterval` products, not `Duration`.
- **Why it matters:** the caps are the format's bounds and are also checked in the builder (`0xFFFE`, `0x00FF_FFFF`) and the reader (`0xFFFF`), so they must agree.
- **Fix direction:** constants on `GeoFormat` (limits for both sides) and `GeoUpdatePolicy` (`Duration`). Use the system `RENAME_SWAP` name if the SDK exposes it, otherwise a named constant.

#### CC-GEO-06 A dead read, and two sources of truth for the dataset date
- **Severity:** Low
- **Rules:** FR-47, FR-40
- **Where:** [`GeoDatabase.swift:49`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L49), [`86`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L86), [`85`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L85)
- **Evidence:** `builtSeconds` is read from the header and then discarded with `_ = builtSeconds`. `datasetDate` comes from the header while `metadata.datasetMonth` comes from the JSON, and the reader never checks that they agree.
- **Why it matters:** the same fact is stored twice and can disagree in a damaged or hand-built file.
- **Fix direction:** keep one source (the header date) and derive the month from it, or validate that `firstOfMonth(datasetMonth)` equals the header value at open.

#### CC-GEO-07 `findPlace` takes 7 parameters and the index decoding is repeated
- **Severity:** Low
- **Rules:** FR-41, FR-04
- **Where:** [`GeoDatabase.swift:113`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L113), [`116-117`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L116), [`216-225`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L216), [`235`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L235)
- **Evidence:** `findPlace(index:data:blocks:total:indexEntry:key:max:)`. `validateRanges` takes 6. The ternary `indexEntry == 8 ? data.geoU32(...).map(UInt64.init) : data.geoU64(...)` appears four times.
- **Why it matters:** a third address family would be a copy of both functions.
- **Fix direction:** a `RangeIndex` value (offsets, entry width, block count, total, max key) with `firstStart(_:)`, `dataOffset(_:)` and the block reader. `findPlace` and `validateRanges` take the index and the key.

#### CC-GEO-08 `geo-build` has one exit code and does not validate the month on every path
- **Severity:** Low
- **Rules:** FR-37, FR-49
- **Where:** [`main.swift:6`](../../../geo-lookup/Sources/geo-build/main.swift#L6), [`main.swift:21`](../../../geo-lookup/Sources/geo-build/main.swift#L21), [`GeoDatabaseBuilder.swift:295-300`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L295)
- **Evidence:** `fail` always exits 2, for usage errors and for build failures. `guard let url = sourceURL ?? GeoSource.downloadURL(month: month)` validates `month` only when `--source-url` is absent. `firstOfMonth` returns 0 for a malformed month, so `--month foo --source-url X` builds a file whose header date is 1970. The tool has no tests.
- **Why it matters:** a mistyped month in the one place that produces the shipped database yields a silently wrong header.
- **Fix direction:** validate `month` with `GeoSource.downloadURL(month:) != nil` always, exit 64 for usage and 1 for failure, and test the argument parsing as a function.

#### CC-GEO-09 Comments and files record process history
- **Severity:** Low
- **Rules:** FR-45
- **Where:** `geo-lookup/README.md`, `geo-lookup/WORKLOG.md`, `geo-lookup/Verification/tests-geo-dns-final.log`, [`GeoDatabaseBuilder.swift:225-227`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L225)
- **Evidence:** the README points to `private research notes...` as "vendor evidence" and says the format is original. The log is named for a geo and DNS run. A builder comment explains a memory optimisation by saying how many MB "those two copies were" in a past peak.
- **Why it matters:** history in comments goes stale, and a log with another module's name is hard to trust.
- **Fix direction:** present-tense comments, and move the worklog and logs out of the package.

### 4.7 Tests

#### TST-GEO-01 The `.ocgeo` format is not pinned by a golden file
- **Severity:** Medium
- **Rules:** FR-23
- **Where:** `RobustnessTests.swift:5-14`, `DatabaseTests.swift:65-68` (`testChunkingDoesNotChangeTheFile`), `StoreAndUpdaterTests.swift:220-240` (`BundledDatabaseTests`)
- **Evidence:** the only version test flips byte 8 to 9 and expects `unsupportedVersion(9)`. `testChunkingDoesNotChangeTheFile` compares the builder with itself. The one test that reads a file made outside the test run, `BundledDatabaseTests`, throws `XCTSkip` when `Data/geoip.ocgeo` is absent, and the README says that file is excluded from source archives.
- **Why it matters:** swapping two header fields, changing the block size or the varint order passes every test, and breaks every shipped database (the seed and all installs) with `corrupt`.
- **Fix direction:** commit a tiny `.ocgeo` built from `Fixture.small` (a few hundred bytes) with its expected SHA-256, a test that opens it and checks a table of lookups, and a test that the builder output equals the file byte for byte. Add the version 1 metadata JSON as a second fixture (OCP-GEO-01).

#### TST-GEO-02 Two sleeps, one of them 2 seconds and timing-dependent
- **Severity:** Medium
- **Rules:** FR-49
- **Where:** `StoreAndUpdaterTests.swift:16` (`Task.sleep` 2 s in `.hang`), `StoreAndUpdaterTests.swift:180` (`Task.sleep` 300 ms)
- **Evidence:** `testConcurrentChecksDoNotOverlap` takes 2.05 s of the 3.4 s suite in `Verification/tests-geo-dns-final.log`. The test waits 300 ms and then expects the first `check()` to be inside the downloader. On a loaded machine the second call can arrive first and the assertion on `.failed("an update is already running")` fails.
- **Why it matters:** a fixed delay is both slow and racy.
- **Fix direction:** a downloader fake that signals when it has been entered (an `AsyncStream` or continuation) and waits for an explicit release. No sleeps.

#### TST-GEO-03 The corruption fuzz is not reproducible
- **Severity:** Low
- **Rules:** FR-49
- **Where:** `RobustnessTests.swift:24-34`
- **Evidence:** `SystemRandomNumberGenerator`, 600 rounds, and `XCTAssertGreaterThan(opened, 50)`. A failure cannot be replayed.
- **Why it matters:** a crash in a lookup path found once would be lost.
- **Fix direction:** a seeded generator, with the seed printed in the failure message.

#### TST-GEO-04 Assertions on message text
- **Severity:** Low
- **Rules:** FR-49
- **Where:** `StoreAndUpdaterTests.swift:88,147,152,173,182`
- **Evidence:** `message.contains("download failed")`, `m1.contains("refused")`, `m2.contains("notPlausible")`, `XCTAssertEqual(second, .failed("an update is already running"))`.
- **Why it matters:** rewording a message breaks the tests, and the tests cannot tell two different causes with similar words apart.
- **Fix direction:** assert on the failure enum from CC-GEO-04.

#### TST-GEO-05 Test support is not hermetic or thread-safe, and the suites are XCTest
- **Severity:** Low
- **Rules:** FR-24, FR-49, FR-11
- **Where:** `Support.swift:34-38`, `Support.swift:48`, `StoreAndUpdaterTests.swift:4,24`
- **Evidence:** `Fixture.gzip` runs `/usr/bin/gzip` with `Process` and a `DispatchQueue.global()` writer. `nonisolated(unsafe) static var cleanup: [URL]` is shared by every test. `FakeDownloader` and `Clock` are `@unchecked Sendable`. All suites are XCTest and named by area (`MemoryTests`, `RobustnessTests`).
- **Why it matters:** the tests depend on a system binary, and the shared cleanup list is a race once tests run in parallel.
- **Fix direction:** write the gzip fixture with a stored-block encoder in the test support (or commit a small `.gz` file), use `addTeardownBlock` or Swift Testing traits for cleanup, and name suites by production type.

#### TST-GEO-06 `geo-build`, the v6 overlap case and the state-write failure are untested
- **Severity:** Low
- **Rules:** FR-49
- **Where:** `DatabaseTests.swift:92-111` (`testBuilderRejectsBadInput`)
- **Evidence:** the rejection table has no IPv6 overlap row, which is why BUG-GEO-01 is not caught. Nothing exercises `main.swift`. The install step has no failing-write test.
- **Why it matters:** the claims in the README ("rejects unsorted, overlapping or malformed rows") exceed the tests.
- **Fix direction:** add the IPv6 overlap row, a parser test for the tool's arguments once it is a function, and an install failure test through the store fake.

### 4.8 Defects

#### BUG-GEO-01 Overlapping IPv6 ranges are accepted
- **Severity:** Low
- **Verdict:** Confirmed
- **Rules:** FR-38
- **Where:** [`GeoDatabaseBuilder.swift:28-45`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L28)
- **Evidence:** `if !truncating, let previousEnd = lastEnd, start <= previousEnd { throw GeoError.overlappingRange(line: line) }`. The check is skipped when `truncating` is true, which is the IPv6 encoder.
- **Trace:** feed `2001:db8::,2001:db8:0:ff::,...` then `2001:db8:0:80::,2001:db8:1::,...` (the second starts inside the first). `start == held.start` is false, `start > held.start` is true, the overlap test is skipped, the first range is emitted and the second becomes pending. No error is thrown and the overlap is resolved silently in favour of the later row. The intended tolerance is only a shared last /64 (`start == previousEnd`).
- **Impact:** none with the real DB-IP file, which is gap-free and sorted. It contradicts the README's "rejects overlapping rows" for malformed input to `geo-build` and for the updater, which relies on the builder plus plausibility floors.
- **Fix direction:** in truncating mode reject `start < previousEnd` and allow `start == previousEnd`. Add the row to `testBuilderRejectsBadInput`.

#### BUG-GEO-02 A state-write failure after the swap reports a failed update, and the new database is not loaded
- **Severity:** Low
- **Verdict:** Plausible
- **Rules:** FR-37
- **Where:** [`GeoDatabaseStore.swift:93-114`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L93), [`GeoUpdater.swift:123-127`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L123)
- **Evidence:** `install` swaps the file at line 100 and only then writes the state (`try encoder.encode(state).write(to: temporary)` at 111, `guard rename(...) == 0 else { throw ... }` at 113).
- **Trace:** if the state write or rename fails (disk full, permissions), `install` throws after the new database is already `geoip.ocgeo`. `attempt` returns `.failure("update refused: ...")`. The daemon's scheduler sees `.failed` and does not call `provider.reload()` ([`GeoSupport.swift:158-166`](../../../daemon-host/Sources/DaemonHost/GeoSupport.swift#L158)), so the running process keeps the old database until restart. `state.installed` still names the old month, so `check()` downloads and builds the same month again after the back-off. `openCurrent` heals itself after a restart, by hashing the file against its trailer.
- **Fix direction:** write the state first with the new record marked pending, or treat the swap as the commit and report `.installed` with a warning. A test through the store fake from DIP-GEO-01.

### 4.9 Remote handling summary (for the lead)

`geo-build` makes no network call. The remote path is `GeoDownloading` (port in this package, one requirement, documented contract), `GeoDatabaseUpdater` (host allow-list through `GeoSource.isAllowedDownload`, month file then previous month, size cap from policy, deep validation, plausibility floors, previous file kept) and the daemon's `URLSessionGeoDownloader` (ephemeral session, no cookies or cache, TLS 1.2 minimum, every redirect refused, status 200 only, 404 to `notFound`, size checked from headers and again after). The structure is right. What is missing is the typed failure (CC-GEO-04), a shared contract suite (LSP-GEO-01), and cancellation (DIP-GEO-03). The DB-IP archive has no published hash, so the recorded SHA-256 is the first-download value and nothing more.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Strict versioned format with a trailer hash | Magic, exact version, fixed header, contiguous sections, size relations and a SHA-256 make a damaged file fail at open | [`GeoDatabase.swift:44-76`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L44), `testChecksumDetectsAnyFlippedByte` |
| Untrusted-file reading discipline | Every offset is bounds-checked, lookups read inside validated windows and a damaged entry answers no location | [`GeoFormat.swift:48-93`](../../../geo-lookup/Sources/GeoLookup/GeoFormat.swift#L48), `testCorruptedFilesNeverCrashLookups` |
| Memory-mapped database and streamed hash | A 51 MiB file is paged in on demand and the hash runs through a separate read | [`GeoDatabase.swift:22-39`](../../../geo-lookup/Sources/GeoLookup/GeoDatabase.swift#L22), `testTheDatabaseReadsTheCallersBytesInPlace` |
| Vouched open | The whole-file hash is skipped only when the install record names this exact trailer | [`GeoDatabaseStore.swift:83-87`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L83), `testStoreSkipsTheWholeFileHashOnlyWhenTheInstallRecordVouchesForTheFile` |
| `GzipStreamDecoder` as an enum state machine with bounded memory | It checks CRC and size and holds back the trailer for a decoder that swallows input | [`GzipStream.swift:7-67`](../../../geo-lookup/Sources/GeoLookup/GzipStream.swift#L7), `GzipTests` |
| Streaming builder with a temp file and rename | The daemon's peak memory is bounded and no partial file is ever visible | [`GeoDatabaseBuilder.swift:228-253`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseBuilder.swift#L228), `testStreamedBuildEqualsTheInMemoryBuild` |
| Updater safety rules | One host, redirects refused, size cap, deep validation, range floors, no shrinking below half, previous file kept, never overlaps itself | [`GeoUpdater.swift:69-128`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L69), `testImplausibleOrDamagedDatasetsAreRefused`, `testShrinkAgainstInstalledIsRefused` |
| `GeoDownloading` as a port owned by this package | The daemon supplies URLSession and tests supply fakes | [`GeoUpdater.swift:5-7`](../../../geo-lookup/Sources/GeoLookup/GeoUpdater.swift#L5) |
| Atomic swap with a kept previous file | A reader sees the old or the new database and a damaged current falls back | [`GeoDatabaseStore.swift:93-114`](../../../geo-lookup/Sources/GeoLookup/GeoDatabaseStore.swift#L93), `testStoreFallsBackToPreviousWhenCurrentIsDamagedAndToSeed` |
| Attribution carried with the data | The licence text and URL are in the file, the state and the constants | [`GeoLocation.swift:21-64`](../../../geo-lookup/Sources/GeoLookup/GeoLocation.swift#L21), `Data/ATTRIBUTION.txt` |
| Month and URL validation in one place | `GeoSource.downloadURL` rejects malformed months and `isAllowedDownload` rejects userinfo, ports and lookalike hosts | [`GeoLocation.swift:57-63`](../../../geo-lookup/Sources/GeoLookup/GeoLocation.swift#L57), `testSourceRules` |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | N/A | Library and one tool. |
| FR-02 | Partial | `GeoDatabaseBuilder` has 15 stored properties, at the limit, and three kinds of work (SRP-GEO-01). The rest are well under 15. |
| FR-03 | Partial | `openCurrent` decides and performs (SRP-GEO-04). The updater's schedule decision is nearly pure. |
| FR-04 | Partial | State file written three ways, index decode four times, a fake downloader in two packages (SRP-GEO-06, CC-GEO-07, LSP-GEO-01). |
| FR-05 | Supported | `GzipStreamDecoder.State` is an enum. |
| FR-06 | Supported | No follow-up calls. |
| FR-07 | Supported | Results are return values. `GeoDatabaseUpdater.running` is a guard flag, not an outcome carrier. |
| FR-08 | N/A | No views. |
| FR-09 | Open | `openCurrent` writes to disk (SRP-GEO-04). |
| FR-10 | Supported | Only data and the legal attribution string. |
| FR-11 | Partial | File and type names do not match in four places (SRP-GEO-05). |
| FR-12 | N/A | No screens. |
| FR-13 | Supported | 2 `default:` in sources, one over CLI option strings and one over an address-family pair, both external input. |
| FR-14 | Supported | One source (`GeoSource`), one format table (`GeoFormat.Section`). |
| FR-15 | N/A | No JavaScript. |
| FR-16 | N/A | Not a refreshable source. The daemon owns the schedule. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No reusable component. |
| FR-19 | Open | `GeoDownloading` has a real adapter and two fakes and no shared contract suite (LSP-GEO-01). |
| FR-20 | Partial | Database opens fail closed and nothing is overwritten except damaged data replaced by a seed. `readState` returns empty (CC-GEO-03). |
| FR-21 | Supported | No protocol extension defaults. |
| FR-22 | Supported | No identity types. |
| FR-23 | Partial | Format has magic, version and a documented layout. No golden file, unversioned metadata and state JSON (TST-GEO-01, OCP-GEO-01). Dates are explicit (`.iso8601`, Unix seconds in the header). |
| FR-24 | Partial | 2 `@unchecked Sendable` outside an allow-listed file, probably unnecessary (ISP-GEO-01). One `nonisolated(unsafe)` in test support. |
| FR-25 | N/A | No views or models. |
| FR-26 | Supported | `GeoDownloading` has 1 requirement. |
| FR-27 | N/A | Not observable. |
| FR-28 | Partial | No `[String: Any]`. `GeoDatabaseBuilder` and mutable `GeoState` are `public` for tests (ISP-GEO-01). |
| FR-29 | Supported | Lookups take address text or keys and return domain values. |
| FR-30 | Supported | Adapters are built by the daemon and by `geo-build`. One default clock. |
| FR-31 | Supported | No globals. `GeoSource` constants are values. |
| FR-32 | Open | 11 `FileManager.default` sites and 7 POSIX renames in the module, no port (DIP-GEO-01). |
| FR-33 | Partial | Updater clock injected. `Date()` in the store and as defaults (DIP-GEO-02). |
| FR-34 | Supported | Depends on nothing in the repository. |
| FR-35 | Partial | Downloader is a port owned here. The response policy sits in the daemon adapter (CC-GEO-04, LSP-GEO-01). |
| FR-36 | Supported | No sample mode. The seed is a real file. |
| FR-37 | Open | Untyped `throws`, `failed(String)`, one error enum for four layers (CC-GEO-04). |
| FR-38 | Open | 21 `try?` lines, none commented, several harmful (CC-GEO-02). |
| FR-39 | Partial | No sleeps. One `Task.detached` that ignores cancellation (DIP-GEO-03). |
| FR-40 | Partial | File names (`geoip.ocgeo`, `.previous`, `geo-state.json`) are declared once. Failure text is used as a key. Dataset date stored twice (CC-GEO-04, CC-GEO-06). |
| FR-41 | Open | 37 over-wide source lines, `GeoDatabase.init` 46, `process` 44, `findPlace` 7 parameters (CC-GEO-01, SRP-GEO-02, SRP-GEO-03, CC-GEO-07). |
| FR-42 | Supported | "Database", "store", "updater", "source" are used consistently. |
| FR-43 | Partial | Policy has named thresholds. Format caps and delays are bare literals (CC-GEO-05). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Mostly present-tense comments. One history comment and process files (CC-GEO-09). |
| FR-46 | N/A | No user text. |
| FR-47 | Partial | One dead read (CC-GEO-06). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Partial | No network, mostly deterministic. XCTest, two sleeps, unseeded fuzz, message-text asserts, no golden (TST-GEO-01 to TST-GEO-06). |

## 7. Proposed fix order for this area

1. **Characterize the format.** Commit a small `.ocgeo` fixture with its SHA-256 and the version 1 metadata JSON, with lookup and byte-equality tests. No production change. Closes TST-GEO-01.
2. **Typed failures first.** `GeoUpdateFailure`, split `GeoError`, persisted code instead of text, tests on the enum, `download` with a typed error. Closes CC-GEO-04, TST-GEO-04 and half of LSP-GEO-01.
3. **Fix the two defects with tests.** IPv6 overlap row (BUG-GEO-01). The install order with a fake store (BUG-GEO-02) needs step 5 first, so write the test then.
4. **Small mechanical clean-ups.** Harmless-comment or logged `try?`, named constants, line widths, the dead read, month validation and exit codes in `geo-build`. Closes CC-GEO-01, CC-GEO-02 (the harmless ones), CC-GEO-05, CC-GEO-06, CC-GEO-08, CC-GEO-09.
5. **Store port.** `GeoStoring` with the real store and a fault-injecting fake, one `writeState`, `readState() throws` with a moved-aside damaged file, `openCurrent` split into plan and execute. Closes DIP-GEO-01, SRP-GEO-04, SRP-GEO-06, CC-GEO-03, BUG-GEO-02 and the state half of CC-GEO-02.
6. **Version the metadata and state.** Optional new fields and a schema key, with the fixtures from step 1 as the migration test. Closes OCP-GEO-01.
7. **Split by responsibility.** `GeoHeader` shared by reader and writer, then the builder into CSV reader, place table and writer, `inflate` out of `process`, `RangeIndex`, one file per type name. Each step keeps the fixture green. Closes SRP-GEO-01, SRP-GEO-02, SRP-GEO-03, SRP-GEO-05, CC-GEO-07.
8. **Cancellation and clock.** Drop `Task.detached`, check cancellation between chunks and before install, pass `installedAt` in. Closes DIP-GEO-03, DIP-GEO-02.
9. **Tests.** Contract suite for `GeoDownloading` with one shared fake, no sleeps, a seeded fuzz, a stored-block gzip fixture, Swift Testing by production type. Closes LSP-GEO-01, TST-GEO-02, TST-GEO-03, TST-GEO-05, TST-GEO-06. Make the builder `package` and try plain `Sendable` (ISP-GEO-01).

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `Sources/GeoLookup/GeoDatabase.swift` | `GeoDatabase.init(data:verifyChecksum:)` (line 41) | 46 | split planned | The validation is one straight sequence, but it parses a header the writer also produces. A shared `GeoHeader` takes the parsing, and the init shrinks to checksum and metadata. |
| `Sources/GeoLookup/GzipStream.swift` | `GzipStreamDecoder.process` (line 22) | 44 | split planned | Extract the `.body` inflate loop and the trailer check. The state enum and the switch stay. |
| `Sources/GeoLookup/GeoDatabaseBuilder.swift` | `GeoDatabaseBuilder` (type, not flagged by the size report) | about 245 | split planned | Three reasons to change (CSV, place tables, file format). Under the size trigger, split for responsibility only. |
| `Sources/GeoLookup/GeoDatabase.swift` | `GeoDatabase` (type with `GeoAddress`) | 220 | one concept | One read-only view of one file. `GeoAddress` moves to its own file for naming, not size. |
| `Sources/GeoLookup/GeoDatabaseBuilder.swift` | `layout()` (line 256) and `placeReference` (line 130) | 36, 34 | one concept | Under the function trigger. `layout` is the writer half of SRP-GEO-02. |
