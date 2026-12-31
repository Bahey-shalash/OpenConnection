#!/usr/bin/env python3
# File: size-report.py
# --------------------
# Layer: Tests
# Description: Lists the Swift files, types and functions whose size calls for a design review
#              (FR-11).
#
# Authors: Bahey Shalash
# Version: 0.5
# Date: 02/11/2026

"""Lists the Swift files, types and functions whose size calls for a design review (FR-11).

Size is a signal, not a rule: code is split where a responsibility ends, never to meet a number.
Crossing a threshold only asks the question "does this still do one thing?", and the answer is
recorded in docs/standards/size-review.md. This report fails for any item over a threshold that has
no recorded answer, or that grew by more than a fifth since it was reviewed.

Counts are code lines: blank lines and comment-only lines are left out, so a comment saying why
never pushes code over a threshold.

Usage: deployment/size-report.py [--all] [path ...]    (default: every Swift package in the repository)
"""
import os
import re
import sys

FUNCTION_REVIEW, FUNCTION_STRONG = 40, 80
TYPE_REVIEW, TYPE_STRONG = 300, 600
FILE_REVIEW, FILE_STRONG, FILE_SMELL = 400, 500, 1000
GROWTH_ALLOWED = 1.2

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REGISTER = os.path.join(ROOT, "docs", "standards", "size-review.md")
# Build products and package caches are not source.
SKIPPED_DIRECTORIES = {".git", ".claude", ".build", "build", ".cache", "DerivedData", "xcuserdata"}

TYPE_DECL = re.compile(r"\b(class|struct|enum|actor|extension|protocol)\s+([A-Za-z_][\w.]*)")
FUNC_DECL = re.compile(r"\b(func\s+([^\s(<]+)|(init)\??\s*[(<]|(deinit)\b|(subscript)\s*[(<])")
VAR_BODY = re.compile(r"\bvar\s+([A-Za-z_]\w*)\s*:[^=]*\{\s*$")
OTHER_DECL = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|private|fileprivate|open|static|final|override|nonisolated|mutating|convenience|required|lazy|weak|unowned)\s+)*(?:let|var|case|typealias|associatedtype)\b")


def strip(lines):
    """The lines with comments and string contents removed, so braces and keywords in them do not count."""
    out = []
    block_depth = 0
    in_multiline = None
    for raw in lines:
        line, i, text = raw.rstrip("\n"), 0, []
        while i < len(line):
            if in_multiline:
                end = line.find(in_multiline, i)
                if end == -1:
                    i = len(line)
                    break
                i = end + len(in_multiline)
                in_multiline = None
                text.append('""')
                continue
            if block_depth:
                if line.startswith("/*", i):
                    block_depth += 1
                    i += 2
                elif line.startswith("*/", i):
                    block_depth -= 1
                    i += 2
                else:
                    i += 1
                continue
            if line.startswith("//", i):
                break
            if line.startswith("/*", i):
                block_depth += 1
                i += 2
                continue
            hashes = 0
            while line.startswith("#", i + hashes):
                hashes += 1
            if line.startswith('"""', i + hashes):
                in_multiline = '"""' + "#" * hashes
                i += hashes + 3
                continue
            if line.startswith('"', i + hashes):
                closing = '"' + "#" * hashes
                j = i + hashes + 1
                while j < len(line):
                    if hashes == 0 and line[j] == "\\":
                        j += 2
                        continue
                    if line.startswith(closing, j):
                        j += len(closing)
                        break
                    j += 1
                text.append('""')
                i = j
                continue
            text.append(line[i])
            i += 1
        out.append("".join(text))
    return out


