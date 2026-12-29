import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// `propose-rule`: what it sends the service and what it tells the person.
struct ProposeRuleCommandTests {
    private func service() -> FakeService {
        let service = FakeService(configuration: sampleConfiguration())
        service.proposalResult = RuleProposalResult(ruleID: "proposed-1", revision: 8)
        return service
    }

    @Test("a suggestion names the program, the server and the port, and says that it waits")
    func aSuggestionNamesWhatItIsAbout() async throws {
        let s = service()
        let run = await invoke(
            ["propose-rule", "allow", "API.example.com", "-a", "/Applications/Example.app", "-p", "443", "-t"], service: s, origin: .terminal)
        #expect(run.status == 0, "\(run.err)")
        #expect(
            run.out
                == "Suggested: allow API.example.com for /Applications/Example.app/Contents/MacOS/Example (rule proposed-1). It does nothing until you "
                + "allow it in the app.\n")
        let sent = try #require(s.proposals.first)
        #expect(sent.action == .allow)
        #expect(sent.host == "api.example.com")
        #expect(sent.includeSubdomains == nil)
        #expect(sent.port == 443)
        #expect(sent.transport == .tcp)
        #expect(sent.process?.teamIdentifier == "TEAM123456")
    }

    @Test("an address, the names below a name, and JSON")
    func anAddressSubdomainsAndJSON() async throws {
        let s = service()
        _ = await invoke(["propose-rule", "deny", "192.0.2.7"], service: s)
        _ = await invoke(["propose-rule", "deny", "example.com", "-s"], service: s)
        let json = await invoke(["propose-rule", "deny", "example.com", "-j"], service: s)
        #expect(json.out.contains("proposed-1"))
        #expect(s.proposals.map(\.address) == ["192.0.2.7", nil, nil])
        #expect(s.proposals.map(\.includeSubdomains) == [nil, true, nil])
    }

    @Test(
        "what is not a rule is refused before the service is asked",
        arguments: [
            ["ask", "example.com"], ["allow", "not a name"], ["allow", "192.0.2.7", "-s"], ["allow", "example.com", "-p", "0"],
            ["allow", "example.com", "-t", "-u"], ["allow"]
        ])
    func whatIsNotARuleIsRefused(_ arguments: [String]) async {
        let s = service()
        let run = await invoke(["propose-rule"] + arguments, service: s)
        #expect(run.status == 2, "\(run.out)")
        #expect(s.proposals.isEmpty)
    }
}
