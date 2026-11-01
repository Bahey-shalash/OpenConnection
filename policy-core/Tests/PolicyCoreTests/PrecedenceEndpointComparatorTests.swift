import Testing
@testable import PolicyCore

struct PrecedenceEndpointComparatorTests {
    @Test("the endpoint primary rank decides before the list rank and IP range presence outranks the endpoint count")
    func theEndpointPrimaryRankDecidesBeforeTheListRankAndIPRangePresenceOutranksTheEndpointCount() throws {
        let ip = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 256)
        let nonIPList = PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: true, allEndpointsCount: 100)
        let ipList = PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: false, allEndpointsCount: 200)
        #expect(try PrecedenceEndpointComparator.compare(ip, ipList) == .above)
        #expect(try PrecedenceEndpointComparator.compare(ipList, nonIPList) == .above, "IP range presence dominates endpoint count")
        let smallerNonIPList = PrecedenceEndpointFields(rawKind: 14, ipAddressRangesEmpty: true, allEndpointsCount: 1)
        #expect(try PrecedenceEndpointComparator.compare(smallerNonIPList, nonIPList) == .above)
        #expect(throws: (any Error).self) { try PrecedenceEndpointComparator.compare(PrecedenceEndpointFields(rawKind: 5), nonIPList) }
    }
    @Test("the name count decides before the domain label total and a host outranks a domain")
    func theNameCountDecidesBeforeTheDomainLabelTotalAndAHostOutranksADomain() throws {
        let oneHost = PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: 1)
        let twoHosts = PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: 2)
        #expect(try PrecedenceEndpointComparator.compare(oneHost, twoHosts) == .above)
        let oneDomain = PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: 1, domainLabelSum: 2)
        let deeperDomain = PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: 1, domainLabelSum: 3)
        let manyDomains = PrecedenceEndpointFields(rawKind: 3, dnsNamesCount: 2, domainLabelSum: 10)
        #expect(try PrecedenceEndpointComparator.compare(deeperDomain, oneDomain) == .above)
        #expect(try PrecedenceEndpointComparator.compare(oneDomain, manyDomains) == .above, "Count precedes aggregate labels")
        #expect(try PrecedenceEndpointComparator.compare(oneHost, deeperDomain) == .above, "Host primary rank precedes domain specificity")
    }
    @Test("the IP address count keeps its double range and a missing count is refused")
    func theIPAddressCountKeepsItsDoubleRangeAndAMissingCountIsRefused() throws {
        let small = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 1)
        let huge = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 3.402823669209385e38)
        #expect(try PrecedenceEndpointComparator.compare(small, huge) == .above)
        let missingSetObservedZero = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 0)
        #expect(try PrecedenceEndpointComparator.compare(missingSetObservedZero, small) == .above)
        #expect(throws: (any Error).self) { try PrecedenceEndpointComparator.compare(PrecedenceEndpointFields(rawKind: 1), small) }
        #expect(throws: (any Error).self) { try PrecedenceEndpointComparator.compare(PrecedenceEndpointFields(rawKind: 1, ipAddressCount: .nan), small) }
    }
}
