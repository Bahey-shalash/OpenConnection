import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

/// The messages of a suggested rule, what the authorization table says about the call, and when a rule counts as waiting.
struct RuleProposalWireTests {
    private let topic = "RuleProposalWire"

    @Test("the suggestion and the reply have goldens")
    func theSuggestionAndTheReplyHaveGoldens() throws {
        let process = ProcessIdentity(path: "/Applications/Example.app/Contents/MacOS/Example", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456")
        let proposal = RuleProposal(action: .allow, host: "api.example.com", includeSubdomains: true, port: 443, transport: .tcp, process: process)
        try GoldenFile.expectCodable(proposal, topic, "RuleProposal.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        let result = RuleProposalResult(ruleID: "proposed-1", revision: 7)
        try GoldenFile.expectCodable(result, topic, "RuleProposalResult.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
    }

    /// Pins invariants.md F36: suggesting is open to every pinned client and always written down.
    @Test("suggesting needs no permission and is written down")
    func suggestingNeedsNoPermissionAndIsWrittenDown() {
        #expect(AgentOperation.proposeRule.authority == OperationAuthority(.boundConnection, origin: .recorded))
    }

    @Test("a rule waits while it is off and has a suggestion's ID")
    func aRuleWaitsWhileItIsOffAndHasASuggestionsID() {
        var rule = Rule(id: "proposed-1", action: .allow)
        #expect(!rule.isWaitingProposal, "it is on")
        rule.enabled = false
        #expect(rule.isWaitingProposal)
        rule.id = "mine"
        #expect(!rule.isWaitingProposal, "the owner's own rule that is off")
    }
}
