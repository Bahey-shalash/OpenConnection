import XCTest
@testable import PolicyCore

final class PrecedenceComparatorTests: XCTestCase {
    func testObservedEndpointPrimaryRankTable() throws {
        XCTAssertEqual(
            try (UInt8(0)...UInt8(13)).map { try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: $0) }, [0, 10, 7, 6, 2, 0, 0, 4, 0, 0, 5, 3, 0, 1])
        XCTAssertEqual(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 14, ipAddressRangesEmpty: true), 8)
        XCTAssertEqual(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 14, ipAddressRangesEmpty: false), 9)
        XCTAssertThrowsError(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 14))
        XCTAssertThrowsError(try PrecedenceRuleComparator.endpointPrimaryRank(rawKind: 255))
    }
    func testObservedPriorityEndpointAndPortOrdering() throws {
        var left = PrecedenceRuleFields(priority: 2)
        var right = PrecedenceRuleFields(priority: 1)
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .below), .above)
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .below, options: 1), .below)
        left.priority = 0
        right.priority = 0
        left.portCount = 5
        right.portCount = 1
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .above), .above)
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .below)
    }
    func testObservedProtocolAndPatternOrdering() throws {
        var left = PrecedenceRuleFields(protocolNumber: 6)
        var right = PrecedenceRuleFields(protocolNumber: 0)
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        right.protocolNumber = 17
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        left.protocolNumber = 17
        left.primaryPatternRank = 1
        right.viaPatternRank = 3
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        XCTAssertEqual(try PrecedenceRuleComparator.processPrecedence(primary: 3, via: 2), 14)
        XCTAssertThrowsError(try PrecedenceRuleComparator.processPrecedence(primary: 4, via: 0))
    }
    func testObservedUserDirectionAndActionOrdering() throws {
        var left = PrecedenceRuleFields(userID: 501)
        var right = PrecedenceRuleFields()
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        right.userID = 502
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        left.userID = 502
        left.direction = 0
        right.direction = 2
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        left.direction = 2
        left.action = 2
        right.action = 1
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        left.action = 1
        right.action = 3
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .above)
        XCTAssertEqual((-1...7).map { PrecedenceRuleComparator.actionRank(Int32($0)) }, [-1, 1, 2, 3, 0, 1, 1, 1, -1])
        left.action = 4
        right.action = 6
        XCTAssertEqual(try PrecedenceRuleComparator.compare(left, right, endpointOrdering: .equal), .equal)
    }
}
