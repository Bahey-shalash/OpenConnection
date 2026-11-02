# Updater (OpenConnectionUpdater and make-appcast)

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 29 findings below, 16 are closed,
> 12 are open and 1 are superseded. The status of each is in [finding-status.md](../finding-status.md#upd). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `app-updater/` (library target `OpenConnectionUpdater` with 11 files, executable `make-appcast`, tests, `Package.swift`). 16 files, 1,463 lines (900 source, 547 tests, 16 manifest). No third-party dependencies. All three targets are compiled in Swift 5 language mode ([`Package.swift:12-14`](../../../app-updater/Package.swift#L12)). The only consumer is `app/` (`PackageUpdater` in [`Updates.swift:78`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L78)). The shipped endpoint is empty ([`Updates.swift:18`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L18)), so no update can run in a current build.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | The flow is one concept, but the "may this bundle replace the running app" decision lives in four places and the preferences struct holds both user settings and replay-protection state. |
| O Open/closed | Good | Small closed enums (`Channel`, `UpdateError`), one verifier protocol, one file-operations protocol. |
| L Liskov substitution | Mixed | The two `PreferencesStore` conformers disagree on failure, and `load()` cannot fail at all. |
| I Interface segregation | Mixed | `BundleVerifier`, `Unarchiver` and `InstallFileOps` are small. `UpdateController` exposes its store and a test-only install target. |
| D Dependency inversion | Mixed | Verifier, unarchiver, file operations and clock are injected. But defaults build I/O, `URLSession` is concrete, and `FileManager.default` appears 12 times. |
| Clean code | Mixed | Low line density and a typed error enum. But 31 `try?` lines (several on file moves and persisted security state), fail-open defaults, and false statements in the README. |
| Tests | Mixed | 50 hermetic tests, injected clock, no sleeps. But one 305-line class pins eight types, and the security negative paths that matter most are missing. |

## 1. Summary

- **The feed trust chain is strong and decided in one place.** `AppcastVerifier.verify` decodes the envelope, checks the Ed25519 signature over the exact payload bytes against the pinned key, and only then parses the payload. Every failure throws a typed `UpdateError` ([`Appcast.swift:98-113`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L98)). It is called from exactly one place in the app path ([`UpdateController.swift:80`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L80)). Keep it.
- **The bundle admission decision is not decided once.** The identity, version and build rules are written inline in `stage` ([`UpdateController.swift:130-138`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L130)). The signature and Team ID check runs through `BundleVerifier` at stage time and again in a post-install closure ([`:139`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L139), [`:153-155`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L153)). `rollbackToPrevious` runs no check at all (BUG-UPD-02, SRP-UPD-01).
- **The release tool can destroy the signing key.** `make-appcast keygen` writes the key with `FileManager.createFile`, which replaces an existing file, although the error text says "(exists?)" ([`FeedBuilder.swift:52-56`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L52)). Every shipped app pins the old public key (BUG-UPD-01).
- **Replay protection fails open.** `newestFeedDate` lives in the user preferences file. If the file is unreadable it loads as defaults, and a failed write is dropped silently ([`Preferences.swift:41-51`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L41)). Then an older signed feed is accepted (BUG-UPD-03, SRP-UPD-02).
- **31 `try?` lines in 900 lines.** By category: 6 map a parse failure to a typed error (fail-closed, no cause kept), 5 swallow preference persistence, 15 sit on file moves, removals and backup discovery in `Installer.swift`, 2 clean up the staging folder, 4 others (the redirect guard, two handle closes, one directory listing). The ones that matter are listed in CC-UPD-01.
- **Fail-open default for the host list.** An empty `allowedHosts` set means "any HTTPS host" ([`UpdateController.swift:19`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L19), [`Appcast.swift:123`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L123)), and the app's endpoint defaults to the empty list (CC-UPD-03).
- **The Team ID check is a string comparison, not an anchored requirement.** `SecurityBundleVerifier` validates the candidate's seal and then compares `kSecCodeInfoTeamIdentifier` strings. It never evaluates a code requirement anchored to Apple's CA (DIP-UPD-04).
- **The build number contract with `deployment/` is broken.** `BundleInfo.read` needs an integer `CFBundleVersion` ([`BundleSecurity.swift:17`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L17)), but `deployment/build.py` stamps `20261028.1238` (BUG-UPD-04, shared with BUG-DEP-02).
- **Dependencies are mostly injected, with seams still missing.** `FileManager.default` appears on 12 lines and only four operations sit behind `InstallFileOps`. Default arguments construct `URLSession`, `SecurityBundleVerifier`, `DittoUnarchiver` and `DefaultInstallFileOps` ([`UpdateController.swift:60-65`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L60)). `HTTPSClient` takes a concrete `URLSession`.
- **Some code ships unused.** `UpgradePlan` (a plan for steps nothing executes, and the cause of all 10 source lines over 160 characters), `UpdaterConfiguration.currentVersion` (never read), `InMemoryPreferencesStore` (tests only).
- **Tests are hermetic but weighted to the happy path.** `UpdateControllerTests` is one 305-line class with 41 tests over eight production types. Not covered: rollback with a failing verifier, empty host list, corrupt preferences, `keygen` over an existing file, a dotted `CFBundleVersion`, cancellation.

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `UpdateController.swift` | 134 | `CheckResult`, `StagedUpdate`, `UpdaterConfiguration`, `UpdateController` | Check, select, skip, stage, install, rollback | everything below | One concept (the update flow). SRP-UPD-01 applies to the admission rule inside it. |
| `Appcast.swift` | 102 | `Channel`, `AppcastItem`, `Appcast`, `SignedAppcast`, `PinnedKey`, `AppcastSigner`, `AppcastVerifier`, `URLPolicy` | Feed model, signing, verification, URL policy | `CryptoKit` | Mixed: `URLPolicy` belongs with the network code (SRP-UPD-03). |
| `Installer.swift` | 117 | `InstallFileOps`, `DefaultInstallFileOps`, `InstallReceipt`, `AtomicInstaller` | Swap, fallback renames, post-install check, rollback, prune, restore | `FileManager`, `renamex_np` | One concept (atomic replace with rollback). Good seam (`InstallFileOps`). |
| `Network.swift` | 66 | `RedirectGuard`, `NetworkLimits`, `HTTPSClient` | Feed fetch, streaming download with hash and cap, redirect and response policy | `URLSession`, `CryptoKit` | One concept. DIP-UPD-02 applies. |
| `BundleSecurity.swift` | 52 | `BundleInfo`, `BundleVerifier`, `SecurityBundleVerifier` | Info.plist reading, code signature and Team ID check | `Security` | Mixed: `BundleInfo` is unrelated to signatures (SRP-UPD-03). |
| `Preferences.swift` | 42 | `UpdatePreferences`, `PreferencesStore`, `InMemoryPreferencesStore`, `FilePreferencesStore` | Settings, replay state, due check, two stores | `FileManager` | Mixed: SRP-UPD-02. |
| `Unarchive.swift` | 28 | `Unarchiver`, `DittoUnarchiver`, `BundleFinder` | Run `ditto`, find the single `.app` | `Process` | Mixed: `BundleFinder` is separate (SRP-UPD-03). |
| `Errors.swift` | 47 | `UpdateError` | Typed failures with English text | none | Good. Text belongs to a presenter (CC-UPD-02). |
| `Version.swift` | 49 | `Version` | Dotted version with pre-release ordering | none | Good: pure, one concept. |
| `FeedBuilder.swift` | 49 | `FeedBuilder` | Release-side hashing, input model, private key files | `CryptoKit` | One concept. BUG-UPD-01 lives here. |
| `UpgradePlan.swift` | 27 | `UpgradeStep`, `UpgradePlan` | Prose plan for the app, daemon and extension upgrade | none | Dead data (CC-UPD-08). |
| `make-appcast/main.swift` | 48 | script | keygen, sign, verify, hash commands | `OpenConnectionUpdater` | CLI composition root. Small items in CC-UPD-09. |
| `FeedTests.swift` | 60 | `FeedTests` | Signature, version, key, hashing tests | library | Good. |
| `Support.swift` | 99 | `StubURLProtocol`, fakes, `Fixture` | Test support | library | Good, but global stub state (TST-UPD-03). |
| `UpdateControllerTests.swift` | 308 | `UpdateControllerTests` | Controller, installer, ditto, verifier, plan and store tests | library | Weak: eight production types in one class (TST-UPD-01). |

## 3. Responsibility maps of the major types

### 3.1 `UpdateController` ([`UpdateController.swift:51-162`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L51), 7 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Wire defaults for network, verifier, unarchiver, file operations, clock | [`60-70`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L60) | stored ports | `URLSession`, `SecurityBundleVerifier`, `DittoUnarchiver`, `DefaultInstallFileOps` |
| Check: due test, fetch, verify feed, replay test, persist, select | [`75-92`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L75) | `UpdatePreferences` | `HTTPSClient`, `AppcastVerifier`, `PreferencesStore` |
| Select the newest eligible item | [`95-102`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L95) | none | `UpdatePreferences`, `UpdaterConfiguration` |
| Skip a version | [`104-108`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L104) | preferences | `PreferencesStore` |
| Stage: downgrade guard, host guard, staging folder, download, unpack, identity guards, signature check | [`113-145`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L113) | staging directory | client, unarchiver, `BundleFinder`, `BundleInfo`, verifier |
| Install with post-install signature check | [`150-156`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L150) | none | `AtomicInstaller`, verifier |
| Roll back | [`159-161`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L159) | none | `AtomicInstaller` |

**Verdict.** One concept (the update flow), correctly a facade over small collaborators. The stage function (33 lines) mixes four admission rules with the I/O sequence. Extract the rules (SRP-UPD-01). Do not split the class by size.

### 3.2 `AtomicInstaller` ([`Installer.swift:33-141`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L33))

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Copy next to the target | [`58-62`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L58) | none | `InstallFileOps` |
| Swap, or two-rename fallback with undo | [`63-83`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L63) | none | `InstallFileOps` |
| Post-install check, retire old copy, roll back on failure | [`90-113`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L90) | none | `postInstallCheck` |
| Prune old backups | [`115-125`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L115) | none | `FileManager` |
| Restore the kept previous version | [`128-140`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L128) | none | `install` |

**Verdict.** One concept (replace a bundle atomically and be able to undo it). The seam is right and well tested with failing operations. The faults are in its details (CC-UPD-01, CC-UPD-04, BUG-UPD-02, BUG-UPD-06).

## 4. Findings

### 4.1 Single responsibility

#### SRP-UPD-01 The "may this bundle replace the running app" decision is spread over four places, and rollback skips it
- **Severity:** High
- **Rules:** FR-03, FR-04
- **Where:** [`UpdateController.swift:98`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L98), [`:114`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L114), [`:130-139`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L130), [`:153-155`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L153), [`:159-161`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L159), [`Installer.swift:93-95`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L93)
- **Evidence:** the downgrade rule `build > currentBuild` is written three times (select line 98, stage lines 114 and 136). Identity and version are checked inline in `stage`. The signature check runs in `stage` and, through a closure, after the swap in `install`. `rollbackToPrevious` passes no check ([`:160`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L160)).
- **Why it matters:** the update path is the one route by which new root-adjacent code (the app bundle carries the daemon and the extensions) reaches the machine. A rule that exists in four copies has already been forgotten in the fifth path (BUG-UPD-02).
- **Fix direction:** one pure `UpdateAdmission` type, `requireAdmissible(item:, candidate: BundleInfo, running: BundleInfo, runningBuild:)`, tested alone. Both `stage` and the restore path call it, and `BundleVerifier` stays the single port for the signature.

#### SRP-UPD-02 `UpdatePreferences` mixes user settings with replay-protection state, and two owners write the file
- **Severity:** Medium
- **Rules:** FR-01, FR-04, FR-27
- **Where:** [`Preferences.swift:5-15`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L5), [`UpdateController.swift:82-84`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L82), [`Updates.swift:100-104`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L100), [`:115`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L115)
- **Evidence:** `automaticChecks`, `checkInterval`, `channel` and `skippedVersions` are user choices. `newestFeedDate` is a security fact. The controller and the app's `PackageUpdater` both do load, change, save on the same `PreferencesStore` with no lock and no atomic update method.
- **Why it matters:** a settings save in the app can overwrite a check result written a moment before (lost update), and a user-visible reset of "preferences" also resets replay protection.
- **Fix direction:** a separate `FeedTrustState` (newest accepted date) with one owner (the controller), and an `update(_ change: (inout UpdatePreferences) -> Void)` method on the store.

#### SRP-UPD-03 Three files hold a second, unrelated concept
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`Appcast.swift:115-125`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L115) (`URLPolicy`), [`BundleSecurity.swift:4-21`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L4) (`BundleInfo`), [`Unarchive.swift:25-34`](../../../app-updater/Sources/OpenConnectionUpdater/Unarchive.swift#L25) (`BundleFinder`)
- **Evidence:** `URLPolicy` is network policy used by `Network.swift` and the controller, `BundleInfo` reads a plist, `BundleFinder` lists a directory.
- **Why it matters:** "where is the rule for allowed URLs" is not answerable from a file name.
- **Fix direction:** `URLPolicy.swift`, `BundleInfo.swift`, `BundleFinder.swift`, each named after its concept.

### 4.2 Open/closed

#### OCP-UPD-01 The channel rule is a boolean expression inside `select`
- **Severity:** Low
- **Rules:** FR-14
- **Where:** [`UpdateController.swift:97`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L97)
- **Evidence:** `.filter { prefs.channel == .beta || $0.channel == .stable }`.
- **Why it matters:** a third channel needs an edit in the controller. Today there are two channels and the code is correct.
- **Fix direction:** `Channel.includes(_ itemChannel: Channel) -> Bool` with a test table.

### 4.3 Liskov substitution

#### LSP-UPD-01 The two `PreferencesStore` conformers disagree on failure, and `load()` cannot fail
- **Severity:** Medium
- **Rules:** FR-19, FR-20
- **Where:** [`Preferences.swift:25-52`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L25)
- **Evidence:** `func load() -> UpdatePreferences` and `func save(_ prefs:)` are non-throwing. `FilePreferencesStore.load` returns `UpdatePreferences()` on any read or decode error and `save` ignores every error. `InMemoryPreferencesStore` never fails, and all controller tests use it ([`UpdateControllerTests.swift:15`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L15)).
- **Why it matters:** the protocol cannot express "unreadable", so a failed read becomes an empty, fresh start (BUG-UPD-03). The tests can never see that behaviour.
- **Fix direction:** `load() throws -> UpdatePreferences?` and `save(_:) throws`, a shared contract suite for both conformers, and a controller policy for "unreadable" (fail the check, keep the newest date, move the file aside).

#### LSP-UPD-02 `InstallFileOps` has three conformers and no contract suite
- **Severity:** Low
- **Rules:** FR-19
- **Where:** [`Installer.swift:5-23`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L5), [`Support.swift:92-113`](../../../app-updater/Tests/OpenConnectionUpdaterTests/Support.swift#L92)
- **Evidence:** `DefaultInstallFileOps`, `FailingOps` and `FlakyOps` exist, but nothing pins the semantics every conformer must share (a `move` onto an existing path fails, a `swap` of missing paths throws).
- **Why it matters:** the fallback path depends on `move` failing when the backup exists. A fake that overwrote silently would hide a bug.
- **Fix direction:** one parameterised contract suite run against the real adapter on a temp directory and against the fakes.

### 4.4 Interface segregation

#### ISP-UPD-01 `UpdateController` exposes its store and a test-only install target
- **Severity:** Low
- **Rules:** FR-25, FR-47
- **Where:** [`UpdateController.swift:52-53`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L52), [`:150`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L150), [`:159`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L159)
- **Evidence:** `public let configuration` and `public let store`, and `install(_:over target: URL? = nil)` and `rollbackToPrevious(over:)` accept any target path. The app keeps its own reference to the store and writes to it behind the controller (SRP-UPD-02). Only tests pass a target.
- **Why it matters:** a public API that can install over an arbitrary path is wider than the product needs.
- **Fix direction:** make the target a constructor argument of the controller (fixed at wiring), and hide `store`.

### 4.5 Dependency inversion

#### DIP-UPD-01 Default arguments construct I/O dependencies
- **Severity:** Medium
- **Rules:** FR-30, FR-33
- **Where:** [`UpdateController.swift:60-65`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L60), [`Installer.swift:39`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L39)
- **Evidence:** `session: URLSession = URLSession(configuration: .ephemeral)`, `verifier: BundleVerifier = SecurityBundleVerifier()`, `unarchiver: Unarchiver = DittoUnarchiver()`, `fileOps: InstallFileOps = DefaultInstallFileOps()`, `now: () -> Date = Date.init`, and `ops: InstallFileOps = DefaultInstallFileOps()`.
- **Why it matters:** a caller that forgets an argument gets the live, real implementation. The one wiring site (`PackageUpdater.make`) is not forced to state its choices.
- **Fix direction:** no defaults. The wiring site in the app (or a `live()` factory in one file) passes each adapter.

#### DIP-UPD-02 No HTTP port, and the response policy is inline
- **Severity:** Medium
- **Rules:** FR-35, FR-36, FR-37
- **Where:** [`Network.swift:22-75`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L22)
- **Evidence:** `HTTPSClient` holds a `URLSession`. Status handling, the allowed-host test on the final URL and the size policy live in `check`, `fetchFeed` and `download`. Tests drive it through `StubURLProtocol`.
- **Why it matters:** the rules of a trustworthy response are security rules and can only be tested through a real `URLSession` with a global stub.
- **Fix direction:** an `HTTPTransport` port returning a status, headers and an async byte stream, a pure `ResponsePolicy`, and a fake transport in tests.

#### DIP-UPD-03 `FileManager.default` on 12 lines, with only four operations behind a port
- **Severity:** Medium
- **Rules:** FR-32
- **Where:** [`Installer.swift:15-17`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L15), [`:50`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L50), [`:116`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L116), [`:130`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L130), [`UpdateController.swift:118`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L118), [`:152`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L152), [`Network.swift:52`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L52), [`Preferences.swift:49`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L49), [`FeedBuilder.swift:53`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L53), [`Unarchive.swift:28`](../../../app-updater/Sources/OpenConnectionUpdater/Unarchive.swift#L28)
- **Evidence:** `InstallFileOps` covers copy, swap, move and remove. The listing, directory creation, file creation and the rest go to `FileManager` directly, including in the install, prune and restore code that the file-operations port was meant to isolate.
- **Why it matters:** a failing listing in `prune` or `restorePrevious` cannot be simulated, which is why those branches have `try?` and no tests.
- **Fix direction:** widen the port (`list`, `createDirectory`, `exists`, `attributes`) and use it in the installer, the controller's staging and the preferences store.

#### DIP-UPD-04 The Team ID check compares strings and is not anchored to Apple's CA
- **Severity:** Medium
- **Rules:** FR-03, FR-04
- **Where:** [`BundleSecurity.swift:33-60`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L33)
- **Evidence:** the verifier creates a `SecStaticCode`, runs `SecStaticCodeCheckValidityWithErrors` with strict and nested-code flags and no `SecRequirement`, then reads `kSecCodeInfoTeamIdentifier` and compares it with the running app's value. The README table says the vendor uses "a fixed Developer ID requirement". This design has none.
- **Why it matters:** the check proves the bundle is intact and claims Team ID X. It does not prove the signature chains to an Apple-issued Developer ID certificate with that Team ID. I could not settle from the code how `codesign` fills the team identifier for a self-signed identity, so whether an attacker can forge a matching value is Plausible. The feed signature and the SHA-256 are the other layers, so this is defence in depth.
- **Fix direction:** build a `SecRequirement` (`anchor apple generic and certificate leaf[subject.OU] = "<team>"` and the bundle identifier), pass it to the validity check, and keep the Team ID comparison as a second check.

#### DIP-UPD-05 Swift 5 mode, and the app must paper over missing `Sendable`
- **Severity:** Low
- **Rules:** FR-24
- **Where:** [`Package.swift:12-14`](../../../app-updater/Package.swift#L12), [`Updates.swift:78`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L78), [`deployment/generate.py:96`](../../../deployment/generate.py#L96)
- **Evidence:** `UpdateController` is a non-`Sendable` class with closure and protocol dependencies that are not `Sendable`. The app wraps it in `PackageUpdater: @unchecked Sendable` and a lock. No reason for Swift 5 mode is recorded, and the Xcode generator repeats the choice.
- **Why it matters:** an `@unchecked Sendable` appears in the app only because the library does not offer a safe type. Strict checking is off for the security code.
- **Fix direction:** make the controller an actor (or `Sendable` with `Sendable` ports), move the package to Swift 6, and delete the app's `@unchecked`.

### 4.6 Clean code

#### CC-UPD-01 31 `try?` lines, several on downloads, signatures and file moves
- **Severity:** Medium
- **Rules:** FR-38, FR-20
- **Where:** see the table. The module has 32 occurrences on 31 lines (`Installer.swift:132` has two).
- **Evidence:**

| Site | What is swallowed | Class | Judgement |
|---|---|---|---|
| [`Appcast.swift:76`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L76), [`:101`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L101), [`:107`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L107) | key creation, envelope decode, payload decode | signature path | Fail-closed (mapped to `malformedFeed`). Cause is dropped. Add a same-line reason. |
| [`BundleSecurity.swift:13`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L13), [`:14`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L14) | plist read and parse | signature path | Fail-closed (throws `bundleMismatch`). Acceptable with a reason. |
| [`Network.swift:10`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L10) | URL policy in the redirect guard | download | Fail-closed (redirect refused). Acceptable with a reason. |
| [`Network.swift:54`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L54) | `handle.close()` after the download | download | Harmless, as the hash is checked after the last write. Reason needed. |
| [`Preferences.swift:42`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L42), [`:44`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L44), [`:48`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L48), [`:49`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L49), [`:50`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L50) | read, decode, encode, create folder, write | persisted security state | Fail-open (BUG-UPD-03). Must be `do/catch` with a log line. |
| [`Unarchive.swift:28`](../../../app-updater/Sources/OpenConnectionUpdater/Unarchive.swift#L28) | directory listing | file | An unreadable folder becomes "no app in the download". Cause lost. |
| [`Installer.swift:60`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L60), [`:74`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L74), [`:80`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L80) | remove the hidden sibling copy | file move | Cleanup. A failure leaves `.OpenConnection.oc-new-*` next to the app. Log it. |
| [`Installer.swift:97`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L97) | remove the old backup before the move | file move | A failed removal makes the next move fail, and the cause is hidden. |
| [`Installer.swift:103`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L103), [`:107`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L107) | cleanup after a rollback | file move | Cleanup. Log it. |
| [`Installer.swift:117`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L117), [`:120`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L120), [`:121`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L121), [`:124`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L124) | prune: list, dates, remove | file move | Cleanup. An unreadable date sorts as oldest. Log it. |
| [`Installer.swift:130`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L130), [`:132`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L132) | backup discovery and build reading | file move | An unreadable backup folder becomes `noPreviousVersion` (a failed read shown as empty). Unreadable builds sort as 0. |
| [`Installer.swift:137`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L137), [`:139`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L139) | remove the staging copy, move it back | file move | Can delete the only previous version (BUG-UPD-06). |
| [`UpdateController.swift:142`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L142), [`:152`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L152) | remove the staging folder | file | Cleanup. Log it. |
| [`FeedBuilder.swift:20`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L20), [`:46`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L46) | close a read handle, key parse | release tool | Harmless and fail-closed. |
- **Why it matters:** the risky group is the persisted security state and the backup handling. A silent failure there changes what the next update is allowed to do.
- **Fix direction:** `do/catch` with a log line for the preference, installer and unarchive sites, a one-line reason on the harmless ones, and no `try?` on removal or move calls whose failure changes what is on disk.

#### CC-UPD-02 Not every failure is a typed `UpdateError`, and prose lives in the error enum
- **Severity:** Medium
- **Rules:** FR-37, FR-39, FR-46
- **Where:** [`Network.swift:35`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L35), [`:49`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L49), [`UpdateController.swift:87-91`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L87), [`Errors.swift:26-49`](../../../app-updater/Sources/OpenConnectionUpdater/Errors.swift#L26)
- **Evidence:** the README says "Every failure is a typed `UpdateError`". But `session.bytes(for:)` throws `URLError`, and `createDirectory`, `copyItem` and the file handle calls throw `CocoaError`, all of which escape unwrapped. `checkForUpdate`'s `catch` records any error, including `CancellationError`, as a failed check ([`UpdateController.swift:88-90`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L88)). `UpdateError.description` holds English sentences, and the app uses `"\(error)"` in user text ([`Updates.swift:96`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L96)).
- **Why it matters:** the app cannot tell "the network failed" from "the signature failed", and a cancelled check shortens the next retry interval.
- **Fix direction:** `throws(UpdateError)` with `.network(URLError.Code)`, `.cancelled`, `.fileSystem(operation:)`, and one presenter in the app.

#### CC-UPD-03 An empty host list means "any HTTPS host"
- **Severity:** Medium
- **Rules:** FR-40, FR-30
- **Where:** [`UpdateController.swift:19`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L19), [`:29`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L29), [`Appcast.swift:121-124`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L121), [`Updates.swift:12-18`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L12)
- **Evidence:** `if !hosts.isEmpty, !hosts.contains(...) { throw ... }`, `allowedHosts: Set<String> = []` in the initializer, and `UpdateEndpoint.builtIn` with `allowedHosts: []`.
- **Why it matters:** the default is open. The signed feed still limits what can be installed (it names the download URL), so the host list is a second layer. But the second layer is off unless every caller remembers to fill it.
- **Fix direction:** require a non-empty set (or default to the feed URL's host) and fail configuration otherwise.

#### CC-UPD-04 The post-install check runs after the new bundle is already live
- **Severity:** Medium
- **Rules:** FR-03
- **Where:** [`Installer.swift:59-66`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L59), [`:85`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L85), [`:92-95`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L92)
- **Evidence:** `install` copies the staged bundle to a sibling and swaps it into place. Only then does `finish` read the plist and call `check(target)`, with a rollback on failure. The staged bundle was verified at `stage` time, but it sat on disk until `install`, and the sibling copy is not verified before the swap.
- **Why it matters:** for the moment between swap and check, unverified bytes are at the app's path. Rollback covers a failed check, so this is a window and not a hole. A time-of-check to time-of-use gap also exists between `stage` and `install`.
- **Fix direction:** verify the sibling copy before the swap (decide, then do) and keep the post-swap check as a second layer.

#### CC-UPD-05 The download is read one byte at a time
- **Severity:** Low
- **Rules:** FR-41
- **Where:** [`Network.swift:59-64`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L59), [`Network.swift:39-42`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L39)
- **Evidence:** `for try await b in bytes { total += 1 ... chunk.append(b) ... }` with a limit of up to 512 MiB.
- **Why it matters:** `URLSession.AsyncBytes` iteration costs one async step per byte. A large app bundle takes a long time and a lot of CPU. The cap logic is right, only the loop is slow.
- **Fix direction:** read through a `URLSessionDataDelegate` or `bytes` chunking helper and count chunks.

#### CC-UPD-06 Literal limits are spread over four files
- **Severity:** Low
- **Rules:** FR-43
- **Where:** [`Network.swift:17-18`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L17), [`:29`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L29), [`:57`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L57), [`:63`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L63), [`Preferences.swift:7-8`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L7), [`FeedBuilder.swift:22`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L22)
- **Evidence:** `NetworkLimits` names two values. The 30 s request timeout, the 65536 chunk size (twice), `24 * 3600`, `3600` and `1 << 20` are literals.
- **Why it matters:** low. The values are read near their use.
- **Fix direction:** put timeouts and chunk sizes on `NetworkLimits` with units, and the intervals on a `CheckSchedule` policy.

#### CC-UPD-07 Dead and test-only code ships in the library
- **Severity:** Low
- **Rules:** FR-47, FR-45
- **Where:** [`UpgradePlan.swift:1-34`](../../../app-updater/Sources/OpenConnectionUpdater/UpgradePlan.swift#L1), [`UpdateController.swift:22`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L22), [`Preferences.swift:30-35`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L30), [`Installer.swift:64`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L64)
- **Evidence:** `UpgradePlan` is read only by a test and documents steps that "this project does not have" the means to run. `currentVersion` is stored and never read (and falls back to `Version("0")!` when the bundle version is unparsable, line 44). `InMemoryPreferencesStore` is used only by tests. `var swapped` and `assert(swapped)` in `install` do nothing.
- **Why it matters:** an unexecuted plan in code looks like behaviour. `UpgradePlan` also accounts for all 10 source lines over 160 characters (lines 17-33).
- **Fix direction:** move the plan to the docs, delete `currentVersion` and `swapped`, move the in-memory store to the test target.

#### CC-UPD-08 Release tool details
- **Severity:** Low
- **Rules:** FR-13, FR-33, FR-42
- **Where:** [`main.swift:30-52`](../../../app-updater/Sources/make-appcast/main.swift#L30), [`main.swift:39`](../../../app-updater/Sources/make-appcast/main.swift#L39), [`main.swift:41`](../../../app-updater/Sources/make-appcast/main.swift#L41), [`FeedBuilder.swift:43-47`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L43)
- **Evidence:** the command is a string `switch` with `default: fail(usage)`. `Date()` is read directly for `generatedAt`. `--output` is read after the key is loaded and the feed is signed, so a missing flag is reported last. Key-file problems are reported as `UpdateError.malformedFeed` ("cannot read key file", "key file must not be accessible...").
- **Why it matters:** small. The wrong error name makes a scripted release harder to diagnose.
- **Fix direction:** a `Command` enum parsed once, all arguments checked before any work, and a `KeyFileError` type.

### 4.7 Tests

#### TST-UPD-01 One test class pins eight production types
- **Severity:** Medium
- **Rules:** FR-11, FR-49
- **Where:** [`UpdateControllerTests.swift:5-362`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L5)
- **Evidence:** 41 tests in one class (305 code lines) cover `UpdateController` (check, select, stage), `HTTPSClient` (redirects, status, caps), `AtomicInstaller` (swap, fallback, rollback, prune), restore, `DittoUnarchiver` ([`:325-340`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L325)), `SecurityBundleVerifier` ([`:342`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L342)), `UpgradePlan` ([`:349`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L349)) and `FilePreferencesStore` ([`:356`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L356)).
- **Why it matters:** the installer tests are the safety net for the riskiest code and are not findable by name.
- **Fix direction:** `AtomicInstallerTests`, `DittoUnarchiverTests`, `HTTPSClientTests`, `PreferencesStoreTests`, `UpdateControllerTests` (check, stage). Same tests, moved.

#### TST-UPD-02 The negative paths that matter are not tested
- **Severity:** Medium
- **Rules:** FR-49, FR-20, FR-37
- **Where:** [`UpdateControllerTests.swift:309-322`](../../../app-updater/Tests/OpenConnectionUpdaterTests/UpdateControllerTests.swift#L309), [`FeedTests.swift:62-69`](../../../app-updater/Tests/OpenConnectionUpdaterTests/FeedTests.swift#L62)
- **Evidence:** `testRollbackToPrevious` runs with the default `FakeVerifier` that never throws. Missing: rollback with a failing verifier, an empty `allowedHosts`, a corrupt or unwritable preferences file with a replayed feed, `writePrivateKey` over an existing file, `BundleInfo.read` with a dotted `CFBundleVersion`, cancellation of a check, a failing directory listing in `restorePrevious`.
- **Why it matters:** each of these is a finding above (BUG-UPD-01 to BUG-UPD-04, BUG-UPD-06, CC-UPD-03).
- **Fix direction:** characterization tests first, then the fixes.

#### TST-UPD-03 XCTest and a global stub
- **Severity:** Low
- **Rules:** FR-49, FR-24
- **Where:** [`Support.swift:6-10`](../../../app-updater/Tests/OpenConnectionUpdaterTests/Support.swift#L6)
- **Evidence:** all test files use `XCTestCase`. `StubURLProtocol` keeps `nonisolated(unsafe) static var stubs` and `requested`, so tests share state. There are no sleeps and the clock is injected (`now: { self.clock }`).
- **Why it matters:** parallel runs are unsafe, and discovery is by prefix.
- **Fix direction:** Swift Testing and a fake `HTTPTransport` per test (after DIP-UPD-02).

### 4.8 Defects

#### BUG-UPD-01 `make-appcast keygen` overwrites an existing signing key
- **Verdict:** Confirmed. **Severity:** High
- **Rules:** FR-20
- **Where:** [`FeedBuilder.swift:52-56`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L52), [`main.swift:31-34`](../../../app-updater/Sources/make-appcast/main.swift#L31)
- **Trace:** `keygen --private-key release.key` generates a new key, then `writePrivateKey` calls `FileManager.createFile(atPath:contents:attributes:)`. That method replaces the contents of a file that already exists and returns true. The guard `guard ok else { throw ... "(exists?)" }` therefore never fires for an existing file. The new public key is printed and the old private key is gone.
- **Outcome:** the one irreplaceable release secret is silently destroyed. Every installed copy pins the old public key and can never accept an update signed by the new key. The key test only checks file permissions ([`FeedTests.swift:62-69`](../../../app-updater/Tests/OpenConnectionUpdaterTests/FeedTests.swift#L62)).
- **Fix direction:** create with `O_CREAT | O_EXCL` (or check existence first), a test over an existing file, and a name that states the scope (`createNewPrivateKey`).

#### BUG-UPD-02 Rollback installs a backup without any signature or Team ID check
- **Verdict:** Confirmed. **Severity:** High
- **Rules:** FR-03, FR-04
- **Where:** [`UpdateController.swift:159-161`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L159), [`Installer.swift:128-140`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L128)
- **Trace:** `rollbackToPrevious` calls `installer.restorePrevious(over:)` with the default `postInstallCheck: { _ in }`. `restorePrevious` picks the highest-build `.app` in the backup folder by name prefix, moves it to a staging name and calls `install(new:over:postInstallCheck:)` with that no-op. `finish` then compares `BundleInfo` with the incoming plist, which is the same bundle, so it passes. No `verifier.verify` runs on the restored bundle. Installing a new version runs two verifications.
- **Outcome:** anything placed in the backup folder (user-writable `~/Library/Application Support/OpenConnection/Updates/previous`) with the right name prefix replaces the installed app when the user presses "Go back". The app bundle carries the root daemon and the system extensions, so this bypasses the Team ID gate that every update passes. It needs write access to that folder and to the install location, so it is not reachable by a remote attacker, but the check that exists for every other path is missing here.
- **Fix direction:** run the same admission and `BundleVerifier` on the restored bundle before the swap (SRP-UPD-01), with a test that a failing verifier refuses a rollback.

#### BUG-UPD-03 Replay protection is lost when the preferences file is unreadable or cannot be written
- **Verdict:** Confirmed. **Severity:** Medium
- **Rules:** FR-20, FR-38
- **Where:** [`Preferences.swift:41-51`](../../../app-updater/Sources/OpenConnectionUpdater/Preferences.swift#L41), [`UpdateController.swift:76`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L76), [`:81-84`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L81)
- **Trace:** a corrupt, truncated or deleted `updates.json` makes `load()` return `UpdatePreferences()`, whose `newestFeedDate` is nil. `if let newest = prefs.newestFeedDate, cast.generatedAt < newest` is then skipped and an older signed feed passes. In the other direction, `save` ignores a failed write, so the newest date never reaches disk and the next launch starts with nil.
- **Outcome:** an attacker who can serve an old signed feed (or who corrupts the file) can freeze a user on an older offer, or hide a newer release. A downgrade of the installed app stays refused by the build checks, so the effect is limited to offering older-but-newer-than-installed builds and hiding fixes. Channel and skipped versions also reset silently.
- **Fix direction:** a separate trust-state file with a throwing store. An unreadable file blocks the check with a typed error and is moved aside, never replaced with defaults.

#### BUG-UPD-04 A dotted or large `CFBundleVersion` makes the running app unupdatable
- **Verdict:** Latent. **Severity:** Medium
- **Rules:** FR-40, FR-37
- **Where:** [`BundleSecurity.swift:17`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L17), [`deployment/build.py:19`](../../../deployment/build.py#L19), [`deployment/generate.py:21`](../../../deployment/generate.py#L21), [`Updates.swift:92-96`](../../../app/Sources/OpenConnectionKit/Models/Updates.swift#L92)
- **Trace:** `build.py` passes `--build-number 20261028.1238` and `generate.py` writes it as `CFBundleVersion`. `BundleInfo.read` converts it with `Int.init` (or accepts an `Int` plist value), which is nil for a string with a dot, so it throws `bundleMismatch("unreadable Info.plist ...")`. `UpdaterConfiguration.forRunningApp` rethrows, and `PackageUpdater.make` returns `UnconfiguredUpdater("This copy of the app cannot be updated: ...")`. `AtomicInstaller.install` also reads the target through `BundleInfo.read`.
- **Outcome:** every app built by `build.py` can never update, and the user sees an error about the copy. It is latent because the built-in feed URL is empty, so `forRunningApp` is not reached today (also see BUG-DEP-02).
- **Fix direction:** one owner for the build-number format (a number the updater compares), written by the generator from that definition and pinned by a test on both sides.

#### BUG-UPD-05 `ditto` can block forever on a full stderr pipe, and the unpacked size is not capped
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-39, FR-43
- **Where:** [`Unarchive.swift:12-21`](../../../app-updater/Sources/OpenConnectionUpdater/Unarchive.swift#L12)
- **Trace:** `unpack` starts `ditto`, calls `p.waitUntilExit()`, and reads standard error only afterwards. If `ditto` writes more than the pipe buffer (about 64 KiB) to stderr, it blocks and `waitUntilExit` never returns. The call is synchronous inside an async function, so it holds a cooperative-pool thread. There is no timeout.
- **Outcome:** a malformed archive that produces many warnings hangs the update flow. A zip with a very large decompressed size can also fill the disk, because only the compressed download is capped. I could not trigger either from the code alone.
- **Fix direction:** read stderr concurrently (or send it to a file), add a timeout, and cap the unpacked size.

#### BUG-UPD-06 A failed restore can delete the only copy of the previous version
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-38, FR-20
- **Where:** [`Installer.swift:135-139`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L135)
- **Trace:** `restorePrevious` moves the backup to a `.restore-*` staging name and registers `defer { try? ops.remove(staging) }`. If `install` throws, the `catch` tries `try? ops.move(staging, to: latest)` to put the backup back. If that move fails, the `defer` runs next and removes the staging folder, which is then the only copy.
- **Outcome:** a failed rollback followed by a failed move-back leaves no previous version. It needs two file-system failures in a row.
- **Fix direction:** do not delete staging after a failed move-back, report both errors, and make the cleanup conditional on success.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Ed25519 over the exact payload bytes, signature checked before the payload is parsed | No canonical-JSON problem and no parser exposure before authentication. | [`Appcast.swift:98-113`](../../../app-updater/Sources/OpenConnectionUpdater/Appcast.swift#L98) |
| Anti-replay by `generatedAt` | A signed old feed can be refused. The idea is right, only the storage is weak (BUG-UPD-03). | [`UpdateController.swift:81`](../../../app-updater/Sources/OpenConnectionUpdater/UpdateController.swift#L81) |
| SHA-256 and exact size from the signed feed, enforced while streaming | A hostile server cannot exceed the signed size or swap the file. | [`Network.swift:47-69`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L47) |
| HTTPS plus allowed-host check on every redirect and on the final response URL | Both the hop and the destination are checked. | [`Network.swift:5-14`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L5), [`:71-74`](../../../app-updater/Sources/OpenConnectionUpdater/Network.swift#L71) |
| Atomic `renamex_np(RENAME_SWAP)` install with a two-rename fallback and rollback | The app is never half replaced. | [`Installer.swift:49-113`](../../../app-updater/Sources/OpenConnectionUpdater/Installer.swift#L49) |
| `InstallFileOps` with failing fakes for each step | The failure paths of the riskiest code are exercised. | [`Support.swift:92-113`](../../../app-updater/Tests/OpenConnectionUpdaterTests/Support.swift#L92) |
| Unsigned running app refuses everything | A development build cannot be updated into an unknown identity. | [`BundleSecurity.swift:56-59`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L56) |
| Typed `UpdateError` with one case per refusal | The rule that fired is visible to callers and tests. | [`Errors.swift:4-24`](../../../app-updater/Sources/OpenConnectionUpdater/Errors.swift#L4) |
| Private key file mode check | A key readable by others is refused. | [`FeedBuilder.swift:41-45`](../../../app-updater/Sources/OpenConnectionUpdater/FeedBuilder.swift#L41) |
| Pure `Version` ordering with tests | One concept in one small file. | [`Version.swift`](../../../app-updater/Sources/OpenConnectionUpdater/Version.swift#L1) |
| Low line density | Only the dead `UpgradePlan` prose passes 160 characters. | `awk 'length>160'` over the module |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Partial | `UpdatePreferences` holds user settings and trust state, with two writers (SRP-UPD-02). |
| FR-02 | Supported | 7 stored properties in the controller. |
| FR-03 | Partial | Feed decision is pure. Bundle admission is scattered and interleaved with I/O (SRP-UPD-01, CC-UPD-04). |
| FR-04 | Partial | Downgrade rule three times, verification in four paths, rollback skips it. |
| FR-05 | Supported | No flow flags. `CheckResult` is an enum. |
| FR-06 | Supported | No derived state needing follow-up calls. |
| FR-07 | Supported | Outcomes are return values. |
| FR-08 | N/A | No views. |
| FR-09 | Supported | No getter writes state. |
| FR-10 | Partial | `UpdateError.description` is English prose in the module (CC-UPD-02). |
| FR-11 | Partial | Three files with a second concept (SRP-UPD-03), one test class over eight types (TST-UPD-01). |
| FR-12 | N/A | No screens. |
| FR-13 | Partial | No `default:` over app enums in the library. `make-appcast` switches on a string with `default:` (CC-UPD-08). |
| FR-14 | Supported | `Channel` and `UpdateError` are single declarations. |
| FR-15 | N/A | No JavaScript vocabulary. |
| FR-16 | N/A | Not a data source. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No reusable components of this kind. |
| FR-19 | Open | Two `PreferencesStore` and three `InstallFileOps` conformers with no contract suite (LSP-UPD-01, LSP-UPD-02). |
| FR-20 | Open | Failed preference read becomes defaults, backup discovery failures become "none", keygen overwrites (BUG-UPD-01, BUG-UPD-03). |
| FR-21 | Supported | No protocol extensions. |
| FR-22 | N/A | No identity types. |
| FR-23 | Partial | Appcast schema versioned and signed. Preferences file unversioned, no golden tests. |
| FR-24 | Supported | 0 `@unchecked Sendable` and no `nonisolated(unsafe)` in the library. The consequence sits in the app (DIP-UPD-05). |
| FR-25 | Partial | `public let store` is reached through by the app (ISP-UPD-01). |
| FR-26 | Supported | Every protocol has 1 to 4 requirements. |
| FR-27 | Open | Preferences are changed by two owners with load, change, save (SRP-UPD-02). |
| FR-28 | Partial | `[String: Any]` in `BundleInfo.read` at the plist boundary only. `public` is used for tests. |
| FR-29 | Supported | Pure code takes domain values (`BundleInfo`, `AppcastItem`). |
| FR-30 | Open | Defaults construct `URLSession`, verifier, unarchiver, file operations (DIP-UPD-01). |
| FR-31 | Supported | No globals in the library. |
| FR-32 | Open | `FileManager.default` on 12 lines, `Security` and `Process` direct (DIP-UPD-03). |
| FR-33 | Partial | Clock injected in the controller. `Date.init` default, and `Date()` in `make-appcast` ([`main.swift:39`](../../../app-updater/Sources/make-appcast/main.swift#L39)). |
| FR-34 | Supported | The package depends on nothing. `app` depends on it. |
| FR-35 | Open | `URLSession` concrete, response policy inline (DIP-UPD-02). |
| FR-36 | Partial | `InMemoryPreferencesStore` and the target override ship in production. |
| FR-37 | Partial | `UpdateError` typed, entry points untyped, `URLError` and `CocoaError` escape, cancellation unmapped (CC-UPD-02). |
| FR-38 | Open | 31 `try?` lines, many on files and persisted state without a reason (CC-UPD-01). |
| FR-39 | Partial | No sleeps. `Process.waitUntilExit` blocks a pool thread (BUG-UPD-05). Cancellation recorded as failure. |
| FR-40 | Partial | Build-number format has no single owner (BUG-UPD-04). Preference and backup names are literals. |
| FR-41 | Supported | 10 source lines over 160 (all in `UpgradePlan.swift`), no function over 40 code lines. `stage` is 33 lines. |
| FR-42 | Supported | Names read as roles. One misuse: key problems reported as `malformedFeed`. |
| FR-43 | Partial | Literals for timeouts, chunk sizes and intervals (CC-UPD-06). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | One false statement in the README (every failure is typed). `UpgradePlan` describes behaviour that is not implemented. |
| FR-46 | Partial | English text in `UpdateError` and `UpgradePlan`. |
| FR-47 | Partial | `UpgradePlan`, `currentVersion`, `InMemoryPreferencesStore`, `swapped` (CC-UPD-07). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Partial | 50 hermetic tests, no sleeps. XCTest only, one class over eight types, no negative tests for the security paths (TST-UPD-01 to TST-UPD-03). |

## 7. Proposed fix order for this area

1. **Characterization tests first** (TST-UPD-02): a rollback with a failing verifier, an empty `allowedHosts`, a corrupt preferences file with an old feed, `writePrivateKey` over an existing file, a dotted `CFBundleVersion`, and a failing listing in `restorePrevious`. Each starts as a test that documents today's wrong result.
2. **Stop the destructive and the unverified paths** (BUG-UPD-01, BUG-UPD-02): exclusive create for the key file, and the verifier on the restore path. These are small, local changes with a regression test each.
3. **Make the admission decision one type** and use it from `stage`, install and restore (SRP-UPD-01, CC-UPD-04).
4. **Replay state with a throwing store** and a controller policy for "unreadable" (BUG-UPD-03, LSP-UPD-01, SRP-UPD-02).
5. **Agree the build-number format with `deployment/`** and pin it on both sides (BUG-UPD-04, BUG-DEP-02).
6. **Require a non-empty host list and anchor the Team ID check** with a `SecRequirement` (CC-UPD-03, DIP-UPD-04).
7. **Ports and typed errors**: widen `InstallFileOps` into a file port, add the HTTP transport port, `throws(UpdateError)` with `.cancelled`, no default-constructed I/O (DIP-UPD-01, DIP-UPD-02, DIP-UPD-03, CC-UPD-02).
8. **Replace `try?` on file and preference calls** with `do/catch` and a log line (CC-UPD-01, BUG-UPD-06).
9. **Unarchive and download hardening** (BUG-UPD-05, CC-UPD-05).
10. **Move to Swift 6**, make the controller an actor and delete the app's `@unchecked Sendable` (DIP-UPD-05).
11. **Tidy**: split the three mixed files, remove dead code, name the limits, split the test class by production type, move to Swift Testing (SRP-UPD-03, CC-UPD-06, CC-UPD-07, CC-UPD-08, TST-UPD-01, TST-UPD-03).

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `UpdateControllerTests.swift` | `UpdateControllerTests` | 305 | split planned | It pins eight production types. Split by production type into five suites (TST-UPD-01). |
| `UpdateController.swift` | `UpdateController` | about 105 | one concept | One flow (check, stage, install, roll back) as a facade over injected collaborators. Only the admission rule moves out (SRP-UPD-01). |
| `UpdateController.swift` | `stage` (line 113) | 33 lines, under the trigger | split planned | Mixes four admission rules with the I/O sequence. The rules become `UpdateAdmission`. |
| `Installer.swift` | `AtomicInstaller` | about 100 | one concept | One concept (atomic replace with rollback). Its nested error handling is long but straightforward. |
| `Appcast.swift` | whole file | 102 | split planned | `URLPolicy` leaves for the network file (SRP-UPD-03). The feed model, signer and verifier stay together. |
