import Foundation
import CryptoKit
import PolicyCore

// MARK: shared helpers

enum ListText {
    static let maxBytes = FetchLimits.maximumListBytes
    static let maxLineBytes = 4096

    /// UTF-8 text with an optional BOM removed, split into lines (CR, LF and CRLF).
    static func lines(_ data: Data) throws -> [String] {
        guard data.count <= maxBytes, var text = String(data: data, encoding: .utf8) else {
            throw PolicyError.invalid("List must be UTF-8 and at most 16 MiB")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return splitLines(text)
    }

    /// Splits on CRLF, LF and CR, one break each. `components(separatedBy: .newlines)` would split CR and LF of a CRLF separately.
    static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        var previousWasCR = false
        for character in text.unicodeScalars {
            if character == "\n" && previousWasCR {
                previousWasCR = false
                continue
            }
            previousWasCR = character == "\r"
            if character == "\r" || character == "\n" || character == "\u{2028}" || character == "\u{2029}" || character == "\u{0B}"
                || character == "\u{0C}" || character == "\u{85}"
            {
                lines.append(current)
                current = ""
            } else {
                current.unicodeScalars.append(character)
            }
        }
        lines.append(current)
        return lines
    }

    static func ruleID(group: String, kind: String, value: String) -> String {
        let digest = SHA256.hash(data: Data("\(group)\0\(kind)\0\(value)".utf8)).map { String(format: "%02x", $0) }.joined()
        return "subscription-" + digest
    }
}

// MARK: Adblock-style lists (domain-blocking subset)

/// Result of reading an Adblock-style list. Only the domain-blocking subset is understood: `||domain^`
/// (optionally followed by the neutral options `$important` / `$all`) blocks, `@@||domain^` excepts.
/// Everything else is counted, never guessed at.
public struct AdblockParseResult: Sendable, Equatable {
    /// Domains to block (lowercase ACE, sorted) after exceptions were applied.
    public var domains: [String]
    /// Domains named by valid `@@||domain^` exceptions (sorted).
    public var exceptionDomains: [String]
    /// Blocked domains removed because an exception covers them (the exception domain or one of its parents).
    public var domainsRemovedByExceptions: Int
    /// Exceptions that name a subdomain of a still-blocked domain. A deny-only blocklist cannot express
    /// "block the parent but not this child", so the block stays. Counted so a person can see it.
    public var unrepresentableExceptions: Int
    /// Element-hiding, scriptlet and similar cosmetic rules (ignored by design).
    public var cosmeticRuleCount: Int
    /// Network rules outside the supported subset: paths, wildcards, regexes, ports, restrictive options, `$badfilter`.
    public var unsupportedRuleCount: Int
    /// 1-based numbers of lines that looked like domain rules but carry an invalid domain (or are oversized).
    public var invalidLineNumbers: [Int]
    public var commentCount: Int
    public var headerCount: Int
    public var duplicateCount: Int
}

public enum AdblockListParser {
    /// Options that do not narrow what a domain block covers.
    static let neutralBlockOptions: Set<String> = ["important", "all"]
    /// Options that, for an exception, still mean "do not block this domain".
    static let neutralExceptionOptions: Set<String> = ["important", "all", "document", "doc"]
    static let cosmeticMarkers = ["##", "#@#", "#?#", "#$#", "#%#", "#@$#", "#@?#", "#@%#", "$$", "$@$"]
    static let hostStop: Set<Character> = ["^", "/", "$", "*", "|", ":", "?", "#", "&", "="]

    enum Line: Equatable {
        case skip, comment, header, cosmetic, unsupported
        case block(String), importantBlock(String), except(String)
    }

