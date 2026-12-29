import PortsTestSupport
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// The alert request built from a service prompt.
@MainActor struct AlertRequestTests {
    @Test("a prompt keeps the verified and the asserted names separate")
    func promptConversionKeepsVerifiedAndAssertedNamesSeparate() throws {
        var flow = Flow(
            id: "f1", process: ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.example.curl", teamIdentifier: "T123456789", instanceID: "i"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.4", remotePort: 8443, verifiedHostnames: nil,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.assertedHostname = "claimed.example.com"
        flow.suspectedHostnames = ["guess.example.com"]
        flow.loginSessionID = "audit-session:7"
        let principal = AgentPrincipal(userID: 501, sessionID: "audit-session:7")
        let json: [String: Any] = [
            "token": UUID().uuidString, "flow": try JSONSerialization.jsonObject(with: JSONEncoder().encode(flow)),
            "principal": try JSONSerialization.jsonObject(with: JSONEncoder().encode(principal)), "hideFromMonitor": false, "attempts": 12
        ]
        let prompt = try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: json))
        let request = AlertRequest(prompt: prompt)
        #expect(request.verifiedHostnames.isEmpty)
        #expect(request.assertedHostname == "claimed.example.com")
        #expect(request.suspectedHostnames == ["guess.example.com"] && request.bestName == nil, "a guess is no name to make a rule from")
        #expect(request.displayHost == "198.51.100.4", "an asserted name is never shown as the destination")
        #expect(request.remotePort == 8443)
        #expect(request.loginSessionID == "audit-session:7")
        #expect(request.processInstanceID == "i")
        #expect(request.attempts == 12, "how often the program asked reaches the alert")
        #expect(AlertRuleBuilder.summary(for: request) == "curl wants to connect to 198.51.100.4 on port 8443")
    }
}
