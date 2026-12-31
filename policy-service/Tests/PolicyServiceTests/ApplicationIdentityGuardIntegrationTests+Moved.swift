import Clocks
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import SharedTestSupport
import Testing

@testable import PolicyService

/// A downloaded app that macOS runs from another folder at every start, and another app that only has the same name.
extension ApplicationIdentityGuardIntegrationTests {
    private func path(_ start: Int) -> String {
        "/private/var/folders/ab/cd/T/AppTranslocation/0A1B2C3D-0000-4000-8000-00000000000\(start)/d/Tool.app/Contents/MacOS/Tool"
    }
    private func allow(_ id: String, path: String, only address: String? = nil) -> Rule {
        var rule = Rule(id: id, action: .allow, destination: address.map { Destination(.ip, $0) })
        rule.process = IdentityPattern(path: path)
        return rule
    }

    /// Answers the program's first connection with a rule for that address, starts it again from a new folder, and connects to `address`.
    private func answerThenStartAgain(existing: [Rule], then address: String) async throws -> ProviderEvaluation {
        let signing = FakeCodeSigning()
        func start(_ number: Int) throws -> Data {
            var code = FakeCode.adHoc(identifier: "org.example.tool")
            code.executablePath = path(number)
            let token = try scriptedToken(pid: 99_500 + Int32(number))
            signing.register(code, auditToken: token)
            return token
        }
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: signing, clock: SystemClock())
        let h = try await ServiceHarness.make(rules: existing, identityGuard: guardian, codeSigning: signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let asked = try await h.admit(provider, address: "198.51.100.10", token: try start(2))
        #expect(asked.evaluation.state == .pending)
        let prompt = try #require(try await h.prompts(agent).first { $0.flow.id == asked.id.uuidString })
        let reply = PromptReply(token: prompt.token, action: .allow, rule: allow("", path: path(2), only: "198.51.100.10"))
        let payload = try WireCoding.encoder.encode(reply)
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        #expect(result.ruleStored)
        return try await h.admit(provider, address: address, token: try start(3)).evaluation
    }

    @Test("an answer for one app does not hand it an older allow for another app of the same name")
    func anAnswerDoesNotHandOverAnOlderAllow() async throws {
        let older = allow("older", path: path(1))
        #expect(try await answerThenStartAgain(existing: [older], then: "198.51.100.11").state == .pending)
    }

    @Test("an answer follows the app into its next folder")
    func anAnswerFollowsTheApp() async throws {
        var block = allow("block", path: path(1), only: "192.0.2.1")
        block.action = .deny
        let own = allow("own", path: "/Applications/Tool.app/Contents/MacOS/Tool")
        #expect(try await answerThenStartAgain(existing: [block, own], then: "198.51.100.10").decision?.action == .allow)
    }
}
