# File: source_rules.py
# ---------------------
# Layer: Tests
# Description: The source-reading checks of check.py: wall clock, layering, string catalogue and glossary (FR-10, FR-32, FR-33, FR-34,
#              FR-42, FR-46).
#
# Authors: Bahey Shalash
# Version: 0.1
# Date: 02/11/2026

"""The source-reading checks that `check.py` runs next to the formatter, the size report and the dead-code scan.

Each check is a function over the repository's git-tracked files and returns `(ok, detail, problems)`: `problems` are lines of the
form `path:line: what`, listed by `check.py`. Nothing is built and nothing leaves the machine. Swift is read through the lexer of
`deployment/dead-code.py`, which blanks comments and the text of string literals, so a word in a comment or a message never counts.

What each check proves, and what it does not:

wall-clock   FR-33, FR-39. Production Swift has no `Date()`, `Date.now`, `Date(timeIntervalSinceNow:)`, `NSDate()`, `Thread.sleep`,
             `Task.sleep` or `usleep(` and no read of `systemUptime` outside `ports/Sources/Clocks`, the live clock. It does not
             see `DispatchTime.now()` or an implicit `.now`: the sites that still use those are recorded under FR-33 in the register.
layering     FR-10, FR-32, FR-34. (a) The packages that hold no platform code (`policy-core`, `traffic-stats`, `geo-lookup`,
             `subscription-updater`, `ports`) import no platform framework. (b) A UI framework is imported only by the app, a
             system-extension framework only by the packages that host or install the extensions. (c) A process-level module is imported only by its
             own process: `PolicyService` by the daemon, `OpenConnectionKit` by the app target, and so on. (d) `DNSProxyCore`, the pure DNS
             logic, imports no `NetworkExtension`. It does not decide whether a platform call outside those frameworks (Security,
             Network, FileManager) sits behind a port.
catalogue    FR-46. Every entry of `app/Resources/Localizable.xcstrings` is translated into every language the file declares, with no
             entry left new, stale or in need of review, and every plural variant is translated too. It does not look for text that
             never reached the catalogue.
glossary     FR-42. Every package folder and every product named in a `Package.swift` has a row in `docs/standards/glossary.md`.
"""
import importlib.util
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAX_LISTED = 20

_dead_code = None


def dead_code():
    """The dead-code scan as a module: its lexer blanks comments and string text, its `is_test_path` says what is test code."""
    global _dead_code
    if _dead_code is None:
        spec = importlib.util.spec_from_file_location("dead_code_scan", os.path.join(ROOT, "deployment", "dead-code.py"))
        module = importlib.util.module_from_spec(spec)
        sys.modules["dead_code_scan"] = module
        spec.loader.exec_module(module)
        _dead_code = module
    return _dead_code


def production_code(files, root=ROOT):
    """`(path, code view)` for every production Swift file: not under a Tests folder or a ...TestSupport target, comments and strings blanked."""
    scan = dead_code()
    views = []
    for path in files:
        if scan.is_test_path(path) or os.path.basename(path) == "Package.swift":
            continue
        with open(os.path.join(root, path), encoding="utf-8", errors="replace") as handle:
            views.append((path, scan.code_view(handle.read())))
    return views


def package_of(path):
    return path.split("/")[0]


# ---------------------------------------------------------------------------------------------------------------------
# wall-clock
# ---------------------------------------------------------------------------------------------------------------------

CLOCK_FOLDER = "ports/Sources/Clocks/"
WALL_CLOCK_CALLS = [
    (re.compile(r"\bDate\(\)"), "Date()"),
    (re.compile(r"\bDate\.now\b"), "Date.now"),
    (re.compile(r"\bDate\(timeIntervalSinceNow\b"), "Date(timeIntervalSinceNow:)"),
    (re.compile(r"\bNSDate\(\)"), "NSDate()"),
    (re.compile(r"\bThread\.sleep\b"), "Thread.sleep"),
    (re.compile(r"\bTask\.sleep\b"), "Task.sleep"),
    (re.compile(r"(?<![\w.])(?:usleep|nanosleep)\(|\bDarwin\.sleep\("), "usleep(...)"),
    (re.compile(r"\bsystemUptime\b"), "systemUptime"),
]


