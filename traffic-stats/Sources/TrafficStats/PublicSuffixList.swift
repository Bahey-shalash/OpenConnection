import Foundation
import CryptoKit

/// Public Suffix List reader: finds the registrable domain ("eTLD+1") of a hostname.
///
/// Implements the published algorithm: a rule is a sequence of labels; `*` matches exactly one label; a rule starting
/// with `!` is an exception. Among all matching rules an exception wins, otherwise the one with the most labels;
/// with no match the implicit rule `*` applies (the last label is the suffix). For an exception rule the public
/// suffix is the rule without its leftmost label. The registrable domain is the public suffix plus one label.
///
/// The list data is third-party (Mozilla Public License 2.0). This is our own parser.
public struct PublicSuffixList: Sendable {
    struct Rule: Sendable { var isPrivate: Bool }

    var normal: [String: Rule] = [:]  // "co.uk"
    var wildcard: [String: Rule] = [:]  // "*.ck" stored as "ck"
    var exception: [String: Rule] = [:]  // "!www.ck" stored as "www.ck"
    public private(set) var ruleCount = 0

    /// Which section of the list a suffix may come from.
    public enum Sections: Sendable { case icannOnly, includingPrivate }

    public init() {}

    /// Parses the list text. Unicode rules are stored in ACE (`xn--`) form so they match ASCII hostnames.
    public init(parsing text: String) {
        var isPrivate = false
        var text = text
        let big = text.utf8.count > 50_000
        if big {
            normal.reserveCapacity(10_500)
            wildcard.reserveCapacity(128)
            exception.reserveCapacity(128)
        }
        // The real list has about 16,000 lines. Plain ASCII ones (nearly all) are read straight from the UTF-8 bytes; creating a String per
        // line, per trimmed copy and per split piece left megabytes of garbage behind in a process that stays up for months. A line with
        // other characters, and a text with Unicode line separators, takes the original path below.
        let handled: Bool = text.withUTF8 { bytes in
            // U+0085, U+2028 and U+2029 also end a line for `isNewline`.
            for i in 0..<bytes.count {
                if bytes[i] == 0xC2, i + 1 < bytes.count, bytes[i + 1] == 0x85 { return false }
                if bytes[i] == 0xE2, i + 2 < bytes.count, bytes[i + 1] == 0x80, bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9 { return false }
            }
            var start = 0
            while start < bytes.count {
                var end = start
                var ascii = true
                while end < bytes.count, !(bytes[end] >= 0x0A && bytes[end] <= 0x0D) {
                    if bytes[end] >= 0x80 { ascii = false }
                    end += 1
                }
                var lo = start
                var hi = end
                defer { start = end + 1 }
                if !ascii {
                    handle(String(decoding: bytes[lo..<hi], as: UTF8.self), &isPrivate)
                    continue
                }
                while lo < hi, bytes[lo] == 0x20 || bytes[lo] == 0x09 { lo += 1 }
                while hi > lo, bytes[hi - 1] == 0x20 || bytes[hi - 1] == 0x09 { hi -= 1 }
                if lo == hi { continue }
                if bytes[lo] == 0x2F, lo + 1 < hi, bytes[lo + 1] == 0x2F {
                    // Comment: only the section markers matter.
                    if bytes[lo..<hi].contains(0x3D) { handle(String(decoding: bytes[lo..<hi], as: UTF8.self), &isPrivate) }
                    continue
                }
                var tokenEnd = lo
                while tokenEnd < hi, bytes[tokenEnd] != 0x20, bytes[tokenEnd] != 0x09 { tokenEnd += 1 }
                add(token: String(decoding: bytes[lo..<tokenEnd], as: UTF8.self), isPrivate: isPrivate)
            }
            return true
        }
        if !handled {
            isPrivate = false
            normal = [:]
            wildcard = [:]
            exception = [:]
            ruleCount = 0
            for rawLine in text.split(whereSeparator: \.isNewline) { handle(String(rawLine), &isPrivate) }
        }
    }

