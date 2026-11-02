import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The scope tokens an alert offers for a request, and the sentence that summarises it.
extension AlertRuleBuilderTests {
    @Test("the scope tokens cover host, port, domain, local network and any connection")
    func scopeTokensCoverHostPortDomainLocalNetworkAndAnyConnection() {
        let r = sampleRequest(host: "www.example.org", port: 80)
        let all = AlertRuleBuilder.tokens(for: r)
        #expect(
            all.map(\.title) == [
                "Only www.example.org", "Only www.example.org and port 80 TCP", "Only domain example.org", "Only domain example.org and port 80 TCP",
                "Only port 80 TCP", "Any connection"
            ])
        #expect(all.filter { !$0.advanced }.count == 5, "five rows show before D is pressed")
        #expect(all.last?.scope == .anyServer)
        let local = AlertRuleBuilder.tokens(for: sampleRequest(host: nil, port: 5353, local: true))
        #expect(local.contains { $0.title == "Only local network" })
        #expect(local.contains { $0.title == "Only 203.0.113.7" })
        let incoming = AlertRequest(flowID: "i", processPath: "/usr/bin/x", remoteAddress: "198.51.100.1", remotePort: 22, direction: .incoming)
        #expect(AlertRuleBuilder.tokens(for: incoming).first?.title == "Only from 198.51.100.1")
        #expect(AlertRuleBuilder.summary(for: incoming) == "x wants to accept an incoming connection from 198.51.100.1 on port 22")
    }
}