def check_wall_clock(files, root=ROOT):
    """No production code reads the wall clock or sleeps outside the live clock in ports/Sources/Clocks (FR-33, FR-39)."""
    problems, scanned = [], 0
    for path, view in production_code(files, root):
        if path.startswith(CLOCK_FOLDER):
            continue
        scanned += 1
        for number, line in enumerate(view.split("\n"), 1):
            for pattern, name in WALL_CLOCK_CALLS:
                if pattern.search(line):
                    problems.append(f"{path}:{number}: {name} outside {CLOCK_FOLDER}")
    if problems:
        return False, f"{len(problems)} wall-clock calls outside the live clock", problems
    return True, f"{scanned} production files, no wall-clock call or sleep outside {CLOCK_FOLDER}", problems


# ---------------------------------------------------------------------------------------------------------------------
# layering
# ---------------------------------------------------------------------------------------------------------------------

PURE_PACKAGES = ["policy-core", "traffic-stats", "geo-lookup", "subscription-updater", "ports"]
PLATFORM_FRAMEWORKS = [
    "AppKit", "SwiftUI", "UIKit", "MapKit", "Charts", "UserNotifications", "Carbon", "Security", "Network", "NetworkExtension",
    "EndpointSecurity", "SystemExtensions", "ServiceManagement", "CoreWLAN", "LocalAuthentication", "SystemConfiguration",
]
# A framework that only these packages may import (the others are free to use it or not).
FRAMEWORK_OWNERS = {
    "AppKit": {"app"}, "SwiftUI": {"app"}, "MapKit": {"app"}, "Charts": {"app"}, "UserNotifications": {"app"}, "Carbon": {"app"},
    "NetworkExtension": {"filter-platform", "deployment"}, "EndpointSecurity": {"endpoint-security"},
    "SystemExtensions": {"deployment"}, "ServiceManagement": {"deployment"}, "CoreWLAN": {"daemon-host"},
    "LocalAuthentication": {"app", "daemon-host", "filter-platform"}, "SystemConfiguration": {"daemon-host", "filter-platform"},
}
# A module that only the packages of its own process may import. The app target compiles `deployment/Sources` and the app's
# executable, so `deployment` and `app` share the app's modules.
MODULE_OWNERS = {
    "PolicyService": {"policy-service", "daemon-host"}, "DaemonHost": {"daemon-host"}, "OpenConnectionKit": {"app", "deployment"},
    "FilterPlatform": {"filter-platform"}, "EndpointSecurityPlatform": {"endpoint-security"},
}
NO_NETWORK_EXTENSION_FOLDER = "filter-platform/DNSProxyCore/"
IMPORT = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:struct|class|enum|func|protocol|var|let|typealias)\s+)?([A-Za-z_]\w*)", re.M)


def check_layering(files, root=ROOT):
    """Platform frameworks and process-level modules are imported only where the layering allows (FR-10, FR-32, FR-34)."""
    problems, imports = [], 0
    for path, view in production_code(files, root):
        package = package_of(path)
        for match in IMPORT.finditer(view):
            name, number = match.group(1), view.count("\n", 0, match.start(1)) + 1
            imports += 1
            if package in PURE_PACKAGES and name in PLATFORM_FRAMEWORKS:
                problems.append(f"{path}:{number}: {package} holds no platform code but imports {name}")
            elif name in FRAMEWORK_OWNERS and package not in FRAMEWORK_OWNERS[name]:
                problems.append(f"{path}:{number}: {name} may only be imported by {', '.join(sorted(FRAMEWORK_OWNERS[name]))}")
            if name in MODULE_OWNERS and package not in MODULE_OWNERS[name]:
                problems.append(f"{path}:{number}: {name} may only be imported by {', '.join(sorted(MODULE_OWNERS[name]))}")
            if name == "NetworkExtension" and path.startswith(NO_NETWORK_EXTENSION_FOLDER):
                problems.append(f"{path}:{number}: DNSProxyCore is the pure DNS logic and imports no NetworkExtension")
    if problems:
        return False, f"{len(problems)} imports against the layering", problems
    return True, f"{imports} imports in {len(production_code(files, root))} production files, all within the layering", problems