    /// Classifies one line. Domain text is returned unvalidated.
    static func classify(_ original: String) -> Line {
        let line = original.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return .skip }
        if line.hasPrefix("!") { return .comment }
        if line.hasPrefix("["), line.hasSuffix("]") { return .header }
        if cosmeticMarkers.contains(where: { line.contains($0) }) { return .cosmetic }
        var body = Substring(line)
        var isException = false
        if body.hasPrefix("@@") {
            isException = true
            body = body.dropFirst(2)
        }
        guard body.hasPrefix("||") else { return .unsupported }
        body = body.dropFirst(2)
        let host = body.prefix { !hostStop.contains($0) }
        guard !host.isEmpty else { return .unsupported }
        var rest = body.dropFirst(host.count)
        var important = false
        guard rest.hasPrefix("^") else { return .unsupported }
        rest = rest.dropFirst()
        if !rest.isEmpty {
            guard rest.hasPrefix("$") else { return .unsupported }
            let options = rest.dropFirst().split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            important = options.contains("important")
            let allowed = isException ? neutralExceptionOptions : neutralBlockOptions
            guard !options.isEmpty, options.allSatisfy({ allowed.contains($0) }) else {
                // Exception options such as `elemhide` only affect cosmetic filtering.
                if isException, options.contains(where: { ["elemhide", "generichide", "specifichide", "ehide", "ghide", "shide"].contains($0) }) {
                    return .cosmetic
                }
                return .unsupported
            }
        }
        return isException ? .except(String(host)) : important ? .importantBlock(String(host)) : .block(String(host))
    }

    public static func parse(_ data: Data) throws -> AdblockParseResult {
        var blocked: [(line: Int, text: String)] = []
        var importantBlocked: Set<String> = []
        var excepted: [(line: Int, text: String)] = []
        var result = AdblockParseResult(
            domains: [], exceptionDomains: [], domainsRemovedByExceptions: 0, unrepresentableExceptions: 0,
            cosmeticRuleCount: 0, unsupportedRuleCount: 0, invalidLineNumbers: [], commentCount: 0, headerCount: 0, duplicateCount: 0)
        for (index, original) in try ListText.lines(data).enumerated() {
            if original.utf8.count > ListText.maxLineBytes {
                result.invalidLineNumbers.append(index + 1)
                continue
            }
            switch classify(original) {
            case .skip: break
            case .comment: result.commentCount += 1
            case .header: result.headerCount += 1
            case .cosmetic: result.cosmeticRuleCount += 1
            case .unsupported: result.unsupportedRuleCount += 1
            case .block(let d): blocked.append((index + 1, d))
            case .importantBlock(let d):
                blocked.append((index + 1, d))
                importantBlocked.insert(d)
            case .except(let d): excepted.append((index + 1, d))
            }
        }
        func normalize(_ entries: [(line: Int, text: String)]) -> [(Int, String)?] {
            entries.map { entry in
                guard let ace = HostnameNormalizer.aceName(entry.text, trailingDot: .stripOne), !ace.isEmpty, IPAddressText.parse(ace) == nil,
                    !ace.contains("_"), ace != "localhost", ace.contains(".")
                else { return nil }
                return (entry.line, ace)
            }
        }
        var blockSet = Set<String>()
        var exceptSet = Set<String>()
        for (entry, n) in zip(blocked, normalize(blocked)) {
            guard let (_, ace) = n else {
                result.invalidLineNumbers.append(entry.line)
                continue
            }
            if !blockSet.insert(ace).inserted { result.duplicateCount += 1 }
        }
        for (entry, n) in zip(excepted, normalize(excepted)) {
            guard let (_, ace) = n else {
                result.invalidLineNumbers.append(entry.line)
                continue
            }
            exceptSet.insert(ace)
        }
        result.invalidLineNumbers.sort()
        // Exceptions remove the named domain and everything below it from the block set, except a `$important` block: in
        // Adblock semantics an ordinary exception does not override it (BUG-SUB-04).
        let important = Set(normalize(importantBlocked.sorted().map { (0, $0) }).compactMap { $0?.1 })
        let before = blockSet.count
        blockSet = blockSet.filter { domain in important.contains(domain) || !exceptSet.contains { domain == $0 || domain.hasSuffix("." + $0) } }
        result.domainsRemovedByExceptions = before - blockSet.count
        // An exception strictly below a still-blocked domain cannot be represented.
        result.unrepresentableExceptions = exceptSet.filter { e in blockSet.contains { e.hasSuffix("." + $0) } }.count
        result.domains = blockSet.sorted()
        result.exceptionDomains = exceptSet.sorted()
        return result
    }

    /// Deny-only blocklist rules, one per domain (same shape as plain domain lists). The IDs are not the same: the recipe here adds the kind
    /// (`groupID NUL "domain" NUL domain`, see `ListText.ruleID`), so one domain gets a different ID in an Adblock list than in a plain list.
    /// Stored rules, disabled states and usage counters are keyed by these IDs, so they stay as they are (BUG-SUB-03).
    public static func rules(from result: AdblockParseResult, groupID: String) -> [Rule] {
        result.domains.map { domain in
            var rule = Rule(id: ListText.ruleID(group: groupID, kind: "domain", value: domain), action: .deny, destination: Destination(.domain, domain))
            rule.groupID = groupID
            return rule
        }
    }
}

// MARK: IP address text

/// Address parsing through the C library so IPv4 and IPv6 forms are judged by one trusted parser.
enum IPAddressText {
    struct Address: Equatable {
        var bytes: [UInt8]
        var text: String
        var isV6: Bool { bytes.count == 16 }
    }

    static func parse(_ value: String) -> Address? {
        guard !value.isEmpty, value.utf8.count <= 45, value.allSatisfy({ $0.isASCII }) else { return nil }
        var v4 = in_addr()
        var v6 = in6_addr()
        if value.contains(":") {
            guard !value.contains("%"), inet_pton(AF_INET6, value, &v6) == 1 else { return nil }
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            return Address(bytes: bytes, text: format(bytes))
        }
        guard inet_pton(AF_INET, value, &v4) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &v4) { Array($0) }
        return Address(bytes: bytes, text: format(bytes))
    }

    static func format(_ bytes: [UInt8]) -> String {
        var buffer = [CChar](repeating: 0, count: 64)
        if bytes.count == 4 {
            var a = in_addr()
            withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET, &a, &buffer, 64)
        } else {
            var a = in6_addr()
            withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET6, &a, &buffer, 64)
        }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    static func lessOrEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool { !b.lexicographicallyPrecedes(a) }
}

