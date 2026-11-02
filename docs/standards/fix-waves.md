# Proposed order of work

> Part of the [OpenConnection standards audit](README.md). Code snapshot: commit `1464e3b` (branch `main`), audited
> 28 October 2026. This is a proposal: no code changes until Bahey agrees to a wave.

The work goes in eight waves, numbered 0 to 7. Each wave leaves a firewall that builds, passes every package's tests and behaves the
same in the Parallels VM, except where a wave fixes a defect on purpose. Within a wave the packages are independent,
so they can land as separate small commits, or in parallel sessions that each own one package.

Three principles set the order:

- **Protection before structure.** Defects that weaken the firewall or lose the user's data come first, each with a
  regression test, because the restructuring takes weeks.
- **Pin before moving.** Before a behaviour moves, a characterization test or golden file holds it. The decision path
  and the persisted formats are pinned in wave 2, before waves 3 to 6 touch them.
- **Cohesion over fragmentation.** Code is split where a responsibility ends. A size only asks for a review
  ([size-review.md](size-review.md)). No wave splits a file to meet a number.

Live checks run only in the Parallels VM (see the project's VM notes). Nothing is installed on the host Mac.

## What the product must be

The owner's goals, stated on 28 October 2026. Every wave is judged against them.

1. **Set up once, then it runs in the background.** The daemon and the system extension do the work. The UI opens
   when needed and closes again, and nothing may depend on it being open.
2. **A no-no list, Pi-hole style.** Known advertising and telemetry servers are blocked for every program, both as
   connections and in DNS. The list comes from public lists plus the addresses the owner adds after looking at the
   history and the analytics from time to time.
3. **History worth reading.** Connection history can be switched on or off, with ranges up to all time, so it can be
   used to grow the no-no list.
4. **Profiles.** Profile A blocks X, Y and Z, profile B blocks A, B and C, and global blocks apply in every profile.
5. **The map.** A world map of where the Mac connects is a core feature, not decoration.
6. **A way to stop everything.** When something breaks, the user can stop the filter, the DNS proxy and the daemon
   cleanly, and start them again, even if the UI itself is broken.
7. **Easy to disable or delete, and open about what is installed.** Turning the daemon and the extensions off, or
   removing every trace of them, is one obvious step. The app shows every piece it installs on the Mac (app,
   system extensions, launch daemon, data folders, the System keychain key), where it is and whether it is running.
8. **No servers of its own.** OpenConnection is a monitor of what goes in and out of the Mac and where. It must
   not itself talk to outside servers, since that defeats its privacy purpose. A server is reached only for
   something the owner turned on (an online list they added, an update feed, encrypted DNS). Invariant U23.
   Online lists (owner, 28 October 2026): downloaded once when added, then only when the owner chooses Update Now,
   unless they pick a weekly or monthly schedule for that list. The schedule can be changed later, in the app and with
   `openconnection update-rule-groups --schedule`. Done after `1464e3b` (the default was daily).

What the code at `1464e3b` already does and where it falls short of these goals:

| Goal | Today | Gap |
|---|---|---|
| 1 Background | The daemon is a launchd job and the filter a system extension. Silent Allow and Silent Deny need no UI. | In Alert mode, a new connection waits for an answer from the app. With the app closed, nobody answers and it is denied after 29 s (TCP) or 7 s (UDP) ([invariants.md](invariants.md) F13). The service does not check whether an app is listening. The app also starts its own background work only when its main window appears (BUG-ACT-02). |
| 2 No-no list | Built-in telemetry lists, online lists from the web, both applied to connections and to DNS (blocked names answer `0.0.0.0` and `::`). | The DNS block decision disagrees with the rule engine (BUG-CORE-02). A large online list refresh never finishes (BUG-CORE-01). |
| 3 History | Ranges of 5 minutes, 1 hour, 24 hours and "All retained", plus `destinations.csv` of every place contacted. | No on/off switch. The longest stored tier is three days, so "All retained" means at most three days. Two stores overlap (SRP-MON-07). |
| 4 Profiles | Rules carry an optional profile (no profile means global), and a group or blocklist can be disabled in chosen profiles. Profiles switch by network. | Per-profile blocking works through groups and per-profile rules, but the UI for it is part of the rebuild. Exporters drop the per-profile group state (BUG-CORE-04). |
| 5 Map | A world map with arcs, pills and My Location. | Part of the UI rebuild. My Location asks Cloudflare for the public address (decision 5). |
| 6 Stop everything | Uninstall All (deactivates the extensions and unregisters the daemon) and `deployment/uninstall-local.sh`. | No stop-and-start without uninstalling. Uninstall unregisters the daemon after a fixed 3 s (BUG-DEP-04). No CLI command for it. |
| 7 Disable, delete, transparency | Uninstall All removes the extensions and the daemon registration. `uninstall-local.sh` (run with sudo) boots out `local.openconnection.policy`, deletes the System keychain key and `/Library/Application Support/OpenConnection`. | Neither removes everything: the app's own `~/Library/Application Support/OpenConnection` and its preferences stay, and Uninstall All leaves the daemon's data and key. Nothing in the app lists what is installed and where. |

## Decisions for the owner

These change the design, so they come before the wave that needs them.

1. **The filter's fail mode** (before wave 0, item 6, and wave 4). Today every missing, late or malformed decision,
   a full pending table (256 flows) and a dead bridge mean *allow*. The README says *deny*. This was a deliberate
   choice after a live outage on 27 October 2026. It should become one named policy with a stated reason, and
   perhaps a setting ([DIP-PLAT-03](areas/platform.md#dip-plat-03-the-no-decision-policy-is-not-a-named-value-and-is-repeated-in-nine-places)).
   **Owner's answer (29 October 2026):** make it a setting. The default stays *allow*; a switch in settings chooses
   *deny*, for every situation without a decision or only for overload (flows already waiting at the limit).
   Done in wave 4: one `FailMode` in the filter maps each `NoDecision` situation from the setting
   `settings.general.filterFailMode` (`allow`, `denyOnOverload`, `denyAll`; Settings › General › "Without a decision"). The
   filter learns it over `ProviderRPC.filterAvailability`, keeps the last mode when the service is gone (`allow` until it
   learned one), and reports its flows without a decision, overload on its own, to the filter verification status
   (invariants.md X37, F01 to F09).
2. **Who is an administrator** (before wave 4). With no `configurationWriterUserIDs`, every pinned user may change
   the configuration, and a `nil` actor skips authorization
   ([SRP-SVC-07](areas/service.md#srp-svc-07-the-administrator-default-is-fail-open)).
   **Owner's answer (29 October 2026):** the macOS `admin` group. With no writer list, members of `admin` may change the
   configuration; other users may read it and answer their own alerts. Internal calls carry an explicit internal
   authority instead of `nil`.
3. **Two connection-history stores** (before wave 5). `ConnectionHistoryStore` and `TrafficHistory` overlap with
   different rules ([SRP-MON-07](areas/monitor.md)). Keep one. **Owner's answer (28 October 2026):** history is a
   feature to keep and grow. It gets an on/off switch, and its views offer ranges up to all time (today the longest
   tier keeps three days and "All retained" means at most that), because the full record is what a blocklist is built
   from. The one store that remains must serve those ranges.
   The design is [history-store-design.md](history-store-design.md): `TrafficStats` stays as the one store, with
   tiers up to all time, a permanent destination table and `settings.monitor.recordHistory`. **Owner's answers to its
   questions (30 October 2026):** off keeps only nameless totals, rule usage and the live view in memory; existing data
   is kept and an *Erase history* action deletes it; rows are kept 3 days; the destination table starts now; the switch
   covers `destinations.csv`; `history.enc` is deleted after its import.
4. **Demo and development switches in release builds** (before wave 5). `Simulation`, `DemoData`, the
   "Load Example Rules" button, the service-pin editor and 17 `OPENCONNECTION_*` environment switches, one of which
   activates the system extensions. Move them to a debug-only target or delete them (FR-36). **Owner's answer
   (28 October 2026):** not a concern yet. The app is far from release and its UI will be rebuilt completely, so the
   view-layer switches go with the rebuild. Decide again before the first release.
5. **The map's automatic location lookup** (before wave 5). Opening the map sends one HTTPS request to
   `https://1.1.1.1/cdn-cgi/trace` unless a location was set by hand
   ([DIP-MDL-02](areas/app-models.md)). For a project that promises nothing leaves the Mac without permission, this
   may need a switch or a first-use prompt. The request exists only to learn this network's public address, which
   the Mac cannot see by itself behind a router. Cloudflare was picked because `1.1.1.1` answers by plain IP address,
   with no DNS lookup and no account. Any such service learns the address and
   the time the map was opened. The alternatives are a different echo service, the user's own DNS resolver if it
   offers one, or no lookup at all: the time-zone guess or a place set by hand. **Owner's answer (28 October 2026):**
   no external servers. Done after `1464e3b`: the lookup is removed, My Location is a place set by hand or else the
   time zone, and the daemon no longer downloads the location database each month unless its settings turn that on.
6. **Folder and package names** (before wave 6). Whether `clone/` becomes `policy-core/` and so on
   ([CC-ARCH-02](areas/cross-cutting.md#cc-arch-02-folder-package-and-product-names-differ-for-the-same-module)).
   **Owner's answer (28 October 2026):** yes, rename.

## Wave 0: fix what reaches users now

The twelve defects under [Fix first](defects.md#fix-first), each as the smallest change in its own commit, with a
regression test named after the behaviour.

| Defect | Package | Check before fixing |
|---|---|---|
| BUG-CFG-01 tour switches the mode to Silent Allow | app | none (confirmed) |
| BUG-UPD-02 rollback skips verification, BUG-UPD-01 keygen overwrites the key, BUG-UPD-03 replay protection resets | updater | none |
| BUG-CORE-01 quadratic merge | clone | a timing test with 10,000 rules |
| BUG-MDL-01, BUG-MDL-08, BUG-MDL-14 unreadable data overwritten | app | none |
| BUG-PLAT-03 address-family mismatch allowed without policy | platform | VM: IPv4 to a dual-stack socket, scoped IPv6 |
| BUG-ACT-01/MDL-11, BUG-ACT-02 startup tied to windows | app | VM: menu bar item hidden, main window closed at launch |
| BUG-ACT-03 alert shortcuts while typing | app | VM |
| BUG-CFG-02 import ignores the editing lock | app | none |
| BUG-CORE-02 DNS matcher blocks what the engine allows | clone | none |
| BUG-PLAT-02 bridge never reconnects after an early failure | platform | none |
| BUG-CLI-01 `dns-log` always fails | cli | none |

**Exit:** the twelve fixed, the Plausible ones confirmed or refuted in the VM and recorded in [defects.md](defects.md).

## Wave 1: make the code reviewable, no behaviour change

| Work | Closes | Notes |
|---|---|---|
| A checked-in `swift-format` configuration with a 160-character limit and one statement per line, applied package by package | CC-ARCH-01 and every area's line-width finding | Pure formatting commits, one per package. Rerun the size report afterwards and add rows for what now crosses a threshold. |
| Test classes moved into files named after their production type | TST-ARCH-01, TST-MDL-01, TST-CORE-03 | Moves only. |
| One `deployment/check.py` that runs `swift test` in every package (scratch path outside iCloud), the size report and the formatter in lint mode | TST-ARCH-03 | It becomes the review gate for every later wave. |
| Delete the tracked `service/test-*.txt` captures | CC-SVC-13 | |
| The same rewrite for `generate.py` and `verify.py`: named functions, readable names, no code golf, `assert` replaced with explicit checks | SRP-DEP-01, SRP-DEP-02, CC-DEP-01, CC-DEP-05 | Output byte-identical, checked by diffing the generated project. |

**Exit:** no line over 160 characters, `check.py` passes, size report passes with updated rows.

**Done 28 October 2026 on branch `wave-1-reviewable-code`.** `.swift-format` (160 columns, one statement and one variable per
line, every other rule off) applied with one commit per package; the 2,668 lines over 160 are now 0 (string literals split
with unchanged values, localized SwiftUI texts as multi-line literals so their keys stay the same). Round-named test files in
`app` and `clone` split into one file per test class, with unchanged test counts. `deployment/check.py` runs line length,
`swift format lint --strict`, the size report and every package's tests. `generate.py` and `verify.py` rewritten with
byte-identical output. The `service/test-*.txt` captures removed. 144 new size items reviewed. Found along the way:
`generate.py` wrote into the gitignored `deployment/Config/` without creating it, so a fresh clone failed until the folder
existed (fixed in wave 2).

## Wave 2: pin behaviour and formats

Characterization tests against today's code, before anything moves: one per row of [invariants.md](invariants.md)
that the later waves touch. Known defects not fixed in wave 0 are pinned as
expected failures that name their BUG ID.

- **The decision path.** A table test of the filter's fail mode for every "no decision" case (DIP-PLAT-03). A parity
  test of `DNSBlockMatcher` against `PolicyEngine` (TST-CORE-01). The service's four verdict assembly paths over the
  same inputs (SRP-SVC-02).
- **Persisted formats, as golden files.** Configuration store envelope, `Policy` JSON and generated rule IDs
  (TST-CORE-02), `.lsrules` and backup export (CC-CORE-06), traffic snapshot, journal framing and generation file
  (TST-MON-02), `.ocgeo` (TST-GEO-01), subscription state (TST-SUB-02), update preferences, the app's settings envelope
  and every XPC payload (CC-SVC-06).
- **Identity.** The classification and fail-closed branches of the code-signature checker (TST-IDN-02).

**Exit:** every format in FR-23 has a golden test, and the decision table runs in `check.py`.

**Done 28 October 2026 on branch `wave-2-pin-behaviour`.** Characterization tests only, with no production code change.
`check.py` passes with 1,506 tests in 14 packages. The 1,173 it printed for wave 1 counted only the largest test
bundle of each package, and it now adds them up. 215 of the 266 live rows of [invariants.md](invariants.md) name the
tests that pin them. Nine rows have no test because the code has no seam yet (D03, U01 to U03, U06 to U08, U19, K24),
and a few cases need the VM or a second user. Rows that are only partly pinned say "Still open".

- **Decision path:** `FilterDataProviderFailModeTests` runs the real provider over every "no decision" case (F01 to
  F13): all of them allow, and only an open alert nobody answered denies. `DNSBlockMatcherParityTests` compares the
  matcher with the engine over a 50-case table and 792 generated policies, with the five intended differences named.
  `PolicyCoordinatorVerdictTests` runs one table through the service's four verdict paths.
- **Golden files** in each package's `Tests/Golden/`: the configuration, settings, state and code-requirement
  envelopes (sealed under fixed test keys, never to be re-recorded), `Policy` JSON, rule IDs, `.lsrules` and
  `.lsbackup` import and export, every XPC payload type, traffic snapshot, journal and generation file, `.ocgeo`,
  subscription state, update preferences, the app's state and settings envelope, the destination log, daemon settings
  and the derived history and statistics keys. `OPENCONNECTION_RECORD_GOLDEN=1` records a missing file.
- **Known defects** still in the code are pinned as expected failures that name their BUG ID, so each test starts
  failing once its bug is fixed. Two races are pinned non-strictly (see [defects.md](defects.md#found-in-wave-2)).
- **Identity:** the classification and fail-closed branches that a test can reach. The Developer ID and other-anchor
  kinds need a certificate-signed binary.
- **Tooling:** `generate.py --output-directory` (hidden from `--help`) writes `Config/` and `project.json` into a
  folder, and the deployment tests generate their own copy on every run, so they pass on a fresh clone. `generate.py`
  now creates `Config/` itself.
- **New defects:** eight, listed in [defects.md](defects.md#found-in-wave-2). One needs an owner decision: whether
  profile edits fall under the rule-editing lock (F30).

## Between waves 2 and 3: every defect fixed

**Done 29 October 2026 on branch `fix-all-defects`**, at the owner's request ("before moving from one phase to another
fix all the defects and bugs"). The register's 72 open defects, the eight found in wave 2 and the gaps left by wave 0
are fixed with regression tests, two of them in part. `check.py` passes with 1,620 tests. The details, the choices
made and the VM results are in [defects.md](defects.md#status-after-the-defect-fixes).

## Wave 3: contracts and ports

Small new targets and protocols, with the old code calling through them. The structure does not change yet.

| Work | Closes |
|---|---|
| `PolicyWire` target: message types, schema versions, typed error kinds and states in place of strings, and the service names in one `ServiceNames` declaration. `AgentClient` moves next to it. | DIP-ARCH-01, DIP-ARCH-02, CC-ARCH-03, ISP-SVC-01, DIP-MDL-05, DIP-CLI-01, CC-SVC-06, CC-SVC-07, CC-MDL-05 |
| One JSON file of bundle identifiers, mach services and team placeholders that `generate.py` reads and `verify.py` checks against | CC-DEP-02, CC-ARCH-03 |
| `Clock` port in a small target every package may import, a live clock per process, `TestClock` in a shared test-support target | DIP-ARCH-03 and each area's FR-33 finding |
| `FileSystem` port (atomic replace with fsync, move aside, read that throws) | DIP-MON-01, DIP-GEO-01, DIP-UPD-03, DIP-SUB-02, SRP-MON-06, DIP-DMN-03 |
| `CodeSigning` port over the Security framework, with a fake | DIP-IDN-01 |
| `HTTPClient` port with one response policy for subscriptions, the updater and geo downloads | DIP-SUB-01, DIP-UPD-02, DIP-GEO-01 |
| Contract suites for every port with several implementations, run against the live adapter and the fake | FR-19 findings in every area |

**Exit:** the client packages import `PolicyWire`, not `PolicyService`. No `Date()` outside live clocks. Sleeping tests
are replaced as each port lands (TST-ARCH-02).

**Done 29 October 2026 on branch `wave-3-contracts-and-ports`.** The three exit criteria hold: no client package imports
`PolicyService` in its sources (their test targets still do, to run a real in-process listener), the only `Date()` in
production code is `SystemClock.now()`, and 63 of the 68 sleeping test sites are gone. `check.py` passes with
1,744 tests in 16 packages, and the Xcode build of the app passes `verify.py`.

- **Wire contract** (`wire/`, see its README): every XPC message type, `ServiceNames`, `ServiceLog`, the typed
  `ServiceFailure` and the agent client. One coder for every call, a `version` on each request family (absent means 1),
  closed vocabularies as enums with `unknown(text)`, and a named schema version per store. 35 wire golden files changed
  on purpose: the date format of the old agent and provider routes, and the new `version` field. The store goldens did
  not change. The CLI no longer depends on the app package.
- **Identities:** `deployment/identities.json` is the one source. `generate.py` writes byte-identical output from it,
  `verify.py`, the install scripts and `app/build.sh` read it, and a new `identities` step in `check.py` fails when a
  tracked file spells one differently. `WireContractTests` checks `ServiceNames` against it.
- **Ports** (`ports/`, see its README): `WallClock` with `SystemClock` and `ManualClock`, `FileSystem` with
  `LiveFileSystem` and a fault-injecting `InMemoryFileSystem`, `HTTPTransport` with `URLSessionTransport`,
  `ScriptedHTTPTransport` and one pure `ResponsePolicy`. Each has a contract suite run against the adapter and the fake.
  Timeouts measure elapsed time (`uptime`), schedules wall time.
- **Adopted:** the monitor stores, geo, the updater, subscriptions, the daemon and the app persist through `FileSystem`
  (one durable atomic replace, so the anti-rollback counter is now synced like the files it vouches for). Subscriptions,
  the updater and the geo download fetch through `HTTPTransport`, and their test hooks (`protocolClasses`,
  `StubURLProtocol`) are gone. Identity has the `CodeSigningInspecting` and `ProcessIdentityResolving` ports with a fake,
  the service gets them injected, and `setLookupForTesting` is gone. The daemon's storage boundary is a pure function
  with a table test. Each process builds its live adapters once: the daemon (clock, file system, transport, code
  signing), the app, the CLI and each system extension (clock).
- **Faster tests:** resolver 11.8 s to 0.7 s, platform 22.8 s to 2.9 s.
- **Sleeping sites left (5):** two in the app's `RealServiceTests` and one helper in the service tests wait for a real
  in-process XPC listener or for a connection to tear down, which nothing can await; two resolver tests wait for a
  loopback listener to close and split a TCP write on a real socket.
- **Defaulted live parameters remain** on library initialisers that tests build without arguments (in identity, monitor,
  geo, subscriptions, the updater, the resolver, the platform packages, the service and the app models). The production
  composition roots pass their adapters explicitly. Removing the defaults is wave 7 work.

Behaviour changes, each deliberate:

- Dates on the old agent and provider routes are whole seconds (ISO 8601), like the stores.
- A few CLI `--json` replies gain a `version` field.
- File-error notices in the app take their detail from the system's error text.
- The daemon also retries startup when a store read is refused with a plain permission error, because the history
  store's read now arrives through the file-system port, which cannot tell the data-protection refusal (EPERM) from a
  permission error (EACCES). A wrong permission therefore keeps the daemon retrying every 30 s instead of exiting.
- Update pruning now protects the copy just retired (the old check compared two spellings of one path), and a failing
  listing of the backup folder is reported instead of read as "no previous version".
- Geo installs fall back to copy and rename where the volume cannot swap two files in one step.
- Encrypted DNS connections are pooled per DNS proxy start.

**VM smoke test, 29 October 2026** (development build `29887963`): the new filter replaced `29887167` without a
prompt. In Silent Deny a connection with no rule was dropped, its IPv4-mapped form too, and both are listed as
`1.0.0.1`. DNS answered through the proxy. Rules, history and statistics survived a daemon restart. With the daemon
killed, connections were answered within 30 ms (the unchanged fail mode). An alert raised with the app hidden brought it
to the front, Allow let the connection through and stored the rule, and an alert nobody answered was denied after the
29 s TCP limit as before. The CLI (export, rule groups, log, traffic, DNS metrics, restrictions) and the activity
window with the map worked, and no "no envelope" line was logged.

Found and fixed during the wave: the restore wizard greyed out every `.lsbackup` file on a Mac with the vendor's app
installed (now in [defects.md](defects.md#status-after-the-defect-fixes)), resolver timeouts briefly measured wall time
during the wave, and a crash could leave temporary files behind (one fixed temporary name per file now).

## Wave 4: one owner per security decision

The heart of the work. Each decision moves into one named type with tests, and the other copies call it.

| Decision | Owner | Closes |
|---|---|---|
| The connection verdict | One pipeline in the service, called from all four paths | SRP-SVC-02, BUG-SVC-02 |
| Who may call what | One authorization table for the agent, provider and lifecycle listeners | SRP-SVC-06, SRP-SVC-07 (after decision 2), DIP-SVC-04, SRP-CLI-05 |
| What happens without a decision | One named `FailMode` in the filter (after decision 1) | DIP-PLAT-03, SRP-PLAT-01 |
| Who a process is | One inspector shared by the audit-token resolver and the signature checker | SRP-IDN-01, BUG-IDN-01, BUG-IDN-02 |
| May this bundle replace the app | One `BundleAdmission`, also used by rollback | SRP-UPD-01, DIP-UPD-04, CC-UPD-04 |
| Rule matching and precedence | `PolicyEngine` split into validator, matcher and ranking, with the DNS block decision derived from the same ranking | SRP-CORE-01 to 03, BUG-CORE-02, ISP-CORE-01 |
| Policy facts the app copied | The app calls `PolicyCore` for local network, rule activity, DNS validation and lifetimes | SRP-MDL-05, SRP-CFG-06, OCP-CORE-03, BUG-MDL-06 |

**Exit:** the wave 2 decision table and parity tests pass unchanged, and each decision has one implementation.

**Done 29 October 2026 on branch `wave-4-one-owner-per-decision`.** Each decision has one owner, and the wave 2 decision
table and parity tests (`PolicyCoordinatorVerdictTests`, `ProviderSessionContractTests`, `DNSBlockMatcherParityTests`,
`FilterDataProviderFailModeTests`, `XPCDecisionBridgeFailOpenTests`, the F rows and every golden) pass with their
assertions unchanged. `check.py` passes with 1,840 tests in 16 packages, and the Xcode build passes `verify.py`.

- **The connection verdict:** `ConnectionVerdictPipeline` (service) runs Block All, own traffic, Apple programs and the
  engine for all four paths, and builds how a waiting prompt ends. The coordinator only records results.
- **Who may call what:** `ServiceAuthorization` (wire) is one table, row per RPC of the agent, provider and lifecycle
  roles, with sub-tables for configuration operations and identity-change actions. `RequestAuthorizer` answers it,
  `ConfigurationActor` has an explicit internal authority, and no method defaults to "no checks". The three listeners
  share one binding check (`PinnedListener.swift`). The CLI's `restrictions` reads the same table. With no writer list
  the writers are the members of `admin` (owner's decision 2), through the new `GroupMembership` port.
- **Without a decision:** `FailMode` in the filter decides all 13 no-decision situations from the new setting
  `settings.general.filterFailMode` (owner's decision 1): allow (default), deny on overload, or deny. The filter learns
  it over the new provider call `filterAvailability`, keeps the last mode while the service is away, and reports how
  many flows went without a decision, at overload and denied; the Security pane shows the counts. A restore lists the
  mode among the protected settings.
- **Who a process is:** `CodeIdentityInspector` runs every check on a process; the resolver and the signature checker
  only assemble their results.
- **May this bundle replace the app:** `BundleAdmission` decides for update, install and rollback, and runs on the
  exact copy that will be swapped in. The signature check also requires an Apple-issued chain for the team.
- **Rule matching and precedence:** `PolicyEngine` (763 lines to 135) composes `PolicyValidator`, `RuleMatcher`,
  `CandidateRanking`, `NameEvaluation`, `Verdict`, `PresentationMatcher` and `LifetimeLedger`. The DNS matcher credits
  through the same ranking, so BUG-CORE-02 cannot come back as a second implementation.
- **Policy facts the app copied:** the app asks `PolicyCore` (`LocalNetwork`, `RuleActivity`, `Lifetime.hasExpired`,
  `tokenBinding`, `PolicyValidator.isValid`, `HostnameNormalizer`, `RulePriority`) instead of its own copies, and so
  does the service for lifetime tokens.

Behaviour changes, each deliberate:

- With no writer list, only members of `admin` may change the configuration; other users read, answer and cancel
  their own prompts and edit their own rules. A user the directory cannot resolve is not a writer. Other users' rule
  usage shows only to a writer while "Hide my connections from other users" is off. The tests that pinned the old
  defaults (X24, X27) were replaced on purpose.
- A date rule whose deadline equals the clock is live in the app as in the engine (F27); the app test that pinned the
  old answer was updated.
- "Additional local network ranges" accept an address range such as `10.0.0.1 - 10.0.0.9`, as the engine does.
- Updates verify the copy to be swapped in, and require the Apple-issued chain; nothing refused before is accepted now.
- Two golden files of the app's settings gain `general.filterFailMode`; new wire goldens cover `filterAvailability`.

**VM check, 29 October 2026** (development build `29888049`): Silent Deny dropped a connection with no rule and its
IPv4-mapped form, DNS answered through the proxy, and the CLI worked. With no writer list, `testadmin` (in `admin`)
changed a setting and `nobody` (not in `admin`) could read settings and export the model but was refused a write
("not authorised for this operation"). With the daemon killed, *allow* let a connection through in 25 ms and *deny*
refused it at once; with the daemon paused, *deny* never let it through. In Interactive mode with *deny on overload*,
273 waiting connections left the 17 beyond the 256-flow limit refused at once and logged as `pendingFull`; none got
through. The filter logged each mode it learned. AAAA lookups through Parallels' resolver timed out for about ten
minutes during the check (A and HTTPS lookups of the same names answered in 25 ms, two restarts of the extension did
not help); afterwards the wave 3 build and then the same wave 4 build answered all of them (50 of 50), so the
resolver, not the proxy, was the cause. `dig` gets no answer in Silent Deny because the filter drops its own DNS packet (it has no
rule), which is correct.

Still open after the wave: `ListenerOperationGate` and the drain lists in `ProviderSession` are two primitives
(DIP-SVC-04), and the DNS proxy keeps its own domain-name rule (`DNSDomain`, for the wave 5 platform split).

**Closed after the wave:** `openconnection restrictions` now says whether the caller is a configuration writer. The
service reports it in the settings read (`SettingsSnapshot.callerIsWriter`, decided when the connection was accepted),
so the tool does not guess; a service that does not report it is shown as "not reported". In the VM (build
`29888422`) `testadmin` shows "Configuration writer: yes" and `nobody` shows "no" with "own rules only, plus what the
Allow settings open".


## Wave 5: restructure the root processes

Package by package, in this order. Each one finishes its strict-concurrency move (Swift 6 mode, the remaining
`@unchecked Sendable` in one reviewed file).

1. **service:** `ConfigurationService` into its ten collaborators, `AgentEndpoint` into capability handlers,
   `PolicyCoordinator` keeping flows, prompts and leases (SRP-SVC-01, 03, 04, 05; ISP-SVC-02).
2. **daemon:** `DaemonRuntime.prepare` into preflight, feature decisions and wiring; optional services registered
   rather than named (SRP-DMN-01, 02, 04; OCP-DMN-01).
3. **platform and platform-es:** `FilterDataProvider` into adapter, decision table and connection state; the pure DNS
   logic into a target without NetworkExtension (SRP-PLAT-01 to 06; DIP-PLAT-01). Swift 6 mode (CC-ARCH-04).
4. **resolver, subscriptions, updater:** one exchange-with-deadline primitive, HTTP/2 framing by protocol, update
   preferences split from replay state (SRP-RES-01 to 03; SRP-SUB-01, 03; SRP-UPD-02). Swift 6 mode.
5. **monitor and geo:** after decision 3, one history store; shared `GeoHeader` (SRP-MON-01 to 07; SRP-GEO-01, 02).

**Exit:** every package in Swift 6 mode, the service and daemon size items closed or recorded as one concept.

**Done 30 October 2026 on branch `wave-5-restructure-root-processes`.** Against the exit: every package builds in
Swift 6 mode except `FilterPlatform`, which keeps Swift 5 mode with complete concurrency checking and no warnings
because Swift 6 hides the datagram calls the live DNS path uses (written in its Package.swift). The service and daemon
size items are closed or recorded as one concept in size-review.md; `ProviderFlowSession` is at 14 stored properties.
Each package's remaining `@unchecked Sendable` is in one `ReviewedSendables.swift`. Item by item:

- **service** (item 1). `PolicyCoordinator` keeps flows, prompts and leases in a `FlowLedger` value (13 stored
  properties, was 21) and takes its time from the injected clock only (the ten `now:` parameters are gone); the provider
  role sees it through `FlowAdmission` and `DNSPolicyReading`. `ConfigurationService` keeps the lock and the one writer
  and calls `EnforcedSettingsStore`, `ActiveProfileTracker`, `StoreRekeyer`, `ConfigurationEdits` and
  `ApplicationChangeProtection`; the profile projection is `Policy.scoped(toProfile:)` in PolicyCore. `AgentEndpoint`
  (416 code lines to 177) dispatches to capability handlers (configuration, prompts, traffic, subscriptions, push) that
  receive an `AgentAuthority`. `ProviderSession` is `ProviderFlowSession` (admission, poll, retire, report) and the
  stateless `ProviderDNSHandler`, which share the connection's `ListenerOperationGate`, now the service's one drain
  primitive (DIP-SVC-04). The package was already in Swift 6 mode; its 17 `@unchecked Sendable` are 3 XPC holders in
  `ReviewedSendables.swift`, the rest moved to `Mutex` or actors. No behaviour or wire change; three tests added.
  Open: the four legacy agent calls still answer with plain-text errors (changing them changes the wire), the code links
  in invariants.md and areas/service.md name the old files, and `ProviderFlowSession` has 16 stored properties.
- **daemon** (item 2). `DaemonRuntime` (28 stored properties to 7, `prepare` 119 code lines to 8) runs three stages:
  `HostPreflight` checks storage and loads the configuration, keys, history and code requirements; `HostFeatures` is the
  pure decision of which optional parts are on; `HostWiring` builds `HostCore` and registers each enabled `HostFeature`'s
  `HostService`s in `HostServices`, which starts and stops them in list order, so the runtime names no feature
  (OCP-DMN-01). `HistoryCheckpointer` owns the history saves, `HostPhase` the lifecycle, `HostListeners` the three roles,
  and one `ScheduledLoop` drives both schedulers. `HostPolicy` holds the literals. `DaemonSettings` is six groups with
  their own validation, on the same flat JSON keys: the golden files are unchanged and a new shape test pins the format
  and all 28 refusal messages. One `@unchecked Sendable` is left (`ReviewedSendables.swift`). Small order changes, none
  visible to a client: discovery now starts before subscriptions (stop order unchanged), a damaged history archive
  fails in preflight before anything is built, and a checkpoint racing `stop` is either awaited or refused. 21 tests
  added. Open: the unapplied-retry back-off (CC-DMN-06 b, a behaviour change), SRP-DMN-03's file splits, `KeyToken`,
  and `SubscriptionManager` (SRP-DMN-05).
- **platform and platform-es** (item 3). `FilterDataProvider` (466-line file to 196) is the NetworkExtension adapter over
  a generic `FlowDecisionTable` (held flows, the 256 cap, backstops, late answers) and a `BridgeConnection` (reconnect
  back-off 2 to 30 s); `FailMode`, `CapturedFlow`, `DecisionBridge` and `ClockTimer` have their own files. The pure DNS
  logic is the new `DNSProxyCore` module without NetworkExtension, which the app and the filter link (the app no longer
  compiles two of its files by path); the old 547-line core and 404-line telemetry files are one file per concept,
  `DNSProxyComposition` builds the proxy graph, and the six XPC clients share one channel and one `ReplyGate`.
  `DNSProxyCore` and `EndpointSecurityPlatform` build in Swift 6. `FilterPlatform` stays in Swift 5 mode with complete
  concurrency checking and no warnings: Swift 6 mode hides the pre-macOS-15 `NEAppProxyUDPFlow` datagram calls the DNS
  path uses, and replacing them changes the live DNS path. Its remaining `@unchecked Sendable` (XPC and NE holders, the
  queue-confined provider and bridge) are in one `ReviewedSendables.swift` per package. The proxy keeps `DNSDomain`: over
  10 million inputs it agrees with PolicyCore's `HostnameNormalizer` except for 9 names containing U+212A KELVIN SIGN,
  which the proxy folds to `k` and PolicyCore refuses; the app writes only names PolicyCore accepts. 17 tests added, no
  assertion changed. Open: `FilterPlatform` in Swift 6, a shared `PinnedXPCChannel` (DIP-PLAT-02),
  `XPCDecisionBridge` (508 lines, one queue-confined class), `DNSQueryHandler.process` (117 code lines),
  `FakeProcessLifecycleSource` in production (DIP-PLAT-04).

  **VM check, 29 October 2026** (build `29888539`, items 1 to 3): the new filter extension activated and replaced the
  old one without prompts. In Silent Deny a connection with no rule was denied and recorded; the DNS proxy answered
  `www.apple.com`, `github.com` and `www.example.org` and answered the four built-in telemetry names with `0.0.0.0` and `::`
  (`example.com` and `example.org` get NXDOMAIN from the host's own resolver, which the VM's resolver forwards to). With
  the daemon killed, *allow* let a connection through in 27 ms and *deny* refused it at once; launchd restarted the
  daemon, the filter reconnected and recorded the next connection, and it logged each fail mode it learned.
  `restrictions` still reports the writer standing.
- **resolver, subscriptions, updater** (item 4). All three modules build in Swift 6 and `SWIFT_5_MODULES` is gone from
  generate.py. One `DeadlineExchange` (continuation, outcome, deadline, cancel hook) replaces the three hand-written
  exchanges of the Network, URLSession and pooled DoH paths; `HTTP2DoHConnection.handle` is a switch over one method per
  frame type, with the response head parsed by `HTTP2ResponseHead`; `HTTPWire.swift` is split into `DoHWire`,
  `HTTP1Wire` and `HTTP2Wire`. Wire bytes, deadlines and failover order are unchanged. The resolver's remaining
  `@unchecked Sendable` (10 queue-confined classes) and the one in subscriptions are each in a `ReviewedSendables.swift`.
  Two deliberate behaviour changes. A subscription update is now `prepare`, then `commit` after the daemon applied the
  rules: nothing marks a list version as live before its rules are in the policy, so a failed apply is fetched again
  after a restart (SRP-SUB-03, BUG-SUB-05); the pure state transitions are `SubscriptionTransitions`. The updater's
  replay protection is `FeedTrustState`, written only by the update controller, and the preferences store gained an
  atomic `update`, which the app's `PackageUpdater` uses: a settings change during a check is no longer lost, and a
  preferences reset keeps the trust date (SRP-UPD-02). `updates.json` keeps its keys (its golden is unchanged), so no
  migration is needed. 46 tests added; tests changed only where the date now lives and for the commit protocol. Open:
  SRP-RES-04/05, SRP-SUB-02, OCP-SUB-01, D48 and D49 in invariants.md still describe the old preferences type.

  **VM check, 30 October 2026** (build `29888582`): through the system resolver the proxy answered A and AAAA and the
  four telemetry names with `0.0.0.0` and `::`. With DoH to Cloudflare over the bootstrap address it answered ten names,
  blocked ones included, over two TLS connections on port 443, so the pooled HTTP/2 connection was reused. The proxy's
  earlier settings were restored afterwards.
- **geo** (item 5, first half). `GeoDatabaseBuilder` (320 code lines to 46) coordinates a `DBIPCSVReader`, a
  `GeoPlaceTable` and an `OCGeoWriter`; `GeoHeader` both parses and writes the file header (SRP-GEO-01, 02). Files are
  named after their types (SRP-GEO-05), and every state-file write goes through one durable replace (SRP-GEO-06). The
  `.ocgeo` golden and the state golden are unchanged. The package builds in Swift 6 with no `@unchecked Sendable`
  (`GeoDatabaseStore` keeps its state in a `Mutex`). 14 tests added. Open: SRP-GEO-03 (`GzipStreamDecoder.process`) and
  SRP-GEO-04 (`openCurrent`).
- **monitor, first half** (item 5, design steps 1 to 5). Pinned first: `HistoryParityTests` drives the real provider
  session, coordinator and both stores through a two-day, two-user scenario and records every history and traffic
  reply (six goldens); `TrafficQueryRangeTests` pins top, counter, series and row answers up to three days; and
  `history-rich.enc` is recorded with today's store for the later import. The history wire value types moved to
  `PolicyWire/HistoryWire.swift` with the same JSON, so the wire package no longer depends on a store. The snapshot
  codec is split by section with one journal tag table, and per-user snapshot version 4 adds row detail, report state,
  overflow shares (completes BUG-MON-05), per-tier options and the destination table; old version 1 and 3 stores and
  their goldens still load. `UserTrafficHistory` (368 code lines to 275) uses `KeyTable`, `TierBuckets` and
  `DestinationTable`. `HistoryConfiguration.allTime` adds the 1 h, 1 day and 30 day (forever) tiers with per-kind key
  caps, a deterministic capped roll-up and the name sweep; the default stays at today's four tiers until the service
  switches to it, so clients see no change yet. Measured: a typical 30-day partition is 20 MB; at the caps the hour and
  day tiers reach 40 MB and 76 MB and the forever tier 6 MB a year. The decoder no longer refuses a full bucket's
  "(other)" keys, which a store could write but not reopen. Rule for the second half: when the name table is full, the
  sweep may also free names that only the destination table holds, dropping those pairs least recently seen first.
- **monitor, steps 6 to 9.** The traffic store is the one connection history. `ProviderFlowSession` (14 stored
  properties) records reports through the hub's `TrafficRecorder`, which cannot fail a report (K31), and closes the
  flows of a connection that ends (BUG-MON-03); idle open rows retire after three days. The `history` reply comes from
  `HistorySnapshotProjection` with its shape and plain-text errors unchanged, and the hub uses the all-time tiers, so
  snapshots are version 4. The parity goldens hold except for eight named deltas (two reports the old store refused now
  count, rows listed for three days, `status.generation`). `settings.monitor.recordHistory` (writers only, protected in
  a restore, a switch in Settings › Monitor) stops recording anything that names a program or server, including
  `destinations.csv`; nameless totals (stored as events with an empty connection ID under the existing journal tags),
  rule usage and a memory-only live view go on. `LegacyHistoryImport` imports `history.enc` once and deletes it after
  compaction; an unreadable archive is left in place and the host runs. `HistoryCheckpointer` and the
  `ConnectionHistory` target are gone; a read-only `LegacyConnectionHistoryArchive` remains for the import.

  **VM check, 30 October 2026** (build `29888722` over `29888582` with a day of history): the import logged 6083
  completed and 40 added flows and deleted `history.enc`; all 1415 rows the old build listed were there by flow ID and
  the traffic totals did not double. A non-writer was refused the switch; while off, new connections showed only from
  memory and were gone after a daemon restart; switched on again they were recorded. The old build over the new store
  reported statistics unavailable, kept filtering and DNS, and left the store files untouched; upgrading again opened
  the store, imported the 39 flows the old build had written to a new `history.enc` and deleted it. Found: 12 of the
  1415 flows, mostly DNS lookups whose IDs share one prefix, had different programs or byte counts in the two old
  stores, so the filter reuses a flow ID across connections; the one store keeps what the live monitor showed. Not
  checked in the VM: a filter kill with long connections open (a unit test covers it).

- **monitor, steps 10 and 11.** `trafficDestinations` lists the permanent program-to-server table (any user,
  their own rows; `log-traffic --destinations`), and the writer-only `eraseHistory` deletes every user's rows, buckets,
  names and destinations, keeps rule usage unless asked, and compacts so the generation rises (`erase-history`, which
  needs `--yes` and offers `--dry-run`). Top lists and the map accept windows up to 1,000 years; a map window beyond
  the three-day row retention reads the destination table. The app's ranges gain week, month and year, and "All
  retained" became "All time"; an unknown stored range reads as the last hour. invariants.md D36 to D42, K31, X14, X27,
  D48 and D49, the READMEs and the monitor area statuses describe the one store; the stale monitor WORKLOG, checkpoint
  and Verification folder are deleted. 64 tests and four wire goldens added; five existing assertions changed with the
  new call and the new limits.

  **VM check, 30 October 2026** (build `29888769`): `log-traffic --destinations` listed 338 pairs and filtered by host
  and outcome; a 60-day top list and a one-year map answered. `erase-history` without `--yes` was refused, `--dry-run`
  changed nothing, a non-writer was refused; as a writer it erased 9304 connections and 395 destinations and kept rule
  usage, the store stayed empty after a daemon restart, recording went on, and `--include-rule-usage` erased the usage
  of 17 rules.

Still open after the wave: the four legacy agent calls keep plain-text errors; `FilterPlatform` in Swift 6 and a shared
`PinnedXPCChannel` (DIP-PLAT-02); `DNSDomain` (it folds U+212A to `k`, PolicyCore refuses it); the unapplied-retry
back-off (CC-DMN-06 b); a filter flow ID reused across DNS connections (12 of 1415 flows in the VM); the area docs'
code links for service, daemon and platform; SRP-RES-04/05, SRP-SUB-02, OCP-SUB-01, SRP-GEO-03/04, SRP-MON-02 and 08.

## Wave 6: the app

The largest wave. Do it after the wire contract, because most app findings come from reaching through `AppModel` to
the service.

1. A real composition root (`AppGraph`) built once at launch, outside any `Scene`. Startup, the ticker, the alert
   window and shortcuts move out of views into an `AppLifecycle` (DIP-MDL-01, SRP-ACT-05, BUG-ACT-01, BUG-ACT-02).
2. `AppModel` dissolves into the models it holds; `RuleStore` splits into repository, service mirror and settings;
   `MonitorModel` into aggregator and screen model (SRP-MDL-01 to 04).
3. Screen models for Monitor, Rules and Destinations, so views read narrow models (SRP-ACT-01, SRP-CFG-05,
   SRP-ACT-06, ISP-ACT-01, ISP-CFG-01).
4. Navigation as an enum instead of notifications with string payloads (ISP-ACT-02, SRP-CFG-08).
5. Settings panes, mode lists and alert shortcuts as tables (OCP-CFG-01, OCP-CFG-03, OCP-ACT-03).
6. Design tokens for paddings, radii and fonts, with a contrast test (CC-ACT-02, CC-CFG-03).
7. All user text through the string catalogue, with plurals (CC-CFG-04, CC-MDL-07, CC-CORE-04).
8. Demo and development switches out of release builds (after decision 4) (DIP-ACT-05, DIP-MDL-06, DIP-CFG-02).

**Exit:** no view takes `AppModel`, and every view-model rule has a test.

Item 8 stays with the UI rebuild, as decision 4 says.

**Done 1 November 2026 on branch `wave-6-the-app`.** Against the exit: no view takes `AppModel`, which is deleted. The rules
of the Monitor, Rules, Destinations, alert, settings, menu bar and blocklist views have tests; the view rules still without
one are listed under part C. The owner has decided that, once the features are done, the UI is rethought and rebuilt from
the ground up (1 November 2026), so those remaining rules and today's layout flaws wait for that rebuild. Item by item:

- **Part A: composition root and models** (items 1 and 2). `AppGraph`, built once by the app delegate, builds every model
  from `AppPorts` and wires them; `AppGraph.live` builds the real adapters. `AppLifecycle` runs the ticker, the service
  connection, shortcuts, the alert window and the extension status, with or without a window (BUG-ACT-01 and 02 stay
  fixed). `AppModel` (315 code lines to about 71) holds the graph and forwards for the views until part B.
  `RuleStore` (985 lines over two files to 191) is a front over `RuleRepository`, `ConfigurationMirror` and
  `SettingsStore`. `MonitorModel` is `MonitorFeed` and `MonitorScreenModel`. `AlertCoordinator` runs `AlertQueue`,
  `AlertCountdown`, `AlertAnswering`, `AlertIdentityReview` and `AlertCancellation`. `Navigator`, `QuickControls` and
  `DNSTestRunner` have their own types. One `@unchecked Sendable` is left in the kit. 40 tests added, no assertion
  changed, no format changed. One deliberate difference: cancelling an alert uses the alert in front when asked, where
  the old code could re-read the front across a suspension and cancel a different alert. Open: `settingsSync.task` may
  stay set after a scheduled push, so the service's settings would not be applied until the next direct push (as before;
  needs its own check); the countdown still counts ticks rather than a deadline.

  **VM check, 1 November 2026** (build `29892423`): twelve screens compared by pixel with the wave 5 build. Eight differ by
  0.14% or less (live counters) and the four with live data keep their layout. Launched hidden with no window, the app
  connected to the service. No crash; a renderbox fault at launch is logged by the wave 5 build too.
- **Part B: screen models and navigation** (items 3 and 4). `AppModel` is deleted and no view names it. Views declare the
  parts they read with typed `@Environment`, handed over in one place (`View.appParts`); explicit parameters would have
  made the top-level views carry nearly every part, which is `AppModel` again. A missing part traps at run time, so
  `AppPartsInEnvironmentTests` scans the views and `WindowRootsInEnvironmentTests` hosts every window root.
  `MonitorListState`, `ChartWindow`, `MonitorInspectorFacts`, `RuleListQuery`, `RulesScreenModel` and
  `DestinationsScreenModel` hold the rules that lived in views. `MainDestination`, `MainSection` and `MainLocation`
  replace `MainSelection`, `NavigationRequest` and the split rule-scope and status-tab state; `Navigator` owns the pending
  request. `MonitorView.swift` went from 1101 lines to 578, `RulesView.swift` 856 to 592, `DestinationsView.swift` 566 to
  383. 111 tests added; two assertions changed to the new navigation type, and the rest of about 55 test files only
  renamed. The moved rules were extracted verbatim and then tested, because no test could reach them inside views. One
  behaviour difference: "Show Rules" while Rules shows another category now always applies its search.

  **VM check, 1 November 2026** (build `29892468`): every window root and the twelve screens opened with no crash, and
  their layout matches the wave 5 build (the larger pixel differences are a tooltip under the VM's pointer and a list
  short enough to have no scrollbar). Clicking Ask switched the mode and the alert window opened by itself; ⌘Return
  allowed, the Deny button refused at once and closed the window, "o" set Once, and clicking Block switched back. The
  sidebar opened Destinations and Rules. Not exercised: the sheets, the toolbar's other menus, and "Show Rules" from the
  monitor's row menu (right-clicks are not available to the test tools).

  Found, older than this work: `openconnection://` links do not open from outside the app, because no `CFBundleURLTypes`
  declares the scheme although `DeepLink` parses it. The sidebar's labels are clipped ("tivity") on the Activity page with
  the window fully on screen, and show in full on other pages.
- **Part C: tables, tokens and text** (items 5 to 7, and the exit's remaining rules). `SettingsPane.tabs` is the one list
  of panes and their heights, `SettingsView.swift` (1492 lines to 31) is split by pane, `OperationMode` and `Action` are
  `CaseIterable` with one presentation, `Theme.Kind` holds the kind colours, and `AlertShortcut.all` is the table of the
  nine alert keys. `ThemeTokens.swift` holds the spacing, radius and font values in use, and `ThemeTokensTests` fails on a
  literal outside it. No value was merged: the doc comments list where the same purpose uses different values (card padding
  has seven), as input for the rebuild. The contrast test checks 23 colour pairs in light and dark and records the 15 that
  miss WCAG AA today with their ratios, so a change either way fails it. All user text goes through the catalogue (1110
  entries to 1854, all with German) with 36 plural entries, so "1 connection(s)" reads "1 connection". Persisted and wire
  text stays untranslated. About 75 tests added, for the alert, menu bar, blocklist, dashboard, map and subscription rules.
  One existing assertion changed, for the plural wording. View rules still without a test: `GeoMapView`'s fit, dock and
  zoom, `AlertCardView`'s identity panel and "N more" badge, `AddSubscriptionSheet`'s button enabling, `DNSPane`'s profile
  rows and exception sheet, the installed-apps scan, `MenuBarContent`'s widget and footer, and the tints of `TrafficCapsule`
  and `AllowDenyChip`.

  **VM check, 1 November 2026** (build `29892539`): compared by pixel with the part B build, all ten settings panes, Alerts,
  Blocklists and Profiles are identical, and only live data differs on the rest. "o" set Once and ⌘Return allowed through
  the shortcut table, the Deny button refused and closed the alert, and the app opened in German. Not exercised: the sheets
  and plain-key shortcuts while typing in the Notes field (the table test covers those).

  Found while testing: the VM test tool leaves Return held down after ⌘Return, and the repeating key answered each new alert
  as soon as the one-second guard ended, storing an allow rule. With the key released, alerts wait. The guard worked, but
  a Return held by a person would do the same, so an alert should ignore key repeats. Not fixed: SwiftUI's keyboard
  shortcuts do not expose repeats, so it needs its own change. Fixed after wave 7, see "The worst defects".

## Wave 7: tests and tooling to the standard

- Swift Testing in every package, one suite per production type, behaviour-sentence names, parameterised tables
  (TST-ARCH-01, FR-49).
- Unit suites free of real Security, kernel, `swiftc` and `/private/tmp`. Those tests become an integration tag that
  runs only where they can (TST-SVC-02, TST-IDN-01, TST-MDL-04).
- A dead-code scan in `check.py` (FR-47).
- The `DeploymentController` behind ports with tests (DIP-DEP-02).
- Folder renames and the glossary, after decision 6 (CC-ARCH-02, FR-42).

**Exit:** `check.py` is the full review checklist of [rule-status.md](rule-status.md), and the register is reviewed
again at the new commit.

**Done 2 November 2026 on branch `wave-7-tests-and-tooling`.** Against the exit: `check.py --checklist` covers all 49 rules (1 by
machine, 16 partly, 31 by a person's review, 1 not applicable) and fails if a rule has no entry; the register is reviewed again in
[rule-status.md](rule-status.md), from **0 Supported, 35 Partial, 13 Open, 1 N/A** to **1 Supported, 44 Partial, 3 Open, 1 N/A**. That
review judged the code and not this log, and its section "Where a wave's claim did not hold" corrects statements in the entries of
waves 3 to 7 here: where they disagree, it is right. [finding-status.md](finding-status.md) gives each of the 538 findings a status
(218 closed, 316 open, 4 superseded), and [open-items.md](open-items.md) is the one list of what is still open (142 items). New `check.py`
steps: `wall-clock`, `layering`, `catalogue`, `glossary` and `checklist`. Item by item:

- **Pilot: Swift Testing conventions.** [testing.md](testing.md) sets them: one suite per production type in a file of
  its name, behaviour-sentence names, `@Test(arguments:)` for tables, and a conversion table. Tests using real Security,
  kernel calls, `swiftc` or real XPC carry `.tags(.integration)` and an `IntegrationTests` name, because `swift test`
  selects by name only; `check.py` checks the two agree and has `--unit-only` and `--integration-only`. `SharedTestSupport`
  in `ports` holds the tag, `ScratchFolder` and a Swift Testing `GoldenFile`. `check.py` adds both frameworks' totals and
  fails on a failure in either, shown with a deliberately failing test of each kind. `test-census.py` reports tests,
  table cases and checks per package against `test-census-before-wave-7.txt`, so a conversion cannot quietly lose a check.
  `ports`, `geo`, `platform-es` and `wire` are converted, every package the same or higher in the census. No production
  code changed and no golden changed.
- **First batch: `clone`, `resolver`, `monitor`, `identity`, `subscriptions`, `updater`, `cli`.** Converted with no production
  or golden change, each passing three runs. The census alone is not enough: table cases raise its totals and hid two
  accidental losses (2 tests in `resolver`, 4 in `clone`), so every package now also maps each original test to its successor
  by name, and the pilot's four packages get the same check before the wave closes. The full check runs 2353 tests. Odd
  production code found, not fixed: `HTTPSDNSTransport`'s default initializers share one process-wide pool, so
  `closeConnections()` on one closes them for all; a future timestamp in `PersistentTrafficHistory` throws
  `invalidConfiguration`; a `Generation.swift` comment says 56 bytes where the file is 48.
- **Second batch: `service`, `daemon`, `platform`, `deployment`.** Converted with no production or golden change, every original
  test mapped by name. The wave 2 decision table keeps every row, each now a named case that fails alone: its provider half
  (10 rows) runs as unit tests, its bridge half (11 + 10 + 2 rows) uses real XPC and is tagged integration, so `--unit-only`
  skips it and the default `check.py` run does not. About half of `service` is integration, because `ServiceHarness` runs real
  pinned XPC listeners; moving it behind fakes needs a production seam. Parallel runs exposed three test races (a scheduler
  pass in `daemon`, a late push in `service`, the process-wide `ServiceLog` sink), fixed in the tests. Old test names remain in
  the area documents and `defects.md`, which are the audit's record.
- **The `app` (three groups).** All 620 tests converted, each mapped by name, so no `import XCTest` is left in the repository:
  2405 Swift Testing test functions and 13321 weighted checks, against 2259 tests and 11561 checks before the wave. Tests scope
  the text catalogue and the public suffix list to their own task (`@TaskLocal`), since `.serialized` cannot protect one suite
  from another. Production changed only for that: the two task-local reads, `environment:` on `AppGraph.live` in place of
  `setenv`, and removing the XCTest check in `SystemNotifier` and the test-only `Catalogue.lookup` setter.
  The pilot's four packages were then checked by name too: all 164 tests have a successor. One is deliberately different: the
  `platform-es` dead-service test now bounds a manual clock instead of real time (TST-ARCH-02), so a hang between 3 and 10 real
  seconds would pass it.
- **Dead-code scan** (FR-47). `deployment/dead-code.py`, a step of `check.py` that takes about 3 seconds, parses the sources and
  marks what production reaches, then what tests reach, so it reports dead code and code only tests use. Framework contracts,
  `@objc`, `Codable` and similar are roots by rule; `dead-code-allow.txt` lists the rest with a reason per line, and a line that
  matches nothing fails. 31 dead declarations are deleted, test doubles left production for test targets (DIP-PLAT-04, ISP-RES-02,
  `TrafficStatsTestSupport`, `PolicyServiceTestSupport`), and four stale `checkpoint.json` files are gone. It does not see dead
  parameters or a stored property written through another object. `check.py` also fails on any `import XCTest`.
- **`DeploymentController` behind ports** (DIP-DEP-02). `SystemExtensionService`, `FilterConfigurationStore`,
  `DNSProxyConfigurationStore`, `DaemonRegistration` and `SigningMetadata`, with real adapters in `DeploymentPlatform.swift` and one
  composition point, `DeploymentController.live`. 49 behaviour tests replace the checks that read its source as text: activation
  order, the replacement guard, every failure's text, and the uninstall order across all answer pairs. Breaking the code on purpose
  failed them, apart from one change with no visible effect. Preference values and system call order are unchanged. DIP-DEP-03 stays
  open: a shared module needs the DNS value types moved first (DIP-DEP-01).

  **VM check, 2 November 2026** (build `29893061`): the new controller replaced the filter extension with no prompts, the service
  and DNS came up, the telemetry names got `0.0.0.0` and `::`, and nothing crashed. Not run in the VM: uninstall, which needs the
  owner to approve the removal, and a fresh first activation; the behaviour tests cover both orders.

  Found, not fixed. Features that look meant to run and never do (each marked "Not wired" in the allowlist or below):
  `TrafficStatsHub.acceptRollback`, so a detected statistics rollback can never be accepted; the app's Erase History, which only
  the command line can run until the UI rebuild; `LogRedaction.url`;
  `UpgradePlan`, a runbook no installer runs; `ProfileController.networkChanged` and `DNSHostnameCache.negativeResult`, which tests
  pin though production never reads them; the Endpoint Security path until Apple grants the entitlement. Also: the final uninstall
  status overwrites an extension's removal failure, so it never appears in the problems list.
- **Folder renames and glossary** (decision 6, CC-ARCH-02). Twelve folders now match their main product, for example `clone` is
  `policy-core` and `service` is `policy-service`, and package names follow; modules, products and bundle identifiers did not change.
  864 renames, every golden moved byte for byte, `test-census.py` maps the old names when reading its saved table.
  [glossary.md](glossary.md) has a row per module, the old-to-new map, the domain terms, and the words the UI rebuild should use where
  "Dashboard", "Centre" and "Center" name different things. Older prose in the audit documents and worklogs keeps the old names.

## After wave 7: the worst defects

Branch `fix-worst-defects`, six defects the register review found, chosen by the owner to go before the features.

- **Uninstall hid a failed removal.** The daemon now stays registered while a failed extension is still installed, and the final status names the
  failure. A failed removal of an extension that is not installed counts as removed, because Endpoint Security is optional. A clean uninstall then ran
  in the VM with the owner's password, including that real failed removal. Pressing Cancel at the password prompt gave the other case: the daemon stayed,
  the extension stayed, DNS kept working, and the log named the failure.
- **Settings stopped syncing after the first edit.** `ServiceSettingsSync.task` is cleared when the scheduled push has run. Unit tests only.
- **The DNS proxy stayed on cleartext until its next start.** It now keeps asking the service every 5 seconds and switches to the stored settings when
  they arrive, and it keeps an encrypted copy of them (below). Seen in the VM: fallback at 17:52:56 with the service down, "now uses its stored settings" at 17:53:12, within the 12 seconds the test waited
  after the service returned. The owner chose the saved copy over blocking DNS.
- **The DNS proxy's saved settings.** `EncryptedDNSSavedSettings` keeps the last settings the service gave, AES-GCM in a root-only file, the key in the
  keychain; without a key it saves nothing. With a copy, a start makes one attempt to reach the service and otherwise runs on the copy at once, then
  switches when the service answers differently. Packet capture in the VM with a DNS-over-TLS resolver, service stopped and proxy restarted: 99 packets on
  port 853 and none of the looked-up names on port 53. Back on system DNS: the names on port 53 and none on 853. The file held no plain text, and it
  was written and read after an app update with no prompt. Whether the old build's key was read or replaced was not observed. Only the very first start
  still uses system DNS.
- **A held Return or Escape answered alerts.** `AlertHeldKeyGuard` drops repeats of the answer keys in the alert's window. In the VM with Return held
  (TextEdit filled with new lines first, to prove it), the alert was still open at 18 seconds and no connection was allowed; it ended denied at 29 seconds, the filter's limit for an unanswered TCP connection.
  A single press afterwards allowed the next alert.
- **A detected statistics rollback could not be accepted.** New writer-only call `acceptStatisticsRollback`, a button in Settings > Advanced, and
  `openconnection accept-statistics-rollback --yes`. CLI seen in the VM: refused with `statistics-rollback-detected`, accepted, and readable across a
  restart. The button has not been clicked. Found while testing: an install keeps the counter inside the statistics directory (open-items.md).
- **A corrupt `subscriptions.json` blocked every list.** It is renamed to `subscriptions.json.unreadable` (another version too), the store starts empty
  and `subscriptionStoreStatus` reports the copy until a list is added; a read that fails with an I/O error still throws. The daemon logs it at start,
  and the app and `update-rule-groups` say so. Daemon, log and CLI seen in the VM; the app's banner has not been looked at.
- **Found by the first real uninstall and fresh install.** Both worked: the daemon came back with no prompt, the filter needed the owner's approval, the
  rules matched the backup apart from the export time, and the kernel log showed connections dropped. Three things were wrong and are fixed: the app
  marked every component "Not installed" after any uninstall, even a failed one; a row stayed on "Waiting for approval" until Refresh, because nothing
  told the app when macOS finished; and activating only the filter showed the DNS proxy as failed when nobody had asked for it. The confirmation now says
  rules, settings and history stay on the Mac. Unit tests cover the first and third; `DeploymentActivator` is built only by Xcode, so the second has an
  `ActivationModel` test and no test of the activator's subscription. The rows were then seen updating by themselves during an uninstall in the VM. The
  confirmation's new text was seen too; the row after an approval and the proxy row after activating only the filter were not watched again.
- **A refused filter configuration could not be tried again.** Found when reactivating after that test. macOS answers a save with "permission denied" when
  its approval prompt goes unanswered for about a minute, and Activate then did nothing while the extension was installed, so only quitting the app could
  retry. It now saves the configuration again.
