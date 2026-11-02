#!/usr/bin/env python3
# File: test-census.py
# --------------------
# Layer: Tests
# Description: Counts the tests and the assertion calls of every Swift package, for XCTest and Swift Testing alike,
#              so a conversion between the two can prove that no test and no check was dropped (TST-ARCH-01).
#              Fails while any file still imports XCTest.
#
# Authors: Bahey Shalash
# Version: 0.2
# Date: 02/11/2026

"""Per-package census of tests and assertion calls (standard library only).

What is read: every .swift file under <package>/Tests/ and under <package>/Sources/*TestSupport*/ (the test-support
targets, except the shared SharedTestSupport), with comments and string contents blanked out so that text inside them is never counted.

What is counted, per package:

  xctest    `func test...()` methods of files that import XCTest
  testing   functions marked `@Test`
  cases     xctest + the cases of each `@Test`. A parameterised `@Test(arguments:)` counts one case per element of its
            table when the table is a literal (`[...]`, a range, `zip` of literals, or a `let` constant holding a literal
            in the same file); a table the tool cannot read counts one case and is listed under "unreadable tables"
  asserts   assertion call sites, one per call in the source: XCTAssert*, XCTFail, XCTUnwrap, XCTExpectFailure,
            #expect, #require, Issue.record, withKnownIssue. `#expect(throws: someError)` counts twice (it checks that the
            call throws and which error, like the XCTAssertThrowsError and XCTAssertEqual pair it replaces)
  checks    asserts weighted by the cases of the test they sit in: a call inside a `@Test` with 5 cases is 5 checks.
            Calls outside any test function (helpers) count once. This is the number to compare across a conversion:
            folding five XCTest methods into one parameterised test lowers `asserts` but keeps `checks`

No file imports XCTest any more, so the `xctest` column is 0 everywhere and stays only to read the saved table from before the
conversion (docs/standards/test-census-before-wave-7.txt). The census exits 1 when any file imports XCTest, listing the files.

Usage:
    python3 deployment/test-census.py                         the table for every package
    python3 deployment/test-census.py --only ports,geo-lookup     some packages
    python3 deployment/test-census.py --by-file               also one line per file
    python3 deployment/test-census.py --by-test               also one line per test function (cases and assertion calls)
    python3 deployment/test-census.py --compare FILE          compare with a saved table; exit 1 when a package has fewer
                                                              cases or fewer checks than in FILE (packages missing from
                                                              either side are ignored)
    python3 deployment/test-census.py --save FILE             write the table to FILE

Reading is static: a loop over a table inside one test function is one assert and one check, however many rows it has.
The numbers are a floor for "nothing was removed", not a coverage measure.
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The helper target shared by every package (golden files, scratch folders, awaited occurrences) is not part of any package's census.
SHARED_SUPPORT = "SharedTestSupport"
SKIPPED_FOLDERS = {".build", "build", ".swiftpm", "Golden", "__pycache__"}
ASSERTION = re.compile(
    r"\bXCTAssert\w*\s*\(|\bXCTFail\s*\(|\bXCTUnwrap\s*\(|\bXCTExpectFailure\b|#expect\s*\(|#require\s*\(|\bIssue\.record\s*\(|\bwithKnownIssue\b")
VALUE_THROWS = re.compile(r"#expect\s*\(\s*throws:")
TEST_ATTRIBUTE = re.compile(r"@Test\b")
FUNCTION = re.compile(r"\bfunc\s+([A-Za-z_]\w*)")
MODIFIER_OR_ATTRIBUTE = re.compile(r"\s*(?:@\w+(?:\.\w+)*|nonisolated(?:\([^)]*\))?|static|private|fileprivate|public|internal|final|override)\b")
TRAIT_START = re.compile(r"\.(?:tags|disabled|enabled|serialized|timeLimit|bug|comment|\w+)\b")
HEADER = ("package", "xctest", "testing", "cases", "asserts", "checks")


def blank(source):
    """The source with every comment and the inside of every string literal replaced by spaces (same length, same lines)."""
    out = list(source)
    length = len(source)

    def erase(start, end):
        for index in range(start, min(end, length)):
            if out[index] != "\n":
                out[index] = " "

    def scan_string(start):
        """`start` is at the first quote or the first `#` of a string literal; returns the index after its end."""
        hashes = 0
        index = start
        while index < length and source[index] == "#":
            hashes += 1
            index += 1
        multiline = re.match(r'"""[ \t]*\r?\n', source[index:index + 40]) is not None
        index += 3 if multiline else 1
        closing = ('"""' if multiline else '"') + "#" * hashes
        interpolation = "\\" + "#" * hashes + "("
        body = index
        while index < length:
            if source.startswith(interpolation, index):
                index = skip_code(index + len(interpolation))
                continue
            if hashes == 0 and source[index] == "\\":
                index += 2
                continue
            if source.startswith(closing, index):
                erase(body, index)
                return index + len(closing)
            index += 1
        erase(body, length)
        return length

    def skip_code(start):
        """Skips code to the `)` that closes an interpolation opened just before `start`; returns the index after it."""
        depth = 1
        index = start
        while index < length and depth:
            character = source[index]
            if character == '"' or (character == "#" and re.match(r'#+"', source[index:index + 10])):
                index = scan_string(index)
                continue
            if character == "(":
                depth += 1
            elif character == ")":
                depth -= 1
            index += 1
        return index

    index = 0
    while index < length:
        character = source[index]
        if source.startswith("//", index):
            end = source.find("\n", index)
            end = length if end < 0 else end
            erase(index, end)
            index = end
        elif source.startswith("/*", index):
            depth, end = 1, index + 2
            while end < length and depth:
                if source.startswith("/*", end):
                    depth += 1
                    end += 2
                elif source.startswith("*/", end):
                    depth -= 1
                    end += 2
                else:
                    end += 1
            erase(index, end)
            index = end
        elif character == '"' or (character == "#" and re.match(r'#+"', source[index:index + 10])):
            index = scan_string(index)
        else:
            index += 1
    return "".join(out)


