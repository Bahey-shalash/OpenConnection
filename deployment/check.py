#!/usr/bin/env python3
# File: check.py
# --------------
# Layer: Tests
# Description: The one review gate every change must pass (TST-ARCH-03) and the review checklist of the rule register: line length,
#              formatter, identities, Xcode project, size report, dead code, XCTest ban, integration tags, wall clock, layering, string catalogue,
#              glossary, the checklist itself and the tests of every Swift package.
#
# Authors: Bahey Shalash
# Version: 0.3
# Date: 02/11/2026

"""The one review gate every change must pass (TST-ARCH-03).

Checks, run in this order (standard library only):

1. line-length  Every git-tracked .swift file has lines of at most 160 characters (the width in .swift-format).
                Offenders are listed as file:line:length, at most 20 shown.
2. formatter    `swift format lint --strict` with the repository's .swift-format over the git-tracked Swift
                files. Any warning fails.
3. identities   Every `local.openconnection...` name in the git-tracked files (Swift, scripts, plists, JSON, the generated
                project), except tests, documents and this folder's identities.json itself, must be a value of
                deployment/identities.json (CC-DEP-02): a bundle identifier, Mach service, launchd name, Keychain
                service, extension bundle name, module identifier or one of its listed queue labels. A mistyped or
                stale copy is listed as file:line:name. The installer scripts' `identity <key>` calls must name keys
                that exist in the file.
4. project      The committed Xcode project lists every Swift file the products are built from. build.py generates the project again before
                it builds, so a file missing here only shows when someone opens the project in Xcode. Test support and the endpoint
                security extension, which the committed project leaves out, are not expected.
5. size-report  `python3 deployment/size-report.py`. It fails when a file, type or function over a threshold
                has no review row in docs/standards/size-review.md (FR-11).
6. dead-code   `python3 deployment/dead-code.py` (FR-47). It reads the tracked sources, takes a few seconds and builds nothing. It
                fails on any production declaration that nothing uses, or that only tests use, which is not listed with a
                reason in deployment/dead-code-allow.txt, and on any allowlist line that matches nothing.
7. xctest       No git-tracked Swift file imports XCTest. Every package is on Swift Testing (docs/standards/testing.md), so
                a new `import XCTest` is a regression. Offenders are listed as file:line.
8. integration-tags
                Every Swift Testing file under a Tests folder that uses the `.integration` tag is named
                `...IntegrationTests.swift`, and every file named so uses the tag. That name is what
                `swift test --skip IntegrationTests` (unit suites alone) and `--filter IntegrationTests` select on, so
                a tag without the name, or the name without the tag, would put a test in the wrong run. See
                docs/standards/testing.md.
9. wall-clock   Production Swift has no `Date()`, `Date.now`, `Thread.sleep`, `Task.sleep` or `usleep` outside ports/Sources/Clocks
                (FR-33, FR-39). Offenders are listed as file:line. See deployment/source_rules.py for what it does not see.
10. layering     Platform frameworks and process-level modules are imported only where the layering allows: the pure packages import no
                platform framework, UI frameworks only the app, extension frameworks only the packages that host or install them,
                `PolicyService` only the daemon, `OpenConnectionKit` only the app target, `DNSProxyCore` no NetworkExtension
                (FR-10, FR-32, FR-34).
11. catalogue   Every entry of app/Resources/Localizable.xcstrings is translated into every declared language, plural variants
                included, and none is new, stale or in need of review (FR-46).
12. glossary    Every package folder and every product of a Package.swift has a row in docs/standards/glossary.md (FR-42).
13. checklist   deployment/review-checklist.json has an entry for every rule FR-01 to FR-49 of docs/standards/rule-status.md, every
                step it names exists, every step backs a rule, and the register agrees with itself: its counts line matches Table 2 and
                no rule is Supported or N/A against its Table 1 row. `--checklist` prints the table.
14. tests        `swift test --package-path <pkg> --scratch-path <scratch>/<pkg>` for every package with a
                Package.swift, in a fixed order. `swift test` prints XCTest and Swift Testing totals separately (one
                XCTest "All tests" line and one Swift Testing "Test run" line per test bundle), and both are read:
                the count is the XCTest total plus the Swift Testing total, and a package fails when its exit code is
                not 0, when XCTest reports a failure, when Swift Testing reports a failed run or an issue, or when
                no total of either framework could be read. The full log of each package goes to <scratch>/<pkg>.log.
                Integration suites run by default, where the machine allows them; `--unit-only` runs the unit suites alone
                and `--integration-only` the integration suites alone.

The repository sits in an iCloud-synced folder, where building in place breaks code signing, so the tests
need a scratch folder outside it: --scratch <dir> or the OPENCONNECTION_SCRATCH environment variable. Without
one the tests are refused. A scratch folder inside the repository, or the home folder itself or directly in
it, is refused too.

Usage:
    python3 deployment/check.py --scratch <dir>               all thirteen checks
    python3 deployment/check.py --skip-tests                  the first twelve only, no scratch needed
    python3 deployment/check.py --checklist                   the review checklist: every rule, how it is covered; fails if one has
                                                              no entry (nothing else runs, no scratch needed)
    python3 deployment/check.py --unit-only --scratch <dir>   the tests without the integration suites
    python3 deployment/check.py --integration-only --scratch <dir>
                                                              only the integration suites
    python3 deployment/check.py --only process-identity,geo-lookup --scratch <dir>
                                                              the tests of those packages (other checks still run)
    python3 deployment/check.py --quiet --scratch <dir>       only the summary table

Exit status is 0 only when every check passes.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import review_checklist  # noqa: E402
import source_rules  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAX_LINE = 160
MAX_LISTED = 20
IDENTITIES_FILE = "deployment/identities.json"
PROJECT_FILE = "deployment/OpenConnection.xcodeproj/project.pbxproj"
PROJECT_COMMAND = "python3 deployment/generate.py --team <team> --signing development --no-endpoint-security"
PROJECT_EXCEPTIONS = re.compile(r"(^|/)Package\.swift$|(^|/)Tests/|TestSupport/|^endpoint-security/|EndpointSecurityMain\.swift$")
XCTEST_IMPORT = re.compile(r"^\s*(?:@\w+\s+)*import\s+XCTest\b", re.M)
# A name in the `local.openconnection` namespace; a trailing dot (a sentence end or the module prefix) is kept in the match.
IDENTITY_NAME = re.compile(r"local\.openconnection(?:\.[A-Za-z0-9_-]+)*\.?")
IDENTITY_KEY_CALL = re.compile(r"^[^#\n]*\bidentity ([A-Za-z.]+)", re.M)
IDENTITY_SCRIPTS = ["deployment/uninstall-local.sh"]
TEAM_PREFIX = "$(TeamIdentifierPrefix)"
# Fixed test order: foundations first, then the packages that build on them.
PACKAGES = ["ports", "policy-core", "policy-wire", "policy-service", "daemon-host", "filter-platform", "endpoint-security", "dns-resolver",
            "process-identity", "traffic-stats", "geo-lookup", "subscription-updater", "app-updater", "cli", "app", "deployment"]
# The steps in the order they run. deployment/review-checklist.json names them, and the checklist step fails on a name that is not here.
STEP_NAMES = ["line-length", "formatter", "identities", "project", "size-report", "dead-code", "xctest", "integration-tags", "wall-clock", "layering",
              "catalogue", "glossary", "checklist", "tests"]
FORMAT_BATCH = 100

# swift test prints each framework's totals on its own: XCTest as "Test Suite 'All tests' ... Executed N tests, with F failures",
# Swift Testing as "Test run with N tests in M suites passed|failed after T seconds[ with K issues]" (one line per test bundle).
EXECUTED = re.compile(r"Executed (\d+) tests?, with (\d+) failures?")
ALL_TESTS = re.compile(r"Test Suite 'All tests' (?:passed|failed) at [^\n]*\n\s*Executed (\d+) tests?, with (\d+) failures?")
SWIFT_TESTING_RUN = re.compile(r"Test run with (\d+) tests? in (\d+) suites? (passed|failed) after [\d.]+ seconds?(?: with (\d+) issues?)?")
SWIFT_TESTING_FAILED_MARK = re.compile(r"^✘ Test run with", re.M)
INTEGRATION_SUFFIX = "IntegrationTests"
INTEGRATION_TAG = re.compile(r"\.tags\([^)]*\.integration\b")
SWIFT_TESTING_FILE = re.compile(r"^\s*(?:@Test\b|@Suite\b)", re.M)


class Quiet:
    enabled = False


def say(text=""):
    if not Quiet.enabled:
        print(text, flush=True)


def run(command, cwd=ROOT):
    """Runs a command and returns (exit status, combined output)."""
    try:
        done = subprocess.run(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    except OSError as error:
        return 127, f"cannot run {command[0]}: {error}"
    return done.returncode, done.stdout


def tracked_swift_files():
    status, output = run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.swift"])
    if status != 0:
        raise RuntimeError("git ls-files failed: " + output.strip())
    return sorted(path for path in output.split("\0") if path and os.path.isfile(os.path.join(ROOT, path)))


def check_line_length(files):
    offenders = []
    for path in files:
        with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as handle:
            for number, line in enumerate(handle, 1):
                length = len(line.rstrip("\n").rstrip("\r"))
                if length > MAX_LINE:
                    offenders.append((path, number, length))
    for path, number, length in offenders[:MAX_LISTED]:
        say(f"    {path}:{number}:{length}")
    if len(offenders) > MAX_LISTED:
        say(f"    ... and {len(offenders) - MAX_LISTED} more")
    if offenders:
        return False, f"{len(offenders)} lines over {MAX_LINE} in {len({o[0] for o in offenders})} files"
    return True, f"{len(files)} files, none over {MAX_LINE}"


def check_formatter(files):
    configuration = os.path.join(ROOT, ".swift-format")
    problems = []
    for start in range(0, len(files), FORMAT_BATCH):
        batch = files[start:start + FORMAT_BATCH]
        command = ["swift", "format", "lint", "--strict", "--parallel", "--configuration", configuration] + batch
        status, output = run(command)
        lines = [line for line in output.splitlines() if re.search(r": (warning|error):", line)]
        problems.extend(lines)
        if status != 0 and not lines:
            problems.append(output.strip().splitlines()[-1] if output.strip() else f"swift format exited {status}")
    for line in problems[:MAX_LISTED]:
        say("    " + line.replace(ROOT + os.sep, ""))
    if len(problems) > MAX_LISTED:
        say(f"    ... and {len(problems) - MAX_LISTED} more")
    if problems:
        return False, f"{len(problems)} findings"
    return True, f"{len(files)} files clean"


def tracked_files():
    status, output = run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"])
    if status != 0:
        raise RuntimeError("git ls-files failed: " + output.strip())
    return sorted(path for path in output.split("\0") if path and os.path.isfile(os.path.join(ROOT, path)))


def strings_in(value):
    """Every string in a parsed JSON value, keys excluded."""
    if isinstance(value, str):
        return [value]
    if isinstance(value, dict):
        return [text for item in value.values() for text in strings_in(item)]
    if isinstance(value, list):
        return [text for item in value for text in strings_in(item)]
    return []


def known_identity_names(identities):
    """The names a tracked file may spell: the JSON's own values (without the team prefix of the App Group and the filter's
    Mach service), and the two extension bundles' `<identifier>.systemextension` folder names."""
    names = {text.replace(TEAM_PREFIX, "") for text in strings_in(identities) if text.startswith(("local.", TEAM_PREFIX + "local."))}
    for key in ("filter", "endpointSecurity"):
        names.add(identities["bundleIdentifiers"][key] + ".systemextension")
    return names


