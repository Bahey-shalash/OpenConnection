#!/usr/bin/env python3
# File: dead-code.py
# ------------------
# Layer: Tests
# Description: Lists the production declarations that nothing uses, or that only tests use (FR-47).
#
# Authors: Bahey Shalash
# Version: 0.1
# Date: 02/11/2026

"""Lists the production declarations that nothing uses, or that only tests use (FR-47).

No tool is downloaded and nothing is built: the scan reads the git-tracked Swift sources (about 120,000 lines) and takes about three
seconds, so it also runs under `check.py --skip-tests`. A compiler index would be exact, but it needs every package built first; this
reads names and corrects for the ways names mislead.

How it works
1. A lexer blanks comments and the text of string literals, keeping the code inside `\\( )` interpolations.
2. A declaration parser walks every file and records each type, function, initializer, property, enum case and typealias that is a
   member of a type or sits at the top level (locals inside bodies are the compiler's job), with its modifiers, attributes, the
   protocols its type conforms to and the token range it covers.
3. Every identifier is a reference, attributed to the innermost declaration it sits in. A declaration's own name, parameter names,
   call labels (`foo(label: x)`), `self.name = ...` writes and `name += ...` updates are not references. A reference is narrowed by
   how it is written: a bare `name` reaches only members of the enclosing types and their ancestors, `Type.name` only that type,
   `value.name` only instance members, `.name` and `Type.name` only static members and cases, and a reference from one package reaches
   only the packages it depends on (the app target also compiles `deployment/Sources`). An initializer is reached by a call whose
   argument labels fit its parameters.
4. A mark phase starts from the roots and follows references: first through production code only, then again with every reference of
   the tests added. A production declaration reached by neither is dead; one reached only by the second is test-only. A cycle of
   declarations that only refer to each other is dead, and so is a type used only by a dead function. A protocol requirement in use
   brings its witnesses in every package with it.

Roots, by rule (never by a list of names): `@main`, `@objc` and `@IBAction`, `override`, `dynamic`, operators and `callAsFunction`,
members of an `@objc protocol` and their witnesses, the members a framework protocol requires (a table of the protocols this
repository conforms to; a conformance to an unlisted framework protocol is read as a framework contract and exempts the type's
members), `CodingKey` enums, enum cases of raw-valued, `CaseIterable` and `Codable` enums, stored properties of `Codable`, `Equatable`
and `Hashable` types (synthesis reads them), property-wrapper and result-builder members, associated types and the typealiases that
satisfy them, `Bundle.module`, and any type or function named in a plist, an entitlements file or the project generator.

Test code is every file below a `Tests` folder or a `...TestSupport` target. Only production declarations are reported, and a member of
a reported type is not reported again.

What it misses (the price of reading names instead of a compiler index): two members of the same kind and a name that a call
could reach vouch for each other, so a dead `count` next to a live `count` in a type used the same way is not found; a stored
property that is only written through another object (`model.flag = true`) counts as used; a case matched by an exhaustive `switch`
counts as used even if nothing builds it; dead parameters are not looked for; a closure parameter or a local with a member's name
can keep that member alive.

Findings that are meant to stay are listed in deployment/dead-code-allow.txt, one line each:
    <pattern> | <reason>
where the pattern is an fnmatch pattern over `path:Type.member` (a type is `path:Type`, nested names are joined with dots). The
reason is required. A line that matches no finding is itself a failure, so the list cannot go stale.

Usage: deployment/dead-code.py [--all] [--verbose]
    --all      also list the allowlisted findings with their reason
    --verbose  also list the framework protocols treated as contracts
Exit status is 0 only when every finding is allowlisted and no allowlist line is stale.
"""
import fnmatch
import os
import re
import subprocess
import sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ALLOWLIST = os.path.join(ROOT, "deployment", "dead-code-allow.txt")

