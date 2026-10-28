import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// What the alert offers for a name when the public suffix list is not loaded.
final class DomainScopeWithoutSuffixListTests: XCTestCase {
    /// Pins invariants.md K38 (BUG-MDL-12) and U18: without the list no domain scope should be offered, and `co.uk` is never guessed.
    func testWithoutTheListNoDomainScopeShouldBeOffered() {
        RegistrableDomain.use(nil)
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: ["www.bbc.co.uk"])
        let tokens = AlertRuleBuilder.tokens(for: request)
        XCTAssertTrue(tokens.contains { $0.scope == .host }, "the host scope is always there")
        XCTAssertFalse(tokens.contains { $0.scope == .domain }, tokens.map(\.title).joined(separator: ", "))
        XCTAssertNil(RegistrableDomain.of("www.bbc.co.uk"))
        XCTAssertThrowsError(try AlertRuleBuilder.rule(for: request, action: .allow, choice: domainChoice(), activeProfileID: nil, now: Date()))
    }
    private func domainChoice() -> AlertChoice {
        var choice = AlertChoice()
        choice.scope = .domain
        choice.lifetime = .forever
        return choice
    }

    /// Pins invariants.md U18: a connection without a verified name gets no domain scope, with the list or without it.
    func testAConnectionWithoutAVerifiedNameGetsNoDomainScope() {
        RegistrableDomain.use(nil)
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443)
        let tokens = AlertRuleBuilder.tokens(for: request)
        XCTAssertFalse(tokens.contains { $0.scope == .domain })
        XCTAssertTrue(tokens.contains { $0.scope == .subnet }, "a bare address is widened to a /24 instead")
    }
}
