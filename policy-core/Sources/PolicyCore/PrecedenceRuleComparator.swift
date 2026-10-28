import Foundation

public enum PrecedenceRuleOrdering: Int, Codable, Hashable, Sendable { case below = -1, equal = 0, above = 1 }

/// The facts of a rule that its precedence depends on, not the whole rule.
public struct PrecedenceRuleFields: Sendable {
    public var priority: Int32
    public var portCount: UInt64
    public var protocolNumber: UInt32
    public var primaryPatternRank: UInt8
    public var viaPatternRank: UInt8
    public var userID: UInt64?
    public var direction: Int32
    public var action: Int32
    public init(
        priority: Int32 = 0, portCount: UInt64 = 65_536, protocolNumber: UInt32 = 0, primaryPatternRank: UInt8 = 0, viaPatternRank: UInt8 = 0,
        userID: UInt64? = nil, direction: Int32 = 2, action: Int32 = 0
    ) {
        self.priority = priority
        self.portCount = portCount
        self.protocolNumber = protocolNumber
        self.primaryPatternRank = primaryPatternRank
        self.viaPatternRank = viaPatternRank
        self.userID = userID
        self.direction = direction
        self.action = action
    }
}

/// Compares two rules by the order of precedence.
/// It does not establish how callers choose winners or combine rule trees.
public enum PrecedenceRuleComparator {
    /// Observed primary rank table only; equal ranks still need type-specific comparison.
    public static func endpointPrimaryRank(rawKind: UInt8, ipAddressRangesEmpty: Bool? = nil) throws -> Int {
        if rawKind == 14 {
            guard let ipAddressRangesEmpty else { throw PolicyError.invalid("List endpoint requires observed ipAddressRanges emptiness") }
            return ipAddressRangesEmpty ? 8 : 9
        }
        let ranks = [0, 10, 7, 6, 2, 0, 0, 4, 0, 0, 5, 3, 0, 1]
        guard Int(rawKind) < ranks.count else { throw PolicyError.invalid("Unknown raw endpoint kind") }
        return ranks[Int(rawKind)]
    }

    public static func processPrecedence(primary: UInt8, via: UInt8) throws -> UInt8 {
        guard primary <= 3, via <= 3 else { throw PolicyError.invalid("Executable pattern rank must be 0...3") }
        return (primary << 2) | via
    }

    public static func actionRank(_ raw: Int32) -> Int {
        let ranks = [1, 2, 3, 0, 1, 1, 1]
        return (0...6).contains(raw) ? ranks[Int(raw)] : -1
    }

    /// endpointOrdering must come from endpoint comparison evidence. Its secondary logic
    /// is deliberately not guessed here. options bit 0 skips priority.
    public static func compare(_ lhs: PrecedenceRuleFields, _ rhs: PrecedenceRuleFields, endpointOrdering: PrecedenceRuleOrdering, options: UInt64 = 0) throws
        -> PrecedenceRuleOrdering
    {
        let leftProcess = try processPrecedence(primary: lhs.primaryPatternRank, via: lhs.viaPatternRank)
        let rightProcess = try processPrecedence(primary: rhs.primaryPatternRank, via: rhs.viaPatternRank)
        if options & 1 == 0, lhs.priority != rhs.priority { return lhs.priority > rhs.priority ? .above : .below }
        if endpointOrdering != .equal { return endpointOrdering }
        if lhs.portCount != rhs.portCount { return lhs.portCount < rhs.portCount ? .above : .below }
        if lhs.protocolNumber != rhs.protocolNumber {
            if lhs.protocolNumber == 0 { return .below }
            if rhs.protocolNumber == 0 { return .above }
            return lhs.protocolNumber < rhs.protocolNumber ? .above : .below
        }
        if leftProcess != rightProcess { return leftProcess > rightProcess ? .above : .below }
        switch (lhs.userID, rhs.userID) {
        case (.some, .none): return .above
        case (.none, .some): return .below
        case (.some(let left), .some(let right)) where left != right: return left < right ? .above : .below
        default: break
        }
        if lhs.direction != rhs.direction { return lhs.direction < rhs.direction ? .above : .below }
        let leftAction = actionRank(lhs.action)
        let rightAction = actionRank(rhs.action)
        if leftAction != rightAction { return leftAction > rightAction ? .above : .below }
        return .equal
    }
}
