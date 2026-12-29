import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// Who answers for a program nobody is logged in as. Found in the test VM: a service running as root waited 29 seconds in Ask mode and was
/// then denied, and nobody had been asked.
extension AgentEndpointIntegrationTests {
    private func ask(_ id: String, userID: UInt32, session: String, _ h: ServiceHarness) async throws {
        var flow = h.manualFlow(id, path: "/usr/local/bin/\(id)", instance: id)
        flow.userID = userID
        flow.loginSessionID = session
        guard case .pending = try await h.coordinator.evaluate(flow, principal: AgentPrincipal(userID: userID, sessionID: session)) else {
            Issue.record("Expected a prompt for \(id)")
            return
        }
    }
    private func answer(_ prompt: Prompt, _ rule: Rule, _ h: ServiceHarness, _ agent: NSXPCConnection) async throws -> PromptReplyResult {
        let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: rule.action, rule: rule))
        return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
    }

    @Test("an administrator is asked about the programs of system accounts, and the answer can become a rule")
    func anAdministratorAnswersForSystemPrograms() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        try await ask("daemon", userID: 0, session: "audit-session:100000", h)
        try await ask("neighbour", userID: geteuid() &+ 1, session: "audit-session:7", h)
        let prompts = try await h.prompts(agent)
        #expect(prompts.map(\.flow.id) == ["daemon"], "another person's question is theirs")
        #expect(await h.coordinator.pendingPromptCount(for: h.principal, administrator: true) == 1)
        let result = try await answer(try #require(prompts.first), allowRule("for-daemon", address: "198.51.100.5"), h, agent)
        #expect(result.ruleStored)
        #expect(await h.coordinator.decision(for: "daemon")?.action == .allow)
        await h.shutdown()
    }

    @Test("a user who is not an administrator neither sees nor answers a system program's question")
    func aUserWithoutTheRightIsNotAskedForSystemPrograms() async throws {
        let h = try await ServiceHarness.make(writers: [geteuid() &+ 1])
        defer { Task { await h.shutdown() } }
        try await ask("daemon", userID: 0, session: "audit-session:100000", h)
        #expect(try await h.prompts(h.connectAgent()).isEmpty)
        let waiting = await h.coordinator.outstandingPrompts(for: h.principal, administrator: true)
        let token = try #require(waiting.first).token
        await #expect(throws: ServiceError.unauthorized) { _ = try await h.coordinator.respond(token: token, action: .allow, principal: h.principal) }
        await h.shutdown()
    }

    @Test("a person is asked about their own programs in every session")
    func aPersonIsAskedAboutTheirOwnProgramsInEverySession() async throws {
        let h = try await ServiceHarness.make(writers: [])
        defer { Task { await h.shutdown() } }
        try await ask("over-ssh", userID: geteuid(), session: "audit-session:4242", h)
        #expect(try await h.prompts(h.connectAgent()).map(\.flow.id) == ["over-ssh"])
        await h.shutdown()
    }
}