TYPE_KEYWORDS = {"class", "struct", "enum", "protocol", "actor"}
DECL_KEYWORDS = TYPE_KEYWORDS | {"extension", "func", "var", "let", "init", "deinit", "subscript", "typealias", "case", "associatedtype"}
MODIFIERS = {
    "public", "private", "fileprivate", "internal", "package", "open", "final", "static", "override", "mutating", "nonmutating", "lazy", "weak",
    "unowned", "dynamic", "required", "convenience", "indirect", "nonisolated", "isolated", "consuming", "borrowing", "distributed", "optional",
    "prefix", "postfix", "infix",
}
PAREN_MODIFIERS = {"private", "fileprivate", "internal", "public", "package", "open", "unowned", "nonisolated"}
OBJC_ATTRIBUTES = {"@objc", "@IBAction", "@IBOutlet", "@IBInspectable", "@NSManaged", "@main", "@NSApplicationMain", "@_cdecl", "@_silgen_name"}
RAW_TYPES = {"String", "Int", "UInt", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64", "Double", "Float", "Character"}
SYNTHESISING = {"Codable", "Encodable", "Decodable", "Equatable", "Hashable", "Comparable"}
# What each framework protocol this repository conforms to asks of its conformers. A conformance missing from this table is read as a
# framework contract (a delegate, a data source) and exempts every member of the type. Protocols with no requirements map to {}.
FRAMEWORK_PROTOCOLS = {
    "Sendable": set(), "Error": set(), "AnyObject": set(), "Any": set(), "Actor": set(), "NSObject": set(), "NSObjectProtocol": set(),
    "Equatable": {"=="}, "Hashable": {"hash", "hashValue"}, "Comparable": {"<"}, "Identifiable": {"id"},
    "Codable": {"init", "encode"}, "Encodable": {"encode"}, "Decodable": {"init"},
    "CodingKey": {"stringValue", "intValue", "init"}, "CaseIterable": {"allCases"}, "RawRepresentable": {"rawValue", "init"},
    "CustomStringConvertible": {"description"}, "CustomDebugStringConvertible": {"debugDescription"},
    "LocalizedError": {"errorDescription", "failureReason", "recoverySuggestion", "helpAnchor"},
    "View": {"body"}, "App": {"body"}, "Scene": {"body"}, "ViewModifier": {"body"}, "Commands": {"body"}, "PreviewProvider": {"previews"},
    "Sequence": {"makeIterator", "underestimatedCount"}, "IteratorProtocol": {"next"}, "AsyncSequence": {"makeAsyncIterator"},
    "AsyncIteratorProtocol": {"next"}, "ObservableObject": {"objectWillChange"}, "Observable": set(),
    "ExpressibleByStringLiteral": {"init"}, "ExpressibleByIntegerLiteral": {"init"}, "ExpressibleByArrayLiteral": {"init"},
    "ExpressibleByDictionaryLiteral": {"init"}, "ExpressibleByBooleanLiteral": {"init"}, "ExpressibleByNilLiteral": {"init"},
    "NSViewRepresentable": {"makeNSView", "updateNSView", "makeCoordinator", "sizeThatFits", "dismantleNSView"},
    "AsyncParsableCommand": {"run"}, "ParsableCommand": {"run"}, "UnsignedInteger": set(), "BinaryInteger": set(),
}
FRAMEWORK_PROTOCOLS.update({name: set() for name in RAW_TYPES})
ASSOCIATED_TYPE_NAMES = {"Element", "Index", "Iterator", "Body", "Value", "ID", "Failure", "Output", "Input", "NSViewType", "Context", "AllCases"}
# Files whose names a generated Info.plist or project refers to; every word in them counts as a reference to a type.
NAME_SOURCE_SUFFIXES = (".plist", ".entitlements")
NAME_SOURCE_FILES = ("deployment/generate.py", "deployment/project.json", "deployment/verify.py", "deployment/build.py")

STRING_OR_COMMENT = re.compile(r'//|/\*|#*"""|#*"|[()]')
BLOCK_COMMENT = re.compile(r"/\*|\*/")
TOKEN = re.compile(
    r"`[^`\n]+`|[@#$]?[A-Za-z_][A-Za-z0-9_]*|0[xXbBoO][0-9A-Fa-f_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?|->|\.\.\.|\.\.<|&&|\|\||==|!=|<<=|>>=|[-+*/|&^%<>]=|\?\?|[^\s]")
IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
KEYWORDS = {
    "case", "return", "in", "else", "if", "switch", "where", "let", "var", "throw", "try", "await", "is", "as", "while", "for", "guard", "defer",
    "do", "catch", "repeat", "yield", "default", "inout", "some", "any", "nil", "true", "false"
}
WRITE_OPERATORS = {"=", "+=", "-=", "*=", "/=", "|=", "&=", "^=", "<<=", ">>=", "%="}


def blank(segment):
    return re.sub(r"[^\n]", " ", segment)


def scan_code(text, i, out, interpolation):
    """Appends the code of `text` from `i` to `out`, comments and string text blanked. Inside an interpolation it stops after the
    matching `)` and returns the position after it."""
    n, parens = len(text), 0
    while i < n:
        match = STRING_OR_COMMENT.search(text, i)
        if not match:
            out.append(text[i:])
            return n
        start, token = match.start(), match.group(0)
        out.append(text[i:start])
        i = start
        if token == "(":
            parens += 1
            out.append("(")
            i += 1
        elif token == ")":
            if interpolation and parens == 0:
                out.append(" ")
                return i + 1
            parens -= 1
            out.append(")")
            i += 1
        elif token == "//":
            end = text.find("\n", i)
            end = n if end == -1 else end
            out.append(blank(text[i:end]))
            i = end
        elif token == "/*":
            depth, j = 1, i + 2
            while depth and j < n:
                inner = BLOCK_COMMENT.search(text, j)
                if not inner:
                    j = n
                    break
                depth += 1 if inner.group(0) == "/*" else -1
                j = inner.end()
            out.append(blank(text[i:j]))
            i = j
        else:
            hashes = token.count("#")
            triple = token.endswith('"""')
            close = ('"""' if triple else '"') + "#" * hashes
            escape = "\\" + "#" * hashes
            pattern = re.compile(re.escape(close) + "|" + re.escape(escape))
            j = i + len(token)
            out.append(blank(text[i:j]))
            while j < n:
                inner = pattern.search(text, j)
                if not inner:
                    out.append(blank(text[j:]))
                    return n
                out.append(blank(text[j:inner.start()]))
                if inner.group(0) == close:
                    out.append(blank(close))
                    j = inner.end()
                    break
                after = inner.end()
                if text.startswith("(", after):
                    out.append(blank(text[inner.start():after + 1]))
                    j = scan_code(text, after + 1, out, True)
                else:
                    out.append(blank(text[inner.start():after + 1]))
                    j = after + 1
            i = j
    return n


def code_view(text):
    out = []
    scan_code(text, 0, out, False)
    return "".join(out)


def tokenize(view):
    """The tokens of a code view as (text, line) pairs; `$name` and backticks are removed, `@attribute` and `#directive` kept."""
    tokens, lines = [], []
    for number, line in enumerate(view.split("\n"), 1):
        for match in TOKEN.finditer(line):
            text = match.group(0)
            if text.startswith("`"):
                text = text[1:-1]
            elif text.startswith("$") and len(text) > 1 and not text[1].isdigit():
                text = text[1:]
            tokens.append(text)
            lines.append(number)
    return tokens, lines


class Declaration:
    __slots__ = ("kind", "name", "path", "line", "start", "end", "mods", "attrs", "inherits", "owner_type", "owner_chain", "extension",
                 "file", "exempt", "exempt_reason", "detail", "stored", "params")

    def __init__(self, kind, name, file, line, start):
        self.kind, self.name, self.file, self.path, self.line, self.start = kind, name, file, file.path, line, start
        self.end = None
        self.mods, self.attrs, self.inherits = set(), [], []
        self.owner_type, self.owner_chain, self.extension = None, (), False
        self.exempt, self.exempt_reason, self.detail, self.stored, self.params = False, "", "", False, None

    @property
    def qualified(self):
        return ".".join(self.owner_chain + (self.name,))

    @property
    def key(self):
        return f"{self.path}:{self.qualified}"


class SourceFile:
    def __init__(self, path, is_test):
        self.path, self.is_test = path, is_test
        with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as handle:
            view = code_view(handle.read())
        self.tokens, self.lines = tokenize(view)
        self.declarations = []
        self.extension_edges = []  # (extended type, protocol names)
        self.ignored = set()  # token indices that are declarations, not references
        self.is_main = os.path.basename(path) == "main.swift"


def conformances(tokens, start, stop):
    """The protocol and superclass names of an inheritance clause in tokens[start:stop], after the first `:`."""
    angle, colon = 0, None
    for k in range(start, stop):
        if tokens[k] == "<":
            angle += 1
        elif tokens[k] == ">":
            angle -= 1
        elif tokens[k] == ":" and angle == 0:
            colon = k
            break
    if colon is None:
        return []
    names, part, depth = [], [], 0
    pieces = []
    for token in tokens[colon + 1:stop]:
        if token == "where":
            break
        if token in "<(":
            depth += 1
        elif token in ">)":
            depth -= 1
        if token == "," and depth == 0:
            pieces.append(part)
            part = []
        else:
            part.append(token)
    pieces.append(part)
    for piece in pieces:
        cut = piece.index("<") if "<" in piece else len(piece)
        words = [t for t in piece[:cut] if IDENTIFIER.match(t) and t not in ("any", "some", "where")]
        if words:
            names.append(words[-1])
    return names


def parse(file):
    tokens, lines = file.tokens, file.lines
    n = len(tokens)

    def skip_group(i, opening, closing):
        depth = 0
        while i < n:
            if tokens[i] == opening:
                depth += 1
            elif tokens[i] == closing:
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        return n

    def starts_statement(i):
        return i == 0 or lines[i] != lines[i - 1] or tokens[i - 1] in (";", "{", "}")

    def header_end(i):
        """The index of the `{` that opens the body of a type or extension header starting at `i` (or n)."""
        depth = 0
        while i < n:
            if tokens[i] in "([":
                depth += 1
            elif tokens[i] in ")]":
                depth -= 1
            elif tokens[i] == "{" and depth == 0:
                return i
            i += 1
        return n

    def parse_scope(i, chain, type_decl, enclosing_kind):
        depth, siblings = 0, []
        while i < n:
            token = tokens[i]
            if token == "}":
                close = i
                break
            if token in "([":
                depth += 1
                i += 1
                continue
            if token in ")]":
                depth = max(0, depth - 1)
                i += 1
                continue
            if token == "{":
                i = skip_group(i, "{", "}")
                continue
            if token in ("#if", "#elseif", "#else", "#endif", "#warning", "#error"):
                line = lines[i]
                while i < n and lines[i] == line:
                    i += 1
                continue
            if depth == 0 and starts_statement(i):
                result = parse_declaration(i, chain, type_decl, enclosing_kind, siblings)
                if result:
                    i = result
                    continue
            i += 1
        else:
            close = n
        for index, decl in enumerate(siblings):
            if decl.end is None:
                nxt = siblings[index + 1].start if index + 1 < len(siblings) else close
                decl.end = max(nxt, decl.start + 1)
        return min(close + 1, n) if close < n else n

    def parse_declaration(i, chain, type_decl, enclosing_kind, siblings):
        j, mods, attrs = i, set(), []
        while j < n:
            token = tokens[j]
            if token.startswith("@") and len(token) > 1:
                attrs.append(token)
                j += 1
                if j < n and tokens[j] == "(" and lines[j] == lines[j - 1]:
                    j = skip_group(j, "(", ")")
                continue
            if token in MODIFIERS or (token == "class" and j + 1 < n and (tokens[j + 1] in MODIFIERS or tokens[j + 1] in ("func", "var", "let", "subscript"))):
                mods.add(token)
                j += 1
                if token in PAREN_MODIFIERS and j < n and tokens[j] == "(":
                    j = skip_group(j, "(", ")")
                continue
            break
        if j >= n or tokens[j] not in DECL_KEYWORDS:
            return None
        keyword = tokens[j]
        if keyword == "case" and enclosing_kind != "enum":
            return None
        if keyword in ("init", "deinit", "subscript") and enclosing_kind is None:
            return None

        def make(kind, name, at):
            decl = Declaration(kind, name, file, lines[at], i if kind != "case" else at)
            decl.mods, decl.attrs = mods, attrs
            decl.owner_chain = chain
            decl.owner_type = chain[-1] if chain else None
            decl.inherits = []
            decl.detail = enclosing_kind or ""
            decl.extension = type_decl is not None and type_decl.extension
            file.declarations.append(decl)
            siblings.append(decl)
            return decl

        if keyword in TYPE_KEYWORDS:
            name = tokens[j + 1] if j + 1 < n else ""
            if not IDENTIFIER.match(name):
                return None
            file.ignored.add(j + 1)
            brace = header_end(j + 2)
            decl = make(keyword, name, j + 1)
            decl.inherits = conformances(tokens, j + 2, brace)
            decl.end = None
            if brace < n:
                end = parse_scope(brace + 1, chain + (name,), decl, keyword)
                decl.end = end
                return end
            return brace
        if keyword == "extension":
            brace = header_end(j + 1)
            words = []
            for k in range(j + 1, brace):
                if tokens[k] in (":", "where"):
                    break
                words.append(tokens[k])
            idents = [t for t in words if IDENTIFIER.match(t)]
            name = idents[-1] if idents else ""
            for k in range(j + 1, brace):
                file.ignored.add(k)
            protocols = conformances(tokens, j + 1, brace)
            file.extension_edges.append((name, protocols))
            fake = Declaration("extension", name, file, lines[j], i)
            fake.inherits, fake.extension = protocols, True
            fake.attrs, fake.mods = attrs, mods
            if brace < n:
                end = parse_scope(brace + 1, chain + (name,), fake, "extension")
                return end
            return brace
        if keyword in ("func", "var", "let", "typealias", "associatedtype"):
            name = tokens[j + 1] if j + 1 < n else ""
            if keyword == "func" and not IDENTIFIER.match(name):
                decl = make("operator", name, j + 1)
                file.ignored.add(j + 1)
                return j + 2
            if not IDENTIFIER.match(name):
                return None
            file.ignored.add(j + 1)
            kind = {"let": "var", "associatedtype": "associatedtype"}.get(keyword, keyword)
            decl = make(kind, name, j + 1)
            if keyword == "func":
                mark_parameters(j + 2, file)
            elif keyword in ("var", "let"):
                decl.detail = enclosing_kind or "top"
                decl.stored = is_stored(j + 1)
            return j + 2
        if keyword in ("init", "subscript", "deinit"):
            decl = make(keyword, keyword, j)
            file.ignored.add(j)
            if keyword in ("init", "subscript"):
                decl.params = mark_parameters(j + 1, file)
            return j + 1
        if keyword == "case":
            k = j + 1
            while k < n:
                name = tokens[k]
                if not IDENTIFIER.match(name):
                    break
                file.ignored.add(k)
                make("case", name, k)
                k += 1
                if k < n and tokens[k] == "(":
                    k = skip_group(k, "(", ")")
                if k < n and tokens[k] == "=":
                    k += 1
                    depth = 0
                    while k < n:
                        if tokens[k] in "([":
                            depth += 1
                        elif tokens[k] in ")]":
                            depth -= 1
                        elif depth == 0 and (tokens[k] in (",", "}") or lines[k] != lines[k - 1]):
                            break
                        k += 1
                if k < n and tokens[k] == ",":
                    k += 1
                    continue
                break
            return k
        return None

    def mark_parameters(i, file):
        """Marks the parameter names of the parameter list that opens at or after `i` (a function's generics may come first) as
        declarations and returns the parameters as (label, has a default, is variadic) or None."""
        while i < n and tokens[i] != "(":
            if tokens[i] in ("{", "}") or (i > 0 and lines[i] != lines[i - 1] and tokens[i] in DECL_KEYWORDS | MODIFIERS):
                return None
            i += 1
        depth, angle, i, params, current = 1, 0, i + 1, [], []
        while i < n and depth:
            token = tokens[i]
            if token in ("(", "["):
                depth += 1
            elif token in (")", "]"):
                depth -= 1
            elif token == "{":
                i = skip_group(i, "{", "}")
                continue
            elif depth == 1 and token == "<":
                angle += 1
            elif depth == 1 and token == ">":
                angle -= 1
            elif depth == 1 and IDENTIFIER.match(token):
                if i + 1 < n and tokens[i + 1] == ":":
                    file.ignored.add(i)
                elif i + 2 < n and IDENTIFIER.match(tokens[i + 1]) and tokens[i + 2] == ":":
                    file.ignored.update((i, i + 1))
            if depth == 1 and angle == 0 and token == ",":
                params.append(current)
                current = []
            elif depth >= 1 and not (depth == 1 and token == ")"):
                current.append(token)
            i += 1
        if current:
            params.append(current)
        result = []
        for words in params:
            label = words[0] if words and IDENTIFIER.match(words[0]) else None
            result.append((label, "=" in words, "..." in words))
        return result

    def is_stored(i):
        """Whether the property whose name is at `i` stores a value (an initial value or no accessor block) rather than computes one."""
        depth, k = 0, i + 1
        while k < n:
            token = tokens[k]
            if token in ("(", "["):
                depth += 1
            elif token in (")", "]"):
                depth -= 1
            elif depth == 0:
                if token == "=":
                    return True
                if token == "{":
                    return False
                if token in (";", "}") or (lines[k] != lines[k - 1] and tokens[k] in DECL_KEYWORDS | MODIFIERS or tokens[k].startswith("@")):
                    return True
            k += 1
        return True

    parse_scope(0, (), None, None)


def mark_labels_and_writes(file):
    """Call labels `f(label: x)` and the left side of `self.name = x` are not references."""
    tokens, n = file.tokens, len(file.tokens)
    stack = []
    for i, token in enumerate(tokens):
        if token in "([{":
            stack.append(token)
        elif token in ")]}":
            if stack:
                stack.pop()
        elif (IDENTIFIER.match(token) and i + 1 < n and tokens[i + 1] == ":" and (i + 2 >= n or tokens[i + 2] != ":") and i > 0
              and tokens[i - 1] in ("(", ",") and stack and stack[-1] == "("):
            file.ignored.add(i)
        elif token == "=" and i >= 3 and tokens[i - 3] == "self" and tokens[i - 2] == "." and IDENTIFIER.match(tokens[i - 1]):
            if i + 1 >= n or tokens[i + 1] != "=":
                file.ignored.add(i - 1)


def git_files():
    done = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT, stdout=subprocess.PIPE, text=True, errors="replace", check=True)
    return sorted(path for path in done.stdout.split("\0") if path and os.path.isfile(os.path.join(ROOT, path)))


