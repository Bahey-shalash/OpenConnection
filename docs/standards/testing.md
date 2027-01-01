# Testing standard

Rule FR-49 of [rule-status.md](rule-status.md). Swift Testing (`import Testing`) is the framework for every package. `deployment/check.py` fails if any
tracked Swift file imports XCTest (the `xctest` check), and `deployment/test-census.py` fails too. `swift test` still prints a line for XCTest bundles, so
`check.py` reads both frameworks' totals.

## Rules

1. **One suite per production type.** `ResponsePolicy` has `ResponsePolicyTests`. A type with many tests splits by topic
   into extensions of the same suite (`GeoDatabaseTests+Robustness.swift`), never into a second suite. The one allowed
   second suite is a golden suite (`<Name>GoldenTests`), which pins a committed file rather than the type's behaviour.
2. **The file is named after the suite, which is named after the type.** `ResponsePolicyTests.swift`. Files are not named after a work round or a topic. A test of two types is two
   suites in two files. Doubles and builders for one subject sit in `<Subject>Fakes.swift` (`GeoUpdaterFakes.swift`). A contract runner for a type lives in that type's suite; the contract itself stays in the
   test-support target.
3. **Names are behaviour sentences.** The display name says what happens, in the present tense, and reads after "it":
   `@Test("a closed gate refuses new work")`. The function name is the same sentence in camel case without `test`:
   `closedGateRefusesNewWork`. No `testFoo`, no noun phrases such as "report" or "subscriptions".
4. **A table is a parameterised test.** A loop over rows becomes `@Test(arguments:)`, so each row is a named case that
   fails alone. Write the table as a literal array so `deployment/test-census.py` can count its rows.
5. **No wall-clock waits.** Time comes from `ManualClock` (`PortsTestSupport`). A test never calls `Task.sleep`,
   `usleep`, `Thread.sleep` or `asyncAfter`. Waiting for something on another thread uses `Occurrence`. The only tests
   that wait on real time are the integration suites of the live adapters, such as the system clock.
6. **No global state.** A suite builds what it needs in `init` or in stored properties; Swift Testing makes a new value
   for every test. State that cannot be per test (a `static var`, `umask`, an environment variable) puts the suite under
   `.serialized` and is restored in `defer`, and it is listed in the suite's doc comment.
7. **Unit suites touch only the scratch folder.** Real Security and code signing, kernel and Endpoint Security calls, real
   XPC, child processes (`swiftc`), the real file system outside a `ScratchFolder`, Directory Services and the live
   clock make an *integration* suite (below).

## Process-wide state (the app package)

`.serialized` orders the tests of one suite. It does nothing about a test in another suite, so it cannot protect one test from
state that another test changes. State the whole process shares is therefore never changed by a test: the test installs its own
value for its own scope, and production code reads that value first. Three things in the app were shared, and each has a scope:

| Shared state | Test scope (`app/Tests/OpenConnectionKitTests/`) | Production side |
|---|---|---|
| `Catalogue.lookup` (the text `tr` answers) | `@Test(.shippedCatalogue("de"))` or `.shippedCatalogue()` (English), on a test or a suite (`ShippedCatalogue.swift`) | `Catalogue.scoped`, a `@TaskLocal` that `lookup` reads, and the bundle lookup without it (`Catalogue.lookup` has no setter) |
| `RegistrableDomain`'s public suffix list | `@Suite(.publicSuffixList)` for the pinned list, `.noPublicSuffixList` for none (`GlobalStateScopes.swift`) | `RegistrableDomain.scoped`, a `@TaskLocal` that `of` and `usesPublicSuffixList` read first |
| the process environment (`OPENCONNECTION_STATE_DIR`, `OPENCONNECTION_SETTINGS_PANE`) | pass `environment: [...]` to `AppGraph.live`, `AppGraph.launch` and `AppLocations`; never call `setenv` | those take the environment as a parameter that defaults to the process's |

Rules for a test that touches any of them:

