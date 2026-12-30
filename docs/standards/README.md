# OpenConnection standards audit

> Code snapshot: commit `1464e3b` (branch `main`), audited 28 October 2026. Line numbers in every document refer to
> that commit. The audit changed no source code.

This audit checks OpenConnection against Bahey's coding standards: the 49 rules FR-01 to FR-49 and the review
checklist in `~/coding-standards/docs/solid/rewrite-foundations.md` §11, with the clean-code rules
(`principles/clean-code.md` §5) and the test rules (`testing.md` §6) behind them. Those were written for the Reference App app. This audit carries over the principles, not that app's names.

Every production line of the 14 Swift packages there were then (16 now), the deployment scripts and `design/make_frames.py` was read, and the
tests were read for structure. 329 Swift files and 59,709 lines were covered (217 source files, 112 test files with
1,148 test functions).

## Results

- **538 findings**, each with an ID and file:line evidence: 30 High, 284 Medium, 224 Low.
- **87 defects** among them, 40 Confirmed, 36 Plausible and 11 Latent. Nine are High. See [defects.md](defects.md).
- **Rule status:** 0 of 49 rules Supported across the repository, 35 Partial, 13 Open, 1 N/A. See
  [rule-status.md](rule-status.md). Reviewed again on 2 November 2026 at commit `4373dbb`, after waves 0 to 7: 1 Supported,
  44 Partial, 3 Open, 1 N/A. `python3 deployment/check.py --checklist` says how each rule is covered.
- **Size reviews:** 39 files, 34 types and 181 functions cross the review thresholds. Each now has a recorded verdict
  (147 split planned, 109 one concept in 256 rows), so `deployment/size-report.py` passes on the snapshot. See
  [size-review.md](size-review.md).

What stands out:

1. **The structure is right, the insides are not yet.** Every process and concern is its own Swift package, so the
   compiler enforces dependency direction, and the rule engine depends on nothing. Inside the packages, decisions are
   made in several places at once.
2. **Security decisions have more than one owner.** The connection verdict is assembled in four places in the
   service, caller authority in four, identity facts in two resolvers, the DNS block decision twice (one of them
   ignores rule priority), and update admission in four (rollback skips it). See
   [service.md](areas/service.md), [identity.md](areas/identity.md), [policy-core.md](areas/policy-core.md),
   [updater.md](areas/updater.md).
3. **The filter fails open, by choice and without a name.** Every missing, late or malformed decision means allow,
   written separately at nine sites. The filter's README says the opposite. See [platform.md](areas/platform.md).
4. **Failed reads become empty data that is then saved.** The app's configuration, the destination CSV and the geo
   state can be overwritten this way, and the service falls back to default settings. See
   [app-models.md](areas/app-models.md) and [geo.md](areas/geo.md).
5. **The code is too dense to review line by line.** 2,668 lines exceed 160 characters, and one-line bodies with
   several statements are the house style. That also makes the size numbers understate size. See
   [cross-cutting.md](areas/cross-cutting.md).
6. **The app has no composition root.** A SwiftUI `Scene` initializer, default arguments and view `onAppear`
   handlers build and start everything, so hiding the menu bar item or closing the main window can stop alerts or
   the service connection. See [app-views-activity.md](areas/app-views-activity.md).
7. **Tests are broad but not to the standard.** Every package has tests, including real-XPC ones, but all are XCTest,
   51 sites sleep, unit suites call the real Security framework and kernel, the filter provider is untested, and no
   CI runs them.

The proposed order of work, with six decisions only the owner can make, is in [fix-waves.md](fix-waves.md). The rows
every wave must keep passing are in [invariants.md](invariants.md).

## Documents

| Document | Contents |
|---|---|
| [rule-status.md](rule-status.md) | Register of the 49 rules: verdict per area and status, evidence and remaining work per rule |
| [open-items.md](open-items.md) | Everything still open after the waves: owner decisions, defects and gaps, what waits for the UI rebuild, remaining refactors |
| [finding-status.md](finding-status.md) | Where each of the 538 findings stands now: closed, open or superseded |
| [fix-waves.md](fix-waves.md) | Decisions for the owner and the proposed eight waves of work |
| [defects.md](defects.md) | All 87 defects, the twelve to fix first, duplicates |
| [glossary.md](glossary.md) | The modules (folder, package, products), the domain terms and the UI words that differ for one thing (CC-ARCH-02, CC-ACT-13) |
| [size-review.md](size-review.md) | The size-review register read by `deployment/size-report.py` |
| [testing.md](testing.md) | The test standard: Swift Testing conventions, the integration tag, shared helpers, the census guard |
| [invariants.md](invariants.md) | 285 rows of behaviour and data every change must preserve: persisted data and identifiers, the XPC contract, filter and DNS decisions, import paths, what the owner relies on, defects not to carry over |

Per-principle syntheses, which group every finding of one principle into systemic patterns and end in numbered
rewrite rules, each with how it is enforced:

| Document | Findings | Patterns | Rules | Principle-specific section |
|---|---:|---:|---:|---|
| [principles/single-responsibility.md](principles/single-responsibility.md) | 95 | 9 | 17 | Largest responsibility bundles |
| [principles/open-closed.md](principles/open-closed.md) | 34 | 6 | 16 | Cost of adding the next rule kind, list format, CLI command, sidebar section, setting, RPC or daemon service |
| [principles/liskov-substitution.md](principles/liskov-substitution.md) | 16 | 6 | 12 | The 53 protocols with more than one implementation |
| [principles/interface-segregation.md](principles/interface-segregation.md) | 25 | 8 | 11 | Proposed capability set |
| [principles/dependency-inversion.md](principles/dependency-inversion.md) | 60 | 11 | 11 | Composition roots and ports |
| [principles/clean-code.md](principles/clean-code.md) | 221 (155 clean code, 66 tests) | 12 | 34 | Measurements |