def measure(path):
    with open(path, encoding="utf-8") as handle:
        stripped = strip(handle.readlines())
    code = [bool(line.strip()) for line in stripped]
    declarations = []  # (kind, name, first line index, depth at declaration)
    pending = None
    open_bodies = []  # (kind, name, start index, depth inside the body)
    depth = 0
    for index, line in enumerate(stripped):
        found = None
        if pending is None or (index > pending[2] and depth <= pending[3]):
            match = TYPE_DECL.search(line)
            if match and not line.lstrip().startswith(("import", "case")):
                found = ("type", match.group(2), index, depth)
            else:
                match = FUNC_DECL.search(line)
                if match:
                    name = match.group(2) or match.group(3) or match.group(4) or match.group(5)
                    found = ("function", name, index, depth)
                else:
                    match = VAR_BODY.search(line)
                    if match:
                        found = ("function", match.group(1), index, depth)
        if found is not None:
            # A declaration without a body (a protocol requirement) is replaced by the next declaration at its depth.
            pending = found
        elif pending is not None and pending[3] == depth and index > pending[2] and OTHER_DECL.match(line) and "{" not in line:
            pending = None
        for char in line:
            if char == "{":
                depth += 1
                if pending is not None and depth == pending[3] + 1:
                    kind, name, start, _ = pending
                    if kind == "function":
                        # Named with its type, as `PrintingView.body`: a file often has several bodies.
                        enclosing = next((body[1] for body in reversed(open_bodies) if body[0] == "type"), None)
                        name = f"{enclosing}.{name}" if enclosing else name
                    open_bodies.append((kind, name, start, depth))
                    pending = None
            elif char == "}":
                if open_bodies and open_bodies[-1][3] == depth:
                    kind, name, start, _ = open_bodies.pop()
                    declarations.append((kind, name, start, index))
                depth -= 1
        if pending is not None and index - pending[2] > 15:
            pending = None
    results = []
    for kind, name, start, end in declarations:
        lines = sum(code[start:end + 1])
        results.append((kind, name, start + 1, lines))
    return sum(code), results


def load_register():
    """`(file, declaration) -> lines at review` from the table in docs/standards/size-review.md."""
    reviewed = {}
    if not os.path.exists(REGISTER):
        return reviewed
    with open(REGISTER, encoding="utf-8") as handle:
        for line in handle:
            cells = [cell.strip().strip("`") for cell in line.strip().strip("|").split("|")]
            if len(cells) >= 4 and cells[2].isdigit():
                reviewed[(cells[0], cells[1])] = int(cells[2])
    return reviewed


def level(lines, review, strong, smell=None):
    if smell and lines >= smell:
        return "smell"
    return "strong reason" if lines >= strong else "review"


def main(arguments):
    show_all = "--all" in arguments
    roots = [argument for argument in arguments if not argument.startswith("--")] or ["."]
    reviewed = load_register()
    items = []
    for root in roots:
        for directory, subdirectories, files in os.walk(os.path.join(ROOT, root)):
            subdirectories[:] = sorted(d for d in subdirectories if d not in SKIPPED_DIRECTORIES)
            for file in sorted(files):
                if not file.endswith(".swift"):
                    continue
                path = os.path.join(directory, file)
                relative = os.path.relpath(path, ROOT)
                total, declarations = measure(path)
                if total > FILE_REVIEW:
                    items.append(("file", relative, "", total, level(total, FILE_REVIEW, FILE_STRONG, FILE_SMELL)))
                for kind, name, line, lines in declarations:
                    if kind == "type" and lines > TYPE_REVIEW:
                        items.append(("type", relative, f"{name}", lines, level(lines, TYPE_REVIEW, TYPE_STRONG)))
                    elif kind == "function" and lines > FUNCTION_REVIEW:
                        items.append(("function", relative, f"{name} (line {line})", lines, level(lines, FUNCTION_REVIEW, FUNCTION_STRONG)))
    unreviewed = []
    for kind, relative, name, lines, grade in sorted(items, key=lambda item: -item[3]):
        key = (relative, name.split(" (line")[0] or "(file)")
        at_review = reviewed.get(key)
        if at_review is None:
            state = "not reviewed"
            unreviewed.append(key)
        elif lines > at_review * GROWTH_ALLOWED:
            state = f"grew since review ({at_review})"
            unreviewed.append(key)
        else:
            state = "reviewed"
        if show_all or state != "reviewed":
            print(f"{kind:8} {lines:5}  {grade:13}  {state:24}  {relative}  {name}")
    counts = {kind: sum(1 for item in items if item[0] == kind) for kind in ("file", "type", "function")}
    print(f"\nOver the review thresholds: {counts['file']} files > {FILE_REVIEW}, {counts['type']} types > {TYPE_REVIEW}, "
          f"{counts['function']} functions > {FUNCTION_REVIEW} code lines; {len(unreviewed)} without a recorded review.")
    return 1 if unreviewed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