def matching(text, start, opening, closing):
    """Index of the bracket that closes the one at `start`, or -1."""
    depth = 0
    for index in range(start, len(text)):
        if text[index] == opening:
            depth += 1
        elif text[index] == closing:
            depth -= 1
            if depth == 0:
                return index
    return -1


def split_top_level(text):
    """Splits on commas that are not inside (), [] or {}; blank pieces are dropped."""
    pieces, depth, current = [], 0, []
    for character in text:
        if character in "([{":
            depth += 1
        elif character in ")]}":
            depth -= 1
        if character == "," and depth == 0:
            pieces.append("".join(current))
            current = []
        else:
            current.append(character)
    pieces.append("".join(current))
    return [piece.strip() for piece in pieces if piece.strip()]


def literal_count(expression, text, depth=0):
    """The number of elements of a table expression, or None when it cannot be read."""
    expression = expression.strip()
    if depth > 4 or not expression:
        return None
    if expression.startswith("["):
        end = matching(expression, 0, "[", "]")
        if end < 0:
            return None
        inner = expression[1:end].strip()
        if inner == ":":
            return 0
        return len(split_top_level(inner))
    if expression.startswith("zip("):
        end = matching(expression, 3, "(", ")")
        parts = split_top_level(expression[4:end])
        counts = [literal_count(part, text, depth + 1) for part in parts]
        return None if any(count is None for count in counts) or not counts else min(counts)
    if expression.startswith("Array(") or expression.startswith("("):
        start = expression.index("(")
        end = matching(expression, start, "(", ")")
        return literal_count(expression[start + 1:end], text, depth + 1)
    span = re.fullmatch(r"(-?\d+)\s*(\.\.\.|\.\.<)\s*(-?\d+)", expression)
    if span:
        low, high = int(span.group(1)), int(span.group(3))
        return max(0, high - low + (1 if span.group(2) == "..." else 0))
    name = re.fullmatch(r"(?:Self\.|[A-Z]\w*\.)?([A-Za-z_]\w*)", expression)
    if name:
        declaration = re.search(r"\b(?:let|var)\s+" + re.escape(name.group(1)) + r"\b[^=\n]*=\s*", text)
        if declaration:
            rest = text[declaration.end():]
            if rest.startswith("[") or rest.startswith("zip(") or rest.startswith("Array("):
                return literal_count(rest, text, depth + 1)
    return None


def case_count(arguments, text):
    """(cases, readable) of an `@Test` attribute's argument list (the text between its parentheses)."""
    pieces = split_top_level(arguments)
    tables = []
    seen = False
    for piece in pieces:
        if piece.startswith("arguments:"):
            seen = True
            piece = piece[len("arguments:"):].strip()
        if seen:
            tables.append(piece)
    if not tables:
        return 1, True
    total, readable = 1, True
    for table in tables:
        count = literal_count(table, text)
        if count is None:
            readable = False
            count = 1
        total *= count
    return total, readable


