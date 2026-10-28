import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService

/// Prompt replies with rules, configuration read/write and settings, over real code-pinned anonymous XPC.
final class ConfigurationRPCTests: XCTestCase, @unchecked Sendable {
    override class func setUp() {
        super.setUp()
        ResponsibleAttribution.setLookupForTesting { _ in nil }
    }
    private func allowRule(_ id: String, address: String = "192.0.2.7") -> Rule {
        Rule(id: id, action: .allow, destination: Destination(.ip, address))
    }
    private func expectFailure(_ expected: ServiceReplyError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ServiceReplyError { XCTAssertEqual(error, expected, file: file, line: line) } catch {
            XCTFail("Unexpected \(error)", file: file, line: line)
        }
    }

    func testReplyWithRuleStoresRuleAnswersPromptAndDecidesLaterFlows() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let first = try await h.admit(provider, address: "192.0.2.7")
        XCTAssertEqual(first.evaluation.state, .pending)
        let second = try await h.admit(provider, address: "192.0.2.7")  // second prompt for the same destination, still pending
        XCTAssertEqual(second.evaluation.state, .pending)
        let prompts = try await h.prompts(agent)
        let prompt = try XCTUnwrap(prompts.first { $0.flow.id == first.id.uuidString })
        var rule = allowRule("")  // empty ID: the service picks one
        rule.process = IdentityPattern(path: h.executablePath)
        rule.notes = "from alert"
        let payload = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        XCTAssertTrue(result.ruleStored)
        let storedID = try XCTUnwrap(result.ruleID)
        XCTAssertTrue(storedID.hasPrefix("prompt-"))
        XCTAssertEqual(result.decision.action, .allow)
        XCTAssertEqual(result.decision.ruleID, storedID, "the new rule is the attribution of the answered flow")
        XCTAssertEqual(result.revision, 2)
        // The other waiting prompt is re-evaluated against the new policy and decided by the stored rule.
        let verdict = try await h.providerCall(provider) { $0.poll(flowID: second.id.uuidString, withReply: $1) }
        let decided = try JSONDecoder().decode(ProviderEvaluation.self, from: verdict)
        XCTAssertEqual(decided.state, .decided)
        XCTAssertEqual(decided.decision?.action, .allow)
        XCTAssertEqual(decided.decision?.ruleID, storedID)
        // A new flow is decided immediately.
        let third = try await h.admit(provider, address: "192.0.2.7")
        XCTAssertEqual(third.evaluation.decision?.ruleID, storedID)
        // Saved in the encrypted store, not only in memory.
        let reloaded = try await EncryptedConfigurationStore(url: h.directory.appendingPathComponent("configuration.enc"), keys: h.keys).load()
        XCTAssertEqual(reloaded?.revision, 2)
        XCTAssertEqual(reloaded?.configuration.policy.rules.map(\.id), [storedID])
        XCTAssertEqual(reloaded?.configuration.policy.rules.first?.notes, "from alert")
        let raw = try Data(contentsOf: h.directory.appendingPathComponent("configuration.enc"))
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("192.0.2.7"))
        await h.shutdown()
    }

    func testReplyRuleValidationLeavesPromptPendingAndOldRespondStillWorks() async throws {
        let h = try await ServiceHarness.make(rules: [allowRule("existing", address: "192.0.2.50")])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let flow = try await h.admit(provider, address: "198.51.100.1")
        let prompt = try await h.prompts(agent).first!
        func send(_ reply: PromptReply) async throws -> PromptReplyResult {
            let payload = try ConfigurationWire.encoder.encode(reply)
            return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        }
        // Action mismatch, duplicate ID, invalid destination: all rejected, prompt untouched.
        await expectFailure(.invalid("Rule action must match the reply")) {
            _ = try await send(PromptReply(token: prompt.token, action: .allow, rule: Rule(id: "x", action: .deny)))
        }
        await expectFailure(.invalid("A rule with this ID already exists")) {
            _ = try await send(PromptReply(token: prompt.token, action: .allow, rule: allowRule("existing")))
        }
        do {
            _ = try await send(
                PromptReply(token: prompt.token, action: .allow, rule: Rule(id: "bad", action: .allow, destination: Destination(.ip, "not-an-ip"))))
            XCTFail("Invalid destination accepted")
        } catch let error as ServiceReplyError { guard case .invalid = error else { return XCTFail("\(error)") } }
        let stillPending = try await h.prompts(agent)
        XCTAssertEqual(stillPending.count, 1)
        let revisions = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.configurationRevisions(withReply: $1) }
        XCTAssertEqual(revisions.revision, 1, "nothing was written")
        // A bare reply through the new call behaves like the old respond.
        let bare = try await send(PromptReply(token: prompt.token, action: .deny))
        XCTAssertFalse(bare.ruleStored)
        XCTAssertEqual(bare.decision.action, .deny)
        // The old call still works for another prompt.
        let other = try await h.admit(provider, address: "198.51.100.2")
        let old = try await h.prompts(agent).first { $0.flow.id == other.id.uuidString }!
        let decision = try await h.agentDecode(ServiceDecision.self, agent) { $0.respond(token: old.token.uuidString, action: "allow", withReply: $1) }
        XCTAssertEqual(decision.action, .allow)
        _ = flow
        await h.shutdown()
    }

    func testLifetimeTokensComeFromTheServiceAndOnceIsNotStored() async throws {
        let h = try await ServiceHarness.make(bootID: "boot:fixed-test-boot")
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        func prompt(_ address: String) async throws -> Prompt {
            let admitted = try await h.admit(provider, address: address)
            return try await h.prompts(agent).first { $0.flow.id == admitted.id.uuidString }!
        }
        func reply(_ prompt: Prompt, _ rule: Rule) async throws -> PromptReplyResult {
            let payload = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
            return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        }
        var restart = allowRule("until-restart", address: "192.0.2.21")
        restart.lifetime = Lifetime(.untilRestart)
        let p1 = try await prompt("192.0.2.21")
        XCTAssertEqual(p1.flow.bootID, "boot:fixed-test-boot")
        _ = try await reply(p1, restart)
        var exit = allowRule("until-exit", address: "192.0.2.22")
        exit.lifetime = Lifetime(.untilProcessExit)
        let p2 = try await prompt("192.0.2.22")
        _ = try await reply(p2, exit)
        var forged = allowRule("forged", address: "192.0.2.23")
        forged.lifetime = Lifetime(.untilProcessExit, token: "someone-else")
        let p3 = try await prompt("192.0.2.23")
        await expectFailure(.invalid("Lifetime token does not belong to this connection")) { _ = try await reply(p3, forged) }
        var once = allowRule("once", address: "192.0.2.24")
        once.lifetime = Lifetime(.once)
        let p4 = try await prompt("192.0.2.24")
        let onceResult = try await reply(p4, once)
        XCTAssertFalse(onceResult.ruleStored)
        XCTAssertEqual(onceResult.decision.action, .allow)
        let snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        let byID = Dictionary(uniqueKeysWithValues: snapshot.configuration.policy.rules.map { ($0.id, $0) })
        XCTAssertEqual(Set(byID.keys), ["until-restart", "until-exit"])
        XCTAssertEqual(byID["until-restart"]?.lifetime?.token, "boot:fixed-test-boot")
        XCTAssertEqual(byID["until-exit"]?.lifetime?.token, p2.flow.process.instanceID)
        // The "until restart" rule matches the next flow of this boot.
        let next = try await h.admit(provider, address: "192.0.2.21")
        XCTAssertEqual(next.evaluation.decision?.ruleID, "until-restart")
        await h.shutdown()
    }

    func testConfigurationReadWriteRevisionsAndValidation() async throws {
        let h = try await ServiceHarness.make(rules: [allowRule("r1")])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        var snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        XCTAssertEqual(snapshot.revision, 1)
        XCTAssertEqual(snapshot.configuration.policy.rules.map(\.id), ["r1"])
        XCTAssertEqual(snapshot.effectiveMode, .interactive)
        func change(_ ops: [ConfigurationOperation], at revision: UInt64) async throws -> ConfigurationChangeResult {
            let payload = try ConfigurationWire.encoder.encode(ConfigurationChange(expectedRevision: revision, operations: ops))
            return try await h.agentDecode(ConfigurationChangeResult.self, agent) { $0.updateConfiguration(payload: payload, withReply: $1) }
        }
        var domainRule = Rule(id: "r2", action: .deny, destination: Destination(.domain, "ads.example.com"))
        domainRule.groupID = "g1"
        domainRule.profileID = "work"
        let result = try await change(
            [
                .upsertGroup(RuleGroup(id: "g1", name: "Group")), .upsertProfile(Profile(id: "work", name: "Work", mode: .silentDeny)),
                .upsertRule(domainRule), .setOperationMode(.silentAllow), .setRuleEnabled(id: "r1", enabled: false)
            ], at: 1)
        XCTAssertEqual(result.revision, 2)
        XCTAssertEqual(result.effectiveMode, .silentAllow)
        // Stale revision, nothing applied.
        await expectFailure(.revisionConflict(current: 2)) { _ = try await change([.deleteRule(id: "r1")], at: 1) }
        // Invalid operations are rejected as a whole with a reason; the revision does not move.
        await expectFailure(.invalid("Unknown rule")) { _ = try await change([.upsertRule(Rule(id: "r3", action: .allow)), .deleteRule(id: "missing")], at: 2) }
        var orphan = Rule(id: "r4", action: .allow)
        orphan.groupID = "no-such-group"
        do {
            _ = try await change([.upsertRule(orphan)], at: 2)
            XCTFail("Unknown group accepted")
        } catch let error as ServiceReplyError { guard case .invalid = error else { return XCTFail("\(error)") } }
        do {
            _ = try await change([.deleteProfile(id: "work")], at: 2)
            XCTFail("Profile still referenced")
        } catch let error as ServiceReplyError { guard case .invalid = error else { return XCTFail("\(error)") } }
        snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        XCTAssertEqual(snapshot.revision, 2)
        XCTAssertEqual(snapshot.configuration.policy.rules.map(\.id).sorted(), ["r1", "r2"])
        XCTAssertEqual(snapshot.configuration.policy.rules.first { $0.id == "r1" }?.enabled, false)
        XCTAssertEqual(snapshot.configuration.profiles.map(\.id), ["work"])
        XCTAssertEqual(snapshot.configuration.policy.groups?.first?.name, "Group")
        // Switching the profile is runtime state: no revision change, mode follows the profile, the live policy follows too.
        let switched = try await change([.setActiveProfile("work")], at: 2)
        XCTAssertEqual(switched.revision, 2)
        XCTAssertEqual(switched.effectiveMode, .silentDeny)
        let flow = try await h.admit(provider, address: "203.0.113.9")
        XCTAssertEqual(flow.evaluation.decision?.action, .deny, "silent deny mode of the active profile is applied to new flows")
        await expectFailure(.invalid("Unknown profile")) { _ = try await change([.setActiveProfile("ghost")], at: 2) }
        // Blocklist entries can be left out of a read to keep it small.
        var listRule = Rule(id: "b1", action: .deny, destination: Destination(.domain, "tracker.example"))
        listRule.groupID = "bl"
        _ = try await change([.upsertGroup(RuleGroup(id: "bl", isBlocklist: true)), .upsertRule(listRule)], at: 2)
        let slim = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: false, withReply: $1) }
        XCTAssertFalse(slim.configuration.policy.rules.contains { $0.id == "b1" })
        XCTAssertEqual(slim.omittedRuleCounts, ["bl": 1])
        // Oversized and malformed payloads.
        let huge = Data(repeating: 0x20, count: ConfigurationWire.maximumRequestBytes + 1)
        await expectFailure(.invalid("Payload too large")) { _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: huge, withReply: $1) } }
        await expectFailure(.invalid("Malformed request")) {
            _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: Data("{}".utf8), withReply: $1) }
        }
        // Persisted: a fresh store instance sees every change.
        let reloaded = try await EncryptedConfigurationStore(url: h.directory.appendingPathComponent("configuration.enc"), keys: h.keys).load()
        XCTAssertEqual(reloaded?.revision, 3)
        await h.shutdown()
    }

    func testSettingsAreVersionedEncryptedAndOpaque() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let initial = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        XCTAssertEqual(initial.revision, 0)
        func update(_ json: String, at revision: UInt64) async throws -> ConfigurationRevisions {
            let payload = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: revision, data: Data(json.utf8)))
            return try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.updateSettings(payload: payload, withReply: $1) }
        }
        let first = try await update(#"{"alertTimeout":45,"secretLookingValue":"plaintext-marker"}"#, at: 0)
        XCTAssertEqual(first.settingsRevision, 1)
        XCTAssertEqual(first.revision, 1, "rules revision is independent")
        let second = try await update(#"{"alertTimeout":60}"#, at: 1)
        XCTAssertEqual(second.settingsRevision, 2)
        await expectFailure(.revisionConflict(current: 2)) { _ = try await update("{}", at: 1) }
        await expectFailure(.invalid("Settings must be a JSON object up to \(ConfigurationWire.maximumSettingsBytes) bytes")) {
            _ = try await update("[1,2]", at: 2)
        }
        let read = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        XCTAssertEqual(read.revision, 2)
        XCTAssertEqual(String(decoding: read.data, as: UTF8.self), #"{"alertTimeout":60}"#)
        // Encrypted on disk and bound to its key.
        _ = try await update(#"{"secretLookingValue":"plaintext-marker"}"#, at: 2)
        let raw = try Data(contentsOf: h.directory.appendingPathComponent("settings.enc"))
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("plaintext-marker"))
        let wrong = EncryptedSettingsStore(url: h.directory.appendingPathComponent("settings.enc"), keys: StaticKeys(9), keyIdentifier: "k1")
        do {
            _ = try await wrong.load()
            XCTFail("Wrong key opened the settings")
        } catch {}
        // A new service instance picks the saved settings up.
        let again = try await EncryptedSettingsStore(url: h.directory.appendingPathComponent("settings.enc"), keys: h.keys, keyIdentifier: "k1").load()
        XCTAssertEqual(again?.revision, 3)
        await h.shutdown()
    }

    func testWritesNeedAnAuthorizedUserReadsAndBareAnswersDoNot() async throws {
        let nobody = geteuid() &+ 1
        let h = try await ServiceHarness.make(writers: [nobody])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let read = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        XCTAssertEqual(read.revision, 1)
        let change = try ConfigurationWire.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) } }
        let settings = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateSettings(payload: settings, withReply: $1) } }
        let flow = try await h.admit(provider, address: "192.0.2.77")
        let prompt = try await h.prompts(agent).first!
        let withRule = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: allowRule("sneaky", address: "192.0.2.77")))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.respondWithRule(payload: withRule, withReply: $1) } }
        let bare = try ConfigurationWire.encoder.encode(PromptReply(token: prompt.token, action: .allow))
        let answered = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: bare, withReply: $1) }
        XCTAssertEqual(answered.decision.action, .allow)
        XCTAssertFalse(answered.ruleStored)
        let revisions = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.configurationRevisions(withReply: $1) }
        XCTAssertEqual(revisions, ConfigurationRevisions(revision: 1, settingsRevision: 0))
        _ = flow
        await h.shutdown()
    }

    func testProviderRoleCannotReachConfigurationAndWrongPinIsRejected() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        // The provider listener exports ProviderRPC only; an agent-style call is not delivered.
        let wrongRole = h.connect(h.providerServer.listener.endpoint, AgentRPC.self)
        let rejected = expectation(description: "Configuration call on the provider role fails")
        rejected.assertForOverFulfill = false
        let proxy = try XCTUnwrap(wrongRole.remoteObjectProxyWithErrorHandler { _ in rejected.fulfill() } as? AgentRPC)
        proxy.configuration(includeBlocklistRules: true) { _, _ in
            XCTFail("Provider role served a configuration read")
            rejected.fulfill()
        }
        await fulfillment(of: [rejected], timeout: 5)
        // A peer with a different code pin never reaches the exported object.
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        let store = EncryptedConfigurationStore(url: h.directory.appendingPathComponent("other.enc"), keys: h.keys)
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "k1", expectedRevision: nil)
        let storedConfiguration = try await store.load()
        let loaded = try XCTUnwrap(storedConfiguration)
        let config = try await ConfigurationService(store: store, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: service)
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: try .codeDirectoryHash(Data(repeating: 0, count: 20)), coordinator: service, configuration: config)
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let blocked = expectation(description: "Wrong pin rejects configuration write")
        blocked.assertForOverFulfill = false
        let wrongProxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { _ in blocked.fulfill() } as? AgentRPC)
        wrongProxy.updateConfiguration(payload: Data("{}".utf8)) { _, _ in
            XCTFail("Wrong-code peer reached the configuration")
            blocked.fulfill()
        }
        await fulfillment(of: [blocked], timeout: 5)
        await h.shutdown()
    }

    func testUnavailableWhenServiceHasNoConfiguration() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator)
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let answered = expectation(description: "unavailable")
        let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { _ in answered.fulfill() } as? AgentRPC)
        proxy.configurationRevisions { data, error in
            XCTAssertNil(data)
            XCTAssertEqual(error.map(ServiceReplyError.init(wire:)), .unavailable)
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 5)
    }
}
