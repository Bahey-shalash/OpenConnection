import Testing
@testable import PolicyCore

struct PrecedenceBlocklistGatewayTests {
    @Test("the gateway searches the blocklist only where the candidate does not already win")
    func theGatewaySearchesTheBlocklistOnlyWhereTheCandidateDoesNotAlreadyWin() throws {
        #expect(try PrecedenceBlocklistGateway.shouldSearch(candidate: nil))
        #expect(!(try PrecedenceBlocklistGateway.shouldSearch(candidate: PrecedenceBlocklistGateway.upperExemplar)), "Upper tie skips search")
        let host = PrecedenceRuleCandidate(rule: PrecedenceRuleFields(action: 1), endpoint: PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: 1))
        #expect(try PrecedenceBlocklistGateway.shouldSearch(candidate: host))
        let ip = PrecedenceRuleCandidate(rule: PrecedenceRuleFields(action: 1), endpoint: PrecedenceEndpointFields(rawKind: 1, ipAddressCount: 1))
        #expect(!(try PrecedenceBlocklistGateway.shouldSearch(candidate: ip)), "Regular direct IP ranks above upper list exemplar")
        var highHost = host
        highHost.rule.priority = 1
        #expect(!(try PrecedenceBlocklistGateway.shouldSearch(candidate: highHost)))
        #expect(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: highHost, resultTag: 2))
        #expect(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: highHost, resultTag: 255))
        #expect(!(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: highHost, resultTag: 0)))
        #expect(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: host, resultTag: 0))
        #expect(
            !(try PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: PrecedenceBlocklistGateway.lowerExemplar, resultTag: 1)),
            "Lower tie discards result")
        var unresolvedHigh = highHost
        unresolvedHigh.endpoint = PrecedenceEndpointFields(rawKind: 5)
        #expect(!(try PrecedenceBlocklistGateway.shouldSearch(candidate: unresolvedHigh)), "Priority short-circuit needs no endpoint secondary interpretation")
    }
}