def count_assertions(text):
    """Assertion calls in `text`. `#expect(throws: someError)` checks both that the call throws and which error, as the
    XCTAssertThrowsError plus XCTAssertEqual pair it replaces, so it counts twice; `throws: SomeType.self` counts once."""
    total = len(ASSERTION.findall(text))
    for match in VALUE_THROWS.finditer(text):
        start = match.end()
        depth, end = 0, start
        while end < len(text):
            character = text[end]
            if character in "([{":
                depth += 1
            elif character in ")]}":
                if depth == 0:
                    break
                depth -= 1
            elif character == "," and depth == 0:
                break
            end += 1
        if not text[start:end].strip().endswith(".self"):
            total += 1
    return total


class FileCensus:
    def __init__(self, path, source):
        self.path = path
        text = blank(source)
        self.xctest = 0
        self.testing = 0
        self.cases = 0
        self.asserts = 0
        self.checks = 0
        self.unreadable = []
        self.tests = []
        imports_xctest = re.search(r"^\s*(?:@\w+\s+)*import\s+XCTest\b", text, re.M) is not None
        self.imports_xctest = imports_xctest
        spans = []
        covered = []
        for match in TEST_ATTRIBUTE.finditer(text):
            position = match.end()
            arguments = ""
            if text[position:position + 1] == "(":
                end = matching(text, position, "(", ")")
                arguments = text[position + 1:end]
                position = end + 1
            while True:
                skipped = MODIFIER_OR_ATTRIBUTE.match(text, position)
                if not skipped:
                    break
                position = skipped.end()
                if text[position:position + 1] == "(":
                    position = matching(text, position, "(", ")") + 1
            function = FUNCTION.match(text, len(text) - len(text[position:].lstrip()))
            if not function:
                continue  # @Test on something that is not a function declaration
            spans.append((function.start(), function.group(1), arguments, True))
        for match in FUNCTION.finditer(text):
            name = match.group(1)
            if imports_xctest and name.startswith("test") and re.match(r"\s*\(\s*\)", text[match.end():]):
                spans.append((match.start(), name, "", False))
        spans = sorted(set(spans))
        for start, name, arguments, is_testing in spans:
            parameters_start = text.find("(", start)
            parameters_end = matching(text, parameters_start, "(", ")")
            body_start = text.find("{", parameters_end)
            if body_start < 0:
                continue
            body_end = matching(text, body_start, "{", "}")
            body = text[body_start:body_end + 1]
            sites = count_assertions(body)
            cases, readable = case_count(arguments, text) if is_testing else (1, True)
            if is_testing:
                self.testing += 1
            else:
                self.xctest += 1
            self.cases += cases
            self.asserts += sites
            self.checks += sites * cases
            self.tests.append((name, cases, sites))
            covered.append((body_start, body_end))
            if not readable:
                self.unreadable.append(f"{os.path.relpath(path, ROOT)}: {name}")
        # Test functions never nest, so what is outside every body is helper code.
        outside = 0
        for match in ASSERTION.finditer(text):
            if not any(start <= match.start() <= end for start, end in covered):
                outside += 1
        self.asserts += outside
        self.checks += outside


def swift_files(folder):
    for current, folders, files in os.walk(folder):
        folders[:] = sorted(name for name in folders if name not in SKIPPED_FOLDERS)
        for name in sorted(files):
            if name.endswith(".swift"):
                yield os.path.join(current, name)


def package_folders(package):
    base = os.path.join(ROOT, package)
    folders = [os.path.join(base, "Tests")]
    sources = os.path.join(base, "Sources")
    if os.path.isdir(sources):
        folders += [os.path.join(sources, name) for name in sorted(os.listdir(sources)) if "TestSupport" in name and name != SHARED_SUPPORT]
    return [folder for folder in folders if os.path.isdir(folder)]


def census(package):
    files = []
    for folder in package_folders(package):
        for path in swift_files(folder):
            with open(path, encoding="utf-8", errors="replace") as handle:
                files.append(FileCensus(path, handle.read()))
    return files


def packages():
    return sorted(name for name in os.listdir(ROOT) if os.path.isfile(os.path.join(ROOT, name, "Package.swift")))


