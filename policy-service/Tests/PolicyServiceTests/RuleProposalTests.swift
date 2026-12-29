import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// What the service makes of a suggested rule.
struct RuleProposalTests {
    private let path = "/Applications/Example.app/Contents/MacOS/Example"

    /// Pins invariants.md F36: the rule is off, the caller's own and in no group, and names what the owner is asked about.
    @Test("the rule is off and belongs to the caller's user")
    func theRuleIsOffAndBelongsToTheCallersUser() throws {
        let process = ProcessIdentity(path: path, codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456")
        let rule = try RuleProposals.rule(
            for: RuleProposal(action: .allow, host: "API.Example.com.", port: 443, transport: .tcp, process: process), userID: 501)
        #expect(rule.isWaitingProposal)
        #expect(rule.userID == 501)
        #expect(rule.groupID == nil)
        #expect(rule.profileID == nil)
        #expect(rule.notes == nil)
        #expect((rule.priority ?? 0) == 0)
        #expect(rule.destination?.kind == .host)
        #expect(rule.destination?.value == "api.example.com")
        #expect(rule.ports?.map(\.lower) == [443])
        #expect(rule.transport == .tcp)
        #expect(
            rule.process
                == IdentityPattern(path: path, codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", requireTrustedSignature: true),
            "the path stays beside the signature the caller claims")
    }

    @Test("a name can stand for the names below it, and an address for itself")
    func aNameCanStandForTheNamesBelowIt() throws {
        let names = try RuleProposals.rule(for: RuleProposal(action: .deny, host: "example.com", includeSubdomains: true), userID: 501)
        #expect(names.destination?.kind == .domain)
        #expect(names.process == nil)
        let address = try RuleProposals.rule(for: RuleProposal(action: .deny, address: "192.0.2.7"), userID: 501)
        #expect(address.destination?.kind == .ip)
    }

    @Test(
        "a suggestion that names no single server or no real program is refused",
        arguments: [
            RuleProposal(action: .ask, host: "example.com"), RuleProposal(action: .allow),
            RuleProposal(action: .allow, host: "example.com", address: "192.0.2.7"), RuleProposal(action: .allow, host: "not a name"),
            RuleProposal(action: .allow, address: "example.com"), RuleProposal(action: .allow, address: "0.0.0.0/0"),
            RuleProposal(action: .allow, host: "example.com", process: ProcessIdentity(path: "Example")),
            RuleProposal(action: .allow, host: "example.com", process: ProcessIdentity(path: "/bin/a\nSafari")),
            RuleProposal(action: .allow, host: "example.com", process: ProcessIdentity(path: "/bin/a\u{202E}irafaS")),
            RuleProposal(action: .allow, host: "example.com", process: ProcessIdentity(path: "/bin/a", codeIdentifier: "com.apple.\u{0}x")),
            RuleProposal(action: .allow, host: "example.com", process: ProcessIdentity(path: "/" + String(repeating: "a", count: 4_096)))
        ])
    func aSuggestionThatNamesNoServerOrProgramIsRefused(_ proposal: RuleProposal) {
        #expect(throws: ServiceError.self) { try RuleProposals.rule(for: proposal, userID: 501) }
    }
}

extension ConfigurationServiceTests {
    /// Pins invariants.md F36: a program that repeats itself adds nothing, one that does not stop is stopped, and no rule in force changes.
    @Test("the same suggestion waits once and only so many wait")
    func theSameSuggestionWaitsOnceAndOnlySoManyWait() async throws {
        let f = try await fixture()
        let before = await f.service.currentConfiguration().configuration.policy.rules.map(\.id)
        let first = try await f.service.propose(RuleProposal(action: .allow, host: "a0.example.com"), as: standard(.terminal))
        let again = try await f.service.propose(RuleProposal(action: .allow, host: "a0.example.com"), as: standard(.terminal))
        #expect(again == first)
        for index in 1..<RuleProposals.maximumWaiting {
            _ = try await f.service.propose(RuleProposal(action: .allow, host: "a\(index).example.com"), as: standard(.terminal))
        }
        await #expect(throws: ServiceError.self) {
            _ = try await f.service.propose(RuleProposal(action: .allow, host: "more.example.com"), as: self.standard(.terminal))
        }
        let rules = await f.service.currentConfiguration().configuration.policy.rules
        #expect(rules.filter(\.isWaitingProposal).count == RuleProposals.maximumWaiting)
        #expect(rules.filter { !$0.isWaitingProposal }.map(\.id) == before)
        // Another user's suggestions are counted on their own.
        let other = ConfigurationActor(userID: me + 1, isAdministrator: false, origin: .terminal)
        _ = try await f.service.propose(RuleProposal(action: .allow, host: "a0.example.com"), as: other)
    }
}
