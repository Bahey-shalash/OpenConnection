import Foundation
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
        return BlocklistParser.splitLines(text)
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
    /// Entries refused on purpose because they cover the whole address space or too much of it (`BlocklistAddressLimit`).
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
            var network = address.bytes
            for bit in prefix..<(network.count * 8) { network[bit / 8] &= ~(UInt8(1) << UInt8(7 - bit % 8)) }
            return limited(AddressListEntry(kind: .cidr, text: "\(IPAddressText.format(network))/\(prefix)", isIPv6: address.isV6))
        }
        if line.contains("-") {
            let parts = line.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let low = IPAddressText.parse(parts[0]), let high = IPAddressText.parse(parts[1]),
                low.bytes.count == high.bytes.count, IPAddressText.lessOrEqual(low.bytes, high.bytes)
            else { return .invalid }
            if low == high { return .entry(AddressListEntry(kind: .address, text: low.text, isIPv6: low.isV6)) }
            return limited(AddressListEntry(kind: .range, text: "\(low.text)-\(high.text)", isIPv6: low.isV6))
        }
        guard let address = IPAddressText.parse(line) else { return .invalid }
        return .entry(AddressListEntry(kind: .address, text: address.text, isIPv6: address.isV6))
    }

    /// The entry, unless it covers too much. A range PolicyCore cannot read (from an IPv4-mapped address to an IPv6 one) is a malformed line.
    private static func limited(_ entry: AddressListEntry) -> Line {
        do { return try BlocklistAddressLimit.isExceeded(by: entry.text) ? .wholeSpace : .entry(entry) } catch { return .invalid }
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
            var rule = Rule(id: RuleIdentity.listEntry(groupID: groupID, kind: .address, value: entry.text), action: .deny, destination: destination)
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
