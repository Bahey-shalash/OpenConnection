import XCTest
@testable import PolicyCore

final class PrecedenceEndpointTests: XCTestCase {
    func testEndpointPrimaryAndListRankPredicate() throws {
        let ip = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 256)
        let nonIPList = PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: true, allEndpointsCount: 100)
        let ipList = PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: false, allEndpointsCount: 200)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(ip, ipList), .above)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(ipList, nonIPList), .above, "IP range presence dominates endpoint count")
        let smallerNonIPList = PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: true, allEndpointsCount: 1)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(smallerNonIPList, nonIPList), .above)
        XCTAssertThrowsError(try PrecedenceEndpointComparator.compare(PrecedenceEndpointFields(rawKind: 5), nonIPList))
    }
    func testNameCardinalityAndDomainAggregate() throws {
        let oneHost = PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: 1)
        let twoHosts = PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: 2)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(oneHost, twoHosts), .above)
        let oneDomain = PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: 1, domainLabelSum: 2)
        let deeperDomain = PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: 1, domainLabelSum: 3)
        let manyDomains = PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: 2, domainLabelSum: 10)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(deeperDomain, oneDomain), .above)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(oneDomain, manyDomains), .above, "Count precedes aggregate labels")
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(oneHost, deeperDomain), .above, "Host primary rank precedes domain specificity")
    }
    func testIPAddressCardinalityPreservesDoubleRange() throws {
        let small = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 1)
        let huge = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 3.402823669209385e38)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(small, huge), .above)
        let missingSetObservedZero = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 0)
        XCTAssertEqual(try PrecedenceEndpointComparator.compare(missingSetObservedZero, small), .above)
        XCTAssertThrowsError(try PrecedenceEndpointComparator.compare(PrecedenceEndpointFields(rawKind: 1), small))
        XCTAssertThrowsError(try PrecedenceEndpointComparator.compare(PrecedenceEndpointFields(rawKind: 1, ipAddressCount: .nan), small))
    }
    func testBoundedBlocklistGatewayControlFlow() throws {
        XCTAssertTrue(try PrecedenceBlocklistGateway.shouldSearch(candidate: nil))
        XCTAssertFalse(try PrecedenceBlocklistGateway.shouldSearch(candidate: PrecedenceBlocklistGateway.upperExemplar), "Upper tie skips search")
        let host = PrecedenceRuleCandidate(rule: PrecedenceRuleFields(action: 1), endpoint: PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: 1))
        XCTAssertTrue(try PrecedenceBlocklistGateway.shouldSearch(candidate: host))
        let ip = PrecedenceRuleCandidate(rule: PrecedenceRuleFields(action: 1), endpoint: PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 1))
        XCTAssertFalse(try PrecedenceBlocklistGateway.shouldSearch(candidate: ip), "Regular direct IP ranks above upper list exemplar")
        var highHost = host
        highHost.rule.priority = 1
        XCTAssertFalse(try PrecedenceBlocklistGateway.shouldSearch(candidate: highHost))
        XCTAssertTrue(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: highHost, resultTag: 2))
        XCTAssertTrue(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: highHost, resultTag: 255))
        XCTAssertFalse(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: highHost, resultTag: 0))
        XCTAssertTrue(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: host, resultTag: 0))
        XCTAssertFalse(
            try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: PrecedenceBlocklistGateway.lowerExemplar, resultTag: 1),
            "Lower tie discards result")
        var unresolvedHigh = highHost
        unresolvedHigh.endpoint = PrecedenceEndpointFields(rawKind: 5)
        XCTAssertFalse(
            try PrecedenceBlocklistGateway.shouldSearch(candidate: unresolvedHigh), "Priority short-circuit needs no endpoint secondary interpretation")
    }
}
