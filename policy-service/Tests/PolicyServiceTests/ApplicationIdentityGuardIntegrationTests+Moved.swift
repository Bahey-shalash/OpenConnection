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

    private struct Outcome {
        var evaluations: [ProviderEvaluation]
        var rules: [String]
        var requirements: Int
    }
    /// Answers the program's first connection with a rule for that address, starts it again from a new folder, and connects to `addresses`, each
    /// question answered the same way.
    private func answerThenStartAgain(
        existing: [Rule], then addresses: [String], administrator: Bool = true, diskIsFull: Bool = false
    ) async throws -> Outcome {
        let signing = FakeCodeSigning()
        func start(_ number: Int) throws -> Data {
            var code = FakeCode.adHoc(identifier: "org.example.tool")
            code.executablePath = path(number)
            let token = try scriptedToken(pid: 99_500 + Int32(number))
            signing.register(code, auditToken: token)
            return token
        }
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: signing, clock: SystemClock())
        let h = try await ServiceHarness.make(rules: existing, writers: administrator ? nil : [], identityGuard: guardian, codeSigning: signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        if diskIsFull { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.directory.path) }
        defer { if diskIsFull { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path) } }
        func connect(to address: String, start number: Int, token: Data) async throws -> ProviderEvaluation {
            let asked = try await h.admit(provider, address: address, token: token)
            guard asked.evaluation.state == .pending else { return asked.evaluation }
            let prompt = try #require(try await h.prompts(agent).first { $0.flow.id == asked.id.uuidString })
            var rule = allow("answer-\(number)-\(address)", path: path(number), only: address)
            if !administrator { rule.userID = geteuid() }
            let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
            let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
            #expect(result.ruleStored == !diskIsFull)
            return asked.evaluation
        }
        #expect(try await connect(to: "198.51.100.10", start: 2, token: try start(2)).state == .pending)
        let token = try start(3)
        var evaluations: [ProviderEvaluation] = []
        for address in addresses { evaluations.append(try await connect(to: address, start: 3, token: token)) }
        return Outcome(
            evaluations: evaluations, rules: await h.configuration.currentPolicy().rules.map(\.id), requirements: await guardian.store.all().count)
    }

    @Test("an answer for one app does not hand it an older allow for another app of the same name")
    func anAnswerDoesNotHandOverAnOlderAllow() async throws {
        let older = allow("older", path: path(1))
        #expect(try await answerThenStartAgain(existing: [older], then: ["198.51.100.11"]).evaluations.first?.state == .pending)
    }

    @Test("an answer follows the app into its next folder")
    func anAnswerFollowsTheApp() async throws {
        var block = allow("block", path: path(1), only: "192.0.2.1")
        block.action = .deny
        let own = allow("own", path: "/Applications/Tool.app/Contents/MacOS/Tool")
        #expect(try await answerThenStartAgain(existing: [block, own], then: ["198.51.100.10"]).evaluations.first?.decision?.action == .allow)
    }

    @Test("an answer takes the place of the allows from an earlier folder, and never of a block")
    func anAnswerReplacesTheAllowsOfAnEarlierFolder() async throws {
        var block = allow("block", path: path(1), only: "192.0.2.1")
        block.action = .deny
        let own = allow("own", path: "/Applications/Tool.app/Contents/MacOS/Tool")
        let older = [allow("older", path: path(1)), allow("older-2", path: path(1), only: "198.51.100.10")]
        let outcome = try await answerThenStartAgain(existing: [block, own] + older, then: ["198.51.100.10", "198.51.100.11", "198.51.100.10"])
        #expect(outcome.evaluations.map(\.state) == [.decided, .pending, .decided], "asked once for each server and not at every start")
        #expect(outcome.rules == ["block", "own", "answer-2-198.51.100.10", "answer-3-198.51.100.11"], "the first answer is still in force")
    }

    @Test("an answer leaves an allow that the person may not change, and the app is asked about again")
    func anAnswerLeavesWhatThePersonMayNotChange() async throws {
        let outcome = try await answerThenStartAgain(existing: [allow("older", path: path(1))], then: ["198.51.100.11"], administrator: false)
        #expect(outcome.evaluations.map(\.state) == [.pending])
        #expect(outcome.rules.first == "older")
        #expect(outcome.requirements == 0)
    }

    /// An administrator answered for a program of their own, and the other person lost the rule for theirs.
    @Test("an answer leaves the allows of another person, and takes the place of the person's own")
    func anAnswerLeavesTheAllowsOfAnotherPerson() async throws {
        var mine = allow("mine", path: path(1), only: "198.51.100.20")
        mine.userID = geteuid()
        var theirs = mine
        (theirs.id, theirs.userID) = ("theirs", geteuid() + 1)
        let outcome = try await answerThenStartAgain(existing: [mine, theirs], then: ["198.51.100.11"])
        #expect(outcome.rules.first == "theirs")
        #expect(!outcome.rules.contains("mine"))
        #expect(outcome.evaluations.map(\.state) == [.pending], "their allow is not for this person")
    }

    @Test("an answer that cannot be saved stores no requirement, which the older allow would follow")
    func anAnswerThatCannotBeSavedChangesNothing() async throws {
        let outcome = try await answerThenStartAgain(existing: [allow("older", path: path(1))], then: ["198.51.100.11"], diskIsFull: true)
        #expect(outcome.evaluations.map(\.state) == [.pending])
        #expect(outcome.rules == ["older"])
        #expect(outcome.requirements == 0)
    }
}