// MARK: IP address / CIDR lists

public struct AddressListEntry: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable { case address, range, cidr }
    public var kind: Kind
    /// Canonical text: an address, `low-high`, or `network/prefix` (host bits cleared).
    public var text: String
    public var isIPv6: Bool
}

public struct AddressListParseResult: Sendable, Equatable {
    public var entries: [AddressListEntry]
    public var rejectedLineNumbers: [Int]
    /// Entries refused on purpose because they cover the whole address space (`/0` or the full range).
    public var wholeSpaceEntryCount: Int
    public var duplicateCount: Int
    public var commentCount: Int
    public var ipv4Count: Int { entries.filter { !$0.isIPv6 }.count }
    public var ipv6Count: Int { entries.filter { $0.isIPv6 }.count }
}

public enum AddressListParser {
    enum Line: Equatable { case skip, comment, entry(AddressListEntry), wholeSpace, invalid }

    /// One address, `low-high` range or `address/prefix` CIDR; the same family on both ends of a range.
    static func classify(_ original: String) -> Line {
        var line = original
        var hadComment = false
        if let i = line.firstIndex(where: { $0 == "#" || $0 == ";" }) {
            line = String(line[..<i])
            hadComment = true
        }
        line = line.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return hadComment ? .comment : .skip }
        if line.contains("/") {
            let parts = line.split(separator: "/", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let address = IPAddressText.parse(parts[0]), !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                let prefix = Int(parts[1]), prefix <= address.bytes.count * 8
            else { return .invalid }
            if prefix == 0 { return .wholeSpace }
            var network = address.bytes
            for bit in prefix..<(network.count * 8) { network[bit / 8] &= ~(UInt8(1) << UInt8(7 - bit % 8)) }
            return .entry(AddressListEntry(kind: .cidr, text: "\(IPAddressText.format(network))/\(prefix)", isIPv6: address.isV6))
        }
        if line.contains("-") {
            let parts = line.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let low = IPAddressText.parse(parts[0]), let high = IPAddressText.parse(parts[1]),
                low.bytes.count == high.bytes.count, IPAddressText.lessOrEqual(low.bytes, high.bytes)
            else { return .invalid }
            if low.bytes.allSatisfy({ $0 == 0 }) && high.bytes.allSatisfy({ $0 == 0xFF }) { return .wholeSpace }
            if low == high { return .entry(AddressListEntry(kind: .address, text: low.text, isIPv6: low.isV6)) }
            return .entry(AddressListEntry(kind: .range, text: "\(low.text)-\(high.text)", isIPv6: low.isV6))
        }
        guard let address = IPAddressText.parse(line) else { return .invalid }
        return .entry(AddressListEntry(kind: .address, text: address.text, isIPv6: address.isV6))
    }

    public static func parse(_ data: Data) throws -> AddressListParseResult {
        var result = AddressListParseResult(entries: [], rejectedLineNumbers: [], wholeSpaceEntryCount: 0, duplicateCount: 0, commentCount: 0)
        var seen = Set<AddressListEntry>()
        for (index, original) in try ListText.lines(data).enumerated() {
            if original.utf8.count > ListText.maxLineBytes {
                result.rejectedLineNumbers.append(index + 1)
                continue
            }
            switch classify(original) {
            case .skip: break
            case .comment: result.commentCount += 1
            case .invalid: result.rejectedLineNumbers.append(index + 1)
            case .wholeSpace:
                result.wholeSpaceEntryCount += 1
                result.rejectedLineNumbers.append(index + 1)
            case .entry(let e): if seen.insert(e).inserted { result.entries.append(e) } else { result.duplicateCount += 1 }
            }
        }
        return result
    }

    /// Deny-only blocklist entries: single address -> `.ip` with the address, CIDR -> `.cidr`, range -> `.ip`
    /// with a one-element `values` list (the same shape the `.lsrules` importer uses for `a-b`).
    public static func rules(from result: AddressListParseResult, groupID: String) -> [Rule] {
        result.entries.map { entry in
            let destination: Destination
            switch entry.kind {
            case .address: destination = Destination(.ip, entry.text)
            case .cidr: destination = Destination(.cidr, entry.text)
            case .range:
                var d = Destination(.ip)
                d.values = [entry.text]
                destination = d
            }
            var rule = Rule(id: ListText.ruleID(group: groupID, kind: "address", value: entry.text), action: .deny, destination: destination)
            rule.groupID = groupID
            return rule
        }
    }

    /// True when the text, ignoring comments and blank lines, consists mostly of address entries.
    static func looksLikeAddressList(_ lines: [String]) -> Bool {
        var valid = 0
        var total = 0
        for l in lines {
            switch classify(l) {
            case .skip, .comment: continue
            case .entry, .wholeSpace:
                valid += 1
                total += 1
            case .invalid: total += 1
            }
        }
        return valid > 0 && valid * 2 > total
    }
}