def is_identity_scanned(path):
    """Production sources only: tests use made-up identifiers on purpose, and documents describe the history."""
    parts = path.split("/")
    if "Tests" in parts or parts[0] == "docs" or path.endswith(".md") or path == IDENTITIES_FILE:
        return False
    return os.path.splitext(path)[1] != ".enc"


def check_identities():
    """Every `local.openconnection` name in a tracked production file is a value of deployment/identities.json."""
    with open(os.path.join(ROOT, IDENTITIES_FILE), encoding="utf-8") as handle:
        identities = json.load(handle)
    known = known_identity_names(identities)
    module_prefix = identities["bundleIdentifiers"]["modulePrefix"]
    problems, scanned, names = [], 0, 0
    for path in tracked_files():
        if not is_identity_scanned(path):
            continue
        with open(os.path.join(ROOT, path), encoding="utf-8") as handle:
            try:
                lines = handle.read().splitlines()
            except UnicodeDecodeError:
                continue
        scanned += 1
        for number, line in enumerate(lines, 1):
            for match in IDENTITY_NAME.finditer(line):
                name = match.group(0)
                names += 1
                if name in known or name.rstrip(".") in known or name.startswith(module_prefix):
                    continue
                problems.append(f"{path}:{number}: {name}")
    for script in IDENTITY_SCRIPTS:
        with open(os.path.join(ROOT, script), encoding="utf-8") as handle:
            for key in IDENTITY_KEY_CALL.findall(handle.read()):
                node = identities
                for part in key.split("."):
                    node = node.get(part) if isinstance(node, dict) else None
                if not isinstance(node, str):
                    problems.append(f"{script}: identity {key} is not a value in {IDENTITIES_FILE}")
    for problem in problems[:MAX_LISTED]:
        say("    " + problem)
    if len(problems) > MAX_LISTED:
        say(f"    ... and {len(problems) - MAX_LISTED} more")
    if problems:
        return False, f"{len(problems)} names that {IDENTITIES_FILE} does not list"
    return True, f"{names} names in {scanned} files, all listed in {IDENTITIES_FILE}"