def is_test_path(path):
    return any(part == "Tests" or part.endswith("TestSupport") for part in path.split("/"))


def package_of(path):
    """The compilation unit a file belongs to. The app target compiles the app's executable folder together with deployment/Sources."""
    if path.startswith("app/Sources/OpenConnectionApp/"):
        return "deployment"
    return path.split("/")[0]


def package_visibility():
    """`package -> the packages whose declarations it can name`: itself, its `.package(path:)` dependencies, transitively. The
    deployment package assembles every extension, so it sees them all."""
    direct = {}
    for path in git_files():
        if path.endswith("/Package.swift") and path.count("/") == 1:
            with open(os.path.join(ROOT, path), encoding="utf-8") as handle:
                direct[package_of(path)] = set(re.findall(r'\.package\(path:\s*"\.\./([\w-]+)"\)', handle.read()))
    direct["deployment"] = set(direct)
    visible = {}
    for name in direct:
        seen, stack = {name}, [name]
        while stack:
            for dependency in direct.get(stack.pop(), ()):
                if dependency not in seen:
                    seen.add(dependency)
                    stack.append(dependency)
        visible[name] = seen
    return visible


def load_allowlist():
    entries, problems = [], []
    if not os.path.exists(ALLOWLIST):
        return entries, problems
    with open(ALLOWLIST, encoding="utf-8") as handle:
        for number, line in enumerate(handle, 1):
            text = line.strip()
            if not text or text.startswith("#"):
                continue
            pattern, _, reason = text.partition(" | ")
            if not pattern.strip() or not reason.strip():
                problems.append(f"{os.path.relpath(ALLOWLIST, ROOT)}:{number}: needs `<pattern> | <reason>`")
                continue
            entries.append((pattern.strip(), reason.strip(), number))
    return entries, problems