- **Use the trait, not the setter.** The setter of `Catalogue.lookup` and `useShippedCatalogue()` are gone. `RegistrableDomain.use(_:)`
  stays because the app's own start-up (`RegistrableDomain.loadBundledIfAvailable`) installs the list with it, and it sets the process-wide
  value, so a test never calls it. A test never calls `setenv`, `umask` or `chdir` either.
- **Without a trait a test sees the process's value**: the bundle lookup, whose answer is the key itself, no public suffix list, and
  the real environment. A test that asserts on English text without a catalogue is correct; a test that asserts on a registrable
  domain must say `.publicSuffixList`; a test that needs no list at all and runs where a list could be installed says `.noPublicSuffixList`.
- **A task-local follows the test's task and the tasks that task starts** (`Task { }`, `async let`, task groups, `await` into another
  actor). It does not follow `Task.detached`, a dispatch queue, a `Thread`, a notification callback or an XPC reply. If text or a
  domain is produced there and the test asserts on it, assert on a value the test's own task read, or inject the dependency.
- **Another shared thing gets a seam of the same kind**, written in the same pass as the test: a `@TaskLocal` that production reads
  first, or a parameter that defaults to the process's value. `UserDefaults`, `NSApp`, `NSPasteboard` and the static caches
  (`CodeSignature.cache`, the icon caches in the views) are not touched by a unit test today; a test that needs one adds the
  seam first and lists it in this table.
- **`@MainActor` suites interleave at every `await`.** A test must not depend on what another test did, in which order, or on the
  main actor being idle between two awaits. `until(_:)` yields instead of sleeping; it is for an effect the code under test already started.
- **`AppGraph.testing(...)` touches nothing outside the test**: a `ManualClock`, an `InMemoryFileSystem`, a recording notifier, a backup
  vault in memory. A test that wants the system clock or the disk says so with an argument, and is then an integration test.

Which app suites are integration (rule 7):

- `RealServiceIntegrationTests`, and anything that starts a real `PolicyService`, opens real XPC (an `AgentClient` to a Mach service or an anonymous
  listener) or asks the process for its own code identity: `...IntegrationTests`, tagged. Examples: `AgentClientServiceIntegrationTests`,
  `AppGraphServiceClientIntegrationTests`, `ServiceConnectionIntegrationTests` (a connection retry against a Mach service that is not there).
- The view-hosting suite (`WindowRootsInEnvironmentIntegrationTests`) draws SwiftUI in an `NSHostingView`. That needs a window-server session and the
  process's one `NSApplication`, which a sandbox without IPC does not have, and its views read the system (app icons through `NSWorkspace`): it is
  integration, tagged.
- A suite that reads the repository's own sources or shipped files (`AppPartsTests`, `DecisionLimitationTextTests`, `BuiltInBlocklistsTests`)
  stays unit: it only reads, and nothing outside the repository is touched.
- A suite that asks Launch Services or the system type database is integration: the answer depends on which applications are installed on
  the machine.

`AppGraph.live(...)` is the one place a unit test builds the real wiring: it constructs `SystemNotifier`, `CarbonHotKeys` and the
admin authoriser without calling them, reads only the environment it is given, and installs the bundled public suffix list only when the process carries
that resource, which a test runner does not.

**Not all at once.** `check.py` sets `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=12`. Without it the app's tests all start
together and take turns on one main thread, so on a busy Mac some wait out their time limits and the run can hang. Set it for a
full `swift test` of the app package too.

## Integration tests

An *integration* suite needs the real machine (rule 7). It carries the one shared tag and a name that ends in
`IntegrationTests`:

```swift
import SharedTestSupport

@Suite(.tags(.integration))
struct LiveFileSystemIntegrationTests { ... }          // LiveFileSystemIntegrationTests.swift
```

`.integration` is defined once, in `SharedTestSupport` (package `ports`). Add the product to the test target:
`.product(name: "SharedTestSupport", package: "ports")`.

Why both the tag and the name: `swift test` cannot select by tag, but it selects by name. `check.py` fails a Swift Testing file that has one without the other, so the
two cannot drift apart. A suite that needs a tool adds a condition: `.enabled(if: IntegrationEnvironment.hasSwiftCompiler, "swiftc is not installed")`.
An integration suite is never skipped silently on the machines that can run it, and `check.py` runs it there.

