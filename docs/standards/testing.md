# Testing standard

> Part of the [OpenConnection standards audit](README.md). Rule FR-49 and findings TST-ARCH-01, TST-ARCH-02, TST-SVC-02,
> TST-IDN-01 and TST-MDL-04. Written in wave 7 with the first four converted packages (`ports`, `geo`, `platform-es`,
> `wire`); every other package has since been converted by the same rules, so no XCTest suite is left.

Swift Testing (`import Testing`) is the framework. XCTest is gone: `deployment/check.py` fails if any tracked Swift file
imports it (the `xctest` check), and `deployment/test-census.py` fails too. `swift test` still prints a line for XCTest
bundles, so `check.py` keeps reading both frameworks' totals, but a new `import XCTest` is a regression, not a second option.

## Rules

1. **One suite per production type.** `ResponsePolicy` has `ResponsePolicyTests`. A type with many tests splits by topic
   into extensions of the same suite (`GeoDatabaseTests+Robustness.swift`), never into a second suite. The one allowed
   second suite is a golden suite (`<Name>GoldenTests`), which pins a committed file rather than the type's behaviour.
2. **The file is named after the suite, which is named after the type.** `ResponsePolicyTests.swift`. Names that come from a
   work round (`ThirdPassTests`, `SpecAlertTests`) or a topic (`MemoryTests`, `Support`) go. A test of two types is two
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

## Before and after

```swift
// Before: ThirdPassTests.swift
final class GateTests: XCTestCase {
    func testClosedGateRefusesNewWork() throws {
        let gate = Gate()
        gate.close()
        XCTAssertThrowsError(try gate.submit(job)) { XCTAssertEqual($0 as? GateError, .closed) }
    }
}

// After: Gate.swift is tested in GateTests.swift
struct GateTests {
    @Test("a closed gate refuses new work")
    func closedGateRefusesNewWork() {
        let gate = Gate()
        gate.close()
        #expect(throws: GateError.closed) { try gate.submit(job) }
    }
}
```

A table:

```swift
// Before
func testStatusTable() {
    let rows: [(Int, Bool, Outcome)] = [(200, false, .success(.content)), (304, false, .failure(.unexpectedNotModified))]
    for row in rows { XCTAssertEqual(evaluate(row.0, row.1), row.2, "status \(row.0)") }
}

// After: each row is a case, shown with its values when it fails
@Test("a status is accepted as content or refused", arguments: [
    (200, false, Outcome.success(.content)), (304, false, .failure(.unexpectedNotModified))
])
func statusIsJudged(status: Int, conditional: Bool, expected: Outcome) { #expect(evaluate(status, conditional) == expected) }
```

Use tuples for up to three plain values. When rows need names or the generic types differ, use a small `Sendable` struct with
`CustomTestStringConvertible` (`WireVocabularyTests.Vocabulary`, `WireVersionTests.Request`). Two collections in
`arguments:` run as a product; `zip(a, b)` runs them pairwise.

## Converting assertions

