import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import SharedTestSupport
import Testing

@testable import PolicyService

/// Scripted programs for the application-change tests. A build is a `FakeCode` (ad hoc, as the linker signs a local build) with its
/// own identifier and CDHash; a launch is a token of this user and session that `FakeCodeSigning` answers for. Nothing is compiled,
/// signed or started, so the tests also run where no toolchain is installed.
final class ScriptedPrograms: @unchecked Sendable {
    let signing = FakeCodeSigning()
    private let lock = NSLock()
    private var builds: [String: FakeCode] = [:]
    private var nextPID: Int32 = 99_000

    /// The program `name` at its fixed path, now built from `variant`. Replaces the earlier build at that path.
    @discardableResult
    func build(_ name: String, variant: String) -> String {
        let path = "/private/tmp/oc-scripted-programs/\(name)"
        var code = FakeCode.adHoc(identifier: "\(name)-\(variant).bin")
        code.cdHash = Data(SHA256.hash(data: Data((name + variant).utf8)).prefix(20))
        code.executablePath = path
        lock.withLock { builds[path] = code }
        signing.register(disk: code, atPath: path)
        return path
    }

    /// Starts the current build at `path` and returns the new process's audit token.
    func launch(_ path: String) throws -> Data {
        let (code, pid) = lock.withLock { () -> (FakeCode?, Int32) in
            defer { nextPID += 1 }
            return (builds[path], nextPID)
        }
        let token = try scriptedToken(pid: pid)
        signing.register(try #require(code, "no build at \(path)"), auditToken: token)
        return token
    }

    /// The process ends: its token no longer names running code.
    func stop(_ token: Data) { signing.failLookup(auditToken: token, with: errSecCSNoSuchCode) }
}

/// Application change protection end to end over real code-pinned XPC, with scripted programs behind the flows: the user's rule reply
/// stores the program's designated requirement; a rebuilt program at the same path then raises an "application changed" prompt, and
/// the sub-panel actions work.
@Suite(.tags(.integration))
struct ApplicationIdentityGuardIntegrationTests {
    private func makeGuard(_ programs: ScriptedPrograms) async throws -> ApplicationIdentityGuard {
        ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: programs.signing, clock: SystemClock())
    }

    private func resolve(_ h: ServiceHarness, _ agent: NSXPCConnection, _ token: UUID, _ action: IdentityChangeAction) async throws -> IdentityChangeResult {
        let payload = try WireCoding.encoder.encode(IdentityChangeReply(token: token, action: action))
        return try await h.agentDecode(IdentityChangeResult.self, agent) { $0.resolveIdentityChange(payload: payload, withReply: $1) }
    }

    private func allowRule(for path: String) -> Rule {
        var rule = Rule(id: "", action: .allow)
        rule.process = IdentityPattern(path: path)
        return rule
    }