    /// One line, the general way (any Unicode whitespace and line content).
    private mutating func handle(_ rawLine: String, _ isPrivate: inout Bool) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("//") {
            if line.contains("===BEGIN PRIVATE DOMAINS===") {
                isPrivate = true
            } else if line.contains("===END PRIVATE DOMAINS===") || line.contains("===BEGIN ICANN DOMAINS===") {
                isPrivate = false
            }
            return
        }
        // A rule is the first whitespace-delimited token.
        guard let token = line.split(whereSeparator: \.isWhitespace).first.map(String.init), !token.isEmpty else { return }
        add(token: token, isPrivate: isPrivate)
    }

    private mutating func add(token: String, isPrivate: Bool) {
        var body = token
        var isException = false
        if body.hasPrefix("!") {
            isException = true
            body.removeFirst()
        }
        var isWildcard = false
        if body.hasPrefix("*.") {
            isWildcard = true
            body.removeFirst(2)
        }
        guard let ace = Self.aceHost(body), !ace.isEmpty, !ace.contains("*"), !ace.contains("!") else { return }
        let rule = Rule(isPrivate: isPrivate)
        if isException { exception[ace] = rule } else if isWildcard { wildcard[ace] = rule } else { normal[ace] = rule }
        ruleCount += 1
    }

    // MARK: Lookup

    /// The part of `host` that is a public suffix (for example `co.uk` for `www.bbc.co.uk`), or nil for IP literals,
    /// empty or malformed names.
    public func publicSuffix(of host: String, sections: Sections = .icannOnly) -> String? {
        guard let labels = Self.labels(of: host) else { return nil }
        return labels[suffixStart(labels, sections)...].joined(separator: ".")
    }

    /// The registrable domain (`bbc.co.uk` for `www.bbc.co.uk`). Nil when `host` is itself a public suffix, a single
    /// label, an IP literal or malformed.
    public func registrableDomain(of host: String, sections: Sections = .icannOnly) -> String? {
        guard let labels = Self.labels(of: host) else { return nil }
        let start = suffixStart(labels, sections)
        guard start >= 1 else { return nil }
        return labels[(start - 1)...].joined(separator: ".")
    }

    /// Whether `host` is itself a public suffix that the list names, so that sites of different owners lie directly below it (`co.uk`).
    /// Made for a check of every line of a long list: `registrableDomain` says the same of a name with a dot, and builds all its parts.
    public func isPublicSuffix(_ host: String, sections: Sections = .icannOnly) -> Bool {
        func allowed(_ rule: Rule?) -> Bool { rule.map { sections == .includingPrivate || !$0.isPrivate } ?? false }
        if allowed(exception[host]) { return false }
        if allowed(normal[host]) { return true }
        guard let dot = host.firstIndex(of: ".") else { return false }
        return allowed(wildcard[String(host[host.index(after: dot)...])])
    }

    func suffixStart(_ labels: [String], _ sections: Sections) -> Int {
        func allowed(_ r: Rule) -> Bool { sections == .includingPrivate || !r.isPrivate }
        let n = labels.count
        // suffixes[i] is labels[i...] joined with dots, built once from the right.
        var suffixes = [String](repeating: "", count: n)
        suffixes[n - 1] = labels[n - 1]
        if n > 1 { for i in stride(from: n - 2, through: 0, by: -1) { suffixes[i] = labels[i] + "." + suffixes[i + 1] } }
        // Exception rules prevail over everything else.
        for i in 0..<n where exception[suffixes[i]].map(allowed) == true { return min(i + 1, n - 1) }
        // Otherwise the matching rule with the most labels, i.e. the smallest start index.
        for i in 0..<n {
            if normal[suffixes[i]].map(allowed) == true { return i }
            if i + 1 < n, wildcard[suffixes[i + 1]].map(allowed) == true { return i }
        }
        return n - 1  // implicit "*" rule
    }

    /// Lowercase ACE labels, or nil for IP literals, empty labels and over-long names.
    static func labels(of host: String) -> [String]? {
        var h = host.trimmingCharacters(in: .whitespaces)
        if h.hasSuffix(".") { h.removeLast() }
        guard !h.isEmpty, h.utf8.count <= 1024, let ace = aceHost(h) else { return nil }
        if ace.contains(":") { return nil }  // IPv6 literal
        let parts = ace.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty }), parts.count <= 127 else { return nil }
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) { return nil }  // IPv4 literal
        return parts
    }

    /// Lowercase, NFC, each non-ASCII label converted to `xn--` Punycode. Dots U+3002/U+FF0E/U+FF61 are separators.
    static func aceHost(_ s: String) -> String? {
        if s.utf8.allSatisfy({ $0 < 0x80 }) { return s.lowercased() }  // fast path: plain ASCII needs no mapping
        let mapped = s.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "\u{3002}", with: ".").replacingOccurrences(of: "\u{FF0E}", with: ".").replacingOccurrences(of: "\u{FF61}", with: ".")
        var out: [String] = []
        for label in mapped.split(separator: ".", omittingEmptySubsequences: false) {
            if label.allSatisfy(\.isASCII) {
                out.append(String(label))
                continue
            }
            guard let p = Punycode.encode(Array(label.unicodeScalars)) else { return nil }
            out.append("xn--" + p)
        }
        return out.joined(separator: ".")
    }

    // MARK: Bundled copy

    public struct Source: Codable, Sendable, Equatable {
        public var file: String
        public var sourceURL: String
        public var sha256: String
        public var bytes: Int
        public var listVersion: String
        public var listCommit: String
        public var downloadedOn: String
        public var license: String
    }

    public enum LoadError: Error, Equatable { case missingResource, hashMismatch(expected: String, actual: String), sizeMismatch, notUTF8 }

    /// Metadata recorded when the copy in `bundle` was downloaded.
    static func source(in bundle: Bundle) throws -> Source {
        guard let url = bundle.url(forResource: "public_suffix_list.source", withExtension: "json") else { throw LoadError.missingResource }
        return try JSONDecoder().decode(Source.self, from: Data(contentsOf: url))
    }

    /// Loads the pinned list from the package resources and verifies its SHA-256 against the recorded value.
    public static func loadBundled() throws -> PublicSuffixList { try load(from: .module) }
    /// The same from another bundle that carries the two files, for a program that ships inside the app.
    public static func load(from bundle: Bundle) throws -> PublicSuffixList {
        let source = try source(in: bundle)
        guard let url = bundle.url(forResource: "public_suffix_list", withExtension: "dat") else { throw LoadError.missingResource }
        let data = try Data(contentsOf: url)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == source.sha256 else { throw LoadError.hashMismatch(expected: source.sha256, actual: actual) }
        guard data.count == source.bytes else { throw LoadError.sizeMismatch }
        guard let text = String(data: data, encoding: .utf8) else { throw LoadError.notUTF8 }
        return PublicSuffixList(parsing: text)
    }

    /// The verified bundled list, or nil when the resource is missing or fails its hash check.
    public static let bundled: PublicSuffixList? = try? loadBundled()
}