def initializer_call(tokens, i, type_names):
    """If the identifier at `i` starts an initializer call (`Type(...)`, `Type<...>(...)`, `.init(...)`, `self.init(...)`), returns
    (type name or None, argument labels, trailing closure); a bare `.init` or `Type.init` without a call returns (name, None, False)."""
    token, n = tokens[i], len(tokens)
    if token == "init" and i > 0 and tokens[i - 1] == ".":
        before = tokens[i - 2] if i > 1 else ""
        if before[:1].isupper() and before not in type_names:
            return None  # `String.init(...)`: a framework type
        name = before if before in type_names else None
        start = i + 1
    elif token in type_names or token == "Self":
        name, start = (token if token != "Self" else None), i + 1
        if start < n and tokens[start] == "<":
            depth = 0
            while start < n:
                depth += (tokens[start] == "<") - (tokens[start] == ">")
                start += 1
                if depth == 0:
                    break
    else:
        return None
    if start < n and tokens[start] == "{" and token != "init":
        return (name, (), True)  # `Type { ... }`: an initializer that takes only a trailing closure (or a type's body: harmless)
    if start >= n or tokens[start] != "(":
        return (name, None, False) if token == "init" else None
    labels, depth, k, first = [], 0, start, True
    while k < n:
        t = tokens[k]
        if t in "([{":
            depth += 1
            if depth == 1:
                k += 1
                first = True
                continue
        elif t in ")]}":
            depth -= 1
            if depth == 0:
                break
        if depth == 1 and (first or tokens[k - 1] == ","):
            if t != ")":
                labels.append(t if IDENTIFIER.match(t) and k + 1 < n and tokens[k + 1] == ":" else None)
            first = False
        k += 1
    trailing = k + 1 < n and tokens[k + 1] == "{"
    return (name, tuple(labels), trailing)