    private func answerWithRule(_ h: ServiceHarness, _ agent: NSXPCConnection, flow: UUID, path: String) async throws -> PromptReplyResult {
        let prompt = try await h.prompts(agent).first { $0.flow.id == flow.uuidString }!
        let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: allowRule(for: path)))
        return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
    }

    @Test("rule reply stores the requirement and a rebuilt program raises the change prompt")
    func ruleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt() async throws {
        let programs = ScriptedPrograms()
        let path = programs.build("changing-app", variant: "v1")
        let token1 = try programs.launch(path)
        let guardian = try await makeGuard(programs)
        let h = try await ServiceHarness.make(identityGuard: guardian, codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()

        // 1. First connection asks. The reply stores an allow rule and, with it, the program's designated requirement.
        let admitted = try await h.admit(provider, address: "198.51.100.10", token: token1)
        #expect(admitted.evaluation.state == .pending)
        let firstPrompts = try await h.prompts(agent)
        #expect(firstPrompts.first?.identityChange == nil)
        let result = try await answerWithRule(h, agent, flow: admitted.id, path: path)
        #expect(result.ruleStored)
        #expect(result.codeRequirementsStored?.count == 1)
        let stored = try await h.agentDecode([CodeRequirementRecord].self, agent) { $0.codeRequirements(withReply: $1) }
        #expect(stored.count == 1)
        let record = try #require(stored.first)
        #expect(record.key == ExecutableKey.key(forPath: path))
        #expect(record.signatureKind == .adHoc)
        #expect(record.identifier == "changing-app-v1.bin")
        #expect(record.cdHash?.count == 20)
        let hex = try #require(record.cdHash).map { String(format: "%02x", $0) }.joined()
        #expect(record.requirement.contains(hex), "an ad hoc program is pinned to its exact build")

        // 2. The same program connects again: the rule applies, the requirement is satisfied.
        let again = try await h.admit(provider, address: "198.51.100.11", token: token1)
        #expect(again.evaluation.decision?.action == .allow)
        #expect((again.evaluation.decision?.policyEvidence?.warnings ?? []) == [])

        // 3. The program is rebuilt at the same path (an update, or malware) and started again. The allow rule still matches
        //    by path, but the stored requirement is not satisfied, so the flow goes to the alert instead of being allowed.
        programs.stop(token1)
        programs.build("changing-app", variant: "v2")
        let token2 = try programs.launch(path)
        // The provider presents the same envelope each time it re-admits a flow, so keep one.
        let envelope = ProviderFlowEnvelope(
            id: UUID(), sourceAppAuditToken: token2, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.12", remotePort: 443, observedAt: Date())
        let envelopePayload = try WireCoding.encoder.encode(envelope)
        func present() async throws -> ProviderEvaluation {
            try WireCoding.decoder.decode(
                ProviderEvaluation.self, from: try await h.providerCall(provider) { $0.evaluate(payload: envelopePayload, withReply: $1) })
        }
        let changed = (id: envelope.id, evaluation: try await present())
        #expect(changed.evaluation.state == .pending, "an Allow rule is not applied silently to a modified program")
        let again2 = try await present()
        #expect(again2.state == .pending, "re-admission before the answer returns the same prompt")
        let prompt = try await h.prompts(agent).first { $0.flow.id == changed.id.uuidString }!
        #expect(prompt.flow.process.storedRequirement == .unsatisfied)
        #expect(prompt.policyEvidence?.warnings == [.identityRequirementUnsatisfied])
        let change = try #require(prompt.identityChange)
        #expect(change.subjects.count == 1)
        let subject = change.subjects[0]
        #expect(subject.role == .process)
        #expect(subject.path == path)
        #expect(subject.issues.contains(.requirementNotSatisfied))
        #expect(subject.issues.contains(.codeHashChanged))
        #expect(subject.issues.contains(.identifierChanged), "the rebuilt program has another signing identifier")
        #expect(change.severity == .suspicious)
        #expect(subject.stored.cdHash == record.cdHash)
        #expect(subject.current?.cdHash != record.cdHash)
        #expect(subject.current?.signatureKind == .adHoc)
        #expect(subject.acceptable)

        // 4. A plain Allow is refused while the change is unresolved; a plain Deny is fine for others, but we resolve instead.
        let plain = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow))
        await expectFailure(.invalid("identity-change-pending")) { _ = try await h.agentCall(agent) { $0.respondWithRule(payload: plain, withReply: $1) } }
        await expectFailure(.other("Response rejected")) {
            _ = try await h.agentCall(agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        }

        // 5. Accept Modification: the new requirement replaces the old, and the flow is decided by the ordinary policy (the rule).
        let accepted = try await resolve(h, agent, prompt.token, .acceptModification)
        #expect(accepted.decision?.action == .allow)
        #expect(accepted.prompt == nil)
        #expect(accepted.records.first?.acceptedModifications == 1)
        #expect(accepted.records.first?.cdHash != record.cdHash)
        #expect(accepted.records.first?.createdAt == record.createdAt)
        let polled = try await h.providerCall(provider) { $0.poll(flowID: changed.id.uuidString, withReply: $1) }
        #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: polled).decision?.action == .allow)
        let next = try await h.admit(provider, address: "198.51.100.13", token: token2)
        #expect(next.evaluation.decision?.action == .allow, "the accepted build is the new baseline")
        // A repeated admission of the already-resolved flow does not trip the immutable-flow check.
        let repeated = try await present()
        #expect(repeated.decision?.action == .allow)

        // 6. Deny Any Connection on the next change: extra-high-priority deny rule for the program, flow denied, later flows denied.
        programs.stop(token2)
        programs.build("changing-app", variant: "v3")
        let token3 = try programs.launch(path)
        let third = try await h.admit(provider, address: "198.51.100.14", token: token3)
        let prompt3 = try await h.prompts(agent).first { $0.flow.id == third.id.uuidString }!
        let denied = try await resolve(h, agent, prompt3.token, .denyAnyConnection)
        #expect(denied.decision?.action == .deny)
        let ruleID = try #require(denied.ruleID)
        let snapshot = await h.configuration.snapshot()
        let rule = try #require(snapshot.configuration.policy.rules.first { $0.id == ruleID })
        #expect(rule.action == .deny)
        #expect(rule.priority == 2)
        #expect(rule.process?.path == path)
        let after = try await h.admit(provider, address: "198.51.100.15", token: token3)
        #expect(after.evaluation.decision?.action == .deny)
        #expect(after.evaluation.decision?.ruleID == ruleID)
    }

    @Test("Block This App after a change also closes a place that a rule of the same rank keeps open")
    func blockingAChangedProgramClosesItsPlaces() async throws {
        let programs = ScriptedPrograms()
        let (path, other) = (programs.build("changing-app", variant: "v1"), programs.build("other-app", variant: "v1"))
        let token1 = try programs.launch(path)
        let h = try await ServiceHarness.make(identityGuard: try await makeGuard(programs), codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let first = try await h.admit(provider, address: "198.51.100.10", token: token1)
        _ = try await answerWithRule(h, agent, flow: first.id, path: path)
        for (id, program) in [("open", path), ("other", other)] {
            var place = Rule(id: id, action: .allow, priority: RulePriority.extraHigh, destination: Destination(.ip, "198.51.100.11"))
            place.process = IdentityPattern(path: program)
            let revision = await h.configuration.snapshot().revision
            _ = try await h.configuration.apply(ConfigurationChange(expectedRevision: revision, operations: [.upsertRule(place)]))
        }
        programs.stop(token1)
        programs.build("changing-app", variant: "v2")
        let token2 = try programs.launch(path)
        let changed = try await h.admit(provider, address: "198.51.100.12", token: token2)
        let prompt = try #require(try await h.prompts(agent).first { $0.flow.id == changed.id.uuidString })
        let denied = try await resolve(h, agent, prompt.token, .denyAnyConnection)
        let after = try await h.admit(provider, address: "198.51.100.11", token: token2)
        #expect(after.evaluation.decision?.action == .deny)
        #expect(after.evaluation.decision?.ruleID == denied.ruleID)
        let rules = await h.configuration.snapshot().configuration.policy.rules
        #expect(rules.rule("open")?.priority == RulePriority.regular)
        #expect(rules.rule("other")?.priority == RulePriority.extraHigh, "another program's rule stays as it is")
    }

    @Test("only an answer stores a requirement: seeing the program does not, nor does a rule made without a question")
    func onlyAnAnswerStoresARequirement() async throws {
        let programs = ScriptedPrograms()
        let path = programs.build("some-app", variant: "v1")
        let token = try programs.launch(path)
        let guardian = try await makeGuard(programs)
        let h = try await ServiceHarness.make(identityGuard: guardian, codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let first = try await h.admit(provider, address: "198.51.100.10", token: token)
        #expect(await guardian.store.count == 0)
        let answered = try await answerWithRule(h, agent, flow: first.id, path: path)
        #expect(await guardian.store.count == 1)
        _ = try await guardian.store.remove(key: ExecutableKey.key(forPath: path))
        var rule = allowRule(for: path)
        rule.id = "made-by-hand"
        let change = ConfigurationChange(
            expectedRevision: await h.configuration.snapshot().revision, operations: [.deleteRule(id: try #require(answered.ruleID)), .upsertRule(rule)])
        let revision = try await h.configuration.apply(change).revision
        _ = try await h.admit(provider, address: "198.51.100.11", token: token)
        #expect(await guardian.store.count == 0)
        _ = try await h.configuration.apply(ConfigurationChange(expectedRevision: revision, operations: [.deleteRule(id: rule.id)]))
        let asked = try await h.admit(provider, address: "198.51.100.12", token: token)
        _ = try await answerWithRule(h, agent, flow: asked.id, path: path)
        #expect(await guardian.store.count == 1)
    }

    @Test("disable identity check forgets the requirement and falls back to the ordinary prompt")
    func disableIdentityCheckForgetsTheRequirementAndFallsBackToTheOrdinaryPrompt() async throws {
        let programs = ScriptedPrograms()
        let path = programs.build("unchecked-app", variant: "v1")
        let token1 = try programs.launch(path)
        let h = try await ServiceHarness.make(identityGuard: try await makeGuard(programs), codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        // Only an "ask" rule would keep asking; use a deny-less setup: the reply stores an allow rule.
        let admitted = try await h.admit(provider, address: "198.51.100.20", token: token1)
        _ = try await answerWithRule(h, agent, flow: admitted.id, path: path)
        programs.stop(token1)
        programs.build("unchecked-app", variant: "v2")
        let token2 = try programs.launch(path)
        let changed = try await h.admit(provider, address: "198.51.100.21", token: token2)
        let prompt = try await h.prompts(agent).first { $0.flow.id == changed.id.uuidString }!
        #expect(prompt.identityChange != nil)
        let result = try await resolve(h, agent, prompt.token, .disableIdentityCheck)
        #expect(result.removedKeys == [ExecutableKey.key(forPath: path)])
        #expect(result.decision?.action == .allow, "without the check the allow rule applies")
        let remaining = try await h.agentDecode([CodeRequirementRecord].self, agent) { $0.codeRequirements(withReply: $1) }
        #expect(remaining.isEmpty)
        let later = try await h.admit(provider, address: "198.51.100.22", token: token2)
        #expect(later.evaluation.decision?.action == .allow)
    }

    @Test("accepted modification that still asks becomes an ordinary prompt")
    func acceptedModificationThatStillAsksBecomesAnOrdinaryPrompt() async throws {
        let programs = ScriptedPrograms()
        let path = programs.build("asking-app", variant: "v1")
        let token1 = try programs.launch(path)
        let guardian = try await makeGuard(programs)
        let h = try await ServiceHarness.make(identityGuard: guardian, codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        // A requirement stored by hand, without any rule: after acceptance the policy has no rule, so the flow still asks.
        let now = Date()
        try await guardian.store.replace(
            CodeRequirementRecord(
                key: ExecutableKey.key(forPath: path), path: path, requirement: "identifier \"some.other.program\"", identifier: "some.other.program",
                teamIdentifier: nil, cdHash: nil, signatureKind: .adHoc, createdAt: now, updatedAt: now, acceptedModifications: 0))
        let flow = try await h.admit(provider, address: "198.51.100.30", token: token1)
        let prompt = try await h.prompts(agent).first { $0.flow.id == flow.id.uuidString }!
        #expect(prompt.identityChange != nil)
        let result = try await resolve(h, agent, prompt.token, .acceptModification)
        #expect(result.decision == nil)
        let remaining = try #require(result.prompt)
        #expect(remaining.token == prompt.token, "same prompt, same deadline")
        #expect(remaining.identityChange == nil)
        #expect(remaining.flow.process.storedRequirement == .satisfied)
        // It is an ordinary prompt now: the plain allow is accepted.
        let answered = try await h.agentDecode(ServiceDecision.self, agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        #expect(answered.action == .allow)
    }

    @Test("only an administrator may accept or disable and a standard user may still deny")
    func onlyAnAdministratorMayAcceptOrDisableAndAStandardUserMayStillDeny() async throws {
        let programs = ScriptedPrograms()
        let path = programs.build("guarded-app", variant: "v1")
        let token = try programs.launch(path)
        let guardian = try await makeGuard(programs)
        // The connecting user is not in the writer list, so it is a standard user.
        let h = try await ServiceHarness.make(writers: [geteuid() &+ 1], identityGuard: guardian, codeSigning: programs.signing)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let now = Date()
        try await guardian.store.replace(
            CodeRequirementRecord(
                key: ExecutableKey.key(forPath: path), path: path, requirement: "identifier \"some.other.program\"", identifier: nil,
                teamIdentifier: nil, cdHash: nil, signatureKind: .adHoc, createdAt: now, updatedAt: now, acceptedModifications: 0))
        let flow = try await h.admit(provider, address: "198.51.100.40", token: token)
        let prompt = try await h.prompts(agent).first { $0.flow.id == flow.id.uuidString }!
        await expectFailure(.unauthorized) { _ = try await self.resolve(h, agent, prompt.token, .acceptModification) }
        await expectFailure(.unauthorized) { _ = try await self.resolve(h, agent, prompt.token, .disableIdentityCheck) }
        let removal = try WireCoding.encoder.encode(CodeRequirementRemoval(key: ExecutableKey.key(forPath: path)))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.removeCodeRequirement(payload: removal, withReply: $1) } }
        let denied = try await resolve(h, agent, prompt.token, .denyAnyConnection)
        #expect(denied.decision?.action == .deny)
        let snapshot = await h.configuration.snapshot()
        #expect(snapshot.configuration.policy.rules.first { $0.id == denied.ruleID }?.userID == geteuid(), "a standard user's deny rule is scoped to that user")
        let stillThere = await guardian.store.count
        #expect(stillThere == 1)
    }

    @Test("without a guard nothing changes")
    func withoutAGuardNothingChanges() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let flow = try await h.admit(provider, address: "198.51.100.50")
        let prompt = try await h.prompts(agent).first { $0.flow.id == flow.id.uuidString }!
        #expect(prompt.identityChange == nil)
        #expect(prompt.flow.process.storedRequirement == nil)
        await expectFailure(.unavailable) { _ = try await h.agentCall(agent) { $0.codeRequirements(withReply: $1) } }
        await expectFailure(.unavailable) { _ = try await self.resolve(h, agent, prompt.token, .denyAnyConnection) }
        var rule = Rule(id: "", action: .allow)
        rule.process = IdentityPattern(path: h.executablePath)
        let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        #expect(result.codeRequirementsStored == nil)
    }

    /// Found in the test VM: after a rule for `curl` in a terminal, any other tool in that terminal raised "the signature of the terminal
    /// changed". The tool's signature had been stored, and was checked, under the terminal's path.
    @Test("tools run by one program do not pass for changes of that program")
    func toolsRunByOneProgramDoNotPassForChangesOfThatProgram() async throws {
        let programs = ScriptedPrograms()
        let paths = ["terminal", "first-tool", "second-tool"].map { programs.build($0, variant: "v1") }
        let (terminal, first, second) = (try programs.launch(paths[0]), try programs.launch(paths[1]), try programs.launch(paths[2]))
        let clock = ManualClock()
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: programs.signing, clock: clock)
        let identity = ProcessIdentityResolver(inspector: programs.signing, clock: clock)
        let session = ProviderFlowSession(
            admission: try PolicyCoordinator(policy: Policy(rules: []), clock: clock, identityGuard: guardian),
            flowResolver: TrustedFlowResolver(
                identity: identity, responsible: ResponsibleAttribution { $0 == terminal ? nil : try? identity.resolve(auditToken: terminal) }))
        func connect(_ token: Data) async throws -> String {
            let id = UUID()
            _ = try await session.evaluate(
                ProviderFlowEnvelope(
                    id: id, sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                    observedAt: clock.now()))
            return id.uuidString
        }
        let stored = try await guardian.remember(await guardian.requirements(flowID: try await connect(first)))
        #expect(Set(stored.map { "\($0.path) \($0.identifier ?? "")" }) == ["\(paths[0]) terminal-v1.bin", "\(paths[1]) first-tool-v1.bin"])
        let other = await guardian.assessment(forFlow: try await connect(second))
        #expect(other == ApplicationIdentityGuard.Assessment(process: .satisfied))
        // A rebuilt tool is still noticed, as the tool.
        programs.build("first-tool", variant: "v2")
        let changed = await guardian.assessment(forFlow: try await connect(try programs.launch(paths[1])))
        #expect(changed?.change?.subjects.map(\.path) == [paths[1]])
        #expect(changed?.change?.subjects.map(\.role) == [.helper])
    }
}