/// RFC 3492 Punycode encoder (label payload only, without the `xn--` prefix).
enum Punycode {
    static func encode(_ input: [Unicode.Scalar]) -> String? {
        let base = 36
        let tMin = 1
        let tMax = 26
        let skew = 38
        let damp = 700
        var n = 128
        var delta = 0
        var bias = 72
        var output = input.filter { $0.isASCII }.map { Character($0) }
        let b = output.count
        var h = b
        if b > 0 { output.append("-") }
        func digit(_ d: Int) -> Character { Character(UnicodeScalar(UInt8(d < 26 ? 97 + d : 22 + d))) }
        func adapt(_ d: Int, _ points: Int, _ first: Bool) -> Int {
            var delta = first ? d / damp : d / 2
            delta += delta / points
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 {
                delta /= base - tMin
                k += base
            }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        while h < input.count {
            guard let m = input.map({ Int($0.value) }).filter({ $0 >= n }).min() else { return nil }
            let (inc, o1) = (m - n).multipliedReportingOverflow(by: h + 1)
            let (nd, o2) = delta.addingReportingOverflow(inc)
            if o1 || o2 { return nil }
            delta = nd
            n = m
            for c in input {
                let v = Int(c.value)
                if v < n {
                    delta += 1
                    if delta == Int.max { return nil }
                }
                if v == n {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, h + 1, h == b)
                    delta = 0
                    h += 1
                }
            }
            delta += 1
            n += 1
        }
        return String(output)
    }
}

extension DomainGrouping {
    /// The domain a host is counted under when the adapter gives none. IP literals stay whole.
    func domain(of host: String) -> String {
        let h = host.lowercased()
        if h.contains(":") || h.allSatisfy({ $0.isNumber || $0 == "." }) { return h }
        switch self {
        case .publicSuffixList, .publicSuffixListIncludingPrivate:
            if let list = PublicSuffixList.bundled, let d = list.registrableDomain(of: h, sections: self == .publicSuffixList ? .icannOnly : .includingPrivate)
            {
                return d
            }
            if PublicSuffixList.bundled != nil { return h.hasSuffix(".") ? String(h.dropLast()) : h }  // a bare suffix or one label
        case .lastTwoLabels: break
        }
        let labels = h.split(separator: ".")
        return labels.count <= 2 ? h : labels.suffix(2).joined(separator: ".")
    }
}