def check_size_report():
    status, output = run([sys.executable, os.path.join(ROOT, "deployment", "size-report.py")])
    lines = [line for line in output.strip().splitlines() if line.strip()]
    if status != 0:
        for line in lines[-MAX_LISTED:]:
            say("    " + line)
    detail = lines[-1].strip() if lines else "no output"
    return status == 0, detail if status != 0 else (detail or "no unreviewed items")


def check_dead_code():
    """Production declarations that nothing uses, or that only tests use, are listed in deployment/dead-code-allow.txt with a reason."""
    status, output = run([sys.executable, os.path.join(ROOT, "deployment", "dead-code.py")])
    lines = [line for line in output.strip().splitlines() if line.strip()]
    if status != 0:
        for line in lines[-MAX_LISTED - 2:]:
            say("    " + line)
    detail = lines[-1].strip() if lines else "no output"
    return status == 0, detail


def check_project(files):
    """Every Swift file of the products is in the committed Xcode project."""
    with open(os.path.join(ROOT, PROJECT_FILE), encoding="utf-8") as handle:
        listed = set(re.findall(r"/\* (\S+\.swift) \*/", handle.read()))
    built = [path for path in files if not PROJECT_EXCEPTIONS.search(path)]
    missing = [path for path in built if os.path.basename(path) not in listed]
    for path in missing[:MAX_LISTED]:
        say("    " + path)
    if missing:
        return False, f"{len(missing)} files are not in the Xcode project; run {PROJECT_COMMAND}"
    return True, f"all {len(built)} product files are in the Xcode project"