def initializer_matches(params, call):
    """Whether a call with these argument labels can reach an initializer with these parameters."""
    name, labels, trailing = call
    if labels is None:
        return True
    position = 0
    for label in labels:
        while position < len(params) and not (params[position][0] == label or (label is None and params[position][0] == "_")):
            if not params[position][1]:
                return False
            position += 1
        if position == len(params):
            return False
        position += 1
    # A `{` after the call is a trailing closure or the body of an `if`: either reading may be the right one.
    return all(parameter[1] for parameter in params[position:]) or (trailing and position < len(params))


def analyse(verbose=False):
    paths = [path for path in git_files() if path.endswith(".swift") and os.path.basename(path) != "Package.swift"]
    files = []
    for path in paths:
        file = SourceFile(path, is_test_path(path))
        parse(file)
        mark_labels_and_writes(file)
        files.append(file)
    declarations = [decl for file in files for decl in file.declarations]

    # What each type conforms to, over its declaration and every extension of it.
    conforms = defaultdict(set)
    protocols_objc, repo_protocols, associated = set(), set(), set(ASSOCIATED_TYPE_NAMES)
    raw_typed = set()
    for decl in declarations:
        if decl.kind in TYPE_KEYWORDS:
            conforms[decl.name].update(decl.inherits)
            if decl.kind == "protocol":
                repo_protocols.add(decl.name)
                if "@objc" in decl.attrs:
                    protocols_objc.add(decl.name)
            if decl.kind == "enum" and any(name in RAW_TYPES for name in decl.inherits):
                raw_typed.add(decl.name)
        elif decl.kind == "associatedtype":
            associated.add(decl.name)
    for file in files:
        for name, protocols in file.extension_edges:
            conforms[name].update(protocols)
    type_attrs = {}
    for decl in declarations:
        if decl.kind in TYPE_KEYWORDS:
            type_attrs.setdefault(decl.name, set()).update(decl.attrs)
    for name, protocols in list(conforms.items()):  # inherited conformances: a protocol that refines a framework protocol
        stack, seen = list(protocols), set()
        while stack:
            current = stack.pop()
            if current in seen:
                continue
            seen.add(current)
            stack.extend(conforms.get(current, ()))
        conforms[name] = seen

    objc_names = {decl.name for decl in declarations if decl.owner_type in protocols_objc}
    unknown = set()

    def exemption(decl):
        """The rule that makes a declaration a root, or ''."""
        if decl.file.is_test:
            return ""
        attrs = set(decl.attrs)
        owner = decl.owner_type
        if attrs & OBJC_ATTRIBUTES:
            return "objc or entry point"
        if "override" in decl.mods or "dynamic" in decl.mods:
            return "override or dynamic"
        if decl.kind == "operator" or decl.name == "callAsFunction":
            return "operator"
        if decl.name == "module" and decl.owner_type == "Bundle":
            return "package resource accessor"
        if decl.kind == "associatedtype" or (decl.kind == "typealias" and decl.name in associated):
            return "associated type"
        if owner is not None:
            owner_attrs = type_attrs.get(owner, set())
            if decl.name == "main" and "@main" in owner_attrs:
                return "entry point"
            if "@objcMembers" in owner_attrs or owner in protocols_objc:
                return "objc members"
            if owner_attrs & {"@propertyWrapper", "@resultBuilder", "@dynamicMemberLookup"}:
                return "wrapper or builder"
            kinds = conforms.get(owner, set())
            if kinds & protocols_objc and decl.name in objc_names:
                return "witness of an objc protocol"
            if "CodingKey" in kinds:
                return "coding key"
            if decl.kind == "case" and (owner in raw_typed or kinds & {"CaseIterable", "Codable", "Decodable", "Encodable"}):
                return "raw, iterable or coded case"
            if decl.kind == "var" and decl.stored and decl.detail in ("struct", "class", "actor", "enum", "extension"):
                if "static" not in decl.mods and kinds & SYNTHESISING:
                    return "synthesised conformance"
            for protocol in kinds:
                if protocol in repo_protocols or protocol in type_attrs:
                    continue
                required = FRAMEWORK_PROTOCOLS.get(protocol)
                if required is None:
                    unknown.add(protocol)
                    return f"framework contract {protocol}"
                if decl.name in required:
                    return f"framework requirement of {protocol}"
        elif decl.file.is_main:
            return "script top level"
        return ""

    for decl in declarations:
        reason = exemption(decl)
        decl.exempt, decl.exempt_reason = bool(reason), reason

    # Names that generated files refer to.
    named = set()
    for path in git_files():
        if path.endswith(NAME_SOURCE_SUFFIXES) or path in NAME_SOURCE_FILES:
            with open(os.path.join(ROOT, path), encoding="utf-8", errors="replace") as handle:
                named.update(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", handle.read()))

    # Owner of every token: the innermost declaration whose range holds it.
    by_name = defaultdict(list)
    for decl in declarations:
        by_name[decl.name].append(decl)
    for decl in declarations:
        if decl.kind in TYPE_KEYWORDS and decl.name in named and not decl.file.is_test:
            decl.exempt, decl.exempt_reason = True, "named by a plist or the project generator"
        if decl.kind == "func" and decl.owner_type is None and decl.name in named and not decl.file.is_test:
            decl.exempt, decl.exempt_reason = True, "named by a plist or the project generator"

    # A reference is (name, mode, qualifier): `bare` (an unqualified name, which can only reach a member of the enclosing types and
    # their ancestors), `self`, `type` (`Type.name`) or `any` (`value.name`, `.name`, which could be any type's member).
    type_names = {decl.name for decl in declarations if decl.kind in TYPE_KEYWORDS}
    type_names |= {name for file in files for name, _ in file.extension_edges}  # a framework type the repository extends is known too
    prod_edges = defaultdict(set)  # declaration -> references inside it
    prod_roots = set()  # references outside every declaration of production files
    test_refs = set()  # (reference, scope) for every reference in test files
    scopes = {}

    def ancestors(names):
        closure = set(names)
        for name in names:
            closure |= conforms.get(name, set())
        return frozenset(closure)

    for file in files:
        ranges = sorted((d for d in file.declarations if d.end is not None), key=lambda d: (d.start, -d.end))
        stack, owner_at, pointer = [], [None] * len(file.tokens), 0
        for i in range(len(file.tokens)):
            while stack and stack[-1].end <= i:
                stack.pop()
            while pointer < len(ranges) and ranges[pointer].start <= i:
                stack.append(ranges[pointer])
                pointer += 1
            owner_at[i] = stack[-1] if stack else None
        tokens, package = file.tokens, package_of(file.path)
        for i, token in enumerate(tokens):
            if i in file.ignored or not IDENTIFIER.match(token):
                continue
            if i + 1 < len(tokens) and tokens[i + 1] in WRITE_OPERATORS and (
                    i == 0 or file.lines[i] != file.lines[i - 1] or tokens[i - 1] in ("{", "}", ";") or (tokens[i - 1] == "." and tokens[i - 2] == "self")):
                continue
            if i > 0 and tokens[i - 1] in ("var", "let"):
                continue
            mode, qualifier = "bare", None
            if i > 0 and tokens[i - 1] == ".":
                before = tokens[i - 2] if i > 1 else ""
                if before in ("self", "Self", "super"):
                    mode = "self"
                elif before in type_names:
                    mode, qualifier = "type", before
                elif before[:1].isupper() and len(before) > 2:
                    mode = "external"  # `Date.now`, `Module.function`: a framework's static member, or a top-level function of a module
                elif before in ("?", "!", ">", "\\"):
                    mode = "any"  # `value?.name`, `condition ? .name : ...` and the key path `\.name`: the tokens do not say which
                elif (IDENTIFIER.match(before) and before not in KEYWORDS) or before in (")", "]", "}") or before[:1].isdigit():
                    mode = "instance"  # `value.name`
                else:
                    mode = "implicit"  # `.name`: a static member or a case of the type the context names
            owner = owner_at[i]
            chain = (owner.owner_chain + ((owner.name,) if owner.kind in TYPE_KEYWORDS else ())) if owner else ()
            scope = scopes.get((chain, package))
            if scope is None:
                scope = scopes[(chain, package)] = (ancestors(chain), package)
            references = []
            if token != "init":
                for name in ((token, token[1:]) if token.startswith("_") and len(token) > 1 else (token,)):
                    references.append((name, mode, qualifier))
            call = initializer_call(tokens, i, type_names)
            if call is not None:
                references.append(("init", "initcall", call))
            for reference in references:
                if file.is_test:
                    test_refs.add((reference, scope))
                elif owner is None:
                    prod_roots.add((reference, scope))
                else:
                    prod_edges[owner].add((reference, scope))
        for name, protocols in file.extension_edges:
            if not file.is_test:
                prod_edges[("type", name)].update(
                    ((protocol, "any", None), (frozenset(), package_of(file.path))) for protocol in protocols)

    type_parts = defaultdict(list)  # initializers, subscripts and deinit live and die with their type
    for decl in declarations:
        if decl.kind in ("subscript", "deinit") and decl.owner_type:
            type_parts[decl.owner_type].append(decl)

    visible = package_visibility()

    def reaches(decl, reference, scope):
        name, mode, qualifier = reference
        scope, package = scope
        if package_of(decl.path) not in visible.get(package, (package,)):
            return False
        if decl.kind == "init":
            if mode != "initcall":
                return False
            call_type, labels, _trailing = qualifier
            if call_type is not None and call_type != decl.owner_type and call_type not in conforms.get(decl.owner_type, ()) and decl.owner_type not in conforms.get(call_type, ()):
                return False
            return decl.params is None or any(p[2] for p in decl.params) or initializer_matches(decl.params, qualifier)
        if decl.kind in TYPE_KEYWORDS or decl.owner_type is None or decl.kind not in ("func", "var", "case", "typealias"):
            return True  # a type, a top-level declaration (`Module.name` reaches it) or an initializer
        if mode == "any":
            return True
        if mode == "external":
            return False
        is_static = "static" in decl.mods or "class" in decl.mods or decl.kind in ("case", "typealias")
        if mode == "instance":
            return not is_static
        if mode == "implicit":
            return is_static
        if mode == "type":
            return decl.owner_type == qualifier or decl.owner_type in conforms.get(qualifier, ())
        return decl.owner_type in scope

    def reach(extra):
        live, queue = set(), []

        def mark(decl):
            if id(decl) not in live:
                live.add(id(decl))
                queue.append(decl)

        def visit(reference, scope):
            for decl in by_name.get(reference[0], ()):
                if reaches(decl, reference, scope):
                    mark(decl)

        for reference, scope in prod_roots:
            visit(reference, scope)
        for reference, scope in extra:
            visit(reference, scope)
        for decl in declarations:
            if decl.exempt and not decl.file.is_test:
                mark(decl)
        while queue:
            decl = queue.pop()
            for reference, scope in prod_edges.get(decl, ()):
                visit(reference, scope)
            if decl.owner_type in repo_protocols and decl.kind in ("func", "var", "typealias"):
                for witness in by_name.get(decl.name, ()):  # a requirement in use: its witnesses (in any package) are in use
                    if witness.owner_type and (witness.owner_type == decl.owner_type or decl.owner_type in conforms.get(witness.owner_type, ())):
                        mark(witness)
            if decl.kind in TYPE_KEYWORDS:
                for reference, scope in prod_edges.get(("type", decl.name), ()):
                    visit(reference, scope)
                for part in type_parts.get(decl.name, ()):
                    mark(part)
        return live

    analyse.edges = (prod_edges, prod_roots)
    live_prod = reach(())
    live_any = reach(test_refs)
    return files, declarations, live_prod, live_any, unknown, repo_protocols


def main(arguments):
    show_all, verbose = "--all" in arguments, "--verbose" in arguments
    files, declarations, live_prod, live_any, unknown, _ = analyse(verbose)
    findings = []
    for decl in declarations:
        if decl.file.is_test or decl.kind in ("operator",) or id(decl) in live_prod:
            continue
        if decl.kind in ("deinit", "subscript"):
            continue
        findings.append((decl, "test-only" if id(decl) in live_any else "dead"))
    reported_types = {decl.name for decl, _ in findings if decl.kind in TYPE_KEYWORDS}
    findings = [item for item in findings if not any(name in reported_types for name in item[0].owner_chain)]
    findings.sort(key=lambda item: (item[0].path, item[0].line))
    entries, problems = load_allowlist()
    used = set()
    reported, allowed = [], []
    for decl, state in findings:
        match = next((entry for entry in entries if fnmatch.fnmatchcase(decl.key, entry[0])), None)
        if match:
            used.add(match[2])
            allowed.append((decl, state, match[1]))
        else:
            reported.append((decl, state))
    for pattern, reason, number in entries:
        if number not in used:
            problems.append(f"{os.path.relpath(ALLOWLIST, ROOT)}:{number}: matches no finding: {pattern}")
    for decl, state in reported:
        print(f"{decl.path}:{decl.line}: {state:9} {decl.kind} {decl.qualified}")
    if show_all:
        for decl, state, reason in allowed:
            print(f"{decl.path}:{decl.line}: allowed   {decl.kind} {decl.qualified}  ({state}; {reason})")
    if verbose:
        print("framework protocols read as contracts: " + ", ".join(sorted(unknown)))
    for problem in problems:
        print(problem)
    production = sum(1 for d in declarations if not d.file.is_test)
    print(f"\nDead-code scan: {production} production declarations in {sum(1 for f in files if not f.is_test)} files; "
          f"{sum(1 for _, s in reported if s == 'dead')} dead and {sum(1 for _, s in reported if s == 'test-only')} test-only without a reason, "
          f"{len(allowed)} allowlisted, {len(problems)} allowlist problems.")
    return 1 if reported or problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
