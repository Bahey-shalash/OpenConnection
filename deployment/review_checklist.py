# File: review_checklist.py
# -------------------------
# Layer: Tests
# Description: The review checklist of the rule register: how each rule FR-01 to FR-49 is covered, and the checks that keep that table
#              and the register honest.
#
# Authors: Bahey Shalash
# Version: 0.1
# Date: 02/11/2026

"""The review checklist behind `check.py --checklist` and the `checklist` step.

`deployment/review-checklist.json` is the one table. For each rule of `docs/standards/rule-status.md` it says how the rule is covered:

    machine         checked by the `check.py` steps named in `steps`.
    partial         the named steps check part of the rule; a person reviews the rest, described in `review`.
    review          no step checks it; a person reviews it, as described in `review`.
    not-applicable  the rule has no counterpart in OpenConnection.

An entry may also carry `open` (the finding that keeps the rule from Supported, so a reader sees why no step enforces it), `evidence`
(test files that pin part of the rule; they must exist) and `note`.

The check fails when:
- a rule of the register has no entry, or an entry names a rule the register does not have;
- an entry has an unknown coverage, a `machine` or `partial` entry without `steps`, a `partial` or `review` entry without `review` text,
  or a step that does not exist in check.py;
- a step of check.py that proves something about a rule is named by no rule;
- an evidence file does not exist;
- the register contradicts itself: Table 2 does not list FR-01 to FR-49 once each, its counts line does not match its rows, a rule is
  Supported although a column of Table 1 is not, or N/A although a column of Table 1 applies.
"""
import json
import os
import re
import textwrap

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHECKLIST = "deployment/review-checklist.json"
REGISTER = "docs/standards/rule-status.md"
RULES = [f"FR-{number:02d}" for number in range(1, 50)]
COVERAGE = ("machine", "partial", "review", "not-applicable")
# Steps that check the checklist or the tests as a whole rather than one rule.
UNNAMED_STEPS = {"checklist"}

TABLE_ROW = re.compile(r"^\|\s*(FR-\d\d)\s*\|(.*)\|\s*$")
STATUSES = ("Supported", "Partial", "Open", "N/A")
COUNTS_LINE = re.compile(r"Table 2 records \*\*(\d+) Supported, (\d+) Partial, (\d+) Open and (\d+) N/A\*\* rules")


def text(value):
    """A JSON text field: a string, or a list of lines that read as one paragraph."""
    return " ".join(value) if isinstance(value, list) else value


def load(root=ROOT):
    with open(os.path.join(root, CHECKLIST), encoding="utf-8") as handle:
        return json.load(handle)


def register_tables(root=ROOT):
    """`(table 1, table 2, counts line)` of the register: rule -> list of cells, rule -> status, and the four numbers (or None)."""
    with open(os.path.join(root, REGISTER), encoding="utf-8") as handle:
        document = handle.read()
    table_one, table_two = {}, {}
    for line in document.splitlines():
        match = TABLE_ROW.match(line)
        if not match:
            continue
        cells = [cell.strip() for cell in match.group(2).split("|")]
        if cells and cells[0] in STATUSES:
            table_two.setdefault(match.group(1), []).append(cells[0])
        elif cells and all(cell in ("S", "P", "O", "-", "–") for cell in cells):
            table_one.setdefault(match.group(1), []).append(cells)
    counts = COUNTS_LINE.search(document)
    return table_one, table_two, tuple(int(n) for n in counts.groups()) if counts else None


def register_problems(root=ROOT):
    """Contradictions inside the register itself."""
    problems = []
    table_one, table_two, counts = register_tables(root)
    for rule in RULES:
        if len(table_two.get(rule, [])) != 1:
            problems.append(f"{REGISTER}: Table 2 lists {rule} {len(table_two.get(rule, []))} times, not once")
        if len(table_one.get(rule, [])) != 1:
            problems.append(f"{REGISTER}: Table 1 lists {rule} {len(table_one.get(rule, []))} times, not once")
    for rule in sorted(set(table_two) | set(table_one)):
        if rule not in RULES:
            problems.append(f"{REGISTER}: {rule} is not one of FR-01 to FR-49")
    if counts is None:
        problems.append(f"{REGISTER}: no line \"Table 2 records **N Supported, N Partial, N Open and N N/A** rules\"")
    else:
        actual = tuple(sum(1 for rule in table_two if table_two[rule][0] == status) for status in STATUSES)
        if actual != counts:
            problems.append(f"{REGISTER}: the counts line says {counts}, Table 2 has {actual} (Supported, Partial, Open, N/A)")
    for rule in RULES:
        if len(table_one.get(rule, [])) != 1 or len(table_two.get(rule, [])) != 1:
            continue
        cells = [cell for cell in table_one[rule][0] if cell not in ("-", "–")]
        status = table_two[rule][0]
        if status == "Supported" and any(cell != "S" for cell in cells):
            problems.append(f"{REGISTER}: {rule} is Supported but a column of Table 1 is not S")
        if status == "N/A" and cells:
            problems.append(f"{REGISTER}: {rule} is N/A but a column of Table 1 applies")
        if status != "N/A" and not cells:
            problems.append(f"{REGISTER}: {rule} is {status} but no column of Table 1 applies")
        if status in ("Partial", "Open") and cells and all(cell == "S" for cell in cells):
            problems.append(f"{REGISTER}: {rule} is {status} but every column of Table 1 is S")
    return problems


