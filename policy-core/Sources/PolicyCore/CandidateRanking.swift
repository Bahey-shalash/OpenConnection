import Foundation

/// Rule precedence (rows 3 to 9): the recovered comparator between two rules, the blocklist gateway between an ordinary winner and a
/// blocklist hit, and the walk that credits rules among the candidates for one name. The engine and `DNSBlockMatcher` rank and credit
/// only through this type, so the DNS proxy cannot block a name the filter would allow for a different reason (BUG-CORE-02).
struct CandidateRanking: Sendable {
    let compiled: CompiledPolicy

    /// How strong a blocklist hit is (rows 7 and 9): an IP hit beats a host hit beats a domain hit, and among domain hits the longest
    /// matching suffix wins. The vendor's numeric tags do not represent this order, so the category order is explicit.
    struct HitStrength: Comparable {
        let tier: Int
        let suffixLength: Int
        init(_ kind: DestinationKind?, suffixLength: Int) {
            switch CandidateRanking.blocklistTag(kind) {
            case 2: tier = 3
            case 0: tier = 2
            default: tier = 1
            }
            self.suffixLength = tier == 1 ? suffixLength : 0
        }
        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.tier, lhs.suffixLength) < (rhs.tier, rhs.suffixLength) }
    }

    /// The rules credited among the candidates for one name.
    struct Credit<Candidate> {
        /// Ordinary candidates that no other ordinary candidate outranks for certain.
        let winners: [Candidate]
        /// Each winner, or the strongest blocklist hits that replace it; the strongest hits when there is no winner. In rule-list order,
        /// so a tie of identical verdicts credits the first rule, as the vendor did in the runtime comparison (T1c).
        let outcomes: [Candidate]
    }

    /// The credit walk shared by the engine and `DNSBlockMatcher`. `position` is the candidate's index in the rule list and identifies it;
    /// `outranks(a, b)` is whether `a` ranks above `b` for certain, `replaces(winner, hit)` the gateway. The DNS matcher passes rankings it
    /// computed in advance from the same two functions.
    static func credit<Candidate>(
        ordinary: [Candidate], blocklist: [Candidate], position: (Candidate) -> Int, strength: (Candidate) -> HitStrength,
        outranks: (Candidate, Candidate) throws -> Bool, replaces: (_ winner: Candidate, _ hit: Candidate) throws -> Bool
    ) rethrows -> Credit<Candidate> {
        let winners = try ordinary.filter { candidate in
            try !ordinary.contains { other in
                guard position(other) != position(candidate) else { return false }
                return try outranks(other, candidate)
            }
        }
        let best = blocklist.map(strength).max()
        let hits = blocklist.filter { strength($0) == best }
        var outcomes: [Candidate] = []
        if winners.isEmpty {
            outcomes = hits
        } else {
            for winner in winners {
                let replacing = try hits.filter { try replaces(winner, $0) }
                outcomes += replacing.isEmpty ? [winner] : replacing
            }
        }
        var seen = Set<Int>()
        return Credit(winners: winners, outcomes: outcomes.filter { seen.insert(position($0)).inserted }.sorted { position($0) < position($1) })
    }

    // MARK: Between two rules

    /// Whether `lhs` ranks above `rhs` for every possible executable-pattern class: the test that drops an ordinary candidate.
    func outranksForCertain(_ lhs: Rule, _ rhs: Rule) throws -> Bool { try possibleOrderings(lhs, rhs) == [.above] }

    /// Whether a blocklist hit of this destination kind replaces the ordinary winner (the recovered gateway, rows 7 and 9).
    func blocklistHitReplaces(_ winner: Rule, hitKind: DestinationKind?) throws -> Bool {
        // Sentinel rank differs from every supported ordinary endpoint, so unknown
        // executable-pattern classification cannot affect this gateway comparison.
        let projected = try projection(winner, primary: 1, via: 1)
        return try PrecedenceBlocklistGateway.shouldSearch(candidate: projected)
            && PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: projected, resultTag: Self.blocklistTag(hitKind))
    }

    /// The comparator's possible answers. A pattern carrying a valid identifying-property string has a determined class, and so have two of the
    /// app's own that are plain about how they recognise a program (`classes`); others stay unknown.
    func possibleOrderings(_ lhs: Rule, _ rhs: Rule) throws -> Set<PrecedenceRuleOrdering> {
        // A rule about a program and one about what it does through a helper are not equally narrow: how each knows the program settles nothing.
        let alike = (lhs.helper == nil) == (rhs.helper == nil)
        let (leftPrimary, rightPrimary) = Self.classes(lhs.process, rhs.process, comparable: alike)
        let (leftVia, rightVia) = Self.classes(lhs.helper, rhs.helper, comparable: alike)
        var orders: Set<PrecedenceRuleOrdering> = []
        for lp in leftPrimary {
            for rp in rightPrimary {
                if lhs.process == rhs.process && lp != rp { continue }
                for lv in leftVia {
                    for rv in rightVia {
                        if lhs.helper == rhs.helper && lv != rv { continue }
                        orders.insert(try PrecedenceRuleComparator.compare(projection(lhs, primary: lp, via: lv), projection(rhs, primary: rp, via: rv)))
                    }
                }
            }
        }
        return orders
    }
    /// The pattern classes each side can have. A verified developer and identifier is more specific than a path, which any file can take, and a
    /// certain program, however it is recognised, more than any program with a trusted signature.
    private static func classes(_ lhs: IdentityPattern?, _ rhs: IdentityPattern?, comparable: Bool) -> (left: [UInt8], right: [UInt8]) {
        if comparable, let lhs, let rhs, lhs.isAnyTrustedProgram != rhs.isAnyTrustedProgram { return lhs.isAnyTrustedProgram ? ([1], [2]) : ([2], [1]) }
        let (left, right) = (ExecutableIdentifyingProperty.rank(lhs), ExecutableIdentifyingProperty.rank(rhs))
        if comparable, let left = left ?? lhs?.ownClass, let right = right ?? rhs?.ownClass { return ([left], [right]) }
        return (left.map { [$0] } ?? [1, 2, 3], right.map { [$0] } ?? [1, 2, 3])
    }

    /// The vendor's blocklist result tag: 2 for addresses, 0 for hosts, 1 for domains.
    static func blocklistTag(_ kind: DestinationKind?) -> UInt8 {
        switch kind {
        case .ip, .cidr: 2
        case .host: 0
        default: 1
        }
    }
    static func hitKind(_ kind: DestinationKind?) -> BlocklistHit.Kind {
        switch blocklistTag(kind) {
        case 2: .ip
        case 0: .host
        default: .domain
        }
    }

    // MARK: Projection onto the recovered fields

    private func projection(_ rule: Rule, primary: UInt8, via: UInt8) throws -> PrecedenceRuleCandidate {
        let endpoint = try endpoint(rule)
        let protocolNumber: UInt32
        if let raw = rule.protocolNumber {
            protocolNumber = raw
        } else if rule.transport == .other {
            throw PolicyError.invalid("Unmapped IP protocol")
        } else {
            protocolNumber = PolicyValidator.namedProtocolNumber(rule.transport) ?? 0
        }
        let fields = PrecedenceRuleFields(
            priority: Int32(rule.priority ?? 0), portCount: Self.portCardinality(rule.ports), protocolNumber: protocolNumber,
            primaryPatternRank: rule.process == nil ? 0 : primary, viaPatternRank: rule.helper == nil ? 0 : via, userID: rule.userID.map(UInt64.init),
            direction: rule.direction.map { $0 == .incoming ? 0 : 1 } ?? 2, action: rule.action == .allow ? 1 : (rule.action == .deny ? 2 : 3))
        return PrecedenceRuleCandidate(rule: fields, endpoint: endpoint)
    }

    private func endpoint(_ rule: Rule) throws -> PrecedenceEndpointFields {
        let destination = rule.destination ?? Destination(.any)
        switch destination.kind {
        case .any: return PrecedenceEndpointFields(rawKind: 0)
        case .ip: return PrecedenceEndpointFields(rawKind: 1, ipAddressCount: compiled.addressSets[rule.id]?.cardinality ?? 1)
        case .cidr:
            guard let value = destination.value, let part = value.split(separator: "/").first,
                let declared = value.split(separator: "/").last.flatMap({ Int($0) }), let (address, prefix) = IPAddress.network(String(part), prefix: declared)
            else { throw PolicyError.invalid("Missing validated CIDR") }
            return PrecedenceEndpointFields(rawKind: 1, ipAddressCount: pow(2, Double(address.bytes.count * 8 - prefix)))
        case .host: return PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: UInt64(destination.allValues.count))
        case .domain:
            let names = RuleMatcher(compiled: compiled)
            let labels = destination.allValues.reduce(0) { $0 + UInt64(names.normalize($1).split(separator: ".").count) }
            return PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: UInt64(destination.allValues.count), domainLabelSum: labels)
        case .localNetwork: return PrecedenceEndpointFields(rawKind: 4)
        case .multicast: return PrecedenceEndpointFields(rawKind: 7)
        case .broadcast: return PrecedenceEndpointFields(rawKind: 10)
        case .bonjour: return PrecedenceEndpointFields(rawKind: 11)
        }
    }

    private static func portCardinality(_ ranges: [PortRange]?) -> UInt64 {
        guard let ranges else { return 65_536 }
        let sorted = ranges.sorted { $0.lower < $1.lower }
        var count: UInt64 = 0
        var start: UInt32 = 0
        var end: UInt32 = 0
        var hasRange = false
        for range in sorted {
            let lower = UInt32(range.lower)
            let upper = UInt32(range.upper)
            if !hasRange {
                start = lower
                end = upper
                hasRange = true
            } else if lower <= end + 1 {
                end = max(end, upper)
            } else {
                count += UInt64(end - start + 1)
                start = lower
                end = upper
            }
        }
        return count + (hasRange ? UInt64(end - start + 1) : 0)
    }
}