# ---------------------------------------------------------------------------------------------------------------------
# catalogue
# ---------------------------------------------------------------------------------------------------------------------

CATALOGUE = "app/Resources/Localizable.xcstrings"


def unit_problem(unit):
    """Why one translation unit is not finished, or None."""
    if not isinstance(unit, dict) or not str(unit.get("value", "")).strip():
        return "has no text"
    if unit.get("state") != "translated":
        return f"is in state {unit.get('state')!r}"
    return None


def translation_problems(key, localization):
    """Why one language of one entry is not finished: its text, or any plural variant, is missing or not translated."""
    if "stringUnit" in localization:
        why = unit_problem(localization["stringUnit"])
        return [why] if why else []
    variations = localization.get("variations", {})
    if not variations:
        return ["has neither text nor variations"]
    reasons = []
    for kind, variants in variations.items():
        for variant, content in variants.items():
            why = unit_problem(content.get("stringUnit"))
            if why:
                reasons.append(f"{kind} variant {variant} {why}")
    return reasons


def check_catalogue(root=ROOT, path=CATALOGUE):
    """Every entry of the string catalogue is translated into every language the file declares (FR-46)."""
    with open(os.path.join(root, path), encoding="utf-8") as handle:
        document = json.load(handle)
    entries = document["strings"]
    languages = {document["sourceLanguage"]}
    for entry in entries.values():
        languages.update(entry.get("localizations", {}))
    translated = languages - {document["sourceLanguage"]}
    problems = []
    for key, entry in entries.items():
        if entry.get("shouldTranslate") is False:
            continue
        shown = key if len(key) <= 60 else key[:57] + "..."
        if entry.get("extractionState") in ("stale", "needs_review", "new"):
            problems.append(f"{path}: {shown!r} is {entry['extractionState']}")
        for language in sorted(translated):
            localization = entry.get("localizations", {}).get(language)
            if localization is None:
                problems.append(f"{path}: {shown!r} has no {language} entry")
                continue
            for why in translation_problems(key, localization):
                problems.append(f"{path}: {shown!r} {language} {why}")
    if problems:
        return False, f"{len(problems)} unfinished translations", problems
    return True, f"{len(entries)} entries, each translated into {', '.join(sorted(translated))}", problems


# ---------------------------------------------------------------------------------------------------------------------
# glossary
# ---------------------------------------------------------------------------------------------------------------------

GLOSSARY = "docs/standards/glossary.md"
PRODUCT = re.compile(r"\.(?:library|executable)\(\s*name:\s*\"([^\"]+)\"")


def check_glossary(files, root=ROOT):
    """Every package folder and every product of a Package.swift has a row in docs/standards/glossary.md (FR-42)."""
    with open(os.path.join(root, GLOSSARY), encoding="utf-8") as handle:
        glossary = handle.read()
    problems, folders, products = [], 0, 0
    for path in files:
        if not (path.endswith("/Package.swift") and path.count("/") == 1):
            continue
        folder = package_of(path)
        folders += 1
        if f"`{folder}/`" not in glossary:
            problems.append(f"{path}: folder `{folder}/` has no row in {GLOSSARY}")
        with open(os.path.join(root, path), encoding="utf-8") as handle:
            for name in PRODUCT.findall(handle.read()):
                products += 1
                if f"`{name}`" not in glossary:
                    problems.append(f"{path}: product `{name}` is not in {GLOSSARY}")
    if problems:
        return False, f"{len(problems)} names missing from the glossary", problems
    return True, f"{folders} package folders and {products} products, all in the glossary", problems
