#!/usr/bin/env python3
# File: check.py
# --------------
# Layer: Tests
# Description: The one review gate every change must pass (TST-ARCH-03): line length, formatter, identities,
#              size report and the tests of every Swift package.
#
# Authors: Bahey Shalash
# Version: 0.1
# Date: 28/10/2026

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
4. size-report  `python3 deployment/size-report.py`. It fails when a file, type or function over a threshold
                has no review row in docs/standards/size-review.md (FR-11).
5. tests        `swift test --package-path <pkg> --scratch-path <scratch>/<pkg>` for every package with a
                Package.swift, in a fixed order. The test count is the sum of each XCTest bundle's "All tests"
                total, or the "Test run with N tests" (Swift Testing) number if larger; a failing exit code or a
                reported failure fails the package. The full log of each package goes to <scratch>/<pkg>.log.

The repository sits in an iCloud-synced folder, where building in place breaks code signing, so the tests
need a scratch folder outside it: --scratch <dir> or the OPENCONNECTION_SCRATCH environment variable. Without
one the tests are refused. A scratch folder inside the repository, or the home folder itself or directly in
it, is refused too.

Usage:
    python3 deployment/check.py --scratch <dir>               all five checks
    python3 deployment/check.py --skip-tests                  the first four only, no scratch needed
    python3 deployment/check.py --only identity,geo --scratch <dir>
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

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAX_LINE = 160
MAX_LISTED = 20
IDENTITIES_FILE = "deployment/identities.json"
# A name in the `local.openconnection` namespace; a trailing dot (a sentence end or the module prefix) is kept in the match.
IDENTITY_NAME = re.compile(r"local\.openconnection(?:\.[A-Za-z0-9_-]+)*\.?")
IDENTITY_KEY_CALL = re.compile(r"^[^#\n]*\bidentity ([A-Za-z.]+)", re.M)
IDENTITY_SCRIPTS = ["deployment/install-local.sh", "deployment/uninstall-local.sh"]
TEAM_PREFIX = "$(TeamIdentifierPrefix)"
# Fixed test order: foundations first, then the packages that build on them.
PACKAGES = ["ports", "clone", "wire", "service", "daemon", "platform", "platform-es", "resolver", "identity", "monitor", "geo",
            "subscriptions", "updater", "cli", "app", "deployment"]
FORMAT_BATCH = 100

EXECUTED = re.compile(r"Executed (\d+) tests?, with (\d+) failures?")
ALL_TESTS = re.compile(r"Test Suite 'All tests' (?:passed|failed) at [^\n]*\n\s*Executed (\d+) tests?, with (\d+) failures?")
SWIFT_TESTING = re.compile(r"Test run with (\d+) tests?")
SWIFT_TESTING_FAILED = re.compile(r"Test run with \d+ tests? .*failed|with (\d+) issues?")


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
    status, output = run(["git", "ls-files", "-z", "--", "*.swift"])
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
    status, output = run(["git", "ls-files", "-z"])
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
    # Each XCTest bundle ends with its own "All tests" total, so a package with several test targets sums them.
    bundles = ALL_TESTS.findall(output)
    count = sum(int(executed) for executed, _ in bundles)
    failures = sum(int(failed) for _, failed in bundles)
    if not bundles:
        for match in EXECUTED.finditer(output):
            count = max(count, int(match.group(1)))
            failures = max(failures, int(match.group(2)))
    for match in SWIFT_TESTING.finditer(output):
        count = max(count, int(match.group(1)))
    if re.search(r"Test run with \d+ tests? .*failed", output) or re.search(r"✘ Test run", output):
        failures = max(failures, 1)
    return count, failures


def check_tests(selected, scratch):
    results, failed_packages = [], []
    total = 0
    os.makedirs(scratch, exist_ok=True)
    for name in selected:
        say(f"    {name}: swift test ...")
        started = time.time()
        status, output = run(["swift", "test", "--package-path", os.path.join(ROOT, name), "--scratch-path", os.path.join(scratch, name)])
        with open(os.path.join(scratch, name + ".log"), "w", encoding="utf-8") as log:
            log.write(output)
        count, failures = parse_tests(output)
        total += count
        ok = status == 0 and failures == 0
        seconds = time.time() - started
        say(f"    {name}: {'ok' if ok else 'FAILED'}, {count} tests, {failures} failures, {seconds:.0f}s")
        if not ok:
            failed_packages.append(name)
            for line in [l for l in output.splitlines() if "error:" in l or "failed" in l][:5]:
                say("      " + line.replace(ROOT + os.sep, ""))
            say(f"      full log: {os.path.join(scratch, name + '.log')}")
        results.append((name, ok, count, failures))
    detail = f"{len(selected)} packages, {total} tests"
    if failed_packages:
        detail += ", failed: " + ", ".join(failed_packages)
    return not failed_packages, detail


def main():
    parser = argparse.ArgumentParser(description="The review gate: line length, formatter, identities, size report, tests.")
    parser.add_argument("--skip-tests", action="store_true", help="skip the test step (no scratch folder needed)")
    parser.add_argument("--only", metavar="PKG,...", help="run the test step only for these packages")
    parser.add_argument("--scratch", metavar="DIR", help="scratch root for swift test build folders (or OPENCONNECTION_SCRATCH)")
    parser.add_argument("--quiet", action="store_true", help="print only the summary table")
    args = parser.parse_args()
    Quiet.enabled = args.quiet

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
             ("size-report", check_size_report)]
    if args.skip_tests:
        summary_skip = ("tests", "skipped", "--skip-tests")
    else:
        steps.append(("tests", lambda: check_tests(selected, scratch)))
        summary_skip = None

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
