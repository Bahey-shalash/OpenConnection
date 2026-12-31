import Clocks
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// An updated program opens several connections at once, and each waits with a prompt of its own. One answer about the program is enough.
extension ApplicationIdentityGuardIntegrationTests {
    /// Three connections wait: two of the program's new build and one of a build that came after it. The first is answered with `action`.
    private func answerOne(_ action: IdentityChangeAction, allowed: Bool = true) async throws -> (decisions: [Action?], changes: [Bool]) {
        let programs = ScriptedPrograms()
        let path = programs.build("updated-app", variant: "v1")
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: programs.signing, clock: SystemClock())
        var rule = Rule(id: "allow", action: .allow)
        rule.process = IdentityPattern(path: path)
        let h = try await ServiceHarness.make(rules: allowed ? [rule] : [], identityGuard: guardian, codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let now = Date()
        try await guardian.store.replace(
            CodeRequirementRecord(
                key: ExecutableKey.key(forPath: path), path: path, requirement: "identifier \"updated-app-v1.bin\"", identifier: "updated-app-v1.bin",
                teamIdentifier: nil, cdHash: nil, signatureKind: .adHoc, createdAt: now, updatedAt: now, acceptedModifications: 0))
        programs.build("updated-app", variant: "v2")
        let updated = try programs.launch(path)
        let first = try await h.admit(provider, address: "198.51.100.40", token: updated).id
        let second = try await h.admit(provider, address: "198.51.100.41", token: updated).id
        programs.build("updated-app", variant: "v3")
        let third = try await h.admit(provider, address: "198.51.100.42", token: try programs.launch(path)).id
        let agent = h.connectAgent()
        let prompts = try await h.prompts(agent)
        #expect(prompts.map { $0.identityChange != nil } == [true, true, true])
        let asked = try #require(prompts.first { $0.flow.id == first.uuidString })
        let payload = try WireCoding.encoder.encode(IdentityChangeReply(token: asked.token, action: action))
        _ = try await h.agentDecode(IdentityChangeResult.self, agent) { $0.resolveIdentityChange(payload: payload, withReply: $1) }
        let left = try await h.prompts(agent)
        var decisions: [Action?] = []
        for id in [first, second, third] { decisions.append(await h.coordinator.decision(for: id.uuidString)?.action) }
        return (decisions, [first, second, third].map { id in left.first { $0.flow.id == id.uuidString }?.identityChange != nil })
    }

    @Test("an accepted update holds for the program's other waiting connections, and not for one of other code")
    func anAcceptedUpdateHoldsForTheOtherWaitingConnections() async throws {
        let answered = try await answerOne(.acceptModification)
        #expect(answered.decisions == [.allow, .allow, nil])
        #expect(answered.changes == [false, false, true])
    }

    @Test("a check that is switched off is off for the program's other waiting connections too")
    func aDisabledCheckIsOffForTheOtherWaitingConnections() async throws {
        #expect(try await answerOne(.disableIdentityCheck).decisions == [.allow, .allow, .allow])
    }

    @Test("without a rule the other connections still ask, but no longer about the update")
    func withoutARuleTheOthersStillAsk() async throws {
        let answered = try await answerOne(.acceptModification, allowed: false)
        #expect(answered.decisions == [nil, nil, nil])
        #expect(answered.changes == [false, false, true])
    }
}
