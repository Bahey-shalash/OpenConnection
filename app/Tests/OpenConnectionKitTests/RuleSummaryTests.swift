import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The sentence that describes a rule.
struct RuleSummaryTests {
    @Test("a rule is described in a sentence and the process by its name")
    func ruleIsDescribedInASentenceAndTheProcessByItsName() {
        var r = domainRule(.deny, "example.com")
        r.ports = [PortRange(443)]
        r.transport = .tcp
        r.direction = .outgoing
        #expect(RuleSummary.describe(r) == "deny outgoing TCP connections to domain example.com on port 443")
        #expect(RuleSummary.processName(nil) == "Any Process")
        #expect(RuleSummary.processName(IdentityPattern(path: "/usr/bin/ssh")) == "ssh")
    }
}