def check_xctest(files):
    """No tracked Swift file imports XCTest: every package is on Swift Testing."""
    offenders = []
    for path in files:
        with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        for match in XCTEST_IMPORT.finditer(text):
            offenders.append(f"{path}:{text.count(chr(10), 0, match.start()) + 1}")
    for offender in offenders[:MAX_LISTED]:
        say("    " + offender)
    if offenders:
        return False, f"{len(offenders)} files import XCTest"
    return True, f"none of {len(files)} Swift files imports XCTest"


def check_integration_tags(files):
    """The `.integration` tag and the `...IntegrationTests` file name go together, so `--skip/--filter IntegrationTests` match the tag."""
    problems, suites = [], 0
    for path in files:
        parts = path.split("/")
        if "Tests" not in parts:
            continue
        with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        if not SWIFT_TESTING_FILE.search(text):
            continue
        tagged = INTEGRATION_TAG.search(text) is not None
        named = os.path.basename(path)[:-len(".swift")].endswith(INTEGRATION_SUFFIX)
        suites += named
        if tagged and not named:
            problems.append(f"{path}: uses .integration but is not named ...{INTEGRATION_SUFFIX}.swift")
        if named and not tagged:
            problems.append(f"{path}: is named ...{INTEGRATION_SUFFIX} but has no .tags(.integration)")
    for problem in problems[:MAX_LISTED]:
        say("    " + problem)
    if problems:
        return False, f"{len(problems)} files where the tag and the name disagree"
    return True, f"{suites} integration suite files, tag and name agree"


def report(ok, detail, problems):
    """Lists the problems of a source-rules step like the other steps do and returns (ok, detail)."""
    for problem in problems[:MAX_LISTED]:
        say("    " + problem)
    if len(problems) > MAX_LISTED:
        say(f"    ... and {len(problems) - MAX_LISTED} more")
    return ok, detail


def check_wall_clock(files):
    """No production code reads the wall clock or sleeps outside the live clock (FR-33, FR-39)."""
    return report(*source_rules.check_wall_clock(files))


def check_layering(files):
    """Platform frameworks and process-level modules are imported only where the layering allows (FR-10, FR-32, FR-34)."""
    return report(*source_rules.check_layering(files))


def check_catalogue():
    """The string catalogue is translated into every language it declares (FR-46)."""
    return report(*source_rules.check_catalogue())


