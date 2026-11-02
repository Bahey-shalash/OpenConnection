import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// What the alert offers for a name when the public suffix list is not loaded.
extension AlertRuleBuilderTests {
    private func domainChoice() -> AlertChoice {
        var choice = AlertChoice()
        choice.scope = .domain
        choice.lifetime = .forever
        return choice
    }

    /// Pins invariants.md K38 (BUG-MDL-12) and U18: without the list no domain scope should be offered, and `co.uk` is never guessed.
    @Test("without the list no domain scope is offered and co.uk is never guessed", .noPublicSuffixList)
    func withoutTheListNoDomainScopeIsOffered() {
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: ["www.bbc.co.uk"])
        let tokens = AlertRuleBuilder.tokens(for: request)
        #expect(tokens.contains { $0.scope == .host }, "the host scope is always there")
        #expect(!tokens.contains { $0.scope == .domain }, "\(tokens.map(\.title).joined(separator: ", "))")
        #expect(RegistrableDomain.of("www.bbc.co.uk") == nil)
        #expect(throws: (any Error).self) {
            try AlertRuleBuilder.rule(for: request, action: .allow, choice: domainChoice(), activeProfileID: nil, now: Date())
        }
    }

    /// Pins invariants.md U18: a connection without a verified name gets no domain scope, with the list or without it.
    @Test("a connection without a verified name gets no domain scope", .noPublicSuffixList)
    func connectionWithoutAVerifiedNameGetsNoDomainScope() {
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443)
        let tokens = AlertRuleBuilder.tokens(for: request)
        #expect(!tokens.contains { $0.scope == .domain })
        #expect(tokens.contains { $0.scope == .subnet }, "a bare address is widened to a /24 instead")
    }
}
