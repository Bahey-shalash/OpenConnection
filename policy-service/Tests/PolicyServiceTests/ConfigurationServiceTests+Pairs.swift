import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// A block from a question is kept as two rules (`RulePair`). Pins invariants.md F42.
extension ConfigurationServiceTests {
    @Test("a program blocked by its signature in a question is blocked by its path as well, and an allow stays one rule", arguments: [Action.deny, .allow])
    func aBlockFromAQuestionIsAPair(action: Action) async throws {
        let f = try await fixture()
        var asked = flow("asked")
        asked.process.codeIdentifier = "com.example.app"
        asked.process.teamIdentifier = "TEAM123456"
        asked.process.signatureTrusted = true
        guard case .pending(let prompt) = try await f.coordinator.evaluate(asked, principal: principal) else {
            Issue.record("expected a prompt")
            return
        }
        var rule = Rule(id: "saved", action: action)
        rule.process = ProgramNames(asked.process).signed
        rule.lifetime = Lifetime(.untilLogout)
        let reply = try await f.service.respond(PromptReply(token: prompt.token, action: action, rule: rule), principal: principal)
        #expect(reply.ruleStored && reply.ruleID == "saved" && reply.ruleError == nil)
        let rules = try #require(try await f.store.load()).configuration.policy.rules
        let saved = rules.filter { $0.id.hasPrefix("saved") }
        #expect(saved.allSatisfy { $0.lifetime?.token == "session-A" })
        let names = ProgramNames(asked.process)
        #expect(saved.map(\.process) == (action == .deny ? [names.path, names.signed] : [names.signed]))
        #expect(RuleList(saved).shownCount == 1)
    }
}
