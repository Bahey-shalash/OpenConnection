import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// `ConfigurationService` behind real code-pinned anonymous XPC: configuration and settings reads and writes, revisions, validation,
/// persistence, and the settings the service enforces.
@Suite(.tags(.integration))
struct ConfigurationServiceIntegrationTests {
    var me: UInt32 { geteuid() }

    func decided(_ evaluation: Evaluation, sourceLocation: SourceLocation = #_sourceLocation) -> ServiceDecision? {
        if case .decided(let value) = evaluation { return value }
        Issue.record("Expected a decision", sourceLocation: sourceLocation)
        return nil
    }

    let work = Profile(id: "work", name: "Work", mode: .silentDeny, priority: 1, networks: [NetworkMatch(wifiSSID: "Office")])
    let homeRouter = "10:00:00:00:00:01"
    let home = Profile(
        id: "home", name: "Home", mode: .silentAllow, priority: 0,
        networks: [NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")])
    let cafe = Profile(id: "cafe", name: "Cafe", mode: .interactive, priority: 0, networks: [])
    let recryptWork = Profile(id: "work", name: "Work", mode: .silentDeny)
    func allowRule(_ id: String, address: String = "192.0.2.7") -> Rule {
        Rule(id: id, action: .allow, destination: Destination(.ip, address))
    }

    @Test("configuration read write revisions and validation")
    func configurationReadWriteRevisionsAndValidation() async throws {
        let h = try await ServiceHarness.make(rules: [allowRule("r1")])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        var snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        #expect(snapshot.revision == 1)
        #expect(snapshot.configuration.policy.rules.map(\.id) == ["r1"])
        #expect(snapshot.effectiveMode == .interactive)
        func change(_ ops: [ConfigurationOperation], at revision: UInt64) async throws -> ConfigurationChangeResult {
            let payload = try WireCoding.encoder.encode(ConfigurationChange(expectedRevision: revision, operations: ops))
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
        #expect(result.revision == 2)
        #expect(result.effectiveMode == .silentAllow)
        // Stale revision, nothing applied.
        await expectFailure(.revisionConflict(current: 2)) { _ = try await change([.deleteRule(id: "r1")], at: 1) }
        // Invalid operations are rejected as a whole with a reason; the revision does not move.
        await expectFailure(.invalid("Unknown rule")) { _ = try await change([.upsertRule(Rule(id: "r3", action: .allow)), .deleteRule(id: "missing")], at: 2) }
        var orphan = Rule(id: "r4", action: .allow)
        orphan.groupID = "no-such-group"
        do {
            _ = try await change([.upsertRule(orphan)], at: 2)
            Issue.record("Unknown group accepted")
        } catch let error as ServiceReplyError {
            guard case .invalid = error else {
                Issue.record("\(error)")
                return
            }
        }
        do {
            _ = try await change([.deleteProfile(id: "work")], at: 2)
            Issue.record("Profile still referenced")
        } catch let error as ServiceReplyError {
            guard case .invalid = error else {
                Issue.record("\(error)")
                return
            }
        }
        snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        #expect(snapshot.revision == 2)
        #expect(snapshot.configuration.policy.rules.map(\.id).sorted() == ["r1", "r2"])
        #expect(snapshot.configuration.policy.rules.first { $0.id == "r1" }?.enabled == false)
        #expect(snapshot.configuration.profiles.map(\.id) == ["work"])
        #expect(snapshot.configuration.policy.groups?.first?.name == "Group")
        // Switching the profile is runtime state: no revision change, mode follows the profile, the live policy follows too.
        let switched = try await change([.setActiveProfile("work")], at: 2)
        #expect(switched.revision == 2)
        #expect(switched.effectiveMode == .silentDeny)
        let flow = try await h.admit(provider, address: "203.0.113.9")
        #expect(flow.evaluation.decision?.action == .deny, "silent deny mode of the active profile is applied to new flows")
        await expectFailure(.invalid("Unknown profile")) { _ = try await change([.setActiveProfile("ghost")], at: 2) }
        // Blocklist entries can be left out of a read to keep it small.
        var listRule = Rule(id: "b1", action: .deny, destination: Destination(.domain, "tracker.example"))
        listRule.groupID = "bl"
        _ = try await change([.upsertGroup(RuleGroup(id: "bl", isBlocklist: true)), .upsertRule(listRule)], at: 2)
        let slim = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: false, withReply: $1) }
        #expect(!(slim.configuration.policy.rules.contains { $0.id == "b1" }))
        #expect(slim.omittedRuleCounts == ["bl": 1])
        // Oversized and malformed payloads.
        let huge = Data(repeating: 0x20, count: ConfigurationWire.maximumRequestBytes + 1)
        await expectFailure(.invalid("Payload too large")) { _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: huge, withReply: $1) } }
        await expectFailure(.invalid("Malformed request")) {
            _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: Data("{}".utf8), withReply: $1) }
        }
        // Persisted: a fresh store instance sees every change.
        let reloaded = try await EncryptedConfigurationStore(url: h.directory.appendingPathComponent("configuration.enc"), keys: h.keys).load()
        #expect(reloaded?.revision == 3)
        await h.shutdown()
    }

    @Test("the entries left out of a read come in pages, each for the revision the client has")
    func listEntriesComeInPages() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let names = (0..<900).map { "n\($0).example" }
        let change = ConfigurationChange(expectedRevision: 1, operations: [.replaceNameList(group: RuleGroup(id: "bl", isBlocklist: true), names: names)])
        _ = try await h.agentCall(agent) { [payload = try WireCoding.encoder.encode(change)] in $0.updateConfiguration(payload: payload, withReply: $1) }
        func page(_ group: String = "bl", revision: UInt64 = 2, start: Int) async throws -> BlocklistEntriesPage {
            let payload = try WireCoding.encoder.encode(BlocklistEntriesRequest(groupID: group, revision: revision, start: start))
            return try await h.agentDecode(BlocklistEntriesPage.self, agent) { $0.blocklistEntries?(payload: payload, withReply: $1) }
        }
        let expected = await h.configuration.currentPolicy().rules.rules(inGroup: "bl")
        let all = try await page(start: 0)
        #expect(all.runs.flatMap { Array($0.rules) } == Array(expected))
        let rest = try await page(start: 850)
        #expect(rest.runs.flatMap { Array($0.rules) } == Array(expected[850...]))
        #expect(try await page(start: 900).runs.isEmpty)
        #expect(try await page(start: .max).runs.isEmpty)
        #expect(try await page("other", start: 0).runs.isEmpty)
        await expectFailure(.revisionConflict(current: 2)) { _ = try await page(revision: 1, start: 0) }
        await expectFailure(.invalid("Malformed request")) { _ = try await page(start: -1) }
        await h.shutdown()
    }

    @Test("a page of entries with long notes has fewer of them")
    func aPageStaysUnderItsSize() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let rules = (0..<30).map { number in
            var rule = Rule(id: "e\(number)", action: .deny, destination: Destination(.domain, "n\(number).example"))
            rule.notes = String(repeating: "x", count: 250_000)
            return rule
        }
        try await h.configuration.replaceGroupRules(groupID: "bl", rules: rules, creating: RuleGroup(id: "bl", isBlocklist: true))
        let payload = try WireCoding.encoder.encode(BlocklistEntriesRequest(groupID: "bl", revision: 2, start: 0))
        let data = try await h.agentCall(agent) { $0.blocklistEntries?(payload: payload, withReply: $1) }
        #expect(data.count <= BlocklistEntriesPage.maximumBytes)
        #expect(try WireCoding.decoder.decode(BlocklistEntriesPage.self, from: data).count == 15)
        await h.shutdown()
    }

    @Test("settings are versioned encrypted and opaque")
    func settingsAreVersionedEncryptedAndOpaque() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let initial = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        #expect(initial.revision == 0)
        func update(_ json: String, at revision: UInt64) async throws -> ConfigurationRevisions {
            let payload = try WireCoding.encoder.encode(SettingsChange(expectedRevision: revision, data: Data(json.utf8)))
            return try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.updateSettings(payload: payload, withReply: $1) }
        }
        let first = try await update(#"{"alertTimeout":45,"secretLookingValue":"plaintext-marker"}"#, at: 0)
        #expect(first.settingsRevision == 1)
        #expect(first.revision == 1, "rules revision is independent")
        let second = try await update(#"{"alertTimeout":60}"#, at: 1)
        #expect(second.settingsRevision == 2)
        await expectFailure(.revisionConflict(current: 2)) { _ = try await update("{}", at: 1) }
        await expectFailure(.invalid("Settings must be a JSON object up to \(ConfigurationWire.maximumSettingsBytes) bytes")) {
            _ = try await update("[1,2]", at: 2)
        }
        let read = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        #expect(read.revision == 2)
        #expect(String(decoding: read.data, as: UTF8.self) == #"{"alertTimeout":60}"#)
        // Encrypted on disk and bound to its key.
        _ = try await update(#"{"secretLookingValue":"plaintext-marker"}"#, at: 2)
        let raw = try Data(contentsOf: h.directory.appendingPathComponent("settings.enc"))
        #expect(!(String(decoding: raw, as: UTF8.self).contains("plaintext-marker")))
        let wrong = EncryptedSettingsStore(url: h.directory.appendingPathComponent("settings.enc"), keys: StaticKeys(9), keyIdentifier: "k1")
        await #expect(throws: (any Error).self, "Wrong key opened the settings") {
            _ = try await wrong.load()
        }
        // A new service instance picks the saved settings up.
        let again = try await EncryptedSettingsStore(url: h.directory.appendingPathComponent("settings.enc"), keys: h.keys, keyIdentifier: "k1").load()
        #expect(again?.revision == 3)
        await h.shutdown()
    }

    @Test("writes need an authorized user reads and bare answers do not")
    func writesNeedAnAuthorizedUserReadsAndBareAnswersDoNot() async throws {
        let nobody = geteuid() &+ 1
        let h = try await ServiceHarness.make(writers: [nobody])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let read = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        #expect(read.revision == 1)
        let change = try WireCoding.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) } }
        let settings = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.updateSettings(payload: settings, withReply: $1) } }
        let flow = try await h.admit(provider, address: "192.0.2.77")
        let prompt = try await h.prompts(agent).first!
        let withRule = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: allowRule("sneaky", address: "192.0.2.77")))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.respondWithRule(payload: withRule, withReply: $1) } }
        let bare = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow))
        let answered = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: bare, withReply: $1) }
        #expect(answered.decision.action == .allow)
        #expect(!answered.ruleStored)
        let revisions = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.configurationRevisions(withReply: $1) }
        #expect(revisions == ConfigurationRevisions(revision: 1, settingsRevision: 0))
        _ = flow
        await h.shutdown()
    }

    @Test("provider role cannot reach configuration and wrong pin is rejected")
    func providerRoleCannotReachConfigurationAndWrongPinIsRejected() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        // The provider listener exports ProviderRPC only; an agent-style call is not delivered.
        let wrongRole = h.connect(h.providerServer.listener.endpoint, AgentRPC.self)
        let served = await replyDelivered(wrongRole) { proxy, done in
            (proxy as? AgentRPC)?.configuration(includeBlocklistRules: true) { _, _ in done() }
        }
        #expect(!served, "Provider role served a configuration read")
        // A peer with a different code pin never reaches the exported object.
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        let store = EncryptedConfigurationStore(url: h.directory.appendingPathComponent("other.enc"), keys: h.keys)
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "k1", expectedRevision: nil)
        let storedConfiguration = try await store.load()
        let loaded = try #require(storedConfiguration)
        let config = try await ConfigurationService(store: store, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: service)
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: try .codeDirectoryHash(Data(repeating: 0, count: 20)), coordinator: service, configuration: config,
            writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let reached = await replyDelivered(connection) { proxy, done in
            (proxy as? AgentRPC)?.updateConfiguration(payload: Data("{}".utf8)) { _, _ in done() }
        }
        #expect(!reached, "Wrong-code peer reached the configuration")
        await h.shutdown()
    }

    @Test("unavailable when service has no configuration")
    func unavailableWhenServiceHasNoConfiguration() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let reply = await agentReply(connection) { $0.configurationRevisions(withReply: $1) }
        #expect(reply?.data == nil)
        #expect(reply?.error.map(ServiceReplyError.init(wire:)) == .unavailable)
    }

    @Test("replace group rules keeps user state and other groups")
    func replaceGroupRulesKeepsUserStateAndOtherGroups() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "mine", action: .allow, destination: Destination(.ip, "192.0.2.1"))])
        defer { Task { await h.shutdown() } }
        func deny(_ domain: String) -> Rule { Rule(id: "sub-\(domain)", action: .deny, destination: Destination(.domain, domain)) }
        await #expect(throws: (any Error).self, "Missing group without a template") {
            _ = try await h.configuration.replaceGroupRules(groupID: "feed", rules: [deny("a.example")])
        }
        var revision = try await h.configuration.replaceGroupRules(
            groupID: "feed", rules: [deny("a.example"), deny("b.example")], creating: RuleGroup(id: "feed", isBlocklist: true))
        #expect(revision == 2)
        // The person disables one entry and turns the whole group off; an update must not undo either.
        let snapshot = await h.configuration.snapshot()
        _ = try await h.configuration.apply(
            ConfigurationChange(
                expectedRevision: snapshot.revision,
                operations: [
                    .setRuleEnabled(id: "sub-a.example", enabled: false), .upsertGroup(RuleGroup(id: "feed", enabled: false, isBlocklist: true, name: "Feed"))
                ]))
        revision = try await h.configuration.replaceGroupRules(
            groupID: "feed", rules: [deny("a.example"), deny("c.example")], creating: RuleGroup(id: "feed", isBlocklist: true))
        #expect(revision == 4)
        let result = await h.configuration.snapshot()
        let feed = result.configuration.policy.rules.filter { $0.groupID == "feed" }
        #expect(feed.map(\.id).sorted() == ["sub-a.example", "sub-c.example"])
        #expect(feed.first { $0.id == "sub-a.example" }?.enabled == false)
        #expect(feed.first { $0.id == "sub-c.example" }?.enabled == nil)
        #expect(result.configuration.policy.groups?.first { $0.id == "feed" }?.enabled == false)
        #expect(result.configuration.policy.groups?.first { $0.id == "feed" }?.name == "Feed")
        #expect(result.configuration.policy.rules.contains { $0.id == "mine" })
        await h.shutdown()
    }
}
