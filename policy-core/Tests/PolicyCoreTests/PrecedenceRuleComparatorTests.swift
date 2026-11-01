import Testing
@testable import PolicyCore

struct PrecedenceRuleComparatorTests {
    @Test(
        "the endpoint primary rank follows the observed table",
        arguments: zip([UInt8](0...13), [0, 10, 7, 6, 2, 0, 0, 4, 0, 0, 5, 3, 0, 1]))
    func endpointPrimaryRankFollowsTheObservedTable(rawKind: UInt8, rank: Int) throws {
        #expect(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: rawKind) == rank)
    }
    @Test("a list endpoint ranks by whether its IP ranges are empty and an unknown kind is refused")
    func listEndpointRanksByWhetherItsIPRangesAreEmptyAndAnUnknownKindIsRefused() throws {
        #expect(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 14, ipAddressRangesEmpty: true) == 8)
        #expect(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 14, ipAddressRangesEmpty: false) == 9)
        #expect(throws: (any Error).self) { try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 14) }
        #expect(throws: (any Error).self) { try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 255) }
    }
    @Test("priority decides first, then the endpoint ordering, then the number of ports")
    func priorityDecidesFirstThenTheEndpointOrderingThenTheNumberOfPorts() throws {
        var left = PrecedenceRuleFields(priority: 2)
        var right = PrecedenceRuleFields(priority: 1)
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .below) == .above)
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .below, options: 1) == .below)
        left.priority = 0
        right.priority = 0
        left.portCount = 5
        right.portCount = 1
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .above) == .above)
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .below)
    }
    @Test("a specific protocol and a more specific pattern rank above")
    func aSpecificProtocolAndAMoreSpecificPatternRankAbove() throws {
        var left = PrecedenceRuleFields(protocolNumber: 6)
        var right = PrecedenceRuleFields(protocolNumber: 0)
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        right.protocolNumber = 17
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        left.protocolNumber = 17
        left.primaryPatternRank = 1
        right.viaPatternRank = 3
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        #expect(try PrecedenceRuleComparator.processPrecedence(primary: 3, via: 2) == 14)
        #expect(throws: (any Error).self) { try PrecedenceRuleComparator.processPrecedence(primary: 4, via: 0) }
    }
    @Test("a specific user, a direction and the action rank in the observed order")
    func aSpecificUserADirectionAndTheActionRankInTheObservedOrder() throws {
        var left = PrecedenceRuleFields(userID: 501)
        var right = PrecedenceRuleFields()
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        right.userID = 502
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        left.userID = 502
        left.direction = 0
        right.direction = 2
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        left.direction = 2
        left.action = 2
        right.action = 1
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        left.action = 1
        right.action = 3
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .above)
        #expect((-1...7).map { PrecedenceRuleComparator.actionRank(Int32($0)) } == [-1, 1, 2, 3, 0, 1, 1, 1, -1])
        left.action = 4
        right.action = 6
        #expect(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal) == .equal)
    }
}
