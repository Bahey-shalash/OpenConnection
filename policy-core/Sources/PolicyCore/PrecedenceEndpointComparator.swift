import Foundation

/// Observed comparator inputs. Cardinalities are explicit facts, not inferred from names.
public struct PrecedenceEndpointFields: Sendable {
    public var rawKind: UInt8
    public var ipAddressCount: Double?
    public var dnsNamesCount: UInt64?
    public var domainLabelSum: UInt64?
    public var ipAddressRangesEmpty: Bool?
    public var allEndpointsCount: UInt64?
    public init(
        rawKind: UInt8, ipAddressCount: Double? = nil, dnsNamesCount: UInt64? = nil, domainLabelSum: UInt64? = nil, ipAddressRangesEmpty: Bool? = nil,
        allEndpointsCount: UInt64? = nil
    ) {
        self.rawKind = rawKind
        self.ipAddressCount = ipAddressCount
        self.dnsNamesCount = dnsNamesCount
        self.domainLabelSum = domainLabelSum
        self.ipAddressRangesEmpty = ipAddressRangesEmpty
        self.allEndpointsCount = allEndpointsCount
    }
}

public enum PrecedenceEndpointComparator {
    /// Mirrors recovered supported types only. Unmapped kinds throw rather than invent semantics.
    public static func compare(_ lhs: PrecedenceEndpointFields, _ rhs: PrecedenceEndpointFields) throws -> PrecedenceRuleOrdering {
        let supported: Set<UInt8> = [0, 1, 2, 3, 4, 7, 10, 11, 13, 14]
        guard supported.contains(lhs.rawKind), supported.contains(rhs.rawKind) else {
            throw PolicyError.invalid("Endpoint secondary comparison has unresolved raw kind")
        }
        let leftRank = try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: lhs.rawKind, ipAddressRangesEmpty: lhs.ipAddressRangesEmpty)
        let rightRank = try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: rhs.rawKind, ipAddressRangesEmpty: rhs.ipAddressRangesEmpty)
        if leftRank != rightRank { return leftRank > rightRank ? .above : .below }
        switch lhs.rawKind {
        case 1:
            guard let left = lhs.ipAddressCount, let right = rhs.ipAddressCount, left.isFinite, right.isFinite, left >= 0, right >= 0 else {
                throw PolicyError.invalid("IP endpoints require finite nonnegative observed numberOfAddresses")
            }
            return smallerFirst(left, right)
        case 2, 3:
            guard let left = lhs.dnsNamesCount, let right = rhs.dnsNamesCount else {
                throw PolicyError.invalid("Name endpoints require observed dnsNames count")
            }
            let countOrder = smallerFirst(left, right)
            if countOrder != .equal || lhs.rawKind == 2 { return countOrder }
            guard let leftSum = lhs.domainLabelSum, let rightSum = rhs.domainLabelSum else {
                throw PolicyError.invalid("Domain endpoints require observed ACE label aggregate")
            }
            return leftSum == rightSum ? .equal : (leftSum > rightSum ? .above : .below)
        case 14:
            guard let left = lhs.allEndpointsCount, let right = rhs.allEndpointsCount else {
                throw PolicyError.invalid("List endpoints require observed allEndpointsCount")
            }
            return smallerFirst(left, right)
        default: return .equal
        }
    }
    private static func smallerFirst<T: Comparable>(_ lhs: T, _ rhs: T) -> PrecedenceRuleOrdering {
        lhs == rhs ? .equal : (lhs < rhs ? .above : .below)
    }
}

public struct PrecedenceRuleCandidate: Sendable {
    public var rule: PrecedenceRuleFields
    public var endpoint: PrecedenceEndpointFields
    public init(rule: PrecedenceRuleFields, endpoint: PrecedenceEndpointFields) {
        self.rule = rule
        self.endpoint = endpoint
    }
}

extension PrecedenceRuleComparator {
    public static func compare(_ lhs: PrecedenceRuleCandidate, _ rhs: PrecedenceRuleCandidate, options: UInt64 = 0) throws -> PrecedenceRuleOrdering {
        // The observed routine short-circuits on priority before inspecting endpoint contents.
        if options & 1 == 0, lhs.rule.priority != rhs.rule.priority {
            return try compare(lhs.rule, rhs.rule, endpointOrdering: .equal, options: options)
        }
        return try compare(lhs.rule, rhs.rule, endpointOrdering: PrecedenceEndpointComparator.compare(lhs.endpoint, rhs.endpoint), options: options)
    }
}

/// Orders blocklist hits against ordinary rules. Not a verdict.
public enum PrecedenceBlocklistGateway {
    /// Comparison exemplars represent rank/cardinality only and must never be installed as rules.
    public static var upperExemplar: PrecedenceRuleCandidate {
        PrecedenceRuleCandidate(
            rule: PrecedenceRuleFields(direction: 2, action: 2),
            endpoint: PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: false, allEndpointsCount: 1))
    }
    public static var lowerExemplar: PrecedenceRuleCandidate {
        PrecedenceRuleCandidate(
            rule: PrecedenceRuleFields(direction: 1, action: 2), endpoint: PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: true, allEndpointsCount: 1)
        )
    }
    public static func shouldSearch(candidate: PrecedenceRuleCandidate?) throws -> Bool {
        guard let candidate else { return true }
        return try PrecedenceRuleComparator.compare(candidate, upperExemplar) == .below
    }
    /// true means preserve the returned tuple unchanged, including absent tag 255.
    /// Recovered destination-hit tags: exact host0, domain1, IP2, absent255. They are not actions.
    public static func shouldPreserveSearchResult(candidate: PrecedenceRuleCandidate?, resultTag: UInt8) throws -> Bool {
        guard let candidate else { return true }
        if resultTag == 2 || resultTag == 255 { return true }
        return try PrecedenceRuleComparator.compare(candidate, lowerExemplar) == .below
    }
}
