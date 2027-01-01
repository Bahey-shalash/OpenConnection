import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// Without the DNS proxy a rule that allows a name does not apply, and `explain` must not promise that it does.
@Suite struct ExplainAllowedByNameTests {
    @Test("a name allowed by rule is said to depend on the DNS proxy while it is not connected", arguments: [false, true])
    func dependsOnTheProxy(connected: Bool) async {
        var configuration = sampleConfiguration()
        configuration.policy.rules.append(Rule(id: "by-name", action: .allow, destination: Destination(.host, "example.org")))
        let service = FakeService(configuration: configuration)
        service.verification.dnsProxyConnected = connected
        let rule = ExplainedRule(ruleID: "by-name", action: .allow, destination: "example.org")
        service.explanation = ExplainReply(
            revision: 7, activeProfileID: nil, mode: .interactive, lookup: nil, connection: ExplainedVerdict(action: .allow, rule: rule, reason: "r"),
            connectionOtherwise: nil, matching: [rule], exceptions: [], addressRulesChecked: false)
        let run = await invoke(["explain", "example.org"], service: service)
        #expect(run.out.contains("does not apply now") == !connected, "\(run.out)\(run.err)")
    }
}