def check_glossary(files):
    """Every package and product is in the glossary (FR-42)."""
    return report(*source_rules.check_glossary(files))


def check_checklist():
    """The review checklist covers every rule of the register, names real steps, and the register agrees with itself."""
    return report(*review_checklist.run(STEP_NAMES, show=False))


def scratch_problem(scratch):
    """Why the scratch folder is not acceptable, or None."""
    real = os.path.realpath(os.path.expanduser(scratch))
    home = os.path.realpath(os.path.expanduser("~"))
    repo = os.path.realpath(ROOT)
    if real == repo or real.startswith(repo + os.sep):
        return f"scratch folder {real} is inside the repository"
    if real == home or os.path.dirname(real) == home:
        return f"scratch folder {real} is the home folder or directly in it"
    return None


def parse_tests(output):
    """Reads both frameworks' totals from the output of one `swift test`.

    Returns (xctest tests, xctest failures, swift testing tests, swift testing issues, failed, saw a total). A failed Swift
    Testing run counts as a failure even when no issue number was printed."""
    bundles = ALL_TESTS.findall(output)
    xctest, xctest_failures = sum(int(n) for n, _ in bundles), sum(int(f) for _, f in bundles)
    if not bundles:  # an older toolchain without the "All tests" line: the last "Executed" line is the total
        executed = EXECUTED.findall(output)
        if executed:
            xctest, xctest_failures = int(executed[-1][0]), int(executed[-1][1])
    runs = SWIFT_TESTING_RUN.findall(output)
    testing = sum(int(tests) for tests, _, _, _ in runs)
    issues = sum(int(count) for _, _, _, count in runs if count)
    failed = any(result == "failed" for _, _, result, _ in runs) or SWIFT_TESTING_FAILED_MARK.search(output) is not None
    return xctest, xctest_failures, testing, issues, failed, bool(bundles or runs)


def check_tests(selected, scratch, mode="all"):
    failed_packages = []
    total = xctest_total = testing_total = 0
    extra = {"unit": ["--skip", INTEGRATION_SUFFIX], "integration": ["--filter", INTEGRATION_SUFFIX]}.get(mode, [])
    os.makedirs(scratch, exist_ok=True)
    # Without a limit the app's 1,500 tests all start at once and take turns on one main thread: on a busy Mac the last ones wait out
    # their time limits, and a test that goes on after that can wait for ever.
    os.environ.setdefault("SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH", "12")
    for name in selected:
        say(f"    {name}: swift test ...")
        started = time.time()
        status, output = run(["swift", "test", "--package-path", os.path.join(ROOT, name), "--scratch-path", os.path.join(scratch, name)] + extra)
        with open(os.path.join(scratch, name + ".log"), "w", encoding="utf-8") as log:
            log.write(output)
        xctest, xctest_failures, testing, issues, testing_failed, saw_total = parse_tests(output)
        xctest_total += xctest
        testing_total += testing
        total += xctest + testing
        reasons = []
        if status != 0:
            reasons.append(f"exit status {status}")
        if xctest_failures:
            reasons.append(f"{xctest_failures} XCTest failures")
        if testing_failed or issues:
            reasons.append(f"Swift Testing run failed ({issues} issues)")
        if not saw_total and mode != "integration":
            reasons.append("no XCTest or Swift Testing total in the output")
        seconds = time.time() - started
        say(f"    {name}: {'ok' if not reasons else 'FAILED'}, {xctest + testing} tests ({xctest} XCTest, {testing} Swift Testing), "
            f"{xctest_failures + issues} failures, {seconds:.0f}s")
        if reasons:
            failed_packages.append(name)
            say("      " + "; ".join(reasons))
            for line in [l for l in output.splitlines() if "error:" in l or "failed" in l or "recorded an issue" in l][:5]:
                say("      " + line.replace(ROOT + os.sep, ""))
            say(f"      full log: {os.path.join(scratch, name + '.log')}")
    detail = f"{len(selected)} packages, {total} tests ({xctest_total} XCTest, {testing_total} Swift Testing)"
    if mode != "all":
        detail += f", {mode} suites only"
    if failed_packages:
        detail += ", failed: " + ", ".join(failed_packages)
    return not failed_packages, detail


