import XCTest
import Clocks
import CryptoKit
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
@testable import PolicyService
import PolicyWire
import Security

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
        signing.register(try XCTUnwrap(code, "no build at \(path)"), auditToken: token)
        return token
    }

    /// The process ends: its token no longer names running code.
    func stop(_ token: Data) { signing.failLookup(auditToken: token, with: errSecCSNoSuchCode) }
}

/// Application change protection end to end over real code-pinned XPC, with scripted programs behind the flows: the user's rule reply
/// stores the program's designated requirement; a rebuilt program at the same path then raises an "application changed" prompt, and
/// the sub-panel actions work.
final class ApplicationChangeTests: XCTestCase, @unchecked Sendable {
    private func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ServiceReplyError { XCTAssertEqual(error, expected, file: file, line: line) } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }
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

    func testRuleReplyStoresTheRequirementAndARebuiltProgramRaisesTheChangePrompt() async throws {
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
        XCTAssertEqual(admitted.evaluation.state, .pending)
        let firstPrompts = try await h.prompts(agent)
        XCTAssertNil(firstPrompts.first?.identityChange)
        let result = try await answerWithRule(h, agent, flow: admitted.id, path: path)
        XCTAssertTrue(result.ruleStored)
        XCTAssertEqual(result.codeRequirementsStored?.count, 1)
        let stored = try await h.agentDecode([CodeRequirementRecord].self, agent) { $0.codeRequirements(withReply: $1) }
        XCTAssertEqual(stored.count, 1)
        let record = try XCTUnwrap(stored.first)
        XCTAssertEqual(record.key, ExecutableKey.key(forPath: path))
        XCTAssertEqual(record.signatureKind, .adHoc)
        XCTAssertEqual(record.identifier, "changing-app-v1.bin")
        XCTAssertEqual(record.cdHash?.count, 20)
        let hex = try XCTUnwrap(record.cdHash).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(record.requirement.contains(hex), "an ad hoc program is pinned to its exact build")

        // 2. The same program connects again: the rule applies, the requirement is satisfied.
        let again = try await h.admit(provider, address: "198.51.100.11", token: token1)
        XCTAssertEqual(again.evaluation.decision?.action, .allow)
        XCTAssertEqual(again.evaluation.decision?.policyEvidence?.warnings ?? [], [])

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
        XCTAssertEqual(changed.evaluation.state, .pending, "an Allow rule is not applied silently to a modified program")
        let again2 = try await present()
        XCTAssertEqual(again2.state, .pending, "re-admission before the answer returns the same prompt")
        let prompt = try await h.prompts(agent).first { $0.flow.id == changed.id.uuidString }!
        XCTAssertEqual(prompt.flow.process.storedRequirement, .unsatisfied)
        XCTAssertEqual(prompt.policyEvidence?.warnings, [.identityRequirementUnsatisfied])
        let change = try XCTUnwrap(prompt.identityChange)
        XCTAssertEqual(change.subjects.count, 1)
        let subject = change.subjects[0]
        XCTAssertEqual(subject.role, .process)
        XCTAssertEqual(subject.path, path)
        XCTAssertTrue(subject.issues.contains(.requirementNotSatisfied))
        XCTAssertTrue(subject.issues.contains(.codeHashChanged))
        XCTAssertTrue(subject.issues.contains(.identifierChanged), "the rebuilt program has another signing identifier")
        XCTAssertEqual(change.severity, .suspicious)
        XCTAssertEqual(subject.stored.cdHash, record.cdHash)
        XCTAssertNotEqual(subject.current?.cdHash, record.cdHash)
        XCTAssertEqual(subject.current?.signatureKind, .adHoc)
        XCTAssertTrue(subject.acceptable)

        // 4. A plain Allow is refused while the change is unresolved; a plain Deny is fine for others, but we resolve instead.
        let plain = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow))
        await expectFailure(.invalid("identity-change-pending")) { _ = try await h.agentCall(agent) { $0.respondWithRule(payload: plain, withReply: $1) } }
        await expectFailure(.other("Response rejected")) {
            _ = try await h.agentCall(agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        }

        // 5. Accept Modification: the new requirement replaces the old, and the flow is decided by the ordinary policy (the rule).
        let accepted = try await resolve(h, agent, prompt.token, .acceptModification)
        XCTAssertEqual(accepted.decision?.action, .allow)
        XCTAssertNil(accepted.prompt)
        XCTAssertEqual(accepted.records.first?.acceptedModifications, 1)
        XCTAssertNotEqual(accepted.records.first?.cdHash, record.cdHash)
        XCTAssertEqual(accepted.records.first?.createdAt, record.createdAt)
        let polled = try await h.providerCall(provider) { $0.poll(flowID: changed.id.uuidString, withReply: $1) }
        XCTAssertEqual(try WireCoding.decoder.decode(ProviderEvaluation.self, from: polled).decision?.action, .allow)
        let next = try await h.admit(provider, address: "198.51.100.13", token: token2)
        XCTAssertEqual(next.evaluation.decision?.action, .allow, "the accepted build is the new baseline")
        // A repeated admission of the already-resolved flow does not trip the immutable-flow check.
        let repeated = try await present()
        XCTAssertEqual(repeated.decision?.action, .allow)

        // 6. Deny Any Connection on the next change: extra-high-priority deny rule for the program, flow denied, later flows denied.
        programs.stop(token2)
        programs.build("changing-app", variant: "v3")
        let token3 = try programs.launch(path)
        let third = try await h.admit(provider, address: "198.51.100.14", token: token3)
        let prompt3 = try await h.prompts(agent).first { $0.flow.id == third.id.uuidString }!
        let denied = try await resolve(h, agent, prompt3.token, .denyAnyConnection)
        XCTAssertEqual(denied.decision?.action, .deny)
        let ruleID = try XCTUnwrap(denied.ruleID)
        let snapshot = await h.configuration.snapshot()
        let rule = try XCTUnwrap(snapshot.configuration.policy.rules.first { $0.id == ruleID })
        XCTAssertEqual(rule.action, .deny)
        XCTAssertEqual(rule.priority, 2)
        XCTAssertEqual(rule.process?.path, path)
        let after = try await h.admit(provider, address: "198.51.100.15", token: token3)
        XCTAssertEqual(after.evaluation.decision?.action, .deny)
        XCTAssertEqual(after.evaluation.decision?.ruleID, ruleID)
    }

    func testDisableIdentityCheckForgetsTheRequirementAndFallsBackToTheOrdinaryPrompt() async throws {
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
        XCTAssertNotNil(prompt.identityChange)
        let result = try await resolve(h, agent, prompt.token, .disableIdentityCheck)
        XCTAssertEqual(result.removedKeys, [ExecutableKey.key(forPath: path)])
        XCTAssertEqual(result.decision?.action, .allow, "without the check the allow rule applies")
        let remaining = try await h.agentDecode([CodeRequirementRecord].self, agent) { $0.codeRequirements(withReply: $1) }
        XCTAssertTrue(remaining.isEmpty)
        let later = try await h.admit(provider, address: "198.51.100.22", token: token2)
        XCTAssertEqual(later.evaluation.decision?.action, .allow)
    }

    func testAcceptedModificationThatStillAsksBecomesAnOrdinaryPrompt() async throws {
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
        XCTAssertNotNil(prompt.identityChange)
        let result = try await resolve(h, agent, prompt.token, .acceptModification)
        XCTAssertNil(result.decision)
        let remaining = try XCTUnwrap(result.prompt)
        XCTAssertEqual(remaining.token, prompt.token, "same prompt, same deadline")
        XCTAssertNil(remaining.identityChange)
        XCTAssertEqual(remaining.flow.process.storedRequirement, .satisfied)
        // It is an ordinary prompt now: the plain allow is accepted.
        let answered = try await h.agentDecode(ServiceDecision.self, agent) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        XCTAssertEqual(answered.action, .allow)
    }

    func testOnlyAnAdministratorMayAcceptOrDisableAndAStandardUserMayStillDeny() async throws {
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
        XCTAssertEqual(denied.decision?.action, .deny)
        let snapshot = await h.configuration.snapshot()
        XCTAssertEqual(
            snapshot.configuration.policy.rules.first { $0.id == denied.ruleID }?.userID, geteuid(), "a standard user's deny rule is scoped to that user")
        let stillThere = await guardian.store.count
        XCTAssertEqual(stillThere, 1)
    }

    func testWithoutAGuardNothingChanges() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let flow = try await h.admit(provider, address: "198.51.100.50")
        let prompt = try await h.prompts(agent).first { $0.flow.id == flow.id.uuidString }!
        XCTAssertNil(prompt.identityChange)
        XCTAssertNil(prompt.flow.process.storedRequirement)
        await expectFailure(.unavailable) { _ = try await h.agentCall(agent) { $0.codeRequirements(withReply: $1) } }
        await expectFailure(.unavailable) { _ = try await self.resolve(h, agent, prompt.token, .denyAnyConnection) }
        var rule = Rule(id: "", action: .allow)
        rule.process = IdentityPattern(path: h.executablePath)
        let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        XCTAssertNil(result.codeRequirementsStored)
    }

    func testStoredRequirementsPersistEncryptedAndSurviveARestartAndReKey() async throws {
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = StaticKeys()
        func open(_ id: String) async throws -> CodeRequirementStore {
            try await CodeRequirementStore(
                file: EncryptedSettingsStore(
                    url: directory.appendingPathComponent("codereq.enc"), keys: keys, keyIdentifier: id, format: CodeRequirementStore.format,
                    maximumBytes: CodeRequirementStore.maximumFileBytes))
        }
        let store = try await open("k1")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let record = CodeRequirementRecord(
            key: "/Applications/X.app/Contents/MacOS/X", path: "/Applications/X.app/Contents/MacOS/X", requirement: "identifier \"x\" and anchor apple",
            identifier: "x", teamIdentifier: nil, cdHash: Data(repeating: 1, count: 20), signatureKind: .apple, createdAt: now, updatedAt: now,
            acceptedModifications: 0)
        let inserted = try await store.insertIfAbsent(record)
        let insertedAgain = try await store.insertIfAbsent(record)
        XCTAssertTrue(inserted)
        XCTAssertFalse(insertedAgain)
        let raw = String(decoding: try Data(contentsOf: directory.appendingPathComponent("codereq.enc")), as: UTF8.self)
        XCTAssertFalse(raw.contains("com.apple") || raw.contains("anchor apple"), "encrypted at rest")
        let reopened = try await open("k1")
        let loaded = await reopened.all()
        XCTAssertEqual(loaded, [record])
        // A malformed requirement is never saved.
        var bad = record
        bad.key = "bad"
        bad.requirement = "identifier ("
        do {
            _ = try await store.insertIfAbsent(bad)
            XCTFail("accepted a malformed requirement")
        } catch { XCTAssertEqual(error as? CodeRequirementStoreError, .invalidRequirement) }
        try await store.rekey(to: "k2")
        let rekeyed = try await open("k2")
        let again = await rekeyed.all()
        XCTAssertEqual(again, [record])
        do {
            _ = try await open("k1")
            XCTFail("the old key identifier must no longer open the file")
        } catch {}
    }

    func testTranslocatedPathsShareOneKey() {
        let a = "/private/var/folders/ab/cdef/T/AppTranslocation/11111111-2222-3333-4444-555555555555/d/Foo.app/Contents/MacOS/Foo"
        let b = "/private/var/folders/zz/yyyy/T/AppTranslocation/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/d/Foo.app/Contents/MacOS/Foo"
        XCTAssertEqual(ExecutableKey.key(forPath: a), ExecutableKey.key(forPath: b))
        XCTAssertEqual(ExecutableKey.key(forPath: "/Applications/Foo.app/Contents/MacOS/Foo"), "/Applications/Foo.app/Contents/MacOS/Foo")
    }
    /// BUG-IDN-01 in the service: an unclassified signature (`SignatureKind.unknown`) is "could not be checked", never a basis for a
    /// stored requirement, and stored records keep decoding, old ones and ones that carry the new value.
    func testAnUnclassifiedSignatureCouldNotBeChecked() throws {
        XCTAssertFalse(ApplicationIdentityGuard.isCheckable(.unknown))
        for kind in [SignatureKind.unsigned, .adHoc, .apple, .developer, .otherAnchor, .invalid] {
            XCTAssertTrue(ApplicationIdentityGuard.isCheckable(kind), kind.rawValue)
        }
        XCTAssertFalse(ApplicationIdentityGuard.mayStoreRequirement(for: .unknown))
        XCTAssertFalse(ApplicationIdentityGuard.mayStoreRequirement(for: .unsigned))
        XCTAssertFalse(ApplicationIdentityGuard.mayStoreRequirement(for: .invalid))
        for kind in [SignatureKind.adHoc, .apple, .developer, .otherAnchor] {
            XCTAssertTrue(ApplicationIdentityGuard.mayStoreRequirement(for: kind), kind.rawValue)
        }
        // invariants.md D08: the record's `signatureKind` is the raw string. Every value written before `unknown` existed still decodes.
        for raw in ["unsigned", "adHoc", "apple", "developer", "otherAnchor", "invalid", "unknown"] {
            let head = #"{"key":"k","path":"/p","requirement":"cdhash H\"00\"","signatureKind":""#
            let json = head + raw + #"","createdAt":"2027-01-15T08:00:00Z","updatedAt":"2027-01-15T08:00:00Z","acceptedModifications":0}"#
            let record = try WireCoding.decoder.decode(CodeRequirementRecord.self, from: Data(json.utf8))
            XCTAssertEqual(record.signatureKind.rawValue, raw)
        }
    }
}