def checklist_problems(checklist, steps, root=ROOT):
    """Everything wrong with the table itself and its ties to check.py (`steps`: the names of its steps) and the register."""
    problems = []
    rules = checklist.get("rules", {})
    _, table_two, _ = register_tables(root)
    for rule in RULES:
        if rule not in rules:
            problems.append(f"{CHECKLIST}: {rule} has no entry")
        if rule not in table_two:
            problems.append(f"{REGISTER}: {rule} has no row in Table 2")
    for rule in sorted(rules):
        if rule not in RULES:
            problems.append(f"{CHECKLIST}: {rule} is not one of FR-01 to FR-49")
    named = set()
    for rule in RULES:
        entry = rules.get(rule)
        if entry is None:
            continue
        coverage = entry.get("coverage")
        if coverage not in COVERAGE:
            problems.append(f"{CHECKLIST}: {rule} has coverage {coverage!r}, not one of {', '.join(COVERAGE)}")
        if not text(entry.get("title", "")).strip():
            problems.append(f"{CHECKLIST}: {rule} has no title")
        listed = entry.get("steps", [])
        if coverage in ("machine", "partial") and not listed:
            problems.append(f"{CHECKLIST}: {rule} is {coverage} but names no step")
        if coverage in ("review", "not-applicable") and listed:
            problems.append(f"{CHECKLIST}: {rule} is {coverage} but names steps")
        if coverage in ("partial", "review") and not text(entry.get("review", "")).strip():
            problems.append(f"{CHECKLIST}: {rule} is {coverage} but says nothing about what a person reviews")
        if coverage == "not-applicable" and not text(entry.get("note", "")).strip():
            problems.append(f"{CHECKLIST}: {rule} is not applicable but gives no reason")
        for step in listed:
            named.add(step)
            if step not in steps:
                problems.append(f"{CHECKLIST}: {rule} names step {step!r}, which check.py does not have")
        for path in entry.get("evidence", []):
            if not os.path.isfile(os.path.join(root, path)):
                problems.append(f"{CHECKLIST}: {rule} cites {path}, which does not exist")
    for step in steps:
        if step not in named and step not in UNNAMED_STEPS:
            problems.append(f"{CHECKLIST}: step {step!r} of check.py backs no rule")
    return problems + register_problems(root)


def lines(checklist, steps, root=ROOT):
    """The table `--checklist` prints: one line per rule, then totals."""
    _, table_two, _ = register_tables(root)
    rows = ["rule   coverage        register   title", "        how it is covered", ""]
    totals = {name: 0 for name in COVERAGE}
    for rule in RULES:
        entry = checklist.get("rules", {}).get(rule)
        if entry is None:
            rows.append(f"{rule}  MISSING  no entry in {CHECKLIST}")
            continue
        coverage = entry.get("coverage", "?")
        totals[coverage] = totals.get(coverage, 0) + 1
        if coverage == "machine":
            how = "step " + ", ".join(entry.get("steps", []))
        elif coverage == "partial":
            how = "step " + ", ".join(entry.get("steps", [])) + "; review by a person: " + text(entry.get("review", ""))
        elif coverage == "review":
            how = "review by a person: " + text(entry.get("review", ""))
        else:
            how = text(entry.get("note", ""))
        rows.append(f"{rule}  {coverage:<14}  {table_two.get(rule, ['?'])[0]:<9}  {text(entry.get('title', ''))}")
        rows.extend(textwrap.wrap(how, width=140, initial_indent="        ", subsequent_indent="          "))
        if entry.get("open"):
            rows.extend(textwrap.wrap("open: " + text(entry["open"]), width=140, initial_indent="        ", subsequent_indent="          "))
    rows.append("")
    rows.append(f"steps of check.py: {', '.join(steps)}")
    rows.append("coverage: " + ", ".join(f"{totals[name]} {name}" for name in COVERAGE))
    return rows


def run(steps, root=ROOT, show=True):
    """Prints the checklist when `show`. Returns (ok, detail, problems)."""
    checklist = load(root)
    problems = checklist_problems(checklist, steps, root)
    if show:
        for row in lines(checklist, steps, root):
            print(row)
    totals = {name: sum(1 for rule in checklist.get("rules", {}).values() if rule.get("coverage") == name) for name in COVERAGE}
    detail = "49 rules covered: " + ", ".join(f"{totals[name]} {name}" for name in COVERAGE)
    if problems:
        return False, f"{len(problems)} problems in the checklist or the register", problems
    return True, detail, problems