Area documents, one per module (findings, principle verdicts, responsibility maps, rule verdicts, fix order, size
review):

| Area | Code | Scope | Findings (High / Medium / Low) | Defects |
|---|---|---|---:|---:|
| [policy-core.md](areas/policy-core.md) | CORE | `policy-core/`: rule engine, configuration, Little Snitch import and export | 41 (2 / 28 / 11) | 9 |
| [service.md](areas/service.md) | SVC | `policy-service/`: root policy service, XPC listeners | 51 (3 / 28 / 20) | 9 |
| [platform.md](areas/platform.md) | PLAT | `filter-platform/`, `endpoint-security/`: network filter, DNS proxy, Endpoint Security | 36 (4 / 18 / 14) | 5 |
| [daemon.md](areas/daemon.md) | DMN | `daemon-host/`: the root daemon that hosts the service | 27 (0 / 14 / 13) | 2 |
| [identity.md](areas/identity.md) | IDN | `process-identity/`: audit-token process identity, code signatures | 21 (2 / 11 / 8) | 2 |
| [resolver.md](areas/resolver.md) | RES | `dns-resolver/`: DNS over UDP, TCP, DoT, DoH, DoQ | 32 (0 / 18 / 14) | 2 |
| [monitor.md](areas/monitor.md) | MON | `traffic-stats/`: connection history, traffic statistics | 37 (0 / 15 / 22) | 5 |
| [geo.md](areas/geo.md) | GEO | `geo-lookup/`: location database and its builder | 29 (0 / 10 / 19) | 2 |
| [subscriptions.md](areas/subscriptions.md) | SUB | `subscription-updater/`: blocklist and rule-group subscriptions | 29 (0 / 16 / 13) | 6 |
| [updater.md](areas/updater.md) | UPD | `app-updater/`: app updates, `make-appcast` | 29 (3 / 14 / 12) | 6 |
| [app-models.md](areas/app-models.md) | MDL | `app/`: models, `AgentClient`, app entry, app tests | 53 (8 / 30 / 15) | 15 |
| [app-views-activity.md](areas/app-views-activity.md) | ACT | `app/` views: monitor, map, destinations, DNS, menu bar, alerts | 43 (5 / 21 / 17) | 7 |
| [app-views-configuration.md](areas/app-views-configuration.md) | CFG | `app/` views: settings, rules, groups, editor, tour, backups | 38 (1 / 21 / 16) | 6 |
| [cli.md](areas/cli.md) | CLI | `cli/`: the `openconnection` tool | 30 (0 / 15 / 15) | 6 |
| [deployment.md](areas/deployment.md) | DEP | `deployment/`, `design/make_frames.py`: project generator, build and install scripts, extension entry points | 32 (2 / 18 / 12) | 5 |
| [cross-cutting.md](areas/cross-cutting.md) | ARCH | Package graph, shared identifiers, line width, test shape | 10 (0 / 7 / 3) | 0 |

Finding IDs read `<PRINCIPLE>-<AREA>-<NN>`: SRP, OCP, LSP, ISP, DIP (the five SOLID principles), CC (clean code), TST
(tests) and BUG (defects). IDs are stable: a later review marks findings fixed and never renumbers them.

## How the rules carry over

| Reference App term | OpenConnection meaning |
|---|---|
| `AppGraph.live()`, the composition root (FR-30) | One per process: the app's launch, `DaemonRuntime`, `FilterMain.swift`, `EndpointSecurityMain.swift`, `CLIEnvironment.live()` |
| Application-wide aggregate (FR-01) | Any type that owns state for several features: `AppModel`, `RuleStore`, `ConfigurationService`, `PolicyCoordinator`, `DaemonRuntime` |
| Platform adapters (FR-32) | NetworkExtension, Endpoint Security, XPC, Security, CoreWLAN, Network.framework, MapKit, AppKit, `FileManager`, `ServiceManagement` |
| Core, domain (FR-10, FR-34) | `PolicyCore` and other pure logic |
| Providers and their transport (FR-35, FR-37) | DoH, DoT and DoQ servers, subscription hosts, the update feed, the geo download, and XPC peers as transports |
| Persisted formats (FR-23, FR-40) | The configuration store, `.lsrules` and backups, traffic snapshots and journal, the CSV copy of the list of places, `.ocgeo`, XPC payloads, service names |
| String catalogue (FR-46), design tokens (FR-44) | `Localizable.xcstrings` with `tr`, `Theme.swift` |
| Sample mode (FR-36) | `Simulation`, `DemoData`, the `OPENCONNECTION_*` switches |
| Page scripts (FR-48), widgets, App Intents | No counterpart: N/A |

The owner's sizing rule applies unchanged: split by responsibility, never by size. A size only triggers a review,
recorded in [size-review.md](size-review.md).

## How the audit was done and how to repeat it

- Fifteen area audits ran in parallel, each reading every production line of its packages at `1464e3b` and judging it
  against the rules. The lead auditor wrote the cross-cutting document, merged the registers, rechecked the High and
  Confirmed defects listed in [defects.md](defects.md) against the code, and corrected counts where a grep had
  over-counted (for example `try?` against optional type names such as `Entry?`).
- `deployment/size-report.py` is `~/coding-standards/scripts/size-report.py` adapted to this repository: it walks
  every package (skipping `.build`, `build`, `.cache`, `DerivedData`) and reads its register from
  `docs/standards/size-review.md`. Run it from the repository root:

  ```bash
  python3 deployment/size-report.py
  ```

- Nothing was built, installed or run for this audit. Plausible defects need a check in the Parallels VM before they
  are fixed.