def table(rows):
    widths = [max(len(str(row[index])) for row in rows + [HEADER]) for index in range(len(HEADER))]
    lines = []
    for row in [HEADER] + rows:
        cells = [str(row[0]).ljust(widths[0])] + [str(value).rjust(widths[index + 1]) for index, value in enumerate(row[1:])]
        lines.append("  ".join(cells))
    return lines


# Saved tables from before the folder renames (docs/standards/glossary.md) name packages by their old folder.
RENAMED_PACKAGES = {
    "clone": "policy-core", "wire": "policy-wire", "service": "policy-service", "daemon": "daemon-host",
    "platform": "filter-platform", "platform-es": "endpoint-security", "resolver": "dns-resolver", "identity": "process-identity",
    "monitor": "traffic-stats", "geo": "geo-lookup", "subscriptions": "subscription-updater", "updater": "app-updater",
}


def parse_table(path):
    rows = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            parts = line.split()
            if len(parts) == len(HEADER) and all(part.isdigit() for part in parts[1:]):
                rows[RENAMED_PACKAGES.get(parts[0], parts[0])] = dict(zip(HEADER[1:], map(int, parts[1:])))
    return rows


def main():
    parser = argparse.ArgumentParser(description="Per-package census of tests and assertion calls, XCTest and Swift Testing.")
    parser.add_argument("--only", metavar="PKG,...", help="only these packages")
    parser.add_argument("--by-file", action="store_true", help="also print one line per file")
    parser.add_argument("--by-test", action="store_true", help="also print one line per test function")
    parser.add_argument("--compare", metavar="FILE", help="compare with a table saved earlier; exit 1 when cases or checks dropped")
    parser.add_argument("--save", metavar="FILE", help="write the table to FILE")
    args = parser.parse_args()

    available = packages()
    selected = available
    if args.only:
        wanted = [name.strip() for name in args.only.split(",") if name.strip()]
        unknown = [name for name in wanted if name not in available]
        if unknown:
            parser.error("unknown package(s): " + ", ".join(unknown))
        selected = [name for name in available if name in wanted]

    rows, current, unreadable, file_lines, test_lines = [], {}, [], [], []
    for package in selected:
        files = census(package)
        totals = [sum(getattr(item, key) for item in files) for key in HEADER[1:]]
        rows.append([package] + totals)
        current[package] = dict(zip(HEADER[1:], totals))
        for item in files:
            unreadable += item.unreadable
            test_lines += [f"  {os.path.relpath(item.path, ROOT)}::{name}: cases {cases}, asserts {sites}" for name, cases, sites in item.tests]
            file_lines.append(f"  {os.path.relpath(item.path, ROOT)}: xctest {item.xctest}, testing {item.testing}, cases {item.cases}, "
                              f"asserts {item.asserts}, checks {item.checks}")
    total = ["total"] + [sum(row[index] for row in rows) for index in range(1, len(HEADER))]
    lines = table(rows + [total])
    if unreadable:
        lines += ["", "unreadable tables (counted as one case; write the table as a literal array to count it):"]
        lines += ["  " + entry for entry in unreadable]
    if args.by_file:
        lines += ["", "by file:"] + file_lines
    if args.by_test:
        lines += ["", "by test:"] + test_lines
    stragglers = [os.path.relpath(item.path, ROOT) for package in selected for item in census(package) if item.xctest or item.imports_xctest]
    if stragglers:
        lines += ["", "files that still import XCTest:"] + ["  " + path for path in stragglers]
    print("\n".join(lines))
    if args.save:
        with open(args.save, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")

    if not args.compare:
        return 1 if stragglers else 0
    before = parse_table(args.compare)
    print()
    print("compared with " + args.compare + ":")
    dropped = False
    for package in selected:
        if package not in before:
            continue
        old, new = before[package], current[package]
        deltas = {key: new[key] - old[key] for key in HEADER[1:]}
        worse = deltas["cases"] < 0 or deltas["checks"] < 0
        dropped = dropped or worse
        text = ", ".join(f"{key} {old[key]} -> {new[key]}" for key in HEADER[1:] if deltas[key])
        print(f"  {package}: {'DROPPED' if worse else 'ok'}" + (f" ({text})" if text else " (unchanged)"))
    return 1 if dropped or stragglers else 0


if __name__ == "__main__":
    sys.exit(main())