def main():
    parser = argparse.ArgumentParser(
        description="The review gate: line length, formatter, identities, Xcode project, size report, dead code, XCTest ban, integration tags, wall clock, "
                    "layering, catalogue, glossary, checklist, tests.")
    parser.add_argument("--checklist", action="store_true",
                        help="print every rule FR-01 to FR-49 with how it is covered, and fail if one has no entry; runs nothing else")
    parser.add_argument("--skip-tests", action="store_true", help="skip the test step (no scratch folder needed)")
    parser.add_argument("--only", metavar="PKG,...", help="run the test step only for these packages")
    parser.add_argument("--scratch", metavar="DIR", help="scratch root for swift test build folders (or OPENCONNECTION_SCRATCH)")
    parser.add_argument("--quiet", action="store_true", help="print only the summary table")
    kinds = parser.add_mutually_exclusive_group()
    kinds.add_argument("--unit-only", action="store_true", help="skip the suites named ...IntegrationTests (real Security, XPC, kernel, disk)")
    kinds.add_argument("--integration-only", action="store_true", help="run only the suites named ...IntegrationTests")
    args = parser.parse_args()
    Quiet.enabled = args.quiet
    if args.checklist:
        ok, detail, problems = review_checklist.run(STEP_NAMES)
        for problem in problems:
            print("PROBLEM " + problem)
        print(f"check.py --checklist: {detail}" if ok else f"check.py --checklist: FAILED, {detail}")
        return 0 if ok else 1

    available = [name for name in PACKAGES if os.path.isfile(os.path.join(ROOT, name, "Package.swift"))]
    extra = sorted(d for d in os.listdir(ROOT) if d not in PACKAGES and os.path.isfile(os.path.join(ROOT, d, "Package.swift")))
    available += extra
    selected = available
    if args.only:
        wanted = [name.strip() for name in args.only.split(",") if name.strip()]
        unknown = [name for name in wanted if name not in available]
        if unknown:
            parser.error("unknown package(s): " + ", ".join(unknown) + " (known: " + ", ".join(available) + ")")
        selected = [name for name in available if name in wanted]

    scratch = None
    if not args.skip_tests:
        scratch = args.scratch or os.environ.get("OPENCONNECTION_SCRATCH")
        if not scratch:
            parser.error("the tests need a scratch folder outside the repository: pass --scratch <dir> or set OPENCONNECTION_SCRATCH "
                         "(or use --skip-tests)")
        problem = scratch_problem(scratch)
        if problem:
            parser.error(problem)
        scratch = os.path.realpath(os.path.expanduser(scratch))

    files = tracked_swift_files()
    summary = []
    steps = [("line-length", lambda: check_line_length(files)),
             ("formatter", lambda: check_formatter(files)),
             ("identities", check_identities),
             ("project", lambda: check_project(files)),
             ("size-report", check_size_report),
             ("dead-code", check_dead_code),
             ("xctest", lambda: check_xctest(files)),
             ("integration-tags", lambda: check_integration_tags(files)),
             ("wall-clock", lambda: check_wall_clock(files)),
             ("layering", lambda: check_layering(files)),
             ("catalogue", check_catalogue),
             ("glossary", lambda: check_glossary(files)),
             ("checklist", check_checklist)]
    if args.skip_tests:
        summary_skip = ("tests", "skipped", "--skip-tests")
    else:
        mode = "unit" if args.unit_only else "integration" if args.integration_only else "all"
        steps.append(("tests", lambda: check_tests(selected, scratch, mode)))
        summary_skip = None
    names = [name for name, _ in steps] + (["tests"] if args.skip_tests else [])
    if names != STEP_NAMES:  # the list the checklist is checked against must be the list that runs
        raise RuntimeError(f"STEP_NAMES {STEP_NAMES} does not match the steps {names}")

    for index, (name, step) in enumerate(steps, 1):
        say(f"[{index}/{len(steps)}] {name}")
        try:
            ok, detail = step()
        except Exception as error:  # a broken check is a failed check, not a crash without a table
            ok, detail = False, f"error: {error}"
        summary.append((name, "pass" if ok else "FAIL", detail))
        say(f"    -> {'pass' if ok else 'FAIL'}: {detail}")
    if summary_skip:
        summary.append(summary_skip)

    width = max(len(row[0]) for row in summary)
    print()
    print(f"{'check'.ljust(width)}  result   detail")
    for name, result, detail in summary:
        print(f"{name.ljust(width)}  {result.ljust(7)}  {detail}")
    failed = [row for row in summary if row[1] == "FAIL"]
    print()
    print("check.py: " + ("all checks passed" if not failed else f"{len(failed)} of {len(summary)} checks failed"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