| XCTest | Swift Testing |
|---|---|
| `XCTAssertEqual(a, b)` | `#expect(a == b)` (also `!=`, `<`, `<=`, `>`, `>=` for `NotEqual` and the `Greater`/`Less` forms) |
| `XCTAssertEqual(a, b, "why")` | `#expect(a == b, "why")`. The message is a `Comment`: write `"\(text)"` for a `String` variable |
| `XCTAssertEqual(a, b, accuracy: e)` | `#expect(abs(a - b) <= e)`, parenthesising `a` and `b` if they hold operators |
| `XCTAssertTrue(x)` / `XCTAssertFalse(x)` | `#expect(x)` / `#expect(!x)` |
| `XCTAssertNil(x)` / `XCTAssertNotNil(x)` | `#expect(x == nil)` / `#expect(x != nil)` |
| `try XCTUnwrap(x)` | `try #require(x)`; stops the test, as `XCTUnwrap` does |
| `XCTAssertThrowsError(try f())` | `#expect(throws: (any Error).self) { try f() }` |
| `XCTAssertThrowsError(try f()) { XCTAssertEqual($0 as? E, .x) }` | `#expect(throws: E.x) { try f() }` (`E` is `Equatable`); one call checks both |
| `XCTAssertThrowsError(try f()) { /* custom */ }` | `let error = #expect(throws: E.self) { try f() }`, then check `error` |
| `XCTAssertNoThrow(try f())` | `#expect(throws: Never.self) { try f() }` |
| `do { try f(); XCTFail("x") } catch { XCTAssertEqual(error as? E, .x) }` | `#expect(throws: E.x, "x") { try f() }`; `await #expect(...)` when `f` is async |
| `XCTFail("why")` | `Issue.record("why")`. It returns an `Issue`, so write `Issue.record("why")` then `return`, never `return Issue.record(...)` |
| `XCTSkip("why")` known before the test runs | `@Test(.enabled(if: condition, "why"))`, or the same trait on the suite |
| `throw XCTSkip("why")` found while running | `try Test.cancel("why")`; the test is reported as cancelled, not failed |
| `XCTExpectFailure("bug") { ... }` | `withKnownIssue("bug") { ... }` |
| `setUp()` / `tearDown()` | `init()` / `deinit` of the suite (`init() async throws` if needed; `deinit` needs a `final class` suite) |
| `addTeardownBlock { cleanup }` | `defer { cleanup }`, or a `ScratchFolder` stored on the suite |
| `override class func setUp()` | do not port it; make the state per test (rule 6) or use a `TestScoping` trait |
| `XCTestExpectation` + `fulfillment(of:timeout:)` | `Occurrence` (below), or `await confirmation("what", expectedCount: n) { confirm in ... }` when the callbacks all finish before the closure returns |
| `XCTAssert*` inside a callback on another thread | store the value in a lock-protected box in the callback and `#expect` it in the test body after the wait |

`#expect(try f() == x)` is fine: `try` goes first and covers the whole expression. If `f()` throws, the issue is "Caught error"
and the test **stops there**, where an `XCTAssertEqual(try ...)` recorded a failure and went on. Assertions after it do not run.

**Main actor.** Mark the suite: `@MainActor struct ModelTests { ... }`; its tests run on the main actor, where XCTest needed
`@MainActor` on the class. A suite that is not isolated cannot touch main-actor state without `await`.

**Parallel by default.** `swift test` runs Swift Testing tests in parallel (`--no-parallel` makes it serial; XCTest stays serial
unless `--parallel` is given), so a suite that shares anything with another test must be `.serialized` (which orders only the
tests of that suite) or stop sharing. `deinit` and `defer` run when the test ends.

**Not all at once.** `check.py` sets `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=12`. Without it the app's tests all start
together and take turns on one main thread, so on a busy Mac some wait out their time limits and the run can hang. Set it for a
full `swift test` of the app package too.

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

Which app suites are integration (rule 7), so the groups still to convert decide the same way:

- `RealServiceIntegrationTests`, and anything that starts a real `PolicyService`, opens real XPC (an `AgentClient` to a Mach service or an anonymous
  listener) or asks the process for its own code identity: `...IntegrationTests`, tagged. Done: `AgentClientServiceIntegrationTests`,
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

Why both the tag and the name: `swift test` cannot select by tag, but it selects by name, and an XCTest class named
`...IntegrationTests` is selected the same way. `check.py` fails a Swift Testing file that has one without the other, so the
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
| `ScratchFolder("prefix")` | a folder removed when the object is released. Store it on the suite (`private let scratch = ScratchFolder("geo")`), never in a local: ARC may release a local after its last use, before the code under test has finished with the path. `try scratch.directory()` gives a fresh empty directory. It replaces `makeTestDirectory`, `TestDirectoryCleanup` and `addTeardownBlock`. |
| `Occurrence(times:)` | `fulfill()` in the callback, `await wait(timeout:)` in the test. The timeout is real time and only ends a hang, recording an issue at the caller. |
| `LockedBox(value)` | one value a callback on another thread writes and the test body reads afterwards (the place to keep what an `#expect` inside a callback would have checked) |
| `IntegrationEnvironment` | `hasSwiftCompiler` for `.enabled(if:)` |