| Command | Runs |
|---|---|
| `swift test --package-path <pkg> --scratch-path <scratch>/<pkg>` | everything: unit and integration |
| `... --skip IntegrationTests` | unit suites alone, for a sandbox without IPC or Security |
| `... --filter IntegrationTests` | integration suites alone |
| `python3 deployment/check.py --scratch <dir>` | the whole gate, integration included |
| `python3 deployment/check.py --unit-only --scratch <dir>` | the gate with the unit suites alone |
| `python3 deployment/check.py --integration-only --scratch <dir>` | only the integration suites |

## Shared helpers

`ports/Sources/SharedTestSupport` imports only Foundation and Testing and ships in no product. Each package's test target
depends on it; `PortsTestSupport` (fakes, `ManualClock`, contracts) stays separate.

| Helper | Use |
|---|---|
| `Tag.integration` | the tag above |
| `GoldenFile` | committed files under `<package>/Tests/Golden/<topic>/`: `read`, `record`, `data(record:)`, `expectBytes`, `expectCodable`. A failure is recorded at the line of the test (`Issue.record(sourceLocation:)`). A suite's own wrapper takes `filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation` and passes both on. `OPENCONNECTION_RECORD_GOLDEN=1` still records. |
| `ScratchFolder("prefix")` | a folder removed when the object is released. Store it on the suite (`private let scratch = ScratchFolder("geo")`), never in a local: ARC may release a local after its last use, before the code under test has finished with the path. `try scratch.directory()` gives a fresh empty directory. |
| `Occurrence(times:)` | `fulfill()` in the callback, `await wait(timeout:)` in the test. The timeout is real time and only ends a hang, recording an issue at the caller. |
| `LockedBox(value)` | one value a callback on another thread writes and the test body reads afterwards (the place to keep what an `#expect` inside a callback would have checked) |
| `IntegrationEnvironment` | `hasSwiftCompiler` for `.enabled(if:)` |

The contract suites (`FileSystemContract`, `ClockContract`, `HTTPTransportContract`, `GroupMembershipContract`) throw a `ContractFailure`, so a test calls
them inside `#expect(throws: Never.self) { try Contract.verify(...) }`. `PolicyWireTestSupport` has fixed values and `PortsTestSupport` the fakes.

## What `check.py` counts

A package fails on a non-zero exit status, on any XCTest failure, on a failed Swift Testing run or any issue, or when it finds no total of either
framework. A parameterised test counts once in Swift Testing's total, however many cases it has.

## The loss guard

`python3 deployment/test-census.py` reports, per package, the tests and the assertion calls of both frameworks:

| Column | Meaning |
|---|---|
| `xctest`, `testing` | test methods, and `@Test` functions |
| `cases` | tests plus the extra rows of every parameterised table |
| `asserts` | assertion calls in the source (`#expect`, `#require`, `Issue.record`, `withKnownIssue`); `#expect(throws: someError)` counts twice, because it checks both that the call throws and which error |
| `checks` | `asserts` weighted by the cases of the test they sit in |

To check that a change drops no test, save the table first and compare afterwards with `python3 deployment/test-census.py --compare <saved table>`: it must
not report `DROPPED` (fewer `cases` or `checks`). `--by-test` lists every test with its cases and assertions. The count is static: a `for` loop is one
assertion however many rows it has, and a table the tool cannot read counts one case.

## Pitfalls

- **An optional integer compared with arithmetic literals is false.** `#expect(optionalInt64 == 86_400 * 365)` evaluates to `false` when the values are
  equal, because the right side becomes an `Int`. Write `Int64(86_400 * 365)`, or unwrap first. A `!=` written the same way would pass wrongly.
- **A thrown error stops the test.** With `#expect(try f() == x)`, a throwing `f` records the error and the assertions after it do not run.
- **Suites run in parallel.** A suite that shares anything with another test must be `.serialized` (which orders only its own tests) or stop sharing.
- **Failures in a callback** are not tied to the test: keep the assertion in the test body, storing the value in a `LockedBox` if needed.