Helpers that already work from both frameworks and stay as they are: the contract suites (`FileSystemContract`, `ClockContract`,
`HTTPTransportContract`, `GroupMembershipContract` throw a `ContractFailure`, so a test calls them inside
`#expect(throws: Never.self) { try Contract.verify(...) }`), `PolicyWireTestSupport` (fixed values), and the fakes in
`PortsTestSupport`. A `GoldenFile` copy in a package that is not converted yet stays XCTest until its package is converted;
then it is deleted in favour of the shared one. `TestDirectoryCleanup` (`atexit`) is framework neutral and is deleted with
the last test that tracks a folder.

## What `check.py` counts

`swift test` prints XCTest totals (`Test Suite 'All tests' ... Executed N tests, with F failures`, one per test bundle)
and Swift Testing totals (`Test run with N tests in M suites passed|failed ... with K issues`, one per test bundle)
separately. `check.py` reads both and adds them: a package fails on a non-zero exit status, on any XCTest failure, on a failed
Swift Testing run or any issue, or when it finds no total of either framework. The table shows `N tests (X XCTest, Y Swift
Testing)`. A parameterised test counts once in Swift Testing's total, however many cases it has.

## The loss guard

`python3 deployment/test-census.py` reports, per package, the tests and the assertion calls of both frameworks:

| Column | Meaning |
|---|---|
| `xctest`, `testing` | test methods, and `@Test` functions |
| `cases` | tests plus the extra rows of every parameterised table |
| `asserts` | assertion calls in the source (`XCTAssert*`, `XCTFail`, `XCTUnwrap`, `#expect`, `#require`, `Issue.record`, `withKnownIssue`); `#expect(throws: someError)` counts twice, like the throws and equality pair it replaces |
| `checks` | `asserts` weighted by the cases of the test they sit in |

`docs/standards/test-census-before-wave-7.txt` holds the numbers before any conversion, per package, file and test. After
converting a package: `python3 deployment/test-census.py --only <pkg> --compare docs/standards/test-census-before-wave-7.txt`
must not report `DROPPED` (fewer `cases` or `checks`). `--by-test` lists every test with its cases and assertions, so a
difference can be traced to one test. A lower `asserts` is expected only where a table became a parameterised test, a do/catch
pair became `#expect(throws:)`, or a pair of assertions became one; write each such difference in the commit message.
The count is static: a `for` loop is one assertion however many rows it has, and a table the tool cannot read counts one case.

## Pitfalls found while converting

- **An optional integer compared with arithmetic literals is false.** `#expect(optionalInt64 == 86_400 * 365)` evaluates to
  `false` when the values are equal, because the right side becomes an `Int`. Write `Int64(86_400 * 365)`, or unwrap first.
  A `!=` written the same way would pass wrongly.
- **XCTest re-exported Foundation.** A file that drops `import XCTest` needs `import Foundation`.
- **`Bundle(for: SomeTests.self)`** needs a class: use a `private final class BundleAnchor {}`.
- **Failures in a callback** are not tied to the test: keep the assertion in the test body.
- **A static count of assertions** can drop when a table is parameterised; the census `checks` column is the one to compare.
- **Suites run in parallel**: an `XCTest` class that mutated a `static var` or the process `umask` was safe only because XCTest was
  serial. Look for them first.

## Converting a package

1. `python3 deployment/test-census.py --only <pkg> --by-test` before touching anything (the before file already has it).
2. Add `SharedTestSupport` to the test targets. Make one file and suite per production type (rules 1 and 2), then move
   the tests in. Renames and moves come first, in their own step if the package is large.
3. Convert assertions (table above), tables to `arguments:`, sleeps to `ManualClock`, expectations to `Occurrence`.
4. Tag and rename the integration suites (rule 7). Check `swift test --skip IntegrationTests` is green and `--filter IntegrationTests` runs them.
5. Delete the package's XCTest `GoldenFile`, base test cases and temporary-folder helpers.
6. Census `--compare`, `swift format lint --strict`, lines of at most 160 characters, size-review rows for the moved files, then `check.py`.
7. Before reporting, map every original test to its successor by name (`git show HEAD:<path>`). The census can hide a dropped test
   when new table cases raise the totals.
